//! Read, write, inspect, and composite upstream Koharu (v0.117.0+) `.khr` SQLite projects.
//!
//! Format compatibility (`koharu-scene` v1.6.0):
//! - SQLite 3 database with `PRAGMA application_id = 0x4B485255` (`"KHRU"`), `page_size = 16384`, WAL mode
//! - Tables: `project(id, version, pages, meta)`, `pages(id, page)`, `tiles(layer, x, y, hash)`, `blobs(hash, bytes)`
//! - Exclusive locking (`PRAGMA locking_mode = EXCLUSIVE`) while open in Koharu.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs::{self, OpenOptions};
use std::io::{Cursor, Read as _, Write as _};
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

use anyhow::{anyhow, bail, Context as _, Result};
use flate2::read::ZlibDecoder;
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::{ExtendedColorType, GenericImageView as _, ImageEncoder as _, ImageFormat, ImageReader};
use rusqlite::{params, Connection, ErrorCode, OpenFlags, OptionalExtension};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::koharu::{
    KoharuPageOverview, KoharuPageSceneDto, KoharuProjectLockProbe, KoharuProjectSummary,
    KoharuRasterLayerDto, KoharuRect, KoharuTextLayerDto, KoharuWriteRequest, KoharuWriteResult,
};

/// `"KHRU"` in SQLite's header, matching `koharu-scene/src/store.rs`.
pub(crate) const APPLICATION_ID: i32 = 0x4B48_5255;
const FORMAT_VERSION: &str = "1.6.0";
const PAGE_SIZE: u32 = 16384;
const TILE_SIZE: i64 = 64;

const SCHEMA: &str = "
    CREATE TABLE project(
      id TEXT PRIMARY KEY,
      version TEXT NOT NULL,
      pages TEXT NOT NULL,
      meta TEXT NOT NULL
    ) STRICT;
    CREATE TABLE pages(id TEXT PRIMARY KEY, page TEXT NOT NULL) STRICT;
    CREATE TABLE tiles(
      layer TEXT NOT NULL,
      x INTEGER NOT NULL,
      y INTEGER NOT NULL,
      hash TEXT NOT NULL,
      PRIMARY KEY(layer, x, y)
    ) STRICT, WITHOUT ROWID;
    CREATE TABLE blobs(hash TEXT PRIMARY KEY, bytes BLOB NOT NULL) STRICT;
";

/// Default project style metadata matching `koharu-renderer/src/config.rs` defaults.
const DEFAULT_META_JSON: &str = r#"{"styles":{"antique":{"Cyrl":{"family":"CCWildWords","weight":null,"italic":null},"Grek":{"family":"CCWildWords","weight":null,"italic":null},"Hans":{"family":"Adobe 黑体 Std","weight":null,"italic":null},"Hant":{"family":"微軟正黑體","weight":null,"italic":null},"Jpan":{"family":"小塚ゴシック Pr6N","weight":null,"italic":null},"Latn":{"family":"CCWildWords","weight":null,"italic":null}},"mincho":{"Cyrl":{"family":null,"weight":null,"italic":true},"Grek":{"family":null,"weight":null,"italic":true},"Hans":{"family":"Adobe 宋体 Std","weight":null,"italic":null},"Hant":{"family":"Adobe 明體 Std","weight":null,"italic":null},"Jpan":{"family":"小塚明朝 Pr6N","weight":null,"italic":null},"Latn":{"family":"CCVictorySpeechLower","weight":null,"italic":null}},"gothic":{"Hans":{"family":"思源黑体 CN","weight":null,"italic":null},"Latn":{"family":"CreativeBlock BB","weight":null,"italic":null}},"rounded":{"Cyrl":{"family":null,"weight":null,"italic":true},"Grek":{"family":null,"weight":null,"italic":true},"Hans":{"family":"方正准圆_GBK","weight":null,"italic":null},"Hant":{"family":"華康儷特圓","weight":null,"italic":null},"Latn":{"family":"Anime Ace 3 BB","weight":null,"italic":true}},"handwriting":{"Hans":{"family":"国祥手写体","weight":null,"italic":null},"Hant":{"family":"華康鋼筆體W2","weight":null,"italic":null},"Jpan":{"family":"瀬戸フォント","weight":null,"italic":null},"Latn":{"family":"Ashcan BB","weight":null,"italic":null}},"brush":{"Cyrl":{"family":null,"weight":700,"italic":true},"Grek":{"family":null,"weight":700,"italic":true},"Hans":{"family":"方正行楷_GBK","weight":null,"italic":null},"Hant":{"family":"華康超特楷體斜","weight":null,"italic":null},"Jpan":{"family":"CRＣ＆Ｇ由紀葉太楷書体","weight":null,"italic":null},"Latn":{"family":"Ninjutsu BB","weight":null,"italic":null}},"design":{"Cyrl":{"family":null,"weight":700,"italic":true},"Grek":{"family":null,"weight":700,"italic":true},"Hans":{"family":"华康POP1体W5","weight":null,"italic":null},"Hant":{"family":"華康POP1體W7","weight":null,"italic":null},"Jpan":{"family":"FOT-スランプ Std","weight":null,"italic":null},"Latn":{"family":"Voice Activated BB","weight":null,"italic":null}},"pop":{"Latn":{"family":"Komika Slick","weight":null,"italic":null}},"decorative":{"Latn":{"family":"ManEater BB","weight":null,"italic":null}}}}"#;

// ============================================================================
// Scene JSON schema (`koharu-scene` v1.x)
// ============================================================================

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
struct KhrMeta {
    #[serde(default)]
    styles: BTreeMap<String, BTreeMap<String, KhrFace>>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
struct KhrFace {
    #[serde(default)]
    family: Option<String>,
    #[serde(default)]
    weight: Option<u16>,
    #[serde(default)]
    italic: Option<bool>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct KhrSize {
    width: u32,
    height: u32,
}

#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize)]
struct KhrOffset {
    #[serde(default)]
    x: i32,
    #[serde(default)]
    y: i32,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
struct KhrRect {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
struct KhrBounds {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct KhrBackground {
    file: String,
    visible: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    region: Option<KhrRect>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct KhrPage {
    id: String,
    size: KhrSize,
    background: Option<KhrBackground>,
    #[serde(default)]
    layers: Vec<KhrLayer>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct KhrLayer {
    id: String,
    #[serde(default)]
    name: String,
    #[serde(default = "default_true")]
    visible: bool,
    #[serde(default)]
    locked: bool,
    #[serde(default = "default_one")]
    opacity: f32,
    #[serde(default)]
    blend: Option<String>,
    #[serde(default)]
    kind: String,
    // Group / Panel / Balloon
    #[serde(default)]
    outline: Option<String>,
    // Image
    #[serde(default)]
    file: Option<String>,
    #[serde(default)]
    transform: Option<serde_json::Value>,
    // Raster / Mask
    #[serde(default)]
    offset: Option<KhrOffset>,
    #[serde(default)]
    mode: Option<String>,
    // Block
    #[serde(default)]
    role: Option<String>,
    #[serde(default)]
    source: Option<KhrText>,
    #[serde(default)]
    translation: Option<KhrText>,
    #[serde(default)]
    mask: Option<Box<KhrPartLayer>>,
    #[serde(default)]
    cleanup: Option<Box<KhrPartLayer>>,
    // Standalone Text (flattened fields)
    #[serde(default)]
    content: Option<KhrRichText>,
    #[serde(default)]
    style: Option<KhrTextStyle>,
    #[serde(default)]
    frame: Option<KhrFrame>,
    #[serde(default)]
    direction: Option<String>,
    #[serde(default)]
    language: Option<String>,
    // Children
    #[serde(default)]
    children: Vec<KhrLayer>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct KhrPartLayer {
    id: String,
    #[serde(default = "default_true")]
    visible: bool,
    #[serde(default = "default_one")]
    opacity: f32,
    #[serde(default)]
    offset: KhrOffset,
    #[serde(default)]
    mode: Option<String>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
struct KhrCharStyle {
    #[serde(default)]
    family: Option<String>,
    #[serde(default)]
    weight: Option<u16>,
    #[serde(default)]
    italic: Option<bool>,
    #[serde(default)]
    size: Option<f64>,
    #[serde(default)]
    fill: Option<[f32; 4]>,
    #[serde(default)]
    stroke: Option<[f32; 4]>,
    #[serde(default)]
    stroke_width: Option<f64>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
struct KhrTextStyle {
    #[serde(default)]
    chars: KhrCharStyle,
    #[serde(default)]
    align: Option<String>,
    #[serde(default)]
    line_height: Option<f64>,
    #[serde(default)]
    kernel: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct KhrSpan {
    #[serde(default)]
    insert: String,
    #[serde(default)]
    attributes: KhrCharStyle,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
enum KhrRichText {
    Plain(String),
    Spans(Vec<KhrSpan>),
}

impl Default for KhrRichText {
    fn default() -> Self {
        Self::Spans(Vec::new())
    }
}

impl KhrRichText {
    fn plain_text(&self) -> String {
        match self {
            Self::Plain(s) => s.clone(),
            Self::Spans(spans) => spans.iter().map(|s| s.insert.as_str()).collect(),
        }
    }
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum KhrFrame {
    #[default]
    Point,
    Box {
        bounds: KhrBounds,
        #[serde(default)]
        fit: Option<String>,
        #[serde(default)]
        anchor: Option<String>,
    },
    Path {
        path: String,
        #[serde(default)]
        fit: Option<String>,
        #[serde(default)]
        anchor: Option<String>,
        #[serde(default)]
        inset: Option<f64>,
    },
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
struct KhrText {
    #[serde(default)]
    content: KhrRichText,
    #[serde(default)]
    style: KhrTextStyle,
    #[serde(default)]
    frame: KhrFrame,
    #[serde(default)]
    direction: Option<String>,
    #[serde(default)]
    language: Option<String>,
    #[serde(default)]
    transform: Option<Vec<[f64; 3]>>,
}

fn default_true() -> bool {
    true
}

fn default_one() -> f32 {
    1.0
}

// ============================================================================
// File detection, timestamps, and lock probing
// ============================================================================

pub(crate) fn is_khr_file(path: &Path) -> bool {
    if !path.is_file() {
        return false;
    }
    let Some(file_name) = path.file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    if file_name.starts_with('.') {
        return false;
    }
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("khr"))
}

fn wal_path(path: &Path) -> PathBuf {
    let mut os = path.as_os_str().to_owned();
    os.push("-wal");
    os.into()
}

pub(crate) fn khr_modified_ms(path: &Path) -> i64 {
    let mut latest = 0i64;
    for candidate in [path.to_path_buf(), wal_path(path)] {
        if let Ok(meta) = fs::metadata(&candidate) {
            if let Ok(modified) = meta.modified() {
                if let Ok(dur) = modified.duration_since(UNIX_EPOCH) {
                    latest = latest.max(dur.as_millis() as i64);
                }
            }
        }
    }
    latest
}

fn sqlite_immutable_uri(path: &Path) -> String {
    let raw = path.to_string_lossy();
    let mut encoded = String::with_capacity(raw.len() + 24);
    encoded.push_str("file:");
    for ch in raw.chars() {
        match ch {
            '%' => encoded.push_str("%25"),
            '?' => encoded.push_str("%3F"),
            '#' => encoded.push_str("%23"),
            '\\' if cfg!(windows) => encoded.push('/'),
            other => encoded.push(other),
        }
    }
    encoded.push_str("?immutable=1");
    encoded
}

fn is_busy_error(err: &rusqlite::Error) -> bool {
    matches!(
        err.sqlite_error_code(),
        Some(ErrorCode::DatabaseBusy | ErrorCode::DatabaseLocked)
    )
}

/// Checks whether another process (e.g. Better Koharu) currently holds an
/// exclusive SQLite lock on `path` without creating `-shm` or `-wal` files.
pub(crate) fn is_khr_locked(path: &Path) -> bool {
    let Ok(conn) = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    ) else {
        return false;
    };
    let _ = conn.busy_timeout(Duration::ZERO);
    if let Err(err) = conn.execute_batch("PRAGMA locking_mode=EXCLUSIVE; PRAGMA query_only=ON;") {
        return is_busy_error(&err);
    }
    match conn.query_row("PRAGMA application_id", [], |row| row.get::<_, i32>(0)) {
        Ok(_) => false,
        Err(err) => is_busy_error(&err),
    }
}

/// Opens a `.khr` database for read-only inspection.
///
/// Uses `SQLITE_OPEN_READ_WRITE` + `PRAGMA locking_mode=EXCLUSIVE; PRAGMA query_only=ON;`
/// (matching Koharu's own WAL exclusive locking so SQLite keeps the WAL index in
/// memory and never creates `-shm`, while disallowing writes).
///
/// If Koharu currently holds the exclusive SQLite lock (`DatabaseBusy`), falls
/// back to SQLite's `immutable=1` read-only mode and reports `is_open = true`
/// so Mangayomi can still display the project and its `"OPEN"` badge.
fn open_khr_for_read(path: &Path) -> Result<(Connection, bool)> {
    let open_rw = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    );
    match open_rw {
        Ok(conn) => {
            conn.busy_timeout(Duration::ZERO)?;
            let probe = conn
                .execute_batch("PRAGMA locking_mode=EXCLUSIVE; PRAGMA query_only=ON;")
                .and_then(|()| {
                    conn.query_row("PRAGMA application_id", [], |row| row.get::<_, i32>(0))
                });
            match probe {
                Ok(app_id) => {
                    if app_id != APPLICATION_ID {
                        bail!(
                            "{} is not a valid Koharu .khr project (application_id={app_id})",
                            path.display()
                        );
                    }
                    return Ok((conn, false));
                }
                Err(err) if is_busy_error(&err) => {
                    drop(conn);
                }
                Err(err) => return Err(err.into()),
            }
        }
        Err(_) => {}
    }

    // Fallback: project is locked by Koharu (or read-only on disk) -> read committed snapshot.
    let uri = sqlite_immutable_uri(path);
    let ro = Connection::open_with_flags(
        &uri,
        OpenFlags::SQLITE_OPEN_READ_ONLY
            | OpenFlags::SQLITE_OPEN_URI
            | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .with_context(|| format!("failed to open project snapshot {}", path.display()))?;
    let app_id: i32 = ro.query_row("PRAGMA application_id", [], |row| row.get(0))?;
    if app_id != APPLICATION_ID {
        bail!("{} is not a valid Koharu .khr project", path.display());
    }
    Ok((ro, is_khr_locked(path)))
}

// ============================================================================
// Probing, Scanning, and Inspecting `.khr` Projects
// ============================================================================

pub(crate) fn probe_khr_locks(projects_dir: &Path) -> Result<Vec<KoharuProjectLockProbe>> {
    if !projects_dir.is_dir() {
        return Ok(Vec::new());
    }
    let mut results = Vec::new();
    for entry in fs::read_dir(projects_dir)? {
        let Ok(entry) = entry else { continue };
        let path = entry.path();
        if !is_khr_file(&path) {
            continue;
        }
        let modified_ms = khr_modified_ms(&path);
        results.push(KoharuProjectLockProbe {
            path: path.to_string_lossy().into_owned(),
            is_open_in_koharu: is_khr_locked(&path),
            state_modified_ms: modified_ms,
        });
    }
    Ok(results)
}

pub(crate) fn scan_khr_projects(projects_dir: &Path) -> Result<Vec<KoharuProjectSummary>> {
    if !projects_dir.is_dir() {
        return Ok(Vec::new());
    }
    let mut results = Vec::new();
    for entry in fs::read_dir(projects_dir)? {
        let Ok(entry) = entry else { continue };
        let path = entry.path();
        if !is_khr_file(&path) {
            continue;
        }
        match inspect_khr_project(&path) {
            Ok(summary) => results.push(summary),
            Err(_) => {
                // If a brand-new project is exclusively locked before its first WAL checkpoint,
                // keep it visible with an OPEN badge rather than hiding it from the hub.
                if is_khr_locked(&path) {
                    let name = path
                        .file_stem()
                        .and_then(|s| s.to_str())
                        .unwrap_or("Untitled")
                        .to_owned();
                    results.push(KoharuProjectSummary {
                        name,
                        path: path.to_string_lossy().into_owned(),
                        document_id: String::new(),
                        revision: 0,
                        page_order_epoch: 0,
                        page_count: 0,
                        detected_page_count: 0,
                        ocr_page_count: 0,
                        inpainted_page_count: 0,
                        translated_page_count: 0,
                        total_text_blocks: 0,
                        translated_text_blocks: 0,
                        source_locale: None,
                        target_locales: Vec::new(),
                        cover_blob_path: None,
                        last_modified_ms: khr_modified_ms(&path),
                        is_open_in_koharu: true,
                        page_epochs: BTreeMap::new(),
                        pages: Vec::new(),
                    });
                }
            }
        }
    }
    results.sort_by(|a, b| {
        b.last_modified_ms
            .cmp(&a.last_modified_ms)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });
    Ok(results)
}

fn load_project_row(conn: &Connection) -> Result<(String, Vec<String>, KhrMeta)> {
    // Handle both v1.2.0+ (with `meta` column) and earlier v1.0/1.1 schemas (without `meta`).
    let has_meta: bool = conn
        .prepare("PRAGMA table_info(project)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .filter_map(|r| r.ok())
        .any(|col| col == "meta");

    let (id, pages_json, meta_json): (String, String, Option<String>) = if has_meta {
        conn.query_row("SELECT id, pages, meta FROM project LIMIT 1", [], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?
    } else {
        conn.query_row("SELECT id, pages FROM project LIMIT 1", [], |row| {
            Ok((row.get(0)?, row.get(1)?, None))
        })?
    };

    let order: Vec<String> = serde_json::from_str(&pages_json).unwrap_or_default();
    let meta: KhrMeta = meta_json
        .as_deref()
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_default();
    Ok((id, order, meta))
}

fn hash_to_u53(hash: blake3::Hash) -> u64 {
    let bytes = hash.as_bytes();
    let raw = u64::from_le_bytes(bytes[..8].try_into().unwrap());
    // Fit safely into 53 bits for Dart/JSON number precision; avoid 0.
    let v = raw & 0x001F_FFFF_FFFF_FFFF;
    if v == 0 { 1 } else { v }
}

fn detect_image_ext(bytes: &[u8]) -> &'static str {
    if bytes.len() >= 8 && &bytes[..8] == b"\x89PNG\r\n\x1a\n" {
        ".png"
    } else if bytes.len() >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
        ".jpg"
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        ".webp"
    } else {
        ".png"
    }
}

fn materialize_cover_blob(
    conn: &Connection,
    bg: &KhrBackground,
) -> Option<String> {
    let cache_dir = std::env::temp_dir().join("mangayomi_koharu_covers");
    let key = match bg.region {
        Some(r) => format!("{}_{}_{}_{}_{}", bg.file, r.x, r.y, r.width, r.height),
        None => bg.file.clone(),
    };
    // Check if already cached under any recognized extension
    for ext in [".png", ".jpg", ".webp"] {
        let candidate = cache_dir.join(format!("{key}{ext}"));
        if candidate.is_file() {
            return Some(candidate.to_string_lossy().into_owned());
        }
    }
    let bytes: Vec<u8> = conn
        .query_row(
            "SELECT bytes FROM blobs WHERE hash = ?1",
            params![bg.file],
            |row| row.get(0),
        )
        .optional()
        .ok()??;

    let (final_bytes, ext) = if let Some(region) = bg.region {
        let img = decode_image_with_limits(&bytes).ok()?;
        let cropped = img.crop_imm(
            region.x.unsigned_abs(),
            region.y.unsigned_abs(),
            region.width,
            region.height,
        );
        let rgba = cropped.into_rgba8();
        let (w, h) = rgba.dimensions();
        let mut png = Vec::new();
        PngEncoder::new_with_quality(&mut png, CompressionType::Fast, FilterType::Sub)
            .write_image(rgba.as_raw(), w, h, ExtendedColorType::Rgba8)
            .ok()?;
        (png, ".png")
    } else {
        let ext = detect_image_ext(&bytes);
        (bytes, ext)
    };

    let _ = fs::create_dir_all(&cache_dir);
    let dest = cache_dir.join(format!("{key}{ext}"));
    if !dest.is_file() {
        let tmp = cache_dir.join(format!(".{key}.{}.tmp", Uuid::now_v7()));
        if let Ok(mut f) = OpenOptions::new().create_new(true).write(true).open(&tmp) {
            if f.write_all(&final_bytes).is_ok() {
                let _ = fs::rename(&tmp, &dest);
            } else {
                let _ = fs::remove_file(&tmp);
            }
        }
    }
    dest.is_file().then(|| dest.to_string_lossy().into_owned())
}

fn collect_layer_ids_for_tiles(layers: &[KhrLayer], out: &mut Vec<String>) {
    for layer in layers {
        match layer.kind.as_str() {
            "raster" | "mask" => out.push(layer.id.clone()),
            "block" => {
                if let Some(m) = &layer.mask {
                    out.push(m.id.clone());
                }
                if let Some(c) = &layer.cleanup {
                    out.push(c.id.clone());
                }
            }
            _ => {}
        }
        collect_layer_ids_for_tiles(&layer.children, out);
    }
}

pub(crate) fn inspect_khr_project(path: &Path) -> Result<KoharuProjectSummary> {
    let (conn, is_open) = open_khr_for_read(path)?;
    let modified_ms = khr_modified_ms(path);
    let name = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_owned();

    let (doc_id, order, _meta) = load_project_row(&conn)?;

    // Preload tile hashes grouped by layer in a single table scan.
    let mut tiles_by_layer: HashMap<String, Vec<(i32, i32, String)>> = HashMap::new();
    {
        let mut stmt = conn.prepare("SELECT layer, x, y, hash FROM tiles")?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let layer: String = row.get(0)?;
            let x: i32 = row.get(1)?;
            let y: i32 = row.get(2)?;
            let hash: String = row.get(3)?;
            tiles_by_layer.entry(layer).or_default().push((x, y, hash));
        }
    }
    for tiles in tiles_by_layer.values_mut() {
        tiles.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
    }

    // Load all page JSON strings keyed by page id.
    let mut pages_by_id: HashMap<String, String> = HashMap::new();
    {
        let mut stmt = conn.prepare("SELECT id, page FROM pages")?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let json: String = row.get(1)?;
            pages_by_id.insert(id, json);
        }
    }

    let order_json = serde_json::to_string(&order).unwrap_or_default();
    let page_order_epoch = hash_to_u53(blake3::hash(order_json.as_bytes()));

    let mut detected_page_count = 0usize;
    let mut ocr_page_count = 0usize;
    let mut inpainted_page_count = 0usize;
    let mut translated_page_count = 0usize;
    let mut total_text_blocks = 0usize;
    let mut translated_text_blocks = 0usize;
    let mut source_locale: Option<String> = None;
    let mut target_locales_set: BTreeSet<String> = BTreeSet::new();
    let mut cover_blob_path: Option<String> = None;
    let mut page_epochs = BTreeMap::new();
    let mut pages = Vec::with_capacity(order.len());
    let mut project_hasher = blake3::Hasher::new();
    project_hasher.update(order_json.as_bytes());

    for (idx, page_id) in order.iter().enumerate() {
        let Some(page_json) = pages_by_id.get(page_id) else {
            continue;
        };
        let Ok(page) = serde_json::from_str::<KhrPage>(page_json) else {
            continue;
        };

        if cover_blob_path.is_none() {
            if let Some(bg) = &page.background {
                cover_blob_path = materialize_cover_blob(&conn, bg);
            }
        }

        // Compute deterministic per-page epoch from page JSON + its tile hashes.
        let mut page_hasher = blake3::Hasher::new();
        page_hasher.update(page_json.as_bytes());
        let mut tile_layers = Vec::new();
        collect_layer_ids_for_tiles(&page.layers, &mut tile_layers);
        tile_layers.sort();
        for lid in &tile_layers {
            if let Some(tiles) = tiles_by_layer.get(lid) {
                page_hasher.update(lid.as_bytes());
                for (tx, ty, hash) in tiles {
                    page_hasher.update(&tx.to_le_bytes());
                    page_hasher.update(&ty.to_le_bytes());
                    page_hasher.update(hash.as_bytes());
                }
            }
        }
        let page_hash = page_hasher.finalize();
        project_hasher.update(page_hash.as_bytes());
        let epoch = hash_to_u53(page_hash);
        page_epochs.insert(page.id.clone(), epoch);

        let mut has_detection = false;
        let mut has_ocr = false;
        let mut has_inpainting = false;
        let mut page_text_blocks = 0usize;
        let mut page_translated_blocks = 0usize;

        fn scan_layers(
            layers: &[KhrLayer],
            tiles_by_layer: &HashMap<String, Vec<(i32, i32, String)>>,
            has_detection: &mut bool,
            has_ocr: &mut bool,
            has_inpainting: &mut bool,
            page_text_blocks: &mut usize,
            page_translated_blocks: &mut usize,
            source_locale: &mut Option<String>,
            target_locales: &mut BTreeSet<String>,
        ) {
            for layer in layers {
                match layer.kind.as_str() {
                    "panel" | "balloon" => {
                        *has_detection = true;
                    }
                    "raster" => {
                        if tiles_by_layer
                            .get(&layer.id)
                            .is_some_and(|t| !t.is_empty())
                        {
                            *has_inpainting = true;
                        }
                    }
                    "block" => {
                        *has_detection = true;
                        if let Some(cleanup) = &layer.cleanup {
                            if tiles_by_layer
                                .get(&cleanup.id)
                                .is_some_and(|t| !t.is_empty())
                            {
                                *has_inpainting = true;
                            }
                        }
                        let has_src = layer
                            .source
                            .as_ref()
                            .is_some_and(|s| !s.content.plain_text().trim().is_empty());
                        if has_src {
                            *has_ocr = true;
                            *page_text_blocks += 1;
                            if source_locale.is_none() {
                                if let Some(lang) = layer
                                    .source
                                    .as_ref()
                                    .and_then(|s| s.language.as_deref())
                                    .filter(|l| !l.is_empty() && *l != "und")
                                {
                                    *source_locale = Some(lang.to_owned());
                                }
                            }
                        }
                        let has_tr = layer
                            .translation
                            .as_ref()
                            .is_some_and(|t| !t.content.plain_text().trim().is_empty());
                        if has_tr {
                            *page_translated_blocks += 1;
                            if let Some(lang) = layer
                                .translation
                                .as_ref()
                                .and_then(|t| t.language.as_deref())
                                .filter(|l| !l.is_empty() && *l != "und")
                            {
                                target_locales.insert(lang.to_owned());
                            }
                        }
                    }
                    "text" => {
                        let has_tr = layer
                            .content
                            .as_ref()
                            .is_some_and(|c| !c.plain_text().trim().is_empty());
                        if has_tr {
                            *page_translated_blocks += 1;
                            if let Some(lang) = layer
                                .language
                                .as_deref()
                                .filter(|l| !l.is_empty() && *l != "und")
                            {
                                target_locales.insert(lang.to_owned());
                            }
                        }
                    }
                    _ => {}
                }
                scan_layers(
                    &layer.children,
                    tiles_by_layer,
                    has_detection,
                    has_ocr,
                    has_inpainting,
                    page_text_blocks,
                    page_translated_blocks,
                    source_locale,
                    target_locales,
                );
            }
        }

        scan_layers(
            &page.layers,
            &tiles_by_layer,
            &mut has_detection,
            &mut has_ocr,
            &mut has_inpainting,
            &mut page_text_blocks,
            &mut page_translated_blocks,
            &mut source_locale,
            &mut target_locales_set,
        );

        if page_translated_blocks > page_text_blocks {
            page_text_blocks = page_translated_blocks;
        }
        let has_translation = page_translated_blocks > 0;
        if has_detection {
            detected_page_count += 1;
        }
        if has_ocr {
            ocr_page_count += 1;
        }
        if has_inpainting {
            inpainted_page_count += 1;
        }
        if has_translation {
            translated_page_count += 1;
        }
        total_text_blocks += page_text_blocks;
        translated_text_blocks += page_translated_blocks;

        pages.push(KoharuPageOverview {
            id: page.id,
            index: idx,
            label: format!("Page {}", idx + 1),
            width: f64::from(page.size.width),
            height: f64::from(page.size.height),
            epoch,
            // Blobs live inside SQLite rather than loose files on disk.
            source_blob_path: None,
            has_detection,
            has_ocr,
            has_inpainting,
            has_translation,
            text_block_count: page_text_blocks,
            translated_block_count: page_translated_blocks,
        });
    }

    let revision = hash_to_u53(project_hasher.finalize());

    Ok(KoharuProjectSummary {
        name,
        path: path.to_string_lossy().into_owned(),
        document_id: doc_id,
        revision,
        page_order_epoch,
        page_count: pages.len(),
        detected_page_count,
        ocr_page_count,
        inpainted_page_count,
        translated_page_count,
        total_text_blocks,
        translated_text_blocks,
        source_locale,
        target_locales: target_locales_set.into_iter().collect(),
        cover_blob_path,
        last_modified_ms: modified_ms,
        is_open_in_koharu: is_open,
        page_epochs,
        pages,
    })
}

// ============================================================================
// Page Scene Extraction (`.khr` SQLite -> KoharuPageSceneDto)
// ============================================================================

fn rgba_f32_to_u8(rgba: [f32; 4]) -> [u8; 4] {
    [
        (rgba[0].clamp(0.0, 1.0) * 255.0).round() as u8,
        (rgba[1].clamp(0.0, 1.0) * 255.0).round() as u8,
        (rgba[2].clamp(0.0, 1.0) * 255.0).round() as u8,
        (rgba[3].clamp(0.0, 1.0) * 255.0).round() as u8,
    ]
}

fn infer_script(language: Option<&str>, text: &str) -> &'static str {
    if let Some(lang) = language {
        let lower = lang.to_ascii_lowercase();
        if lower.starts_with("ja") {
            return "Jpan";
        }
        if lower.contains("hant") || lower.ends_with("-tw") || lower.ends_with("-hk") {
            return "Hant";
        }
        if lower.starts_with("zh") {
            return "Hans";
        }
        if lower.starts_with("ru") || lower.starts_with("uk") || lower.starts_with("bg") {
            return "Cyrl";
        }
        if lower.starts_with("el") {
            return "Grek";
        }
        if !lower.is_empty() && lower != "und" {
            return "Latn";
        }
    }
    let mut has_kana = false;
    let mut has_han = false;
    let mut has_cyrillic = false;
    for ch in text.chars() {
        let u = ch as u32;
        if (0x3040..=0x30FF).contains(&u) {
            has_kana = true;
        } else if (0x4E00..=0x9FFF).contains(&u) || (0x3400..=0x4DBF).contains(&u) {
            has_han = true;
        } else if (0x0400..=0x04FF).contains(&u) {
            has_cyrillic = true;
        }
    }
    if has_kana {
        "Jpan"
    } else if has_han {
        "Hans"
    } else if has_cyrillic {
        "Cyrl"
    } else {
        "Latn"
    }
}

fn resolve_style_face(
    meta: &KhrMeta,
    kernel: Option<&str>,
    script: &str,
) -> KhrFace {
    let lookup = |k: &str| {
        meta.styles
            .get(k)
            .and_then(|scripts| scripts.get(script))
            .cloned()
    };
    let antique = lookup("antique").unwrap_or_default();
    let own = kernel.and_then(lookup).unwrap_or_default();
    KhrFace {
        family: own.family.or(antique.family),
        weight: own.weight.or(antique.weight),
        italic: own.italic.or(antique.italic),
    }
}

#[derive(Clone, Copy)]
struct Matrix3x3 {
    m: [[f64; 3]; 3],
}

impl Default for Matrix3x3 {
    fn default() -> Self {
        Self {
            m: [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]],
        }
    }
}

impl Matrix3x3 {
    fn from_rows(rows: Option<&Vec<[f64; 3]>>) -> Self {
        match rows.map(|v| v.as_slice()) {
            Some([r0, r1]) => Self {
                m: [*r0, *r1, [0.0, 0.0, 1.0]],
            },
            Some([r0, r1, r2]) => Self { m: [*r0, *r1, *r2] },
            _ => Self::default(),
        }
    }

    fn map_point(&self, (x, y): (f64, f64)) -> (f64, f64) {
        let w = self.m[2][0] * x + self.m[2][1] * y + self.m[2][2];
        let denom = if w.abs() > 1e-9 { w } else { 1.0 };
        (
            (self.m[0][0] * x + self.m[0][1] * y + self.m[0][2]) / denom,
            (self.m[1][0] * x + self.m[1][1] * y + self.m[1][2]) / denom,
        )
    }

    fn angle_degrees(&self) -> f32 {
        self.m[1][0].atan2(self.m[0][0]).to_degrees() as f32
    }
}

/// Flattens an SVG path string (`M`/`m`, `L`/`l`, `H`/`h`, `V`/`v`, `C`/`c`, `Q`/`q`, `Z`/`z`)
/// into a polyline of `(x, y)` coordinates in the path's own coordinate space.
fn flatten_svg_path(svg: &str) -> Vec<(f64, f64)> {
    #[derive(Clone)]
    enum Tok {
        Cmd(char),
        Num(f64),
    }

    let mut tokens = Vec::new();
    let bytes = svg.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_whitespace() || b == b',' {
            i += 1;
            continue;
        }
        if b.is_ascii_alphabetic() {
            tokens.push(Tok::Cmd(b as char));
            i += 1;
            continue;
        }
        let start = i;
        if b == b'+' || b == b'-' {
            i += 1;
        }
        let mut saw_dot = false;
        let mut saw_exp = false;
        while i < bytes.len() {
            let c = bytes[i];
            if c.is_ascii_digit() {
                i += 1;
            } else if c == b'.' && !saw_dot && !saw_exp {
                saw_dot = true;
                i += 1;
            } else if (c == b'e' || c == b'E') && !saw_exp {
                saw_exp = true;
                i += 1;
                if i < bytes.len() && (bytes[i] == b'+' || bytes[i] == b'-') {
                    i += 1;
                }
            } else {
                break;
            }
        }
        if i > start {
            if let Ok(num) = svg[start..i].parse::<f64>() {
                if num.is_finite() {
                    tokens.push(Tok::Num(num));
                }
            }
        } else {
            i += 1;
        }
    }

    let mut pts: Vec<(f64, f64)> = Vec::new();
    let mut cur = (0.0f64, 0.0f64);
    let mut start_pt = (0.0f64, 0.0f64);
    let mut cmd: Option<char> = None;
    let mut idx = 0usize;

    let read_num = |tokens: &[Tok], idx: &mut usize| -> Option<f64> {
        if let Some(Tok::Num(n)) = tokens.get(*idx) {
            *idx += 1;
            Some(*n)
        } else {
            None
        }
    };

    while idx < tokens.len() {
        if let Tok::Cmd(c) = tokens[idx] {
            cmd = Some(c);
            idx += 1;
            if c == 'Z' || c == 'z' {
                cur = start_pt;
                continue;
            }
        }
        let Some(active) = cmd else {
            idx += 1;
            continue;
        };
        match active {
            'M' | 'm' => {
                let (Some(x), Some(y)) = (read_num(&tokens, &mut idx), read_num(&tokens, &mut idx))
                else {
                    break;
                };
                cur = if active == 'm' {
                    (cur.0 + x, cur.1 + y)
                } else {
                    (x, y)
                };
                start_pt = cur;
                pts.push(cur);
                cmd = Some(if active == 'm' { 'l' } else { 'L' });
            }
            'L' | 'l' => {
                let (Some(x), Some(y)) = (read_num(&tokens, &mut idx), read_num(&tokens, &mut idx))
                else {
                    break;
                };
                cur = if active == 'l' {
                    (cur.0 + x, cur.1 + y)
                } else {
                    (x, y)
                };
                pts.push(cur);
            }
            'H' | 'h' => {
                let Some(x) = read_num(&tokens, &mut idx) else {
                    break;
                };
                cur.0 = if active == 'h' { cur.0 + x } else { x };
                pts.push(cur);
            }
            'V' | 'v' => {
                let Some(y) = read_num(&tokens, &mut idx) else {
                    break;
                };
                cur.1 = if active == 'v' { cur.1 + y } else { y };
                pts.push(cur);
            }
            'C' | 'c' => {
                let (Some(x1), Some(y1), Some(x2), Some(y2), Some(x), Some(y)) = (
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                ) else {
                    break;
                };
                let p0 = cur;
                let (p1, p2, p3) = if active == 'c' {
                    (
                        (p0.0 + x1, p0.1 + y1),
                        (p0.0 + x2, p0.1 + y2),
                        (p0.0 + x, p0.1 + y),
                    )
                } else {
                    ((x1, y1), (x2, y2), (x, y))
                };
                const STEPS: usize = 8;
                for s in 1..=STEPS {
                    let t = s as f64 / STEPS as f64;
                    let mt = 1.0 - t;
                    let px = mt * mt * mt * p0.0
                        + 3.0 * mt * mt * t * p1.0
                        + 3.0 * mt * t * t * p2.0
                        + t * t * t * p3.0;
                    let py = mt * mt * mt * p0.1
                        + 3.0 * mt * mt * t * p1.1
                        + 3.0 * mt * t * t * p2.1
                        + t * t * t * p3.1;
                    pts.push((px, py));
                }
                cur = p3;
            }
            'Q' | 'q' => {
                let (Some(x1), Some(y1), Some(x), Some(y)) = (
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                    read_num(&tokens, &mut idx),
                ) else {
                    break;
                };
                let p0 = cur;
                let (p1, p2) = if active == 'q' {
                    ((p0.0 + x1, p0.1 + y1), (p0.0 + x, p0.1 + y))
                } else {
                    ((x1, y1), (x, y))
                };
                const STEPS: usize = 6;
                for s in 1..=STEPS {
                    let t = s as f64 / STEPS as f64;
                    let mt = 1.0 - t;
                    let px = mt * mt * p0.0 + 2.0 * mt * t * p1.0 + t * t * p2.0;
                    let py = mt * mt * p0.1 + 2.0 * mt * t * p1.1 + t * t * p2.1;
                    pts.push((px, py));
                }
                cur = p2;
            }
            _ => {
                idx += 1;
            }
        }
    }

    // Remove duplicate closing point matching start point
    if pts.len() >= 2 {
        let first = pts[0];
        let last = *pts.last().unwrap();
        if (first.0 - last.0).abs() < 1e-3 && (first.1 - last.1).abs() < 1e-3 {
            pts.pop();
        }
    }
    pts
}

fn extract_text_layer(
    id: &str,
    visible: bool,
    opacity: f32,
    source_text: Option<String>,
    translation_text: Option<String>,
    text: &KhrText,
    meta: &KhrMeta,
) -> Option<KoharuTextLayerDto> {
    let mat = Matrix3x3::from_rows(text.transform.as_ref());
    let angle_degrees = mat.angle_degrees();
    let effective_text = translation_text
        .as_deref()
        .filter(|t| !t.trim().is_empty())
        .or(source_text.as_deref())
        .unwrap_or("");

    let (bounds, layout_kind, auto_fit, is_bubble, balloon_contour) = match &text.frame {
        KhrFrame::Path { path, fit, .. } => {
            let local_pts = flatten_svg_path(path);
            let page_pts: Vec<(f64, f64)> =
                local_pts.into_iter().map(|pt| mat.map_point(pt)).collect();
            let frame = crate::koharu_bubble::geometry_frame(
                &page_pts,
                (angle_degrees.abs() > 0.05).then_some(angle_degrees),
            )?;
            let contour: Vec<[f64; 2]> = crate::koharu_bubble::contour(&page_pts, frame)
                .into_iter()
                .map(|(x, y)| [f64::from(x), f64::from(y)])
                .collect();
            let fit_str = fit.as_deref().unwrap_or("shrink");
            let auto_fit = fit_str == "best" || text.style.chars.size.is_none();
            (
                KoharuRect {
                    x: f64::from(frame.bounds.x),
                    y: f64::from(frame.bounds.y),
                    width: f64::from(frame.bounds.width),
                    height: f64::from(frame.bounds.height),
                },
                "paragraph".to_owned(),
                auto_fit,
                contour.len() >= 3,
                (contour.len() >= 3).then_some(contour),
            )
        }
        KhrFrame::Box { bounds, fit, .. } => {
            let corners = [
                mat.map_point((bounds.x, bounds.y)),
                mat.map_point((bounds.x + bounds.width, bounds.y)),
                mat.map_point((bounds.x + bounds.width, bounds.y + bounds.height)),
                mat.map_point((bounds.x, bounds.y + bounds.height)),
            ];
            let frame = crate::koharu_bubble::geometry_frame(
                &corners,
                (angle_degrees.abs() > 0.05).then_some(angle_degrees),
            )?;
            let fit_str = fit.as_deref().unwrap_or("shrink");
            let auto_fit = fit_str == "best" || text.style.chars.size.is_none();
            (
                KoharuRect {
                    x: f64::from(frame.bounds.x),
                    y: f64::from(frame.bounds.y),
                    width: f64::from(frame.bounds.width),
                    height: f64::from(frame.bounds.height),
                },
                "paragraph".to_owned(),
                auto_fit,
                false,
                None,
            )
        }
        KhrFrame::Point => {
            let origin = mat.map_point((0.0, 0.0));
            (
                KoharuRect {
                    x: origin.0,
                    y: origin.1,
                    width: 400.0,
                    height: 100.0,
                },
                "point".to_owned(),
                false,
                false,
                None,
            )
        }
    };

    let script = infer_script(text.language.as_deref(), effective_text);
    let face = resolve_style_face(meta, text.style.kernel.as_deref(), script);

    let preferred_font = text
        .style
        .chars
        .family
        .clone()
        .filter(|s| !s.trim().is_empty())
        .or(face.family);
    let font_weight = text.style.chars.weight.or(face.weight);
    let font_style = text.style.chars.italic.or(face.italic).map(|italic| {
        if italic {
            "italic".to_owned()
        } else {
            "normal".to_owned()
        }
    });
    let writing_mode = match text.direction.as_deref() {
        Some("vertical") => "vertical".to_owned(),
        _ => "horizontal".to_owned(),
    };

    Some(KoharuTextLayerDto {
        id: id.to_owned(),
        content_id: id.to_owned(),
        source_text,
        translation: translation_text,
        visible,
        opacity,
        bounds,
        angle_degrees,
        layout_kind,
        preferred_font,
        font_weight,
        font_style,
        font_size: text.style.chars.size.map(|s| s as f32),
        auto_fit,
        color: text.style.chars.fill.map(rgba_f32_to_u8),
        stroke_color: text.style.chars.stroke.map(rgba_f32_to_u8),
        stroke_width: text.style.chars.stroke_width.map(|w| w as f32),
        alignment: text.style.align.clone(),
        writing_mode,
        language: text
            .language
            .clone()
            .filter(|l| !l.is_empty() && l != "und"),
        is_bubble,
        balloon_contour,
    })
}

pub(crate) fn get_khr_page_scene(path: &Path, page_index: usize) -> Result<KoharuPageSceneDto> {
    let (conn, _is_open) = open_khr_for_read(path)?;
    let (_doc_id, order, meta) = load_project_row(&conn)?;
    let page_id = order.get(page_index).ok_or_else(|| {
        anyhow!(
            "page index {page_index} out of bounds (total {})",
            order.len()
        )
    })?;
    let page_json: String = conn.query_row(
        "SELECT page FROM pages WHERE id = ?1",
        params![page_id],
        |row| row.get(0),
    )?;
    let page: KhrPage = serde_json::from_str(&page_json)?;

    let mut raster_layers = Vec::new();
    let mut text_layers = Vec::new();

    fn visit(
        layers: &[KhrLayer],
        inherited_visible: bool,
        inherited_opacity: f32,
        page_w: f64,
        page_h: f64,
        meta: &KhrMeta,
        raster_layers: &mut Vec<KoharuRasterLayerDto>,
        text_layers: &mut Vec<KoharuTextLayerDto>,
    ) {
        for layer in layers {
            let visible = inherited_visible && layer.visible;
            let opacity = inherited_opacity * layer.opacity.clamp(0.0, 1.0);
            match layer.kind.as_str() {
                "group" | "panel" | "balloon" => {
                    visit(
                        &layer.children,
                        visible,
                        opacity,
                        page_w,
                        page_h,
                        meta,
                        raster_layers,
                        text_layers,
                    );
                }
                "raster" => {
                    raster_layers.push(KoharuRasterLayerDto {
                        id: layer.id.clone(),
                        kind: "cleanup".to_owned(),
                        name: (!layer.name.is_empty()).then(|| layer.name.clone()),
                        blob_path: String::new(),
                        visible,
                        opacity,
                        bounds: KoharuRect {
                            x: 0.0,
                            y: 0.0,
                            width: page_w,
                            height: page_h,
                        },
                    });
                }
                "block" => {
                    if let Some(cleanup) = &layer.cleanup {
                        raster_layers.push(KoharuRasterLayerDto {
                            id: cleanup.id.clone(),
                            kind: "cleanup".to_owned(),
                            name: None,
                            blob_path: String::new(),
                            visible: visible && cleanup.visible,
                            opacity: opacity * cleanup.opacity.clamp(0.0, 1.0),
                            bounds: KoharuRect {
                                x: 0.0,
                                y: 0.0,
                                width: page_w,
                                height: page_h,
                            },
                        });
                    }
                    let source_text = layer
                        .source
                        .as_ref()
                        .map(|s| s.content.plain_text())
                        .filter(|s| !s.trim().is_empty());
                    let translation_text = layer
                        .translation
                        .as_ref()
                        .map(|t| t.content.plain_text())
                        .filter(|s| !s.trim().is_empty());
                    if let Some(active_text) = layer.translation.as_ref().or(layer.source.as_ref())
                    {
                        if let Some(dto) = extract_text_layer(
                            &layer.id,
                            visible,
                            opacity,
                            source_text,
                            translation_text,
                            active_text,
                            meta,
                        ) {
                            text_layers.push(dto);
                        }
                    }
                }
                "text" => {
                    let content_str = layer
                        .content
                        .as_ref()
                        .map(|c| c.plain_text())
                        .unwrap_or_default();
                    if !content_str.trim().is_empty() {
                        let transform_rows = layer.transform.as_ref().and_then(|v| {
                            serde_json::from_value::<Vec<[f64; 3]>>(v.clone()).ok()
                        });
                        let synthetic = KhrText {
                            content: layer.content.clone().unwrap_or_default(),
                            style: layer.style.clone().unwrap_or_default(),
                            frame: layer.frame.clone().unwrap_or_default(),
                            direction: layer.direction.clone(),
                            language: layer.language.clone(),
                            transform: transform_rows,
                        };
                        if let Some(dto) = extract_text_layer(
                            &layer.id,
                            visible,
                            opacity,
                            None,
                            Some(content_str),
                            &synthetic,
                            meta,
                        ) {
                            text_layers.push(dto);
                        }
                    }
                }
                _ => {}
            }
        }
    }

    visit(
        &page.layers,
        true,
        1.0,
        f64::from(page.size.width),
        f64::from(page.size.height),
        &meta,
        &mut raster_layers,
        &mut text_layers,
    );

    let rev = hash_to_u53(blake3::hash(page_json.as_bytes()));
    Ok(KoharuPageSceneDto {
        project_path: path.to_string_lossy().into_owned(),
        project_revision: rev,
        page_id: page.id,
        page_index,
        label: format!("Page {}", page_index + 1),
        width: f64::from(page.size.width),
        height: f64::from(page.size.height),
        source_blob_path: None,
        raster_layers,
        text_layers,
    })
}

// ============================================================================
// Native Raster Compositing (`.khr` SQLite: background + tiled cleanup/masks/rasters)
// ============================================================================

fn load_layer_tiles(
    conn: &Connection,
    layer_id: &str,
    expected_len: usize,
) -> Result<HashMap<(i32, i32), Vec<u8>>> {
    let mut stmt = conn.prepare(
        "SELECT t.x, t.y, b.bytes FROM tiles t JOIN blobs b ON t.hash = b.hash WHERE t.layer = ?1",
    )?;
    let mut rows = stmt.query(params![layer_id])?;
    let mut map = HashMap::new();
    while let Some(row) = rows.next()? {
        let tx: i32 = row.get(0)?;
        let ty: i32 = row.get(1)?;
        let compressed: Vec<u8> = row.get(2)?;
        let mut raw = Vec::with_capacity(expected_len);
        if ZlibDecoder::new(compressed.as_slice())
            .take(expected_len as u64 + 1)
            .read_to_end(&mut raw)
            .is_ok()
            && raw.len() == expected_len
        {
            map.insert((tx, ty), raw);
        }
    }
    Ok(map)
}

fn sample_mask_alpha(
    tiles: &HashMap<(i32, i32), Vec<u8>>,
    offset: KhrOffset,
    px: i64,
    py: i64,
) -> f32 {
    let lx = px - i64::from(offset.x);
    let ly = py - i64::from(offset.y);
    let tx = lx.div_euclid(TILE_SIZE) as i32;
    let ty = ly.div_euclid(TILE_SIZE) as i32;
    let Some(tile) = tiles.get(&(tx, ty)) else {
        return 0.0;
    };
    let rx = lx.rem_euclid(TILE_SIZE) as usize;
    let ry = ly.rem_euclid(TILE_SIZE) as usize;
    f32::from(tile[ry * TILE_SIZE as usize + rx]) / 255.0
}

fn blend_pixel_over(dst: &mut [u8; 4], src: [u8; 4], sa: f32) {
    if sa <= 0.0 {
        return;
    }
    if sa >= 0.999 {
        *dst = [src[0], src[1], src[2], 255];
        return;
    }
    let da = f32::from(dst[3]) / 255.0;
    let out_a = sa + da * (1.0 - sa);
    if out_a > 0.0 {
        let inv_out = 1.0 / out_a;
        for c in 0..3 {
            let sc = f32::from(src[c]);
            let dc = f32::from(dst[c]);
            dst[c] = ((sc * sa + dc * da * (1.0 - sa)) * inv_out)
                .round()
                .clamp(0.0, 255.0) as u8;
        }
        dst[3] = (out_a * 255.0).round().clamp(0.0, 255.0) as u8;
    }
}

fn composite_rgba_tiles(
    base: &mut image::RgbaImage,
    tiles: &HashMap<(i32, i32), Vec<u8>>,
    offset: KhrOffset,
    opacity: f32,
    masks: &[(String, KhrOffset, HashMap<(i32, i32), Vec<u8>>)],
) {
    let (base_w, base_h) = base.dimensions();
    let (bw, bh) = (i64::from(base_w), i64::from(base_h));

    for (&(tx, ty), raw) in tiles {
        let origin_x = i64::from(tx) * TILE_SIZE + i64::from(offset.x);
        let origin_y = i64::from(ty) * TILE_SIZE + i64::from(offset.y);
        let from_x = 0i64.max(-origin_x);
        let to_x = TILE_SIZE.min(bw - origin_x);
        let from_y = 0i64.max(-origin_y);
        let to_y = TILE_SIZE.min(bh - origin_y);
        if from_x >= to_x || from_y >= to_y {
            continue;
        }
        for ry in from_y..to_y {
            let py = origin_y + ry;
            for rx in from_x..to_x {
                let px = origin_x + rx;
                let off = (ry as usize * TILE_SIZE as usize + rx as usize) * 4;
                let src = [raw[off], raw[off + 1], raw[off + 2], raw[off + 3]];
                if src[3] == 0 {
                    continue;
                }
                let mut mask_factor = 1.0f32;
                if !masks.is_empty() {
                    let mut combined = 0.0f32;
                    for (idx, (mode, m_off, m_tiles)) in masks.iter().enumerate() {
                        let m = sample_mask_alpha(m_tiles, *m_off, px, py);
                        if idx == 0 {
                            combined = if mode == "subtract" { 1.0 - m } else { m };
                        } else {
                            combined = match mode.as_str() {
                                "subtract" => (combined - m).max(0.0),
                                "intersect" => combined * m,
                                _ => (combined + m).min(1.0),
                            };
                        }
                    }
                    mask_factor = combined;
                }
                let sa = (f32::from(src[3]) / 255.0) * opacity * mask_factor;
                if sa <= 0.0 {
                    continue;
                }
                let dst = base.get_pixel_mut(px as u32, py as u32);
                blend_pixel_over(&mut dst.0, src, sa);
            }
        }
    }
}

fn layer_has_visible_raster_content(conn: &Connection, layers: &[KhrLayer]) -> bool {
    for layer in layers {
        if !layer.visible || layer.opacity <= 0.0 {
            continue;
        }
        match layer.kind.as_str() {
            "raster" => {
                let exists: bool = conn
                    .query_row(
                        "SELECT 1 FROM tiles WHERE layer = ?1 LIMIT 1",
                        params![layer.id],
                        |_| Ok(true),
                    )
                    .optional()
                    .ok()
                    .flatten()
                    .unwrap_or(false);
                if exists {
                    return true;
                }
            }
            "image" => {
                if layer.file.is_some() {
                    return true;
                }
            }
            "block" => {
                if let Some(cleanup) = &layer.cleanup {
                    if cleanup.visible && cleanup.opacity > 0.0 {
                        let exists: bool = conn
                            .query_row(
                                "SELECT 1 FROM tiles WHERE layer = ?1 LIMIT 1",
                                params![cleanup.id],
                                |_| Ok(true),
                            )
                            .optional()
                            .ok()
                            .flatten()
                            .unwrap_or(false);
                        if exists {
                            return true;
                        }
                    }
                }
            }
            "group" | "panel" | "balloon" => {
                if layer_has_visible_raster_content(conn, &layer.children) {
                    return true;
                }
            }
            _ => {}
        }
    }
    false
}

pub(crate) fn composite_khr_page_raster(
    path: &Path,
    page_index: usize,
    include_overlays: bool,
) -> Result<Vec<u8>> {
    let (conn, _is_open) = open_khr_for_read(path)?;
    let (_doc_id, order, _meta) = load_project_row(&conn)?;
    let page_id = order.get(page_index).ok_or_else(|| {
        anyhow!(
            "page index {page_index} out of bounds (total {})",
            order.len()
        )
    })?;
    let page_json: String = conn.query_row(
        "SELECT page FROM pages WHERE id = ?1",
        params![page_id],
        |row| row.get(0),
    )?;
    let page: KhrPage = serde_json::from_str(&page_json)?;

    let bg = page
        .background
        .as_ref()
        .ok_or_else(|| anyhow!("page {page_index} has no background image"))?;
    let bg_bytes: Vec<u8> = conn
        .query_row(
            "SELECT bytes FROM blobs WHERE hash = ?1",
            params![bg.file],
            |row| row.get(0),
        )
        .with_context(|| format!("missing background blob {}", bg.file))?;

    let has_overlays = include_overlays && layer_has_visible_raster_content(&conn, &page.layers);

    // Zero-copy fast path when there are no visible raster overlays and no strip region crop.
    if !has_overlays && bg.region.is_none() && bg.visible {
        return Ok(bg_bytes);
    }

    let mut base = if bg.visible {
        let img = decode_image_with_limits(&bg_bytes)
            .context("failed to decode page background image")?;
        let cropped = match bg.region {
            Some(r) => img.crop_imm(r.x.unsigned_abs(), r.y.unsigned_abs(), r.width, r.height),
            None => img,
        };
        if cropped.width() != page.size.width || cropped.height() != page.size.height {
            cropped
                .resize_exact(
                    page.size.width,
                    page.size.height,
                    image::imageops::FilterType::Triangle,
                )
                .into_rgba8()
        } else {
            cropped.into_rgba8()
        }
    } else {
        image::RgbaImage::new(page.size.width, page.size.height)
    };

    if has_overlays {
        fn paint_layers(
            conn: &Connection,
            layers: &[KhrLayer],
            inherited_visible: bool,
            inherited_opacity: f32,
            base: &mut image::RgbaImage,
        ) -> Result<()> {
            for layer in layers {
                let visible = inherited_visible && layer.visible;
                let opacity = inherited_opacity * layer.opacity.clamp(0.0, 1.0);
                if !visible || opacity <= 0.0 {
                    continue;
                }
                match layer.kind.as_str() {
                    "group" | "panel" | "balloon" => {
                        paint_layers(conn, &layer.children, visible, opacity, base)?;
                    }
                    "raster" => {
                        let tiles = load_layer_tiles(conn, &layer.id, (TILE_SIZE * TILE_SIZE * 4) as usize)?;
                        if tiles.is_empty() {
                            continue;
                        }
                        let mut masks = Vec::new();
                        for child in &layer.children {
                            if child.kind == "mask" && child.visible {
                                let m_tiles = load_layer_tiles(
                                    conn,
                                    &child.id,
                                    (TILE_SIZE * TILE_SIZE) as usize,
                                )?;
                                masks.push((
                                    child.mode.clone().unwrap_or_else(|| "add".to_owned()),
                                    child.offset.unwrap_or_default(),
                                    m_tiles,
                                ));
                            }
                        }
                        composite_rgba_tiles(
                            base,
                            &tiles,
                            layer.offset.unwrap_or_default(),
                            opacity,
                            &masks,
                        );
                    }
                    "block" => {
                        if let Some(cleanup) = &layer.cleanup {
                            let c_opacity = opacity * cleanup.opacity.clamp(0.0, 1.0);
                            if cleanup.visible && c_opacity > 0.0 {
                                let tiles = load_layer_tiles(
                                    conn,
                                    &cleanup.id,
                                    (TILE_SIZE * TILE_SIZE * 4) as usize,
                                )?;
                                if !tiles.is_empty() {
                                    let mut masks = Vec::new();
                                    if let Some(mask) = &layer.mask {
                                        if mask.visible {
                                            let m_tiles = load_layer_tiles(
                                                conn,
                                                &mask.id,
                                                (TILE_SIZE * TILE_SIZE) as usize,
                                            )?;
                                            masks.push((
                                                mask.mode.clone().unwrap_or_else(|| "add".to_owned()),
                                                mask.offset,
                                                m_tiles,
                                            ));
                                        }
                                    }
                                    composite_rgba_tiles(
                                        base,
                                        &tiles,
                                        cleanup.offset,
                                        c_opacity,
                                        &masks,
                                    );
                                }
                            }
                        }
                    }
                    "image" => {
                        if let Some(file_hash) = &layer.file {
                            if let Ok(Some(bytes)) = conn
                                .query_row(
                                    "SELECT bytes FROM blobs WHERE hash = ?1",
                                    params![file_hash],
                                    |row| row.get::<_, Vec<u8>>(0),
                                )
                                .optional()
                            {
                                if let Ok(overlay_dyn) = image::load_from_memory(&bytes) {
                                    let rows = layer.transform.as_ref().and_then(|v| {
                                        serde_json::from_value::<[[f64; 3]; 2]>(v.clone()).ok()
                                    });
                                    let [[a, _b, tx], [_d, e, ty]] =
                                        rows.unwrap_or([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0]]);
                                    let target_w =
                                        (f64::from(overlay_dyn.width()) * a.abs()).round().max(1.0) as u32;
                                    let target_h =
                                        (f64::from(overlay_dyn.height()) * e.abs()).round().max(1.0) as u32;
                                    let overlay = if overlay_dyn.width() != target_w
                                        || overlay_dyn.height() != target_h
                                    {
                                        overlay_dyn
                                            .resize_exact(
                                                target_w,
                                                target_h,
                                                image::imageops::FilterType::Triangle,
                                            )
                                            .into_rgba8()
                                    } else {
                                        overlay_dyn.into_rgba8()
                                    };
                                    let (bw, bh) = base.dimensions();
                                    let (ow, oh) = overlay.dimensions();
                                    let ox = tx.round() as i64;
                                    let oy = ty.round() as i64;
                                    for y in 0..oh {
                                        let dy = oy + i64::from(y);
                                        if dy < 0 || dy >= i64::from(bh) {
                                            continue;
                                        }
                                        for x in 0..ow {
                                            let dx = ox + i64::from(x);
                                            if dx < 0 || dx >= i64::from(bw) {
                                                continue;
                                            }
                                            let src = overlay.get_pixel(x, y).0;
                                            let sa = (f32::from(src[3]) / 255.0) * opacity;
                                            let dst = base.get_pixel_mut(dx as u32, dy as u32);
                                            blend_pixel_over(&mut dst.0, src, sa);
                                        }
                                    }
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
            Ok(())
        }
        paint_layers(&conn, &page.layers, true, 1.0, &mut base)?;
    }

    let (w, h) = base.dimensions();
    let mut png_bytes = Vec::new();
    PngEncoder::new_with_quality(&mut png_bytes, CompressionType::Fast, FilterType::Sub)
        .write_image(base.as_raw(), w, h, ExtendedColorType::Rgba8)
        .context("failed to encode composited PNG")?;
    Ok(png_bytes)
}

// ============================================================================
// Creating & Appending `.khr` SQLite Projects (100% v1.6.0 Upstream-Compliant)
// ============================================================================

/// Matches `koharu-renderer/src/pixels.rs`: allow decoding tall strips up to
/// 1 GiB of RGBA instead of `image`'s 512 MiB default.
const MAX_DECODE_ALLOC: u64 = 1 << 30;

fn decode_image_with_limits(bytes: &[u8]) -> Result<image::DynamicImage> {
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .context("failed to detect image format")?;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(MAX_DECODE_ALLOC);
    reader.limits(limits);
    reader.decode().context("failed to decode image")
}

/// Long-strip webtoon gutter splitting matching `koharu-desktop/src/strip.rs`:
/// cuts tall webtoon strips (`height > 3840 && height / 5 > width`) at flat
/// gutters into pages around 1920..3840 px tall, each referencing a region of
/// the single deduplicated blob so Koharu renders, detects, translates, and
/// stitches them back seamlessly on export.
const STRIP_HEIGHT: usize = 1920;
const STRIP_REACH: usize = 2 * STRIP_HEIGHT;
const STRIP_STEP: u8 = 25;
const STRIP_MARGIN: usize = 5;
const STRIP_GUTTER: usize = 30;

fn is_long_strip(width: u32, height: u32) -> bool {
    height as usize > STRIP_REACH && height / 5 > width
}

fn is_flat_rgb_row(row: &[u8]) -> bool {
    let width = row.len() / 3;
    let start = STRIP_MARGIN.min(width);
    let end = width.saturating_sub(STRIP_MARGIN).max(start);
    let slice = &row[start * 3..end * 3];
    let mut prev: Option<[u8; 3]> = None;
    for px in slice.chunks_exact(3) {
        let cur = [px[0], px[1], px[2]];
        if let Some(p) = prev {
            if p[0].abs_diff(cur[0]) > STRIP_STEP
                || p[1].abs_diff(cur[1]) > STRIP_STEP
                || p[2].abs_diff(cur[2]) > STRIP_STEP
            {
                return false;
            }
        }
        prev = Some(cur);
    }
    true
}

fn next_strip_cut(flat: &[bool]) -> usize {
    if flat.len() <= STRIP_HEIGHT {
        return flat.len();
    }
    let find_gutter = |after: usize, to: usize| -> Option<usize> {
        let mut best: Option<(usize, usize)> = None;
        let mut start = 0usize;
        while start < flat.len() {
            let val = flat[start];
            let mut end = start + 1;
            while end < flat.len() && flat[end] == val {
                end += 1;
            }
            if val && end - start >= STRIP_GUTTER {
                let top = start.max(after + 1);
                let bottom = end.min(to + 1);
                if top < bottom
                    && best.map_or(true, |(tallest, _)| bottom - top >= tallest)
                {
                    best = Some((bottom - top, (top + bottom) / 2));
                }
            }
            start = end;
        }
        best.map(|(_, row)| row)
    };
    find_gutter(STRIP_HEIGHT / 2, STRIP_HEIGHT)
        .or_else(|| find_gutter(STRIP_HEIGHT, STRIP_REACH))
        .unwrap_or(STRIP_HEIGHT)
}

fn strip_regions_for_image(
    bytes: &[u8],
    width: u32,
    height: u32,
    predecoded: Option<&image::DynamicImage>,
) -> Result<Option<Vec<KhrRect>>> {
    if !is_long_strip(width, height) {
        return Ok(None);
    }
    let owned;
    let img = match predecoded {
        Some(img) => img,
        None => {
            owned = decode_image_with_limits(bytes)?;
            &owned
        }
    };
    let rgb = img.to_rgb8();
    let row_bytes = usize::try_from(width)? * 3;
    let flat: Vec<bool> = rgb
        .as_raw()
        .chunks_exact(row_bytes)
        .map(is_flat_rgb_row)
        .collect();
    let mut regions = Vec::new();
    let mut top = 0usize;
    while top < flat.len() {
        let cut = next_strip_cut(&flat[top..]);
        regions.push(KhrRect {
            x: 0,
            y: i32::try_from(top)?,
            width,
            height: u32::try_from(cut)?,
        });
        top += cut;
    }
    Ok(Some(regions))
}

fn detect_image_info(bytes: &[u8], path_hint: &Path) -> Result<(u32, u32)> {
    let reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .context("failed to detect image format")?;
    let format = reader
        .format()
        .or_else(|| ImageFormat::from_path(path_hint).ok())
        .ok_or_else(|| anyhow!("unsupported image format for {}", path_hint.display()))?;
    match format {
        ImageFormat::Png | ImageFormat::Jpeg | ImageFormat::WebP => {}
        _ => bail!(
            "unsupported Koharu image format {format:?} (only PNG, JPEG, WebP are supported)"
        ),
    }
    let (width, height) = reader
        .into_dimensions()
        .with_context(|| format!("failed to read image dimensions for {}", path_hint.display()))?;
    if width == 0 || height == 0 {
        bail!("image has zero dimensions: {}", path_hint.display());
    }
    Ok((width, height))
}

fn remove_khr_and_journals(path: &Path) {
    let _ = fs::remove_file(path);
    for suffix in ["-wal", "-shm", "-journal"] {
        let mut os = path.as_os_str().to_owned();
        os.push(suffix);
        let _ = fs::remove_file(PathBuf::from(os));
    }
}

pub(crate) fn create_or_append_khr_project(req: &KoharuWriteRequest) -> Result<KoharuWriteResult> {
    if req.pages.is_empty() {
        bail!("no pages provided to write to Koharu project");
    }

    let path = PathBuf::from(&req.project_path);
    let exists = path.exists();
    if exists && !req.append_if_exists {
        bail!("project already exists at {}", path.display());
    }

    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }

    let created = !exists;
    if created {
        // Reserve file atomically so partial failures clean up cleanly.
        OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&path)
            .with_context(|| format!("failed to create {}", path.display()))?;
    }

    let write_res = (|| -> Result<KoharuWriteResult> {
        let mut conn = Connection::open_with_flags(
            &path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )
        .with_context(|| format!("failed to open {}", path.display()))?;
        conn.busy_timeout(Duration::ZERO)?;
        let map_lock = |err: rusqlite::Error| -> anyhow::Error {
            if is_busy_error(&err) {
                anyhow!("PROJECT_LOCKED: This project is currently open in Better Koharu. Close it in Koharu or create a new project.")
            } else {
                err.into()
            }
        };
        conn.execute_batch("PRAGMA locking_mode=EXCLUSIVE; PRAGMA synchronous=NORMAL;")
            .map_err(map_lock)?;

        let (doc_id, mut order, mut seen_hashes) = if created {
            conn.execute_batch(&format!(
                "PRAGMA page_size={PAGE_SIZE};
                 PRAGMA auto_vacuum=INCREMENTAL;
                 PRAGMA journal_mode=WAL;
                 PRAGMA application_id={APPLICATION_ID};
                 {SCHEMA}"
            ))
            .map_err(map_lock)?;
            let doc_id = Uuid::now_v7().to_string();
            conn.execute(
                "INSERT INTO project (id, version, pages, meta) VALUES (?1, ?2, ?3, ?4)",
                params![doc_id, FORMAT_VERSION, "[]", DEFAULT_META_JSON],
            )
            .map_err(map_lock)?;
            (doc_id, Vec::<String>::new(), BTreeSet::<String>::new())
        } else {
            let app_id: i32 = conn
                .query_row("PRAGMA application_id", [], |row| row.get(0))
                .map_err(map_lock)?;
            if app_id != APPLICATION_ID {
                bail!("{} is not a valid Koharu .khr project", path.display());
            }
            let (doc_id, order, _meta) = load_project_row(&conn)?;
            let mut seen = BTreeSet::new();
            if req.skip_duplicates {
                let mut stmt = conn.prepare("SELECT page FROM pages")?;
                let mut rows = stmt.query([])?;
                while let Some(row) = rows.next()? {
                    let json: String = row.get(0)?;
                    if let Ok(page) = serde_json::from_str::<KhrPage>(&json) {
                        if let Some(bg) = page.background {
                            seen.insert(bg.file);
                        }
                    }
                }
            }
            (doc_id, order, seen)
        };

        let mut added_pages = 0usize;
        let mut skipped_duplicates = 0usize;

        let tx = conn.transaction().map_err(map_lock)?;
        for page_spec in &req.pages {
            let file_path = Path::new(&page_spec.file_path);
            let raw_bytes = fs::read(file_path)
                .with_context(|| format!("failed to read page image {}", file_path.display()))?;

            let (final_bytes, width, height, predecoded) =
                match detect_image_info(&raw_bytes, file_path) {
                    Ok((w, h)) => (raw_bytes, w, h, None),
                    Err(_) => {
                        let img = decode_image_with_limits(&raw_bytes).with_context(|| {
                            format!("failed to decode image {}", file_path.display())
                        })?;
                        let (w, h) = img.dimensions();
                        let rgba = img.to_rgba8();
                        let mut png = Vec::new();
                        PngEncoder::new_with_quality(
                            &mut png,
                            CompressionType::Default,
                            FilterType::Adaptive,
                        )
                        .write_image(rgba.as_raw(), w, h, ExtendedColorType::Rgba8)?;
                        (png, w, h, Some(img))
                    }
                };

            let hash = blake3::hash(&final_bytes).to_hex().to_string();
            if req.skip_duplicates && !seen_hashes.insert(hash.clone()) {
                skipped_duplicates += 1;
                continue;
            }

            let regions = strip_regions_for_image(
                &final_bytes,
                width,
                height,
                predecoded.as_ref(),
            )?;

            tx.execute(
                "INSERT OR IGNORE INTO blobs (hash, bytes) VALUES (?1, ?2)",
                params![hash, final_bytes],
            )?;

            let entries: Vec<(u32, u32, Option<KhrRect>)> = match regions {
                Some(regions) => regions
                    .into_iter()
                    .map(|r| (r.width, r.height, Some(r)))
                    .collect(),
                None => vec![(width, height, None)],
            };
            for (page_w, page_h, region) in entries {
                let page_id = Uuid::now_v7().to_string();
                let page = KhrPage {
                    id: page_id.clone(),
                    size: KhrSize {
                        width: page_w,
                        height: page_h,
                    },
                    background: Some(KhrBackground {
                        file: hash.clone(),
                        visible: true,
                        region,
                    }),
                    layers: Vec::new(),
                };
                let page_json = serde_json::to_string(&page)?;
                tx.execute(
                    "INSERT INTO pages (id, page) VALUES (?1, ?2)",
                    params![page_id, page_json],
                )?;
                order.push(page_id);
                added_pages += 1;
            }
        }

        if added_pages > 0 {
            let order_json = serde_json::to_string(&order)?;
            tx.execute("UPDATE project SET pages = ?1", params![order_json])?;
        }
        tx.commit()?;

        // Checkpoint WAL into the main `.khr` file before closing so the file is self-contained.
        let _ = conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");

        let rev = hash_to_u53(blake3::hash(
            serde_json::to_string(&order).unwrap_or_default().as_bytes(),
        ));
        Ok(KoharuWriteResult {
            project_path: path.to_string_lossy().into_owned(),
            document_id: doc_id,
            revision: rev,
            created,
            added_pages,
            skipped_duplicates,
            total_pages: order.len(),
        })
    })();

    if write_res.is_err() && created {
        remove_khr_and_journals(&path);
    }
    write_res
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::koharu::KoharuImportPageSpec;

    fn make_test_png(r: u8, g: u8, b: u8, w: u32, h: u32) -> Vec<u8> {
        let img = image::RgbaImage::from_pixel(w, h, image::Rgba([r, g, b, 255]));
        let mut bytes = Vec::new();
        PngEncoder::new(&mut bytes)
            .write_image(img.as_raw(), w, h, ExtendedColorType::Rgba8)
            .unwrap();
        bytes
    }

    #[test]
    fn round_trip_khr_create_inspect_append_lock_and_composite() {
        let tmp = std::env::temp_dir().join(format!("koharu_khr_test_{}", Uuid::now_v7()));
        fs::create_dir_all(&tmp).unwrap();
        let img1 = tmp.join("001.png");
        let img2 = tmp.join("002.png");
        fs::write(&img1, make_test_png(255, 0, 0, 120, 180)).unwrap();
        fs::write(&img2, make_test_png(0, 255, 0, 140, 200)).unwrap();

        let proj = tmp.join("Test Manga.khr");
        let res = create_or_append_khr_project(&KoharuWriteRequest {
            project_path: proj.to_string_lossy().into_owned(),
            append_if_exists: false,
            skip_duplicates: true,
            pages: vec![KoharuImportPageSpec {
                label: "001.png".to_owned(),
                file_path: img1.to_string_lossy().into_owned(),
            }],
        })
        .unwrap();
        assert!(res.created);
        assert_eq!(res.added_pages, 1);
        assert_eq!(res.total_pages, 1);

        let summary = inspect_khr_project(&proj).unwrap();
        assert_eq!(summary.name, "Test Manga");
        assert_eq!(summary.page_count, 1);
        assert_eq!(summary.pages[0].width, 120.0);
        assert_eq!(summary.pages[0].height, 180.0);
        assert!(!summary.is_open_in_koharu);
        assert!(summary.cover_blob_path.as_deref().is_some_and(|p| Path::new(p).is_file()));

        // Append with one duplicate and one new page
        let res2 = create_or_append_khr_project(&KoharuWriteRequest {
            project_path: proj.to_string_lossy().into_owned(),
            append_if_exists: true,
            skip_duplicates: true,
            pages: vec![
                KoharuImportPageSpec {
                    label: "001.png".to_owned(),
                    file_path: img1.to_string_lossy().into_owned(),
                },
                KoharuImportPageSpec {
                    label: "002.png".to_owned(),
                    file_path: img2.to_string_lossy().into_owned(),
                },
            ],
        })
        .unwrap();
        assert!(!res2.created);
        assert_eq!(res2.added_pages, 1);
        assert_eq!(res2.skipped_duplicates, 1);
        assert_eq!(res2.total_pages, 2);

        let scene = get_khr_page_scene(&proj, 1).unwrap();
        assert_eq!(scene.width, 140.0);
        assert_eq!(scene.height, 200.0);

        let composited = composite_khr_page_raster(&proj, 1, true).unwrap();
        assert!(!composited.is_empty());

        // Verify lock detection matches Koharu's EXCLUSIVE WAL locking without creating -shm
        assert!(!is_khr_locked(&proj));
        {
            let holder = Connection::open_with_flags(
                &proj,
                OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
            )
            .unwrap();
            holder.busy_timeout(Duration::ZERO).unwrap();
            holder
                .execute_batch("PRAGMA locking_mode=EXCLUSIVE; PRAGMA synchronous=NORMAL;")
                .unwrap();
            let _: i32 = holder
                .query_row("PRAGMA application_id", [], |row| row.get(0))
                .unwrap();

            assert!(is_khr_locked(&proj));
            let probes = probe_khr_locks(&tmp).unwrap();
            assert_eq!(probes.len(), 1);
            assert!(probes[0].is_open_in_koharu);

            // Inspecting while locked still succeeds via immutable snapshot and flags OPEN!
            let locked_summary = inspect_khr_project(&proj).unwrap();
            assert!(locked_summary.is_open_in_koharu);
            assert_eq!(locked_summary.page_count, 2);

            // Writing while locked fails with PROJECT_LOCKED
            let write_err = create_or_append_khr_project(&KoharuWriteRequest {
                project_path: proj.to_string_lossy().into_owned(),
                append_if_exists: true,
                skip_duplicates: false,
                pages: vec![KoharuImportPageSpec {
                    label: "003.png".to_owned(),
                    file_path: img1.to_string_lossy().into_owned(),
                }],
            })
            .unwrap_err();
            assert!(
                write_err.to_string().contains("PROJECT_LOCKED"),
                "unexpected error: {write_err:#}"
            );
        }

        assert!(!is_khr_locked(&proj));
        let shm_path = PathBuf::from(format!("{}-shm", proj.display()));
        assert!(!shm_path.exists(), "probing must not leave -shm behind");

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn long_webtoon_strip_splits_into_gutter_regions_sharing_one_blob() {
        let tmp = std::env::temp_dir().join(format!("koharu_strip_test_{}", Uuid::now_v7()));
        fs::create_dir_all(&tmp).unwrap();

        // 400×5200 tall strip (> 3840 and > 5× width): noisy artwork everywhere
        // except a 100px solid white gutter around y = 1600..1700 and y = 3400..3500.
        let (w, h) = (400u32, 5200u32);
        let strip = image::RgbaImage::from_fn(w, h, |x, y| {
            if (1600..1700).contains(&y) || (3400..3500).contains(&y) {
                image::Rgba([255, 255, 255, 255])
            } else if (x / 4) % 2 == 0 {
                image::Rgba([20, 40, 200, 255])
            } else {
                image::Rgba([220, 180, 30, 255])
            }
        });
        let mut png = Vec::new();
        PngEncoder::new_with_quality(&mut png, CompressionType::Fast, FilterType::Sub)
            .write_image(strip.as_raw(), w, h, ExtendedColorType::Rgba8)
            .unwrap();
        let strip_path = tmp.join("episode_01.png");
        fs::write(&strip_path, &png).unwrap();

        let proj = tmp.join("Webtoon Strip.khr");
        let res = create_or_append_khr_project(&KoharuWriteRequest {
            project_path: proj.to_string_lossy().into_owned(),
            append_if_exists: false,
            skip_duplicates: true,
            pages: vec![KoharuImportPageSpec {
                label: "episode_01.png".to_owned(),
                file_path: strip_path.to_string_lossy().into_owned(),
            }],
        })
        .unwrap();
        assert_eq!(res.added_pages, 3);
        assert_eq!(res.total_pages, 3);

        let summary = inspect_khr_project(&proj).unwrap();
        assert_eq!(summary.page_count, 3);
        assert_eq!(summary.pages[0].height, 1650.0);
        assert_eq!(summary.pages[1].height, 1800.0);
        assert_eq!(summary.pages[2].height, 1750.0);

        // Single deduplicated blob in SQLite.
        {
            let (conn, _) = open_khr_for_read(&proj).unwrap();
            let blob_count: i64 = conn
                .query_row("SELECT count(*) FROM blobs", [], |r| r.get(0))
                .unwrap();
            assert_eq!(blob_count, 1);
        }

        // Re-appending the same strip skips it cleanly as a duplicate.
        let dup = create_or_append_khr_project(&KoharuWriteRequest {
            project_path: proj.to_string_lossy().into_owned(),
            append_if_exists: true,
            skip_duplicates: true,
            pages: vec![KoharuImportPageSpec {
                label: "episode_01.png".to_owned(),
                file_path: strip_path.to_string_lossy().into_owned(),
            }],
        })
        .unwrap();
        assert_eq!(dup.added_pages, 0);
        assert_eq!(dup.skipped_duplicates, 1);
        assert_eq!(dup.total_pages, 3);

        // Compositing a split region page returns only that region's dimensions.
        let page1_png = composite_khr_page_raster(&proj, 1, true).unwrap();
        let page1 = image::load_from_memory(&page1_png).unwrap();
        assert_eq!(page1.dimensions(), (400, 1800));

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn inspect_real_khr_project_if_present() {
        let proj = PathBuf::from(
            "/Users/me/Library/Application Support/Koharu.Better/projects/Uramichi Fudousan.khr",
        );
        if !proj.is_file() {
            return;
        }
        let summary = inspect_khr_project(&proj).unwrap();
        assert_eq!(summary.name, "Uramichi Fudousan");
        assert!(summary.page_count > 0);
        assert!(summary.translated_page_count > 0);
        assert!(summary.translated_text_blocks > 0);

        let tr_page = summary.pages.iter().find(|p| p.has_translation).unwrap();
        let scene = get_khr_page_scene(&proj, tr_page.index).unwrap();
        assert!(!scene.text_layers.is_empty());

        let png = composite_khr_page_raster(&proj, tr_page.index, true).unwrap();
        assert!(!png.is_empty());
    }
}
