-- Upgrade an existing XingJi v2 schema as its owner/administrator.
-- Transactional and repeatable. The API version stays 2: no client change is
-- needed, cursors stay contiguous and every returned packet still authenticates.
--
-- Effect: when a record is written again, the encrypted packets of its older
-- change rows are emptied ('{}'). api_changes answers such a row with the
-- record's current packet and revision, so a device that has not pulled it yet
-- simply receives the latest state earlier (applying it twice is idempotent).
BEGIN;

CREATE INDEX IF NOT EXISTS changes_record_idx ON xingji.changes(vault_id,record_id);

CREATE OR REPLACE FUNCTION xingji.api_put_v1(p_vault uuid,p_device uuid,p_base bigint,p_packet jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,xingji AS $$
DECLARE v_record uuid; v_operation uuid; v_packet jsonb; v_old xingji.records%ROWTYPE;
  v_previous xingji.changes%ROWTYPE; v_revision bigint; v_cursor bigint;
BEGIN
  PERFORM xingji.authorize(p_vault);
  IF NOT EXISTS(SELECT 1 FROM xingji.devices WHERE vault_id=p_vault AND device_id=p_device
    AND db_role=session_user AND NOT revoked) THEN
    RAISE EXCEPTION 'device access denied' USING ERRCODE='42501';
  END IF;
  IF p_packet->>'vault_id' IS DISTINCT FROM p_vault::text OR p_packet->>'format' IS DISTINCT FROM '1'
    OR p_packet->>'key_version' IS DISTINCT FROM '1' OR jsonb_typeof(p_packet->'deleted') IS DISTINCT FROM 'boolean'
    OR p_base<0 OR octet_length(p_packet::text)>2097152
    OR octet_length(decode(p_packet->>'nonce','base64')) IS DISTINCT FROM 24
    OR coalesce(octet_length(decode(p_packet->>'payload','base64')),0)<16 THEN
    RAISE EXCEPTION 'invalid encrypted record' USING ERRCODE='22023';
  END IF;
  v_record := (p_packet->>'record_id')::uuid;
  v_operation := (p_packet->>'operation_id')::uuid;
  -- Store a strict allow-list; a buggy client cannot smuggle plaintext fields here.
  v_packet := jsonb_build_object('vault_id',p_vault,'record_id',v_record,'operation_id',v_operation,
    'format',1,'key_version',1,'deleted',(p_packet->>'deleted')::boolean,
    'nonce',p_packet->>'nonce','payload',p_packet->>'payload');
  -- All writers lock the same row BEFORE checking versions and allocating a cursor.
  PERFORM 1 FROM xingji.vaults WHERE id=p_vault FOR UPDATE;
  SELECT * INTO v_previous FROM xingji.changes WHERE vault_id=p_vault AND operation_id=v_operation;
  IF FOUND THEN
    -- A compacted row has an empty packet, so only the record id can be compared.
    IF v_previous.record_id<>v_record
      OR (v_previous.packet<>'{}'::jsonb AND v_previous.packet<>v_packet) THEN
      RAISE EXCEPTION 'operation id reused with different content' USING ERRCODE='22023';
    END IF;
    RETURN jsonb_build_object('status','ok','revision',v_previous.revision,'cursor',v_previous.cursor);
  END IF;
  SELECT * INTO v_old FROM xingji.records WHERE vault_id=p_vault AND record_id=v_record;
  IF coalesce(v_old.revision,0)<>p_base THEN
    RETURN jsonb_build_object('status','conflict','revision',coalesce(v_old.revision,0),'packet',v_old.packet);
  END IF;
  v_revision:=p_base+1;
  UPDATE xingji.vaults SET cursor=cursor+1 WHERE id=p_vault RETURNING cursor INTO v_cursor;
  INSERT INTO xingji.records(vault_id,record_id,revision,packet) VALUES(p_vault,v_record,v_revision,v_packet)
  ON CONFLICT(vault_id,record_id) DO UPDATE SET revision=excluded.revision,packet=excluded.packet;
  INSERT INTO xingji.changes(vault_id,cursor,record_id,revision,operation_id,packet)
  VALUES(p_vault,v_cursor,v_record,v_revision,v_operation,v_packet);
  -- Older versions of this record are superseded by the row just written.
  UPDATE xingji.changes SET packet='{}'::jsonb
  WHERE vault_id=p_vault AND record_id=v_record AND cursor<v_cursor AND packet<>'{}'::jsonb;
  PERFORM pg_notify('xingji_changes',p_vault::text);
  RETURN jsonb_build_object('status','ok','revision',v_revision,'cursor',v_cursor);
END $$;

CREATE OR REPLACE FUNCTION xingji.api_changes(p_vault uuid,p_after bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,xingji AS $$
DECLARE result jsonb;
BEGIN
  PERFORM xingji.authorize(p_vault);
  SELECT coalesce(jsonb_agg(jsonb_build_object('cursor',cursor,'revision',revision,'packet',packet) ORDER BY cursor),'[]'::jsonb)
  INTO result FROM (
    -- Purge markers win; a compacted row is answered with the current record.
    SELECT c.cursor,coalesce(p.revision,r.revision,c.revision) AS revision,
      coalesce(p.packet,r.packet,c.packet) AS packet
    FROM xingji.changes c
    LEFT JOIN xingji.purges p ON p.vault_id=c.vault_id AND p.record_id=c.record_id
    LEFT JOIN xingji.records r ON r.vault_id=c.vault_id AND r.record_id=c.record_id
      AND c.packet='{}'::jsonb
    WHERE c.vault_id=p_vault AND c.cursor>p_after ORDER BY c.cursor LIMIT 200
  ) page;
  RETURN result;
END $$;

-- One-time backfill: empty every change row that a later row of the same record supersedes.
UPDATE xingji.changes c SET packet='{}'::jsonb
WHERE c.packet<>'{}'::jsonb
  AND EXISTS(SELECT 1 FROM xingji.changes n
    WHERE n.vault_id=c.vault_id AND n.record_id=c.record_id AND n.cursor>c.cursor);

REVOKE ALL ON FUNCTION xingji.api_put_v1(uuid,uuid,bigint,jsonb) FROM PUBLIC,xingji_client;
COMMIT;
