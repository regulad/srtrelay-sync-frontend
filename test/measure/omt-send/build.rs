//! Links libomt (`LIBOMT_DIR`, set in `.cargo/config.toml`, fetched by
//! `tools/libomt.ps1`), declares it to Rust from its own `libomt.h` with
//! bindgen, and puts the DLLs the program loads, libomt's and FFmpeg's
//! (`FFMPEG_DIR`, `tools/ffmpeg.ps1`), where Windows finds them, as Koala's
//! build script does for FFmpeg (`regulad/Koala`, `crates/koala/build.rs`):
//! - in this script's `OUT_DIR`, declared as a native library search path,
//!   which Cargo puts on `PATH` for whatever it runs (`cargo run`);
//! - beside the program in `target/<profile>`, for running it directly.

use std::path::{Path, PathBuf};
use std::{env, fs};

fn main() {
    println!("cargo:rerun-if-env-changed=LIBOMT_DIR");
    println!("cargo:rerun-if-env-changed=FFMPEG_DIR");
    let omt = PathBuf::from(env::var_os("LIBOMT_DIR").expect("LIBOMT_DIR, from .cargo/config.toml"));
    let header = omt.join("libomt.h");
    assert!(header.exists(), "no {}: run tools/libomt.ps1", header.display());
    println!("cargo:rerun-if-changed={}", header.display());
    println!("cargo:rustc-link-search=native={}", omt.display());
    println!("cargo:rustc-link-lib=dylib=libomt");

    let out = PathBuf::from(env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    bindgen::Builder::default()
        .header(header.to_string_lossy())
        .allowlist_function("omt_.*")
        .allowlist_type("OMT.*")
        .prepend_enum_name(false)
        .generate()
        .expect("bindgen reads libomt.h")
        .write_to_file(out.join("libomt.rs"))
        .expect("writing libomt.rs");

    let mut dlls = vec![omt.join("libomt.dll"), omt.join("libvmx.dll")];
    if let Some(ffmpeg) = env::var_os("FFMPEG_DIR") {
        let bin = Path::new(&ffmpeg).join("bin");
        match fs::read_dir(&bin) {
            Ok(entries) => dlls.extend(
                entries.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "dll")),
            ),
            Err(_) => println!("cargo:warning=no FFmpeg DLLs in {}: run tools/ffmpeg.ps1", bin.display()),
        }
    }
    copy(&dlls, &out);
    println!("cargo:rustc-link-search=native={}", out.display());
    // OUT_DIR is under target/<profile>/build, whose parent holds the
    // programs.
    match out.ancestors().find(|a| a.file_name().is_some_and(|n| n == "build")).and_then(Path::parent) {
        Some(profile) => copy(&dlls, profile),
        None => println!("cargo:warning=no target/<profile> above {}: the program won't find its DLLs", out.display()),
    }
}

/// Copies `dlls` into `dir`, skipping those already there at the same size.
fn copy(dlls: &[PathBuf], dir: &Path) {
    let _ = fs::create_dir_all(dir);
    for dll in dlls {
        let to = dir.join(dll.file_name().expect("a file"));
        let same = fs::metadata(&to).and_then(|t| Ok(t.len() == fs::metadata(dll)?.len())).unwrap_or(false);
        if !same && let Err(e) = fs::copy(dll, &to) {
            println!("cargo:warning=copying {} to {}: {e}", dll.display(), to.display());
        }
    }
}
