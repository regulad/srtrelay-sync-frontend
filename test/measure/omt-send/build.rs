//! Links libomt (`LIBOMT_DIR`, set in `.cargo/config.toml`, fetched by
//! `tools/libomt.ps1`), declares it to Rust from its own `libomt.h` with
//! bindgen, and puts its DLLs where the program finds them
//! (`paced-graph/dlls.rs`; paced-graph's build script puts FFmpeg's).

include!("../paced-graph/dlls.rs");

fn main() {
    println!("cargo:rerun-if-env-changed=LIBOMT_DIR");
    let omt = PathBuf::from(std::env::var_os("LIBOMT_DIR").expect("LIBOMT_DIR, from .cargo/config.toml"));
    let header = omt.join("libomt.h");
    assert!(header.exists(), "no {}: run tools/libomt.ps1", header.display());
    println!("cargo:rerun-if-changed={}", header.display());
    println!("cargo:rustc-link-search=native={}", omt.display());
    println!("cargo:rustc-link-lib=dylib=libomt");

    let out = PathBuf::from(std::env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    bindgen::Builder::default()
        .header(header.to_string_lossy())
        .allowlist_function("omt_.*")
        .allowlist_type("OMT.*")
        .prepend_enum_name(false)
        .generate()
        .expect("bindgen reads libomt.h")
        .write_to_file(out.join("libomt.rs"))
        .expect("writing libomt.rs");

    put_where_found(&[omt.join("libomt.dll"), omt.join("libvmx.dll")]);
}
