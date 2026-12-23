fn main() {
    println!("cargo:rerun-if-changed=src/enc/linux/t2_sidecar_native.c");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux")
        && std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("x86_64")
    {
        cc::Build::new()
            .file("src/enc/linux/t2_sidecar_native.c")
            .flag_if_supported("-std=c11")
            .warnings(true)
            .compile("pf_t2_sidecar_native");
    }
}
