//! C-ABI FFI surface for Better Koharu `.khr` project integration.
//!
//! Exposed directly from `rust_lib_mangayomi` so Dart can call these via `dart:ffi`
//! without needing `flutter_rust_bridge_codegen` regeneration.

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::catch_unwind;
use std::path::Path;

use serde::Serialize;

use crate::koharu::{self, KoharuWriteRequest};

#[derive(Serialize)]
struct FfiEnvelope<T: Serialize> {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

fn to_c_json<T: Serialize>(result: anyhow::Result<T>) -> *mut c_char {
    let envelope = match result {
        Ok(data) => FfiEnvelope {
            ok: true,
            data: Some(data),
            error: None,
        },
        Err(err) => FfiEnvelope {
            ok: false,
            data: None,
            error: Some(format!("{err:#}")),
        },
    };
    let json = serde_json::to_string(&envelope)
        .unwrap_or_else(|e| format!("{{\"ok\":false,\"error\":\"serialization failed: {e}\"}}"));
    CString::new(json)
        .unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"NUL byte in output\"}").unwrap())
        .into_raw()
}

fn parse_c_str(ptr: *const c_char) -> anyhow::Result<String> {
    if ptr.is_null() {
        anyhow::bail!("null string pointer");
    }
    let s = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map_err(|e| anyhow::anyhow!("invalid UTF-8: {e}"))?;
    Ok(s.to_owned())
}

#[repr(C)]
pub struct KoharuBytesBuf {
    pub ptr: *mut u8,
    pub len: usize,
    pub cap: usize,
    pub error: *mut c_char,
}

impl KoharuBytesBuf {
    fn from_vec(mut vec: Vec<u8>) -> Self {
        let ptr = vec.as_mut_ptr();
        let len = vec.len();
        let cap = vec.capacity();
        std::mem::forget(vec);
        Self {
            ptr,
            len,
            cap,
            error: std::ptr::null_mut(),
        }
    }

    fn from_error(msg: String) -> Self {
        let cstr = CString::new(msg).unwrap_or_else(|_| CString::new("unknown error").unwrap());
        Self {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
            error: cstr.into_raw(),
        }
    }
}

/// Ultra-fast lock & mtime probe for every `.khr` project in `dir_path`.
#[no_mangle]
pub extern "C" fn koharu_probe_locks(dir_path: *const c_char) -> *mut c_char {
    match catch_unwind(|| {
        let dir = parse_c_str(dir_path)?;
        koharu::probe_project_locks(Path::new(&dir))
    }) {
        Ok(res) => to_c_json(res),
        Err(_) => to_c_json::<()>(Err(anyhow::anyhow!("panic in koharu_probe_locks"))),
    }
}

/// Scans a Koharu projects directory (e.g. `~/Library/Application Support/Koharu.Better/projects`) and returns JSON array of summaries.
#[no_mangle]
pub extern "C" fn koharu_scan_projects(dir_path: *const c_char) -> *mut c_char {
    match catch_unwind(|| {
        let dir = parse_c_str(dir_path)?;
        koharu::scan_projects(Path::new(&dir))
    }) {
        Ok(res) => to_c_json(res),
        Err(_) => to_c_json::<()>(Err(anyhow::anyhow!("panic in koharu_scan_projects"))),
    }
}

/// Inspects a single `.khr` project file (or legacy `.khrproj` directory) and returns its JSON summary.
#[no_mangle]
pub extern "C" fn koharu_inspect_project(project_path: *const c_char) -> *mut c_char {
    match catch_unwind(|| {
        let path = parse_c_str(project_path)?;
        koharu::inspect_project(Path::new(&path))
    }) {
        Ok(res) => to_c_json(res),
        Err(_) => to_c_json::<()>(Err(anyhow::anyhow!("panic in koharu_inspect_project"))),
    }
}

/// Extracts the full render/text scene of page `page_index` in a `.khr` project.
#[no_mangle]
pub extern "C" fn koharu_get_page_scene(
    project_path: *const c_char,
    page_index: usize,
) -> *mut c_char {
    match catch_unwind(|| {
        let path = parse_c_str(project_path)?;
        koharu::get_page_scene(Path::new(&path), page_index)
    }) {
        Ok(res) => to_c_json(res),
        Err(_) => to_c_json::<()>(Err(anyhow::anyhow!("panic in koharu_get_page_scene"))),
    }
}

/// Composites a page's source + visible raster overlays (cleanup/inpaint/paint) into PNG bytes.
/// When `include_overlays == 0`, returns the raw original source image bytes directly.
#[no_mangle]
pub extern "C" fn koharu_composite_page_raster(
    project_path: *const c_char,
    page_index: usize,
    include_overlays: u8,
) -> KoharuBytesBuf {
    match catch_unwind(|| {
        let path = parse_c_str(project_path)?;
        koharu::composite_page_raster(Path::new(&path), page_index, include_overlays != 0)
    }) {
        Ok(Ok(bytes)) => KoharuBytesBuf::from_vec(bytes),
        Ok(Err(err)) => KoharuBytesBuf::from_error(format!("{err:#}")),
        Err(_) => KoharuBytesBuf::from_error("panic in koharu_composite_page_raster".to_owned()),
    }
}

/// Creates a new `.khr` project or appends pages to an existing unlocked `.khr` project.
/// Input is JSON serialized `KoharuWriteRequest`.
#[no_mangle]
pub extern "C" fn koharu_create_or_append_project(request_json: *const c_char) -> *mut c_char {
    match catch_unwind(|| {
        let raw = parse_c_str(request_json)?;
        let req: KoharuWriteRequest = serde_json::from_str(&raw)?;
        koharu::create_or_append_project(&req)
    }) {
        Ok(res) => to_c_json(res),
        Err(_) => to_c_json::<()>(Err(anyhow::anyhow!(
            "panic in koharu_create_or_append_project"
        ))),
    }
}

/// Frees a C string returned by `koharu_*` functions.
#[no_mangle]
pub extern "C" fn koharu_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

/// Frees a byte buffer returned by `koharu_composite_page_raster`.
#[no_mangle]
pub extern "C" fn koharu_free_bytes(buf: KoharuBytesBuf) {
    if !buf.ptr.is_null() && buf.cap > 0 {
        unsafe {
            let _ = Vec::from_raw_parts(buf.ptr, buf.len, buf.cap);
        }
    }
    if !buf.error.is_null() {
        unsafe {
            let _ = CString::from_raw(buf.error);
        }
    }
}
