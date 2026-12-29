fn main() {
    let here = std::env::var("CARGO_MANIFEST_DIR").unwrap();
    println!("cargo:rerun-if-changed=bridge.manifest");
    println!("cargo:rustc-link-arg-bins=/MANIFEST:EMBED");
    println!("cargo:rustc-link-arg-bins=/MANIFESTINPUT:{here}\\bridge.manifest");
    println!("cargo:rustc-link-arg-bins=/MANIFESTUAC:NO");
    // libraries only from the folder of Windows
    println!("cargo:rustc-link-arg-bins=/DEPENDENTLOADFLAG:0x800");
}
