// Puts the DLLs a program loads where Windows finds them, as Koala's build
// script does for FFmpeg (`regulad/Koala`, `crates/koala/build.rs`). The
// build scripts of paced-graph (FFmpeg's DLLs) and omt-send (libomt's)
// include this file.

use std::fs;
use std::path::{Path, PathBuf};

/// Copies `dlls` into this build script's `OUT_DIR`, declared as a native
/// library search path, which Cargo puts on `PATH` for whatever it runs
/// (`cargo run`), and beside the programs in `target/<profile>`, for running
/// them directly.
fn put_where_found(dlls: &[PathBuf]) {
    let out = PathBuf::from(std::env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    copy(dlls, &out);
    println!("cargo:rustc-link-search=native={}", out.display());
    // OUT_DIR is under target/<profile>/build, whose parent holds the
    // programs.
    match out.ancestors().find(|a| a.file_name().is_some_and(|n| n == "build")).and_then(Path::parent) {
        Some(profile) => copy(dlls, profile),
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
