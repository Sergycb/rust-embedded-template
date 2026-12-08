fn main() {
    println!("cargo::rustc-link-arg=-Tembedded-test.x");
    println!("cargo::rerun-if-changed=build.rs");
    // Раскладка памяти — та же, что у приложения: тестовый образ заливают на
    // место `app`. Файл один (`crates-cross/cpu/memory.x`), поэтому копии,
    // которую надо держать в такт, больше нет; `rerun-if-changed` — чтобы
    // правка раскладки вызывала перелинковку.
    let manifest_dir = std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR не задан");
    let cpu = std::path::Path::new(&manifest_dir)
        .parent()
        .expect("target-tests лежит в crates-cross/target-tests")
        .join("cpu");
    println!("cargo::rustc-link-search={}", cpu.display());
    println!("cargo::rerun-if-changed={}", cpu.join("memory.x").display());
}
