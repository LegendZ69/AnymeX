//! Read, write, inspect, and composite Better Koharu `.khr` / `.khrproj` projects.
//!
//! Format compatibility:
//! - Envelope: `KHRSTATE` (8B) + version `1u32` LE + body_len `u64` LE + blake3(body) (32B) + revision-encoded `StoredStorageState`
//! - Ping-pong state slots: `state-a.khr` / `state-b.khr` (atomic temp-file + rename publish)
//! - Content-addressed blobs: `blobs/<first 2 hex chars>/<64-char blake3 hex>`
//! - Locking: exclusive `fs4` file lock on `project.lock` for writes; non-blocking lock probe for status.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{Cursor, Write as _};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use anyhow::{anyhow, bail, Context as _, Result};
use fs4::FileExt;
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::{ExtendedColorType, GenericImageView as _, ImageEncoder as _, ImageFormat, ImageReader};
use revision::{revisioned, DeserializeRevisioned, Revisioned, SerializeRevisioned};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

// ============================================================================
// Binary storage & scene format (exact v0.83.5 Koharu revision = 1/2 schemas)
// ============================================================================

const MAGIC: &[u8; 8] = b"KHRSTATE";
const FORMAT_VERSION: u32 = 1;
const HEADER_BYTES: usize = 8 + 4 + 8 + 32;
const MAX_STATE_BYTES: usize = 512 * 1024 * 1024;

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct DocumentId(Uuid);

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Default, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct Revision(u64);

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct BlobId([u8; 32]);

impl BlobId {
    fn for_bytes(bytes: &[u8]) -> Self {
        Self(*blake3::hash(bytes).as_bytes())
    }

    fn hex(self) -> String {
        blake3::Hash::from_bytes(self.0).to_hex().to_string()
    }
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct EntityId(Uuid);

impl EntityId {
    fn new() -> Self {
        Self(Uuid::now_v7())
    }
}

impl fmt::Display for EntityId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.fmt(f)
    }
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct RelationId(Uuid);

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct ProducerId(String);

#[revisioned(revision = 1)]
#[derive(Clone, Debug)]
struct StoredStorageState {
    document: DocumentId,
    revision: Revision,
    blobs: Vec<BlobId>,
    payload: Vec<u8>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct ComponentKey {
    kind: String,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, PartialEq)]
struct StoredComponent {
    schema: u32,
    payload: Vec<u8>,
    record_refs: Vec<EntityId>,
    blob_refs: Vec<BlobId>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, PartialEq)]
struct StoredComponentEntry {
    key: ComponentKey,
    value: StoredComponent,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug)]
struct StoredEntity {
    id: EntityId,
    parent: Option<EntityId>,
    components: Vec<StoredComponentEntry>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug)]
struct StoredPage {
    id: EntityId,
    epoch: u64,
    entities: Vec<StoredEntity>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct Generation {
    producer: ProducerId,
    model: Option<String>,
    confidence: Option<f32>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
enum Origin {
    User,
    Generated(Generation),
}

#[derive(Clone, Debug, PartialEq)]
struct Authored<T> {
    value: T,
    origin: Origin,
}

impl<T: Revisioned> Revisioned for Authored<T> {
    fn revision() -> u16 {
        1
    }
}

impl<T: SerializeRevisioned> SerializeRevisioned for Authored<T> {
    fn serialize_revisioned<W: std::io::Write>(
        &self,
        writer: &mut W,
    ) -> std::result::Result<(), revision::Error> {
        self.value.serialize_revisioned(writer)?;
        self.origin.serialize_revisioned(writer)
    }
}

impl<T: DeserializeRevisioned> DeserializeRevisioned for Authored<T> {
    fn deserialize_revisioned<R: std::io::Read>(
        reader: &mut R,
    ) -> std::result::Result<Self, revision::Error> {
        Ok(Self {
            value: T::deserialize_revisioned(reader)?,
            origin: Origin::deserialize_revisioned(reader)?,
        })
    }
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct RelationKind(String);

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct Relation {
    origin: Origin,
    kind: RelationKind,
    source: EntityId,
    target: EntityId,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug)]
struct StoredRelation {
    id: RelationId,
    value: Relation,
    components: Vec<StoredComponentEntry>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug)]
struct StoredSceneState {
    page_order_epoch: u64,
    project_components: Vec<StoredComponentEntry>,
    pages: Vec<StoredPage>,
    relations: Vec<StoredRelation>,
}

// --- Scene components ---

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct LanguageTag(String);

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Default, Eq, PartialEq)]
struct ProjectComponent {
    source_locale: Option<LanguageTag>,
    target_locales: Vec<LanguageTag>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct PageComponent {
    label: String,
    width: f64,
    height: f64,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct EntityOriginComponent {
    origin: Origin,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, PartialEq)]
struct AssetMetadata {
    width: Option<u32>,
    height: Option<u32>,
    attributes: BTreeMap<String, String>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct Asset {
    origin: Origin,
    blob: BlobId,
    media_type: String,
    metadata: AssetMetadata,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
struct AssetRole(String);

#[revisioned(revision = 1)]
#[derive(Clone, Debug, Default, PartialEq)]
struct AssetsComponent {
    values: BTreeMap<AssetRole, Asset>,
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Default, PartialEq)]
struct ScenePoint {
    x: f64,
    y: f64,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct GeometryComponent {
    origin: Origin,
    points: Vec<ScenePoint>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct VisibilityComponent {
    origin: Origin,
    visible: bool,
    opacity: f32,
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum RasterLayerKind {
    Cleanup,
    Paint,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct RasterLayerComponent {
    origin: Origin,
    name: String,
    kind: RasterLayerKind,
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum TextLayoutKind {
    Point,
    Paragraph,
}

#[revisioned(revision = 2)]
#[derive(Clone, Debug, PartialEq)]
struct TextLayoutComponent {
    origin: Origin,
    kind: TextLayoutKind,
    #[revision(start = 2)]
    angle_degrees: Option<f32>,
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum TextAlignment {
    Start,
    Center,
    End,
    Justify,
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum WritingMode {
    Horizontal,
    Vertical,
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum FontStyle {
    Normal,
    Italic,
    Oblique,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct TypographyComponent {
    origin: Origin,
    preferred_font: Option<String>,
    font_weight: Option<u16>,
    font_style: Option<FontStyle>,
    size: Option<f32>,
    auto_fit: bool,
    color: Option<[u8; 4]>,
    stroke_color: Option<[u8; 4]>,
    stroke_width: Option<f32>,
    alignment: Option<TextAlignment>,
    writing_mode: Option<WritingMode>,
    extensions: BTreeMap<String, String>,
}

#[derive(Clone, Debug, PartialEq)]
struct SourceTextComponent {
    text: Authored<String>,
    language: Option<LanguageTag>,
}

impl Revisioned for SourceTextComponent {
    fn revision() -> u16 {
        1
    }
}

impl DeserializeRevisioned for SourceTextComponent {
    fn deserialize_revisioned<R: std::io::Read>(
        reader: &mut R,
    ) -> std::result::Result<Self, revision::Error> {
        Ok(Self {
            text: Authored::deserialize_revisioned(reader)?,
            language: Option::deserialize_revisioned(reader)?,
        })
    }
}

#[derive(Clone, Debug, PartialEq)]
struct TranslationComponent {
    text: Authored<String>,
    language: Option<LanguageTag>,
}

impl Revisioned for TranslationComponent {
    fn revision() -> u16 {
        1
    }
}

impl DeserializeRevisioned for TranslationComponent {
    fn deserialize_revisioned<R: std::io::Read>(
        reader: &mut R,
    ) -> std::result::Result<Self, revision::Error> {
        Ok(Self {
            text: Authored::deserialize_revisioned(reader)?,
            language: Option::deserialize_revisioned(reader)?,
        })
    }
}

#[revisioned(revision = 1)]
#[derive(Copy, Clone, Debug, Default, Eq, PartialEq)]
enum TextDirection {
    #[default]
    Auto,
    Horizontal,
    Vertical,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct OcrAnalysisComponent {
    origin: Origin,
    direction: TextDirection,
    confidence: Option<f32>,
    line_boundaries: Vec<[ScenePoint; 4]>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct RegionKind(String);

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct RegionComponent {
    origin: Origin,
    kind: RegionKind,
    label: Option<String>,
}

#[revisioned(revision = 1)]
#[derive(Clone, Debug, PartialEq)]
struct GroupComponent {
    origin: Origin,
    name: String,
}

// Component kind constants
const KIND_PROJECT: &str = "dev.koharu.project";
const KIND_PAGE: &str = "dev.koharu.page";
const KIND_ENTITY_ORIGIN: &str = "dev.koharu.entity.origin";
const KIND_ASSETS: &str = "dev.koharu.assets";
const KIND_GEOMETRY: &str = "dev.koharu.geometry";
const KIND_VISIBILITY: &str = "dev.koharu.visibility";
const KIND_GROUP: &str = "dev.koharu.group";
const KIND_RASTER_LAYER: &str = "dev.koharu.layer.raster";
const KIND_TEXT_LAYER: &str = "dev.koharu.layer.text";
const KIND_TYPOGRAPHY: &str = "dev.koharu.text.typography";
const KIND_TEXT_SOURCE: &str = "dev.koharu.text.source";
const KIND_TEXT_TRANSLATION: &str = "dev.koharu.text.translation";
const KIND_ANALYSIS_OCR: &str = "dev.koharu.analysis.ocr";
const KIND_ANALYSIS_REGION: &str = "dev.koharu.analysis.region";

const REL_PRESENTS: &str = "dev.koharu.relation.presents";
const REL_RECOGNIZED_FROM: &str = "dev.koharu.relation.recognized-from";
const REL_FITS_TO: &str = "dev.koharu.relation.fits-to";
const REL_FLOWS_IN: &str = "dev.koharu.relation.flows-in";

// ============================================================================
// Public JSON-serializable DTOs exposed to Dart over FFI
// ============================================================================

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuProjectSummary {
    pub name: String,
    pub path: String,
    pub document_id: String,
    pub revision: u64,
    pub page_order_epoch: u64,
    pub page_count: usize,
    pub detected_page_count: usize,
    pub ocr_page_count: usize,
    pub inpainted_page_count: usize,
    pub translated_page_count: usize,
    pub total_text_blocks: usize,
    pub translated_text_blocks: usize,
    pub source_locale: Option<String>,
    pub target_locales: Vec<String>,
    pub cover_blob_path: Option<String>,
    pub last_modified_ms: i64,
    pub is_open_in_koharu: bool,
    /// Map from page UUID string to `StoredPage.epoch`, matching Koharu's `exports.json`.
    pub page_epochs: BTreeMap<String, u64>,
    pub pages: Vec<KoharuPageOverview>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuPageOverview {
    pub id: String,
    pub index: usize,
    pub label: String,
    pub width: f64,
    pub height: f64,
    pub epoch: u64,
    pub source_blob_path: Option<String>,
    pub has_detection: bool,
    pub has_ocr: bool,
    pub has_inpainting: bool,
    pub has_translation: bool,
    pub text_block_count: usize,
    pub translated_block_count: usize,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuRasterLayerDto {
    pub id: String,
    pub kind: String, // "cleanup" | "paint" | "embedded"
    pub name: Option<String>,
    pub blob_path: String,
    pub visible: bool,
    pub opacity: f32,
    pub bounds: KoharuRect,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuTextLayerDto {
    pub id: String,
    pub content_id: String,
    pub source_text: Option<String>,
    pub translation: Option<String>,
    pub visible: bool,
    pub opacity: f32,
    pub bounds: KoharuRect,
    pub angle_degrees: f32,
    pub layout_kind: String, // "point" | "paragraph"
    pub preferred_font: Option<String>,
    pub font_weight: Option<u16>,
    pub font_style: Option<String>, // "normal" | "italic" | "oblique"
    pub font_size: Option<f32>,
    pub auto_fit: bool,
    pub color: Option<[u8; 4]>,
    pub stroke_color: Option<[u8; 4]>,
    pub stroke_width: Option<f32>,
    pub alignment: Option<String>, // "start" | "center" | "end" | "justify"
    pub writing_mode: String,      // "horizontal" | "vertical"
    #[serde(default)]
    pub language: Option<String>,
    #[serde(default)]
    pub is_bubble: bool,
    #[serde(default)]
    pub balloon_contour: Option<Vec<[f64; 2]>>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuPageSceneDto {
    pub project_path: String,
    pub project_revision: u64,
    pub page_id: String,
    pub page_index: usize,
    pub label: String,
    pub width: f64,
    pub height: f64,
    pub source_blob_path: Option<String>,
    pub raster_layers: Vec<KoharuRasterLayerDto>,
    pub text_layers: Vec<KoharuTextLayerDto>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuImportPageSpec {
    pub label: String,
    pub file_path: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuWriteRequest {
    pub project_path: String,
    pub append_if_exists: bool,
    pub skip_duplicates: bool,
    pub pages: Vec<KoharuImportPageSpec>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuProjectLockProbe {
    pub path: String,
    pub is_open_in_koharu: bool,
    pub state_modified_ms: i64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KoharuWriteResult {
    pub project_path: String,
    pub document_id: String,
    pub revision: u64,
    pub created: bool,
    pub added_pages: usize,
    pub skipped_duplicates: usize,
    pub total_pages: usize,
}

// ============================================================================
// Low-level KHRSTATE read / write & locking helpers
// ============================================================================

#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum Slot {
    A,
    B,
}

impl Slot {
    const fn filename(self) -> &'static str {
        match self {
            Self::A => "state-a.khr",
            Self::B => "state-b.khr",
        }
    }

    const fn other(self) -> Self {
        match self {
            Self::A => Self::B,
            Self::B => Self::A,
        }
    }
}

fn blob_path(root: &Path, id: BlobId) -> PathBuf {
    let hex = id.hex();
    root.join("blobs").join(&hex[..2]).join(hex)
}

fn decode_storage_state(encoded: &[u8]) -> Result<StoredStorageState> {
    if encoded.len() < HEADER_BYTES || &encoded[..8] != MAGIC {
        bail!("not a valid Koharu state file");
    }
    let version = u32::from_le_bytes(encoded[8..12].try_into()?);
    if version != FORMAT_VERSION {
        bail!("unsupported Koharu state format version {version}");
    }
    let body_len = u64::from_le_bytes(encoded[12..20].try_into()?) as usize;
    if body_len > MAX_STATE_BYTES || encoded.len() != HEADER_BYTES + body_len {
        bail!("Koharu state length mismatch");
    }
    let expected = &encoded[20..52];
    let body = &encoded[HEADER_BYTES..];
    if blake3::hash(body).as_bytes() != expected {
        bail!("Koharu state checksum mismatch");
    }
    let state: StoredStorageState =
        revision::from_slice(body).context("failed to decode StoredStorageState")?;
    Ok(state)
}

fn encode_storage_state(state: &StoredStorageState) -> Result<Vec<u8>> {
    if state.payload.len() > MAX_STATE_BYTES {
        bail!("scene payload exceeds maximum size");
    }
    if state.blobs.windows(2).any(|pair| pair[0] >= pair[1]) {
        bail!("state blob IDs must be strictly sorted and unique");
    }
    let body = revision::to_vec(state).context("failed to encode StoredStorageState")?;
    if body.len() > MAX_STATE_BYTES {
        bail!("state exceeds maximum encoded size");
    }
    let checksum = blake3::hash(&body);
    let mut encoded = Vec::with_capacity(HEADER_BYTES + body.len());
    encoded.extend_from_slice(MAGIC);
    encoded.extend_from_slice(&FORMAT_VERSION.to_le_bytes());
    encoded.extend_from_slice(&(body.len() as u64).to_le_bytes());
    encoded.extend_from_slice(checksum.as_bytes());
    encoded.extend_from_slice(&body);
    Ok(encoded)
}

fn atomic_write(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| anyhow!("path has no parent: {}", path.display()))?;
    fs::create_dir_all(parent)?;
    let tmp_name = format!(
        ".{}.{}.tmp",
        path.file_name().and_then(|n| n.to_str()).unwrap_or("tmp"),
        Uuid::now_v7()
    );
    let tmp_path = parent.join(tmp_name);
    {
        let mut f = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&tmp_path)?;
        f.write_all(bytes)?;
        f.sync_all()?;
    }
    if let Err(err) = fs::rename(&tmp_path, path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(err.into());
    }
    Ok(())
}

/// Checks if another process (e.g. Better Koharu.app) currently holds `project.lock`.
pub fn is_project_locked(root: &Path) -> bool {
    let lock_path = root.join("project.lock");
    let Ok(file) = OpenOptions::new().read(true).write(true).open(&lock_path) else {
        return false;
    };
    match FileExt::try_lock(&file) {
        Ok(()) => {
            let _ = FileExt::unlock(&file);
            false
        }
        Err(_) => true,
    }
}

fn acquire_project_lock(root: &Path) -> Result<File> {
    let lock_path = root.join("project.lock");
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(&lock_path)
        .with_context(|| format!("failed to open lock file {}", lock_path.display()))?;
    match FileExt::try_lock(&file) {
        Ok(()) => Ok(file),
        Err(fs4::TryLockError::WouldBlock) => bail!("PROJECT_LOCKED: This project is currently open in Better Koharu. Close it in Koharu or create a new project."),
        Err(fs4::TryLockError::Error(err)) => bail!("PROJECT_LOCKED: Failed to acquire project lock: {err}"),
    }
}

/// Loads the newest valid `(Slot, StoredStorageState, StoredSceneState)` without locking.
fn load_latest_state(root: &Path) -> Result<(Slot, StoredStorageState, StoredSceneState, i64)> {
    if !root.is_dir() {
        bail!("project path is not a directory: {}", root.display());
    }
    let mut candidates: Vec<(Slot, StoredStorageState, i64)> = Vec::new();
    let mut first_err: Option<anyhow::Error> = None;

    for slot in [Slot::A, Slot::B] {
        let p = root.join(slot.filename());
        if !p.exists() {
            continue;
        }
        let modified_ms = fs::metadata(&p)
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        match fs::read(&p).map_err(anyhow::Error::from).and_then(|b| decode_storage_state(&b)) {
            Ok(state) => candidates.push((slot, state, modified_ms)),
            Err(err) => {
                if first_err.is_none() {
                    first_err = Some(err);
                }
            }
        }
    }

    candidates.sort_by_key(|(_, state, _)| std::cmp::Reverse(state.revision));

    for (slot, storage_state, modified_ms) in candidates {
        match revision::from_slice::<StoredSceneState>(&storage_state.payload) {
            Ok(scene_state) => return Ok((slot, storage_state, scene_state, modified_ms)),
            Err(err) => {
                if first_err.is_none() {
                    first_err = Some(anyhow!("failed to decode StoredSceneState: {err}"));
                }
            }
        }
    }

    Err(first_err.unwrap_or_else(|| anyhow!("no valid state-a.khr or state-b.khr found in {}", root.display())))
}

fn find_component<'a>(
    entries: &'a [StoredComponentEntry],
    kind: &str,
) -> Option<&'a StoredComponent> {
    entries
        .iter()
        .find(|entry| entry.key.kind == kind)
        .map(|entry| &entry.value)
}

fn decode_component<T: DeserializeRevisioned>(
    entries: &[StoredComponentEntry],
    kind: &str,
) -> Option<T> {
    let comp = find_component(entries, kind)?;
    revision::from_slice::<T>(&comp.payload).ok()
}

fn encode_component_entry<T: SerializeRevisioned + Revisioned>(
    kind: &str,
    value: &T,
    mut record_refs: Vec<EntityId>,
    mut blob_refs: Vec<BlobId>,
) -> Result<StoredComponentEntry> {
    record_refs.sort_unstable();
    record_refs.dedup();
    blob_refs.sort_unstable();
    blob_refs.dedup();
    let payload = revision::to_vec(value).with_context(|| format!("failed to encode {kind}"))?;
    Ok(StoredComponentEntry {
        key: ComponentKey {
            kind: kind.to_owned(),
        },
        value: StoredComponent {
            schema: u32::from(T::revision()),
            payload,
            record_refs,
            blob_refs,
        },
    })
}

// ============================================================================
// Inspection & Scanning
// ============================================================================

/// Ultra-fast lock & mtime probe for every `.khrproj` in `projects_dir`.
/// Does NOT read or deserialize `state-a.khr` / `state-b.khr` payloads, so it
/// completes in sub-millisecond time and detects POSIX `flock` release on project close.
pub fn probe_project_locks(projects_dir: &Path) -> Result<Vec<KoharuProjectLockProbe>> {
    crate::koharu_sqlite::probe_khr_locks(projects_dir)
}

pub fn scan_projects(projects_dir: &Path) -> Result<Vec<KoharuProjectSummary>> {
    crate::koharu_sqlite::scan_khr_projects(projects_dir)
}

pub fn inspect_project(root: &Path) -> Result<KoharuProjectSummary> {
    if crate::koharu_sqlite::is_khr_file(root) {
        return crate::koharu_sqlite::inspect_khr_project(root);
    }
    inspect_legacy_project(root)
}

fn inspect_legacy_project(root: &Path) -> Result<KoharuProjectSummary> {
    let (_slot, storage, scene, modified_ms) = load_latest_state(root)?;
    let name = root
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_owned();

    let project_comp = decode_component::<ProjectComponent>(&scene.project_components, KIND_PROJECT);
    let source_locale = project_comp
        .as_ref()
        .and_then(|p| p.source_locale.as_ref().map(|l| l.0.clone()));
    let target_locales = project_comp
        .as_ref()
        .map(|p| p.target_locales.iter().map(|l| l.0.clone()).collect())
        .unwrap_or_default();

    let mut detected_page_count = 0usize;
    let mut ocr_page_count = 0usize;
    let mut inpainted_page_count = 0usize;
    let mut translated_page_count = 0usize;
    let mut total_text_blocks = 0usize;
    let mut translated_text_blocks = 0usize;
    let mut cover_blob_path: Option<String> = None;
    let mut page_epochs = BTreeMap::new();
    let mut pages = Vec::with_capacity(scene.pages.len());

    let source_role = AssetRole("source".to_owned());

    for (idx, stored_page) in scene.pages.iter().enumerate() {
        page_epochs.insert(stored_page.id.to_string(), stored_page.epoch);

        let root_entity = stored_page
            .entities
            .iter()
            .find(|e| e.id == stored_page.id);
        let page_meta = root_entity.and_then(|e| decode_component::<PageComponent>(&e.components, KIND_PAGE));
        let label = page_meta
            .as_ref()
            .map(|p| p.label.clone())
            .unwrap_or_else(|| format!("Page {}", idx + 1));
        let width = page_meta.as_ref().map(|p| p.width).unwrap_or(0.0);
        let height = page_meta.as_ref().map(|p| p.height).unwrap_or(0.0);

        let src_blob = root_entity
            .and_then(|e| decode_component::<AssetsComponent>(&e.components, KIND_ASSETS))
            .and_then(|a| a.values.get(&source_role).map(|asset| blob_path(root, asset.blob)))
            .filter(|p| p.is_file())
            .map(|p| p.to_string_lossy().into_owned());

        if cover_blob_path.is_none() {
            cover_blob_path = src_blob.clone();
        }

        let mut has_detection = false;
        let mut has_ocr = false;
        let mut has_inpainting = false;
        let mut page_text_blocks = 0usize;
        let mut page_translated_blocks = 0usize;

        for entity in &stored_page.entities {
            if entity.id == stored_page.id {
                continue;
            }
            if find_component(&entity.components, KIND_ANALYSIS_REGION).is_some() {
                has_detection = true;
            }
            if find_component(&entity.components, KIND_ANALYSIS_OCR).is_some() {
                has_ocr = true;
            }
            if let Some(raster) = decode_component::<RasterLayerComponent>(&entity.components, KIND_RASTER_LAYER) {
                if raster.kind == RasterLayerKind::Cleanup {
                    if let Some(assets) = decode_component::<AssetsComponent>(&entity.components, KIND_ASSETS) {
                        if assets.values.contains_key(&source_role) {
                            has_inpainting = true;
                        }
                    }
                }
            }
            if let Some(src_text) = decode_component::<SourceTextComponent>(&entity.components, KIND_TEXT_SOURCE) {
                if !src_text.text.value.trim().is_empty() {
                    has_ocr = true;
                    page_text_blocks += 1;
                }
            }
            if let Some(tr) = decode_component::<TranslationComponent>(&entity.components, KIND_TEXT_TRANSLATION) {
                if !tr.text.value.trim().is_empty() {
                    page_translated_blocks += 1;
                }
            }
        }

        // If a page has translated blocks without SourceText (e.g. user-authored text), count them in total too.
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
            id: stored_page.id.to_string(),
            index: idx,
            label,
            width,
            height,
            epoch: stored_page.epoch,
            source_blob_path: src_blob,
            has_detection,
            has_ocr,
            has_inpainting,
            has_translation,
            text_block_count: page_text_blocks,
            translated_block_count: page_translated_blocks,
        });
    }

    Ok(KoharuProjectSummary {
        name,
        path: root.to_string_lossy().into_owned(),
        document_id: storage.document.0.to_string(),
        revision: storage.revision.0,
        page_order_epoch: scene.page_order_epoch,
        page_count: scene.pages.len(),
        detected_page_count,
        ocr_page_count,
        inpainted_page_count,
        translated_page_count,
        total_text_blocks,
        translated_text_blocks,
        source_locale,
        target_locales,
        cover_blob_path,
        last_modified_ms: modified_ms,
        is_open_in_koharu: is_project_locked(root),
        page_epochs,
        pages,
    })
}

// ============================================================================
// Page Scene Extraction (exact Koharu layer hierarchy + text & geometry math)
// ============================================================================

fn geometry_points(geometry: &GeometryComponent) -> Vec<(f64, f64)> {
    geometry.points.iter().map(|p| (p.x, p.y)).collect()
}

fn layout_box_to_rect(b: crate::koharu_bubble::LayoutBox) -> KoharuRect {
    KoharuRect {
        x: f64::from(b.x),
        y: f64::from(b.y),
        width: f64::from(b.width),
        height: f64::from(b.height),
    }
}

fn contour_to_dto(contour: Vec<(f32, f32)>) -> Vec<[f64; 2]> {
    contour
        .into_iter()
        .map(|(x, y)| [f64::from(x), f64::from(y)])
        .collect()
}

fn is_chinese_or_japanese_text(text: &str) -> bool {
    text.chars().any(|ch| {
        let u = ch as u32;
        (0x3040..=0x309F).contains(&u) // Hiragana
            || (0x30A0..=0x30FF).contains(&u) // Katakana
            || (0x31F0..=0x31FF).contains(&u) // Katakana Phonetic Extensions
            || (0x3100..=0x312F).contains(&u) // Bopomofo
            || (0x31A0..=0x31BF).contains(&u) // Bopomofo Extended
            || (0x3400..=0x4DBF).contains(&u) // CJK Extension A
            || (0x4E00..=0x9FFF).contains(&u) // CJK Unified Ideographs
            || (0xF900..=0xFAFF).contains(&u) // CJK Compatibility Ideographs
            || (0x20000..=0x2FA1F).contains(&u) // CJK Extensions B-F / Compat
    })
}

fn resolve_writing_mode(
    text: &str,
    bounds: &KoharuRect,
    typography: Option<&TypographyComponent>,
    ocr: Option<&OcrAnalysisComponent>,
) -> &'static str {
    let typography_mode = typography.and_then(|t| t.writing_mode).map(|mode| match mode {
        WritingMode::Horizontal => "horizontal",
        WritingMode::Vertical => "vertical",
    });
    // Match Koharu v0.83.5 renderer.rs: only honor typography.writing_mode on
    // non-CJ text when the user explicitly authored it (Origin::User). Generated
    // OCR/detection typography carries the Japanese source direction and must not
    // force Latin/English translations into vertical columns.
    if typography.is_some_and(|t| matches!(&t.origin, Origin::User)) {
        if let Some(mode) = typography_mode {
            return mode;
        }
    }
    if !is_chinese_or_japanese_text(text) {
        return "horizontal";
    }
    if let Some(mode) = typography_mode {
        return mode;
    }
    match ocr.map(|a| a.direction) {
        Some(TextDirection::Vertical) => "vertical",
        Some(TextDirection::Horizontal) => "horizontal",
        Some(TextDirection::Auto) | None if bounds.height > bounds.width => "vertical",
        Some(TextDirection::Auto) | None => "horizontal",
    }
}

#[derive(Clone)]
struct ResolvedPlacement {
    frame: crate::koharu_bubble::GeometryFrame,
    balloon_contour: Option<Vec<(f32, f32)>>,
}

struct FlowSeed {
    layer: EntityId,
    anchor: Option<(f32, f32)>,
}

/// Resolves per-flow sub-polygons for joined multi-lobe speech balloons,
/// matching Better Koharu `resolve_balloon_flows`.
fn resolve_balloon_flows(
    page_id: EntityId,
    entity_map: &HashMap<EntityId, &StoredEntity>,
    children_map: &HashMap<EntityId, Vec<EntityId>>,
    relations_from: &HashMap<(EntityId, &str), Vec<EntityId>>,
) -> HashMap<EntityId, ResolvedPlacement> {
    let mut groups = BTreeMap::<EntityId, Vec<FlowSeed>>::new();

    fn collect_seeds(
        parent: EntityId,
        entity_map: &HashMap<EntityId, &StoredEntity>,
        children_map: &HashMap<EntityId, Vec<EntityId>>,
        relations_from: &HashMap<(EntityId, &str), Vec<EntityId>>,
        groups: &mut BTreeMap<EntityId, Vec<FlowSeed>>,
    ) {
        let Some(children) = children_map.get(&parent) else {
            return;
        };
        for &entity_id in children {
            let Some(entity) = entity_map.get(&entity_id) else {
                continue;
            };
            if decode_component::<GroupComponent>(&entity.components, KIND_GROUP).is_some() {
                collect_seeds(entity_id, entity_map, children_map, relations_from, groups);
                continue;
            }
            if decode_component::<TextLayoutComponent>(&entity.components, KIND_TEXT_LAYER).is_none()
            {
                continue;
            }
            let Some(balloon) = relations_from
                .get(&(entity_id, REL_FLOWS_IN))
                .and_then(|v| v.first().copied())
            else {
                continue;
            };
            if !entity_map.contains_key(&balloon) {
                continue;
            }
            let Some(content_id) = relations_from
                .get(&(entity_id, REL_PRESENTS))
                .and_then(|v| v.first().copied())
            else {
                continue;
            };
            let Some(content_entity) = entity_map.get(&content_id) else {
                continue;
            };
            let Some(translation) =
                decode_component::<TranslationComponent>(&content_entity.components, KIND_TEXT_TRANSLATION)
            else {
                continue;
            };
            if translation.text.value.trim().is_empty() {
                continue;
            }
            let anchor = relations_from
                .get(&(content_id, REL_RECOGNIZED_FROM))
                .and_then(|v| v.first().copied())
                .and_then(|region_id| entity_map.get(&region_id))
                .and_then(|region| {
                    decode_component::<GeometryComponent>(&region.components, KIND_GEOMETRY)
                })
                .and_then(|geom| crate::koharu_bubble::geometry_bounds(&geometry_points(&geom)))
                .map(|bounds| {
                    (
                        bounds.x + bounds.width * 0.5,
                        bounds.y + bounds.height * 0.5,
                    )
                });
            groups
                .entry(balloon)
                .or_default()
                .push(FlowSeed { layer: entity_id, anchor });
        }
    }

    collect_seeds(page_id, entity_map, children_map, relations_from, &mut groups);

    let mut placements = HashMap::new();
    for (balloon, seeds) in groups {
        let Some(balloon_entity) = entity_map.get(&balloon) else {
            continue;
        };
        let Some(geom) =
            decode_component::<GeometryComponent>(&balloon_entity.components, KIND_GEOMETRY)
        else {
            continue;
        };
        let pts = geometry_points(&geom);
        let Some(frame) = crate::koharu_bubble::geometry_frame(&pts, None) else {
            continue;
        };
        let balloon_contour = crate::koharu_bubble::contour(&pts, frame);
        let center = (
            frame.bounds.x + frame.bounds.width * 0.5,
            frame.bounds.y + frame.bounds.height * 0.5,
        );
        let anchors = seeds
            .iter()
            .map(|seed| seed.anchor.unwrap_or(center))
            .collect::<Vec<_>>();
        let cells = (seeds.len() > 1)
            .then(|| crate::koharu_bubble::flow_cells(frame, &balloon_contour, &anchors));
        for (index, seed) in seeds.into_iter().enumerate() {
            let cell_pts: Vec<(f64, f64)> =
                if let Some(cell) = cells.as_ref().and_then(|cells| cells.get(index)) {
                    let (sin, cos) = f64::from(frame.angle_degrees).to_radians().sin_cos();
                    let half_width = f64::from(frame.bounds.width) * 0.5;
                    let half_height = f64::from(frame.bounds.height) * 0.5;
                    cell.iter()
                        .map(|&(x, y)| {
                            let dx = f64::from(x) - half_width;
                            let dy = f64::from(y) - half_height;
                            (
                                f64::from(frame.bounds.x) + half_width + dx * cos - dy * sin,
                                f64::from(frame.bounds.y) + half_height + dx * sin + dy * cos,
                            )
                        })
                        .collect()
                } else {
                    pts.clone()
                };
            let Some(cell_frame) =
                crate::koharu_bubble::geometry_frame(&cell_pts, Some(frame.angle_degrees))
            else {
                continue;
            };
            placements.insert(
                seed.layer,
                ResolvedPlacement {
                    balloon_contour: Some(crate::koharu_bubble::contour(&cell_pts, cell_frame)),
                    frame: cell_frame,
                },
            );
        }
    }
    placements
}

pub fn get_page_scene(root: &Path, page_index: usize) -> Result<KoharuPageSceneDto> {
    if crate::koharu_sqlite::is_khr_file(root) {
        return crate::koharu_sqlite::get_khr_page_scene(root, page_index);
    }
    get_legacy_page_scene(root, page_index)
}

fn get_legacy_page_scene(root: &Path, page_index: usize) -> Result<KoharuPageSceneDto> {
    let (_slot, storage, scene, _modified_ms) = load_latest_state(root)?;
    let stored_page = scene
        .pages
        .get(page_index)
        .ok_or_else(|| anyhow!("page index {page_index} out of bounds (total {})", scene.pages.len()))?;

    let mut entity_map: HashMap<EntityId, &StoredEntity> = HashMap::new();
    let mut children_map: HashMap<EntityId, Vec<EntityId>> = HashMap::new();
    for entity in &stored_page.entities {
        entity_map.insert(entity.id, entity);
        if let Some(parent) = entity.parent {
            children_map.entry(parent).or_default().push(entity.id);
        }
    }

    // Index relations by (source, kind) -> Vec<target>
    let mut relations_from: HashMap<(EntityId, &str), Vec<EntityId>> = HashMap::new();
    for rel in &scene.relations {
        relations_from
            .entry((rel.value.source, rel.value.kind.0.as_str()))
            .or_default()
            .push(rel.value.target);
    }

    let source_role = AssetRole("source".to_owned());
    let root_entity = entity_map
        .get(&stored_page.id)
        .ok_or_else(|| anyhow!("missing page root entity"))?;
    let page_meta = decode_component::<PageComponent>(&root_entity.components, KIND_PAGE)
        .ok_or_else(|| anyhow!("missing page component"))?;
    let source_blob_path = decode_component::<AssetsComponent>(&root_entity.components, KIND_ASSETS)
        .and_then(|a| a.values.get(&source_role).map(|asset| blob_path(root, asset.blob)))
        .filter(|p| p.is_file())
        .map(|p| p.to_string_lossy().into_owned());

    let balloon_flows = resolve_balloon_flows(
        stored_page.id,
        &entity_map,
        &children_map,
        &relations_from,
    );

    let mut raster_layers = Vec::new();
    let mut text_layers = Vec::new();

    #[allow(clippy::too_many_arguments)]
    fn visit(
        parent: EntityId,
        inherited_visible: bool,
        inherited_opacity: f32,
        page_w: f64,
        page_h: f64,
        root: &Path,
        source_role: &AssetRole,
        entity_map: &HashMap<EntityId, &StoredEntity>,
        children_map: &HashMap<EntityId, Vec<EntityId>>,
        relations_from: &HashMap<(EntityId, &str), Vec<EntityId>>,
        balloon_flows: &HashMap<EntityId, ResolvedPlacement>,
        raster_layers: &mut Vec<KoharuRasterLayerDto>,
        text_layers: &mut Vec<KoharuTextLayerDto>,
    ) {
        let Some(children) = children_map.get(&parent) else {
            return;
        };
        for &entity_id in children {
            let Some(entity) = entity_map.get(&entity_id) else {
                continue;
            };
            let vis = decode_component::<VisibilityComponent>(&entity.components, KIND_VISIBILITY);
            let visible = inherited_visible && vis.as_ref().map(|v| v.visible).unwrap_or(true);
            let opacity = inherited_opacity * vis.as_ref().map(|v| v.opacity).unwrap_or(1.0);

            if decode_component::<GroupComponent>(&entity.components, KIND_GROUP).is_some() {
                visit(
                    entity_id,
                    visible,
                    opacity,
                    page_w,
                    page_h,
                    root,
                    source_role,
                    entity_map,
                    children_map,
                    relations_from,
                    balloon_flows,
                    raster_layers,
                    text_layers,
                );
                continue;
            }

            if let Some(raster) = decode_component::<RasterLayerComponent>(&entity.components, KIND_RASTER_LAYER) {
                if let Some(assets) = decode_component::<AssetsComponent>(&entity.components, KIND_ASSETS) {
                    if let Some(asset) = assets.values.get(source_role) {
                        let p = blob_path(root, asset.blob);
                        if p.is_file() {
                            raster_layers.push(KoharuRasterLayerDto {
                                id: entity_id.to_string(),
                                kind: match raster.kind {
                                    RasterLayerKind::Cleanup => "cleanup".to_owned(),
                                    RasterLayerKind::Paint => "paint".to_owned(),
                                },
                                name: Some(raster.name),
                                blob_path: p.to_string_lossy().into_owned(),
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
                    }
                }
                continue;
            }

            if let Some(text_layout) = decode_component::<TextLayoutComponent>(&entity.components, KIND_TEXT_LAYER) {
                let content_id = relations_from
                    .get(&(entity_id, REL_PRESENTS))
                    .and_then(|targets| targets.first().copied());
                if let Some(content_id) = content_id {
                    let content_entity = entity_map.get(&content_id);
                    let source_comp = content_entity
                        .and_then(|e| decode_component::<SourceTextComponent>(&e.components, KIND_TEXT_SOURCE));
                    let translation_comp = content_entity
                        .and_then(|e| decode_component::<TranslationComponent>(&e.components, KIND_TEXT_TRANSLATION));
                    let source_text = source_comp.as_ref().map(|s| s.text.value.clone());
                    let translation = translation_comp.as_ref().map(|t| t.text.value.clone());
                    let language = translation_comp
                        .as_ref()
                        .and_then(|t| t.language.as_ref().map(|l| l.0.clone()))
                        .or_else(|| {
                            source_comp
                                .as_ref()
                                .and_then(|s| s.language.as_ref().map(|l| l.0.clone()))
                        });

                    // Match Koharu v0.83.5 placement order:
                    // balloon_flows (multi-lobe decomposed) > single FlowsIn > FitsTo > RecognizedFrom.
                    // If the text layer has authored Geometry, use its frame while preserving
                    // balloon status & contour if a FlowsIn placement was present.
                    let authored_geom =
                        decode_component::<GeometryComponent>(&entity.components, KIND_GEOMETRY);
                    let placement = if let Some(p) = balloon_flows.get(&entity_id) {
                        Some(p.clone())
                    } else if let Some(target) = relations_from
                        .get(&(entity_id, REL_FLOWS_IN))
                        .and_then(|v| v.first().copied())
                        .and_then(|id| entity_map.get(&id))
                        .and_then(|e| decode_component::<GeometryComponent>(&e.components, KIND_GEOMETRY))
                    {
                        let pts = geometry_points(&target);
                        crate::koharu_bubble::geometry_frame(&pts, None).map(|frame| {
                            ResolvedPlacement {
                                balloon_contour: Some(crate::koharu_bubble::contour(&pts, frame)),
                                frame,
                            }
                        })
                    } else if let Some(target) = relations_from
                        .get(&(entity_id, REL_FITS_TO))
                        .and_then(|v| v.first().copied())
                        .and_then(|id| entity_map.get(&id))
                        .and_then(|e| decode_component::<GeometryComponent>(&e.components, KIND_GEOMETRY))
                    {
                        let pts = geometry_points(&target);
                        crate::koharu_bubble::geometry_frame(&pts, None).map(|frame| {
                            ResolvedPlacement {
                                frame,
                                balloon_contour: None,
                            }
                        })
                    } else if let Some(target) = relations_from
                        .get(&(content_id, REL_RECOGNIZED_FROM))
                        .and_then(|v| v.first().copied())
                        .and_then(|id| entity_map.get(&id))
                        .and_then(|e| decode_component::<GeometryComponent>(&e.components, KIND_GEOMETRY))
                    {
                        let pts = geometry_points(&target);
                        crate::koharu_bubble::geometry_frame(&pts, None).map(|frame| {
                            ResolvedPlacement {
                                frame,
                                balloon_contour: None,
                            }
                        })
                    } else {
                        None
                    };

                    let resolved = if let Some(geom) = authored_geom {
                        let pts = geometry_points(&geom);
                        crate::koharu_bubble::geometry_frame(&pts, text_layout.angle_degrees).map(
                            |frame| {
                                let has_balloon = placement
                                    .as_ref()
                                    .and_then(|p| p.balloon_contour.as_ref())
                                    .is_some();
                                let balloon_contour =
                                    has_balloon.then(|| crate::koharu_bubble::contour(&pts, frame));
                                (frame, balloon_contour)
                            },
                        )
                    } else {
                        placement.map(|p| (p.frame, p.balloon_contour))
                    };

                    if let Some((frame, balloon_contour)) = resolved {
                        let bounds = layout_box_to_rect(frame.bounds);
                        let angle_degrees = frame.angle_degrees;
                        let is_bubble = balloon_contour.is_some();
                        let typography =
                            decode_component::<TypographyComponent>(&entity.components, KIND_TYPOGRAPHY);
                        let ocr = relations_from
                            .get(&(content_id, REL_RECOGNIZED_FROM))
                            .and_then(|v| v.first().copied())
                            .and_then(|id| entity_map.get(&id))
                            .and_then(|e| decode_component::<OcrAnalysisComponent>(&e.components, KIND_ANALYSIS_OCR));

                        let effective_text = translation
                            .as_deref()
                            .filter(|t| !t.trim().is_empty())
                            .or(source_text.as_deref())
                            .unwrap_or("");
                        let writing_mode = resolve_writing_mode(
                            effective_text,
                            &bounds,
                            typography.as_ref(),
                            ocr.as_ref(),
                        );

                        text_layers.push(KoharuTextLayerDto {
                            id: entity_id.to_string(),
                            content_id: content_id.to_string(),
                            source_text,
                            translation,
                            visible,
                            opacity,
                            bounds,
                            angle_degrees,
                            layout_kind: match text_layout.kind {
                                TextLayoutKind::Point => "point".to_owned(),
                                TextLayoutKind::Paragraph => "paragraph".to_owned(),
                            },
                            preferred_font: typography.as_ref().and_then(|t| t.preferred_font.clone()),
                            font_weight: typography.as_ref().and_then(|t| t.font_weight),
                            font_style: typography.as_ref().and_then(|t| {
                                t.font_style.map(|s| match s {
                                    FontStyle::Normal => "normal".to_owned(),
                                    FontStyle::Italic => "italic".to_owned(),
                                    FontStyle::Oblique => "oblique".to_owned(),
                                })
                            }),
                            font_size: typography.as_ref().and_then(|t| t.size),
                            auto_fit: typography.as_ref().map(|t| t.auto_fit).unwrap_or(true),
                            color: typography.as_ref().and_then(|t| t.color),
                            stroke_color: typography.as_ref().and_then(|t| t.stroke_color),
                            stroke_width: typography.as_ref().and_then(|t| t.stroke_width),
                            alignment: typography.as_ref().and_then(|t| {
                                t.alignment.map(|a| match a {
                                    TextAlignment::Start => "start".to_owned(),
                                    TextAlignment::Center => "center".to_owned(),
                                    TextAlignment::End => "end".to_owned(),
                                    TextAlignment::Justify => "justify".to_owned(),
                                })
                            }),
                            writing_mode: writing_mode.to_owned(),
                            language,
                            is_bubble,
                            balloon_contour: balloon_contour.map(contour_to_dto),
                        });
                    }
                }
                continue;
            }

            if decode_component::<RegionComponent>(&entity.components, KIND_ANALYSIS_REGION).is_some() {
                continue;
            }

            // Embedded image layer
            if let (Some(geom), Some(assets)) = (
                decode_component::<GeometryComponent>(&entity.components, KIND_GEOMETRY),
                decode_component::<AssetsComponent>(&entity.components, KIND_ASSETS),
            ) {
                let pts = geometry_points(&geom);
                if let (Some(frame), Some(asset)) = (
                    crate::koharu_bubble::geometry_frame(&pts, None),
                    assets.values.get(source_role),
                ) {
                    let p = blob_path(root, asset.blob);
                    if p.is_file() {
                        raster_layers.push(KoharuRasterLayerDto {
                            id: entity_id.to_string(),
                            kind: "embedded".to_owned(),
                            name: None,
                            blob_path: p.to_string_lossy().into_owned(),
                            visible,
                            opacity,
                            bounds: layout_box_to_rect(frame.bounds),
                        });
                    }
                }
            }
        }
    }

    visit(
        stored_page.id,
        true,
        1.0,
        page_meta.width,
        page_meta.height,
        root,
        &source_role,
        &entity_map,
        &children_map,
        &relations_from,
        &balloon_flows,
        &mut raster_layers,
        &mut text_layers,
    );

    Ok(KoharuPageSceneDto {
        project_path: root.to_string_lossy().into_owned(),
        project_revision: storage.revision.0,
        page_id: stored_page.id.to_string(),
        page_index,
        label: page_meta.label,
        width: page_meta.width,
        height: page_meta.height,
        source_blob_path,
        raster_layers,
        text_layers,
    })
}

// ============================================================================
// Fast Native Raster Compositing (Source + Cleanup/Inpaint + Paint layers)
// ============================================================================

/// Composites the base page source image and all visible raster overlay layers
/// (cleanup/inpainting, paint, embedded) into a single encoded PNG.
/// When `include_overlays` is false, returns the raw source blob bytes directly (zero re-encode).
pub fn composite_page_raster(
    root: &Path,
    page_index: usize,
    include_overlays: bool,
) -> Result<Vec<u8>> {
    if crate::koharu_sqlite::is_khr_file(root) {
        return crate::koharu_sqlite::composite_khr_page_raster(root, page_index, include_overlays);
    }
    composite_legacy_page_raster(root, page_index, include_overlays)
}

fn composite_legacy_page_raster(
    root: &Path,
    page_index: usize,
    include_overlays: bool,
) -> Result<Vec<u8>> {
    let scene = get_page_scene(root, page_index)?;
    let source_path = scene
        .source_blob_path
        .as_deref()
        .ok_or_else(|| anyhow!("page {page_index} has no source image blob"))?;
    let source_bytes = fs::read(source_path)
        .with_context(|| format!("failed to read source blob {source_path}"))?;

    let active_overlays: Vec<&KoharuRasterLayerDto> = if include_overlays {
        scene
            .raster_layers
            .iter()
            .filter(|l| l.visible && l.opacity > 0.0)
            .collect()
    } else {
        Vec::new()
    };

    if active_overlays.is_empty() {
        return Ok(source_bytes);
    }

    let mut base = image::load_from_memory(&source_bytes)
        .context("failed to decode page source image")?
        .into_rgba8();
    let (base_w, base_h) = base.dimensions();

    for layer in active_overlays {
        let Ok(overlay_bytes) = fs::read(&layer.blob_path) else {
            continue;
        };
        let Ok(overlay_dyn) = image::load_from_memory(&overlay_bytes) else {
            continue;
        };
        let target_w = layer.bounds.width.round().max(1.0) as u32;
        let target_h = layer.bounds.height.round().max(1.0) as u32;
        let overlay = if overlay_dyn.width() != target_w || overlay_dyn.height() != target_h {
            overlay_dyn
                .resize_exact(target_w, target_h, image::imageops::FilterType::Triangle)
                .into_rgba8()
        } else {
            overlay_dyn.into_rgba8()
        };

        let ox = layer.bounds.x.round() as i64;
        let oy = layer.bounds.y.round() as i64;
        let layer_opacity = layer.opacity.clamp(0.0, 1.0);
        let (ow, oh) = overlay.dimensions();

        for y in 0..oh {
            let dy = oy + i64::from(y);
            if dy < 0 || dy >= i64::from(base_h) {
                continue;
            }
            for x in 0..ow {
                let dx = ox + i64::from(x);
                if dx < 0 || dx >= i64::from(base_w) {
                    continue;
                }
                let src = overlay.get_pixel(x, y).0;
                let sa = (f32::from(src[3]) / 255.0) * layer_opacity;
                if sa <= 0.0 {
                    continue;
                }
                let dst = base.get_pixel_mut(dx as u32, dy as u32);
                if sa >= 0.999 {
                    dst.0 = [src[0], src[1], src[2], 255];
                } else {
                    let da = f32::from(dst.0[3]) / 255.0;
                    let out_a = sa + da * (1.0 - sa);
                    if out_a > 0.0 {
                        let inv_out = 1.0 / out_a;
                        for c in 0..3 {
                            let sc = f32::from(src[c]);
                            let dc = f32::from(dst.0[c]);
                            dst.0[c] = ((sc * sa + dc * da * (1.0 - sa)) * inv_out)
                                .round()
                                .clamp(0.0, 255.0) as u8;
                        }
                        dst.0[3] = (out_a * 255.0).round().clamp(0.0, 255.0) as u8;
                    }
                }
            }
        }
    }

    let mut png_bytes = Vec::new();
    let encoder = PngEncoder::new_with_quality(
        &mut png_bytes,
        CompressionType::Fast,
        FilterType::Sub,
    );
    encoder
        .write_image(base.as_raw(), base_w, base_h, ExtendedColorType::Rgba8)
        .context("failed to encode composited PNG")?;
    Ok(png_bytes)
}

// ============================================================================
// Creating & Appending `.khrproj` Projects (100% v0.83.5 Spec-Compliant)
// ============================================================================

fn detect_image_info(bytes: &[u8], path_hint: &Path) -> Result<(u32, u32, &'static str)> {
    let reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .context("failed to detect image format")?;
    let format = reader
        .format()
        .or_else(|| ImageFormat::from_path(path_hint).ok())
        .ok_or_else(|| anyhow!("unsupported image format for {}", path_hint.display()))?;
    let mime = match format {
        ImageFormat::Png => "image/png",
        ImageFormat::Jpeg => "image/jpeg",
        ImageFormat::WebP => "image/webp",
        _ => bail!("unsupported Koharu image format {format:?} (only PNG, JPEG, WebP are supported)"),
    };
    let (width, height) = reader
        .into_dimensions()
        .with_context(|| format!("failed to read image dimensions for {}", path_hint.display()))?;
    if width == 0 || height == 0 {
        bail!("image has zero dimensions: {}", path_hint.display());
    }
    Ok((width, height, mime))
}

fn collect_all_blob_refs(scene: &StoredSceneState) -> Vec<BlobId> {
    let mut set = BTreeSet::new();
    for entry in &scene.project_components {
        set.extend(entry.value.blob_refs.iter().copied());
    }
    for page in &scene.pages {
        for entity in &page.entities {
            for entry in &entity.components {
                set.extend(entry.value.blob_refs.iter().copied());
            }
        }
    }
    for rel in &scene.relations {
        for entry in &rel.components {
            set.extend(entry.value.blob_refs.iter().copied());
        }
    }
    set.into_iter().collect()
}

fn existing_source_blobs(scene: &StoredSceneState) -> BTreeSet<BlobId> {
    let mut set = BTreeSet::new();
    let source_role = AssetRole("source".to_owned());
    for page in &scene.pages {
        if let Some(root_entity) = page.entities.iter().find(|e| e.id == page.id) {
            if let Some(assets) = decode_component::<AssetsComponent>(&root_entity.components, KIND_ASSETS) {
                if let Some(asset) = assets.values.get(&source_role) {
                    set.insert(asset.blob);
                }
            }
        }
    }
    set
}

fn build_new_page_entry(
    label: String,
    width: u32,
    height: u32,
    mime: &str,
    blob_id: BlobId,
) -> Result<StoredPage> {
    let page_id = EntityId::new();
    let mut assets_map = BTreeMap::new();
    assets_map.insert(
        AssetRole("source".to_owned()),
        Asset {
            origin: Origin::User,
            blob: blob_id,
            media_type: mime.to_owned(),
            metadata: AssetMetadata {
                width: Some(width),
                height: Some(height),
                attributes: BTreeMap::new(),
            },
        },
    );
    let assets_comp = AssetsComponent { values: assets_map };
    let page_comp = PageComponent {
        label,
        width: f64::from(width),
        height: f64::from(height),
    };
    let origin_comp = EntityOriginComponent {
        origin: Origin::User,
    };

    let mut components = vec![
        encode_component_entry(KIND_ASSETS, &assets_comp, Vec::new(), vec![blob_id])?,
        encode_component_entry(KIND_ENTITY_ORIGIN, &origin_comp, Vec::new(), Vec::new())?,
        encode_component_entry(KIND_PAGE, &page_comp, Vec::new(), Vec::new())?,
    ];
    components.sort_by(|a, b| a.key.cmp(&b.key));

    Ok(StoredPage {
        id: page_id,
        epoch: 1,
        entities: vec![StoredEntity {
            id: page_id,
            parent: None,
            components,
        }],
    })
}

pub fn create_or_append_project(req: &KoharuWriteRequest) -> Result<KoharuWriteResult> {
    let is_legacy = Path::new(&req.project_path)
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("khrproj"));
    if !is_legacy {
        return crate::koharu_sqlite::create_or_append_khr_project(req);
    }
    create_or_append_legacy_project(req)
}

fn create_or_append_legacy_project(req: &KoharuWriteRequest) -> Result<KoharuWriteResult> {
    if req.pages.is_empty() {
        bail!("no pages provided to write to Koharu project");
    }

    let root = PathBuf::from(&req.project_path);
    let exists = root.join(Slot::A.filename()).exists() || root.join(Slot::B.filename()).exists();

    if exists && !req.append_if_exists {
        bail!("project already exists at {}", root.display());
    }

    fs::create_dir_all(root.join("blobs"))
        .with_context(|| format!("failed to create project directory {}", root.display()))?;
    let _lock = acquire_project_lock(&root)?;

    let (created, target_slot, document_id, next_revision, mut scene_state) = if exists {
        let (current_slot, storage, scene, _) = load_latest_state(&root)?;
        (
            false,
            current_slot.other(),
            storage.document,
            Revision(storage.revision.0.checked_add(1).ok_or_else(|| anyhow!("revision overflow"))?),
            scene,
        )
    } else {
        let doc_id = DocumentId(Uuid::now_v7());
        let project_entry = encode_component_entry(
            KIND_PROJECT,
            &ProjectComponent::default(),
            Vec::new(),
            Vec::new(),
        )?;
        let scene = StoredSceneState {
            page_order_epoch: 0,
            project_components: vec![project_entry],
            pages: Vec::new(),
            relations: Vec::new(),
        };
        (true, Slot::A, doc_id, Revision(1), scene)
    };

    let mut seen_blobs = if req.skip_duplicates {
        existing_source_blobs(&scene_state)
    } else {
        BTreeSet::new()
    };

    let mut added_pages = 0usize;
    let mut skipped_duplicates = 0usize;

    for page_spec in &req.pages {
        let file_path = Path::new(&page_spec.file_path);
        let raw_bytes = fs::read(file_path)
            .with_context(|| format!("failed to read page image {}", file_path.display()))?;

        // Validate format/dimensions (convert non-PNG/JPEG/WebP or invalid images gracefully if possible)
        let (final_bytes, width, height, mime) = match detect_image_info(&raw_bytes, file_path) {
            Ok((w, h, m)) => (raw_bytes, w, h, m),
            Err(_) => {
                // Fallback: decode with image crate and re-encode as PNG
                let img = image::load_from_memory(&raw_bytes)
                    .with_context(|| format!("failed to decode image {}", file_path.display()))?;
                let (w, h) = img.dimensions();
                let rgba = img.into_rgba8();
                let mut png = Vec::new();
                PngEncoder::new_with_quality(&mut png, CompressionType::Default, FilterType::Adaptive)
                    .write_image(rgba.as_raw(), w, h, ExtendedColorType::Rgba8)?;
                (png, w, h, "image/png")
            }
        };

        let blob_id = BlobId::for_bytes(&final_bytes);
        if req.skip_duplicates && !seen_blobs.insert(blob_id) {
            skipped_duplicates += 1;
            continue;
        }

        // Publish blob immutably if not already present
        let dest_blob = blob_path(&root, blob_id);
        if !dest_blob.exists() {
            atomic_write(&dest_blob, &final_bytes)?;
        }

        let label = if page_spec.label.trim().is_empty() {
            file_path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("page.png")
                .to_owned()
        } else {
            page_spec.label.clone()
        };

        let stored_page = build_new_page_entry(label, width, height, mime, blob_id)?;
        scene_state.pages.push(stored_page);
        added_pages += 1;
    }

    if added_pages == 0 && !created {
        return Ok(KoharuWriteResult {
            project_path: root.to_string_lossy().into_owned(),
            document_id: document_id.0.to_string(),
            revision: next_revision.0.saturating_sub(1),
            created: false,
            added_pages: 0,
            skipped_duplicates,
            total_pages: scene_state.pages.len(),
        });
    }

    scene_state.page_order_epoch = scene_state.page_order_epoch.saturating_add(1);
    let payload = revision::to_vec(&scene_state).context("failed to encode StoredSceneState")?;
    let all_blobs = collect_all_blob_refs(&scene_state);

    let storage_state = StoredStorageState {
        document: document_id,
        revision: next_revision,
        blobs: all_blobs,
        payload,
    };
    let encoded = encode_storage_state(&storage_state)?;
    atomic_write(&root.join(target_slot.filename()), &encoded)?;

    Ok(KoharuWriteResult {
        project_path: root.to_string_lossy().into_owned(),
        document_id: document_id.0.to_string(),
        revision: next_revision.0,
        created,
        added_pages,
        skipped_duplicates,
        total_pages: scene_state.pages.len(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_test_png(r: u8, g: u8, b: u8, w: u32, h: u32) -> Vec<u8> {
        let img = image::RgbaImage::from_pixel(w, h, image::Rgba([r, g, b, 255]));
        let mut bytes = Vec::new();
        PngEncoder::new(&mut bytes)
            .write_image(img.as_raw(), w, h, ExtendedColorType::Rgba8)
            .unwrap();
        bytes
    }

    #[test]
    fn round_trip_create_inspect_append_and_composite() {
        let tmp = std::env::temp_dir().join(format!("koharu_test_{}", Uuid::now_v7()));
        fs::create_dir_all(&tmp).unwrap();
        let img1 = tmp.join("001.png");
        let img2 = tmp.join("002.png");
        fs::write(&img1, make_test_png(255, 0, 0, 120, 180)).unwrap();
        fs::write(&img2, make_test_png(0, 255, 0, 140, 200)).unwrap();

        let proj = tmp.join("Test Manga.khr");
        let res = create_or_append_project(&KoharuWriteRequest {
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

        let summary = inspect_project(&proj).unwrap();
        assert_eq!(summary.name, "Test Manga");
        assert_eq!(summary.page_count, 1);
        assert_eq!(summary.pages[0].width, 120.0);
        assert_eq!(summary.pages[0].height, 180.0);
        assert!(!summary.is_open_in_koharu);

        // Append with one duplicate and one new page
        let res2 = create_or_append_project(&KoharuWriteRequest {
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

        let scene = get_page_scene(&proj, 1).unwrap();
        assert_eq!(scene.width, 140.0);

        let composited = composite_page_raster(&proj, 1, true).unwrap();
        assert!(!composited.is_empty());

        // Verify fast lock probe sees the `.khr` project cleanly.
        let unlocked = probe_project_locks(&tmp).unwrap();
        assert_eq!(unlocked.len(), 1);
        assert!(!unlocked[0].is_open_in_koharu);
        assert!(unlocked[0].state_modified_ms > 0);

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn inspect_real_koharu_projects_if_present() {
        let dir = PathBuf::from(
            "/Users/me/Library/Application Support/Koharu.Better/projects",
        );
        if !dir.is_dir() {
            return;
        }
        let projects = scan_projects(&dir).unwrap();
        if projects.is_empty() {
            return;
        }
        let mut saw_translated = false;
        for proj in &projects {
            if proj.translated_text_blocks > 0 {
                saw_translated = true;
                if let Some(tr_page) = proj.pages.iter().find(|p| p.has_translation) {
                    let scene = get_page_scene(Path::new(&proj.path), tr_page.index).unwrap();
                    assert!(
                        !scene.text_layers.is_empty(),
                        "expected text layers on translated page of {}",
                        proj.name
                    );
                    let png =
                        composite_page_raster(Path::new(&proj.path), tr_page.index, true).unwrap();
                    assert!(!png.is_empty());
                    break;
                }
            }
        }
        assert!(
            saw_translated,
            "expected at least one translated .khr project in {}",
            dir.display()
        );
    }

    #[test]
    fn resolve_writing_mode_respects_origin_and_script() {
        let tall = KoharuRect {
            x: 0.0,
            y: 0.0,
            width: 100.0,
            height: 240.0,
        };
        let generated_vertical = TypographyComponent {
            origin: Origin::Generated(Generation {
                producer: ProducerId("ocr".to_owned()),
                model: None,
                confidence: None,
            }),
            preferred_font: None,
            font_weight: None,
            font_style: None,
            size: None,
            auto_fit: true,
            color: None,
            stroke_color: None,
            stroke_width: None,
            alignment: None,
            writing_mode: Some(WritingMode::Vertical),
            extensions: BTreeMap::new(),
        };
        let user_vertical = TypographyComponent {
            origin: Origin::User,
            ..generated_vertical.clone()
        };

        // Generated vertical typography from Japanese OCR must NOT force English into vertical.
        assert_eq!(
            resolve_writing_mode("Maybe...", &tall, Some(&generated_vertical), None),
            "horizontal"
        );
        // Explicit user override is respected even for English.
        assert_eq!(
            resolve_writing_mode("Maybe...", &tall, Some(&user_vertical), None),
            "vertical"
        );
        // Japanese / Chinese stays vertical.
        assert_eq!(
            resolve_writing_mode("他頭飼いをしてたんじゃないの？", &tall, Some(&generated_vertical), None),
            "vertical"
        );
        // Korean stays horizontal unless user explicitly overrides.
        assert_eq!(
            resolve_writing_mode("한국어 번역", &tall, Some(&generated_vertical), None),
            "horizontal"
        );
    }

    #[test]
    fn houses_project_decomposes_joined_balloons_and_uses_horizontal_english() {
        let proj = PathBuf::from("/Users/me/Documents/Koharu/houses u should'nt photograph.khrproj");
        if !proj.is_dir() {
            return;
        }
        let scene = get_page_scene(&proj, 0).unwrap();
        assert_eq!(scene.text_layers.len(), 13);
        for layer in &scene.text_layers {
            assert_eq!(
                layer.writing_mode, "horizontal",
                "layer {:?} should be horizontal",
                layer.translation
            );
            assert!(
                layer.is_bubble,
                "layer {:?} should be a balloon flow",
                layer.translation
            );
            assert!(
                layer
                    .balloon_contour
                    .as_ref()
                    .is_some_and(|c| c.len() >= 3),
                "layer {:?} missing balloon contour",
                layer.translation
            );
        }

        // Center 3-lobe joined balloon layers (0, 1, 2) must have distinct bounds.
        let b0 = &scene.text_layers[0].bounds;
        let b1 = &scene.text_layers[1].bounds;
        let b2 = &scene.text_layers[2].bounds;
        assert!(
            (b0.x - b1.x).abs() > 10.0 || (b0.y - b1.y).abs() > 10.0,
            "lobes 0 and 1 should be separated: {b0:?} vs {b1:?}"
        );
        assert!(
            (b1.x - b2.x).abs() > 10.0 || (b1.y - b2.y).abs() > 10.0,
            "lobes 1 and 2 should be separated: {b1:?} vs {b2:?}"
        );

        // Right 2-lobe joined balloon layers (3, 4) must have distinct bounds.
        let b3 = &scene.text_layers[3].bounds;
        let b4 = &scene.text_layers[4].bounds;
        assert!(
            (b3.x - b4.x).abs() > 10.0 || (b3.y - b4.y).abs() > 10.0,
            "lobes 3 and 4 should be separated: {b3:?} vs {b4:?}"
        );
    }
}
