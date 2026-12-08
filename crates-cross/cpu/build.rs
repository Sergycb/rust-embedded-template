use std::path::PathBuf;

fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    // `rustc-link-search` на свой каталог здесь не печатается нарочно:
    // `memory.x` этого крейта — карта приложения, а `cpu` линкует ещё и
    // bootloader, у которого карта своя. Каталог зависимости стоит в `-L`
    // раньше своего, и `INCLUDE memory.x` взял бы чужой файл. Путь печатает
    // потребитель — `app/build.rs` и `target-tests/build.rs`.

    let manifest = PathBuf::from(
        std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR задаёт cargo"),
    );

    // `[env]` из `crates-cross/.cargo/config.toml` читают `env!` в `cpu`;
    // cargo не считает правку `config.toml` изменением входа build-скрипта,
    // поэтому переменные объявляем явно.
    for var in [
        "WATCHDOG_TIMEOUT_US",
        "STATE_ERASE_SIZE",
        "SWAP_PAGE_SIZE",
        "EXT_PAGE_SIZE",
    ] {
        println!("cargo::rerun-if-env-changed={var}");
    }
    if let Some(config) = manifest.parent().map(|dir| dir.join(".cargo/config.toml"))
        && config.exists()
    {
        println!("cargo::rerun-if-changed={}", config.display());
    }
}
