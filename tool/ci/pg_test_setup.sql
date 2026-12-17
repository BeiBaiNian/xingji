-- Roles used by the PostgreSQL integration tests (test/sync_integration_test.dart,
-- test/purge_sync_test.dart, test/transport_test.dart). Test instance only:
-- run it as the superuser after database/001..003, never against real data.
-- Connections use trust authentication; the roles have no passwords.

CREATE ROLE xingji_test_admin LOGIN SUPERUSER;

CREATE ROLE test_device_a LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
CREATE ROLE test_device_b LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
-- Has the client role but is never added to xingji.vault_access.
CREATE ROLE test_stranger LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;

GRANT xingji_client TO test_device_a, test_device_b, test_stranger;
