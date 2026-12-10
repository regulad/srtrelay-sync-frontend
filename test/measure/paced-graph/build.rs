//! Puts FFmpeg's DLLs (`FFMPEG_DIR`, set in `.cargo/config.toml`, fetched
//! by `tools/ffmpeg.ps1`) where the senders, which load them, find them
//! (`dlls.rs`).

include!("dlls.rs");

fn main() {
    println!("cargo:rerun-if-env-changed=FFMPEG_DIR");
    let Some(ffmpeg) = std::env::var_os("FFMPEG_DIR") else {
        return println!("cargo:warning=no FFMPEG_DIR: .cargo/config.toml sets it");
    };
    let bin = Path::new(&ffmpeg).join("bin");
    match fs::read_dir(&bin) {
        Ok(entries) => put_where_found(
            &entries
                .flatten()
                .map(|e| e.path())
                .filter(|p| p.extension().is_some_and(|x| x == "dll"))
                .collect::<Vec<_>>(),
        ),
        Err(_) => println!("cargo:warning=no FFmpeg DLLs in {}: run tools/ffmpeg.ps1", bin.display()),
    }
}
