//! Encrypted schedule snapshot (Windows DPAPI) and delivered-id bookkeeping.
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};
use std::path::Path;

pub const SCHEMA_VERSION: u32 = 1;
pub const SNAPSHOT_FILE: &str = "reminder_schedule.dat";
pub const DELIVERED_FILE: &str = "reminder_delivered.json";

#[derive(Debug, Clone, PartialEq, Default, Deserialize, Serialize)]
pub struct Item {
    pub id: String,
    #[serde(default)]
    pub record_id: String,
    #[serde(default)]
    pub occurrence: String,
    #[serde(default)]
    pub generation: String,
    pub fire_at_ms: i64,
    pub title: String,
    #[serde(default)]
    pub body: String,
    #[serde(default)]
    pub uri: String,
    #[serde(default)]
    pub actions: bool,
}

#[derive(Debug, Clone, PartialEq, Deserialize, Serialize)]
pub struct Snapshot {
    pub schema_version: u32,
    #[serde(default)]
    pub generated_at_ms: i64,
    pub enabled: bool,
    #[serde(default)]
    pub show_titles: bool,
    #[serde(default)]
    pub items: Vec<Item>,
}

pub fn parse_snapshot(bytes: &[u8]) -> Result<Snapshot, String> {
    let snapshot: Snapshot = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
    if snapshot.schema_version != SCHEMA_VERSION {
        return Err(format!("unsupported schema_version {}", snapshot.schema_version));
    }
    Ok(snapshot)
}

#[cfg(windows)]
mod dpapi {
    use windows::Win32::Foundation::{LocalFree, HLOCAL};
    use windows::Win32::Security::Cryptography::{
        CryptProtectData, CryptUnprotectData, CRYPT_INTEGER_BLOB,
    };

    fn take(blob: CRYPT_INTEGER_BLOB) -> Vec<u8> {
        unsafe {
            let bytes = std::slice::from_raw_parts(blob.pbData, blob.cbData as usize).to_vec();
            // Zero the OS-allocated buffer before releasing it.
            std::ptr::write_bytes(blob.pbData, 0, blob.cbData as usize);
            let _ = LocalFree(Some(HLOCAL(blob.pbData as *mut _)));
            bytes
        }
    }

    #[allow(dead_code)]
    pub fn protect(data: &[u8]) -> Result<Vec<u8>, String> {
        let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB::default();
        unsafe { CryptProtectData(&input, None, None, None, None, 1, &mut out) }
            .map_err(|e| e.to_string())?;
        Ok(take(out))
    }

    pub fn unprotect(data: &[u8]) -> Result<Vec<u8>, String> {
        let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB::default();
        unsafe { CryptUnprotectData(&input, None, None, None, None, 1, &mut out) }
            .map_err(|e| e.to_string())?;
        Ok(take(out))
    }
}
#[cfg(windows)]
#[allow(unused_imports)]
pub use dpapi::{protect, unprotect};

/// Reads, decrypts and parses the snapshot. The plaintext buffer is zeroed.
pub fn load_snapshot(dir: &Path) -> Result<Option<Snapshot>, String> {
    let path = dir.join(SNAPSHOT_FILE);
    let encrypted = match std::fs::read(&path) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.to_string()),
    };
    let mut plain = unprotect(&encrypted)?;
    let parsed = parse_snapshot(&plain);
    plain.iter_mut().for_each(|b| *b = 0);
    parsed.map(Some)
}

pub fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    {
        use std::io::Write;
        let mut file = std::fs::File::create(&tmp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
    }
    // std::fs::rename replaces the destination on Windows (MOVEFILE_REPLACE_EXISTING).
    std::fs::rename(&tmp, path)
}

#[derive(Debug, Default, Deserialize, Serialize)]
pub struct Delivered {
    #[serde(default)]
    pub ids: BTreeMap<String, i64>,
}

impl Delivered {
    pub fn load(dir: &Path) -> Self {
        std::fs::read(dir.join(DELIVERED_FILE))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, dir: &Path) -> std::io::Result<()> {
        let bytes = serde_json::to_vec(self).unwrap_or_default();
        write_atomic(&dir.join(DELIVERED_FILE), &bytes)
    }

    pub fn contains(&self, id: &str) -> bool {
        self.ids.contains_key(id)
    }

    pub fn mark(&mut self, id: &str, at_ms: i64) {
        self.ids.insert(id.to_string(), at_ms);
    }

    /// Drops records whose reminder no longer exists in the snapshot.
    pub fn prune(&mut self, live: &HashSet<&str>) -> bool {
        let before = self.ids.len();
        self.ids.retain(|id, _| live.contains(id.as_str()));
        before != self.ids.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"{"schema_version":1,"generated_at_ms":1,"enabled":true,"show_titles":false,
        "items":[{"id":"a","fire_at_ms":5,"title":"t","body":"b","uri":"xingji://open","actions":true}]}"#;

    #[test]
    fn parses_snapshot_and_defaults_optional_fields() {
        let s = parse_snapshot(SAMPLE.as_bytes()).unwrap();
        assert_eq!(s.items.len(), 1);
        assert_eq!(s.items[0].record_id, "");
        assert!(!s.show_titles);
    }

    #[test]
    fn rejects_bad_schema_and_missing_fields() {
        assert!(parse_snapshot(br#"{"schema_version":2,"enabled":true}"#).is_err());
        assert!(parse_snapshot(br#"{"schema_version":1}"#).is_err());
        assert!(parse_snapshot(br#"{"schema_version":1,"enabled":true,"items":[{"id":"x"}]}"#).is_err());
        assert!(parse_snapshot(b"not json").is_err());
    }

    #[test]
    fn dpapi_round_trip_and_garbage_tolerance() {
        let cipher = protect(SAMPLE.as_bytes()).unwrap();
        assert!(!cipher.windows(5).any(|w| w == b"title"));
        assert_eq!(unprotect(&cipher).unwrap(), SAMPLE.as_bytes());
        assert!(unprotect(b"definitely not dpapi").is_err());
        assert!(unprotect(&[]).is_err());
    }

    #[test]
    fn delivered_round_trip_and_prune() {
        let dir = std::env::temp_dir().join(format!("xj_deliv_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut d = Delivered::default();
        d.mark("a", 1);
        d.mark("b", 2);
        d.save(&dir).unwrap();
        let mut loaded = Delivered::load(&dir);
        assert!(loaded.contains("a") && loaded.contains("b"));
        let live: HashSet<&str> = ["b"].into_iter().collect();
        assert!(loaded.prune(&live));
        assert!(!loaded.contains("a") && loaded.contains("b"));
        assert!(!loaded.prune(&live));
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn snapshot_file_round_trip() {
        let dir = std::env::temp_dir().join(format!("xj_snap_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert!(load_snapshot(&dir).unwrap().is_none());
        write_atomic(&dir.join(SNAPSHOT_FILE), &protect(SAMPLE.as_bytes()).unwrap()).unwrap();
        assert_eq!(load_snapshot(&dir).unwrap().unwrap().items[0].id, "a");
        write_atomic(&dir.join(SNAPSHOT_FILE), b"corrupt").unwrap();
        assert!(load_snapshot(&dir).is_err());
        std::fs::remove_dir_all(&dir).ok();
    }
}
