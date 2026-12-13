// SPDX-License-Identifier: AGPL-3.0-or-later

//! Builds sentry-native (`third_party/sentry-native`) with CMake, declares its
//! functions from its own header, and compiles the C that Rust can't be
//! (`src/shim.c`).

use std::env;
use std::path::PathBuf;

/// What sentry-native's `CMakeLists.txt` links on Windows
/// (`_SENTRY_PLATFORM_LIBS`), and advapi32, which it reads the registry with.
const SENTRY_NEEDS: [&str; 6] = ["dbghelp", "shlwapi", "version", "winhttp", "synchronization", "advapi32"];

/// The functions of sentry-native that `lib.rs` calls. Their types come with
/// them.
const FUNCTIONS: &str = "sentry_(\
    options_(new|set_(dsn_n|release_n|environment_n|database_pathw_n|traces_sample_rate|auto_session_tracking\
    |shutdown_timeout|before_send|debug|logger|logger_level|logger_enabled_when_crashed|transport))\
    |init|close|set_user|start_session|handle_exception|add_breadcrumb|capture_event\
    |set_tag_n|remove_tag_n|set_context_n\
    |transaction_(context_new_n|start|set_data_n|set_status|finish)\
    |transport_(new|free|set_state|set_free_func)\
    |envelope_(serialize|free)|free\
    |event_add_exception\
    |value_(new_(null|int64|uint64|double|bool|string_n|list|object|event|message_event_n|breadcrumb_n|exception_n)\
    |set_by_key_n|get_by_key_n|get_by_index|get_length|append|incref|is_null|as_string|set_stacktrace)\
    )";

/// The one configuration sentry-native is built in, whatever Cargo's
/// profile: optimized, with its debug information, and the C runtime's
/// release libraries, which are all that Rust links, debug build or not.
const CONFIGURATION: &str = "RelWithDebInfo";

/// CMake's own flags for that configuration with MSVC
/// (`CMAKE_<LANG>_FLAGS_RELWITHDEBINFO_INIT` in its
/// `Modules/Platform/Windows-MSVC.cmake`, 4.5, without `/Zi`, which
/// CMP0141's `CMAKE_MSVC_DEBUG_INFORMATION_FORMAT` takes the place of). Under
/// a Visual Studio generator, the cmake crate otherwise puts the cc crate's
/// flags in their place (`set_compiler` in its `lib.rs`, 0.1.58), which
/// leaves out the optimization and `NDEBUG`.
const CONFIGURATION_FLAGS: &str = "/O2 /Ob1 /DNDEBUG";

fn main() {
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let out = PathBuf::from(env::var("OUT_DIR").expect("OUT_DIR"));
    let source = manifest.join("../../third_party/sentry-native");
    let header = source.join("include/sentry.h");

    // The crate is Windows' alone, and empty elsewhere (`lib.rs`).
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    // The whole of the submodule, so that moving it builds sentry-native
    // again.
    println!("cargo::rerun-if-changed={}", source.display());
    println!("cargo::rerun-if-changed=src/shim.c");
    println!("cargo::rerun-if-changed=tests/crash.c");
    assert!(
        source.join("CMakeLists.txt").exists(),
        "third_party/sentry-native is missing: run git submodule update --init"
    );

    bindgen::Builder::default()
        .header(header.to_str().expect("a UTF-8 path"))
        // As it's built below: a static library.
        .clang_arg("-DSENTRY_BUILD_STATIC")
        .allowlist_function(FUNCTIONS)
        // Windows' own, of which the diagnostics read only the exception's
        // code: the rest is Windows' to lay out.
        .opaque_type("_CONTEXT")
        // An enum's values as constants, under the names the header gives
        // them.
        .default_enum_style(bindgen::EnumVariation::Consts)
        .prepend_enum_name(false)
        .layout_tests(false)
        .generate()
        .expect("sentry.h's declarations")
        .write_to_file(out.join("sentry.rs"))
        .expect("writing sentry.rs");

    // The tests' C goes in the same library, as an object of its own, which a
    // linker takes only where something calls it: the tests.
    cc::Build::new().file("src/shim.c").file("tests/crash.c").compile("srtrelay-sync-frontend-diagnostics-shim");

    // sentry-native's C runtime is Rust's: linked in where the target has
    // crt-static, as the custom actions' DLL is built (its Cargo.toml), and
    // the runtime's DLL otherwise. The cc crate, whose flags the cmake crate
    // passes on, goes by crt-static too.
    let crt_static = env::var("CARGO_CFG_TARGET_FEATURE")
        .is_ok_and(|features| features.split(',').any(|feature| feature == "crt-static"));

    // As ChronoTV builds it (its CMakeLists.txt, `_chronotv_sentry_native`),
    // but for the processor, which is left at the compiler's default, so that
    // the custom actions run on a PC without AVX2 to say it has none. Only
    // its in-process crash backend and Windows' WinHTTP, so none of its
    // submodules, and never its screenshots. Its debug information goes in its
    // objects (`/Z7`), and from them into the PDB of whatever links it.
    // Nothing of it may set the stack guarantee of the thread that starts it,
    // which isn't ours: Windows Installer's, for a custom action. Only its
    // `sentry` target is built, which the cmake crate then doesn't install.
    let built = cmake::Config::new(&source)
        .profile(CONFIGURATION)
        .static_crt(crt_static)
        // MSBuild's file tracking, which only an incremental build uses, off
        // (an environment variable is a property to MSBuild): its tracker
        // can't write a log whose path is longer than MAX_PATH, as the ones
        // of CMake's compiler checks were under the release build's
        // `--target` folder in GitHub's checkout (error FTK1011).
        .env("TrackFileAccess", "false")
        .define("CMAKE_C_FLAGS_RELWITHDEBINFO", CONFIGURATION_FLAGS)
        .define("CMAKE_CXX_FLAGS_RELWITHDEBINFO", CONFIGURATION_FLAGS)
        .define("CMAKE_POLICY_DEFAULT_CMP0141", "NEW")
        .define("CMAKE_MSVC_DEBUG_INFORMATION_FORMAT", "Embedded")
        .define("SENTRY_BACKEND", "inproc")
        .define("SENTRY_TRANSPORT", "winhttp")
        .define("SENTRY_SCREENSHOT", "none")
        .define("SENTRY_BUILD_SHARED_LIBS", "OFF")
        .define("SENTRY_BUILD_RUNTIMESTATIC", if crt_static { "ON" } else { "OFF" })
        .define("SENTRY_THREAD_STACK_GUARANTEE_AUTO_INIT", "OFF")
        .define("SENTRY_BUILD_TESTS", "OFF")
        .define("SENTRY_BUILD_EXAMPLES", "OFF")
        .define("SENTRY_BUILD_BENCHMARKS", "OFF")
        .define("SENTRY_ENABLE_INSTALL", "OFF")
        .build_target("sentry")
        .build();

    // In the configuration's folder under a Visual Studio generator, and in
    // the build's own under any other.
    let build = built.join("build");
    let dir = [build.join(CONFIGURATION), build]
        .into_iter()
        .find(|dir| dir.join("sentry.lib").exists())
        .expect("CMake built no sentry.lib");
    println!("cargo::rustc-link-search=native={}", dir.display());
    println!("cargo::rustc-link-lib=static=sentry");
    for lib in SENTRY_NEEDS {
        println!("cargo::rustc-link-lib={lib}");
    }
}
