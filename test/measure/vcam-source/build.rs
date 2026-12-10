//! The DLL's link, for where it runs: inside Windows' camera service, which
//! loads only what Windows has. Visual C++'s runtime is linked in, and the
//! Universal CRT is Windows', as win-vcam-source's crate documentation
//! says, and gives these arguments for: Cargo passes link arguments only to
//! the package whose build script gives them.

fn main() {
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() != Ok("msvc") {
        return;
    }
    for arg in [
        "/NODEFAULTLIB:msvcrt.lib",
        "/NODEFAULTLIB:vcruntime.lib",
        // libcmt's own default: the Universal CRT linked in.
        "/NODEFAULTLIB:libucrt.lib",
        "libcmt.lib",
        "libvcruntime.lib",
        "ucrt.lib",
        // That `DllGetClassObject` and the rest should be `PRIVATE` (left
        // out of the import library): nothing links against it.
        "/IGNORE:4104",
    ] {
        println!("cargo:rustc-cdylib-link-arg={arg}");
    }
}
