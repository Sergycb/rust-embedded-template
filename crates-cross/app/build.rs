{%- if net_services contains "mqtt" -%}
#[path = "build/mqtt.rs"]
mod mqtt;

{% endif -%}
use std::path::{Path, PathBuf};

use shadow_rs::ShadowBuilder;

fn main() {
    println!("cargo::rerun-if-changed=build.rs");
{%- if net_services contains "rest" %}
    require("rest-token.txt", "токена REST API");
{%- endif %}
{%- if ssh_host_key == "file" %}
    require("ssh-host-key.bin", "ключа хоста SSH");
{%- endif %}
{%- if net_services contains "mqtt" %}
    mqtt_config();
{%- endif %}

    let manifest = PathBuf::from(
        std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR задаёт cargo"),
    );
    // Раскладка памяти — знание чипа, поэтому файл лежит в `cpu`
    // (`crates-cross/cpu/memory.x`), а путь к нему печатает потребитель.
    // Печатать его из `cpu/build.rs` нельзя: каталог зависимости стоит в `-L`
    // раньше своего, и bootloader — он тоже линкует `cpu` — получил бы карту
    // приложения вместо собственной.
    //
    // `rerun-if-changed` — без него правка раскладки не вызывает
    // перелинковку, и `build`/`flash` продолжают работать со старой, молча.
    let cpu = manifest
        .parent()
        .expect("app лежит в crates-cross/app")
        .join("cpu");
    println!("cargo::rustc-link-search={}", cpu.display());
    println!("cargo::rerun-if-changed={}", cpu.join("memory.x").display());

    // `[env]` из `crates-cross/.cargo/config.toml` читают `env!` в `bsp` и
    // `app`; cargo не считает правку `config.toml` изменением входа
    // build-скрипта, поэтому переменные объявляем явно.
    for var in [
        "WATCHDOG_TIMEOUT_US",
        "STATE_ERASE_SIZE",
        "SWAP_PAGE_SIZE",
        "EXT_PAGE_SIZE",
        "HTTP_CONNECTIONS",
    ] {
        println!("cargo::rerun-if-env-changed={var}");
    }
    if let Some(config) = manifest.parent().map(|dir| dir.join(".cargo/config.toml"))
        && config.exists()
    {
        println!("cargo::rerun-if-changed={}", config.display());
    }

    // Смена коммита должна пересобирать build-info (`shadow-rs` подставляет
    // SHORT_COMMIT в баннер старта). Смотрим не только на `.git/HEAD`:
    // коммит меняет `refs/heads/*`, а в worktree `.git` — файл со ссылкой
    // на настоящий git-каталог.
    if let Some(root) = manifest.parent().and_then(Path::parent) {
        watch_git(root);
    }

    ShadowBuilder::builder()
        .build()
        .expect("shadow-rs не собрал сведения о сборке");
}

/// Следит за git-ref, который меняется при коммите, и за `packed-refs`.
///
/// `.git` в worktree — файл `gitdir: <путь>`, а не каталог: без разрешения
/// ссылки `HEAD` не находится и `shadow-rs` не перезапускается.
fn watch_git(root: &Path) {
    let dot_git = root.join(".git");
    let git_dir = if dot_git.is_file() {
        let Ok(text) = std::fs::read_to_string(&dot_git) else {
            return;
        };
        let Some(path) = text.strip_prefix("gitdir:") else {
            return;
        };
        let path = path.trim();
        let path = Path::new(path);
        if path.is_absolute() {
            path.to_path_buf()
        } else {
            root.join(path)
        }
    } else {
        dot_git
    };

    let head = git_dir.join("HEAD");
    let Ok(text) = std::fs::read_to_string(&head) else {
        return;
    };
    println!("cargo::rerun-if-changed={}", head.display());

    let Some(reference) = text.strip_prefix("ref: ") else {
        return;
    };
    let reference = git_dir.join(reference.trim());
    if reference.exists() {
        println!("cargo::rerun-if-changed={}", reference.display());
    }
    let packed = git_dir.join("packed-refs");
    if packed.exists() {
        println!("cargo::rerun-if-changed={}", packed.display());
    }
}
{%- if net_services contains "rest" or ssh_host_key == "file" or net_services contains "mqtt" %}

/// Секрет службы из корня проекта, который `src/net.rs` вшивает
/// `include_str!`/`include_bytes!`. Без файла компилятор сказал бы только
/// «couldn't read»; файл создаёт `cargo xtask` (`build`, `lint cross`,
/// прошивка), а голый `cargo build`/`cargo run` в свежем проекте — нет.
fn require(file: &str, what: &str) {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(file);
    println!("cargo::rerun-if-changed={}", path.display());
    assert!(
        path.exists(),
        "нет {} — {what}. Его создаёт `cargo xtask build` (или `cargo xtask lint cross`); \
         запустите её один раз из корня проекта и закоммитьте файл",
        path.display()
    );
}
{%- endif %}
{%- if net_services contains "mqtt" %}

/// Брокер MQTT из `mqtt.toml` в корне проекта — переменными окружения
/// компиляции, из которых `src/net.rs` собирает `BROKER` и `PREFIX`.
/// Битый файл роняет сборку с именем поля, а не плату на старте.
fn mqtt_config() {
    require("mqtt.toml", "настроек брокера MQTT");
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../mqtt.toml");
    let config = std::fs::read_to_string(&path)
        .map_err(|err| err.to_string())
        .and_then(|text| mqtt::parse_mqtt_toml(&text))
        .unwrap_or_else(|err| panic!("{}: {err}", path.display()));
    for (i, octet) in config.host.octets().iter().enumerate() {
        println!("cargo::rustc-env=MQTT_HOST_{i}={octet}");
    }
    println!("cargo::rustc-env=MQTT_PORT={}", config.port);
    println!("cargo::rustc-env=MQTT_USER={}", config.user);
    println!("cargo::rustc-env=MQTT_PASSWORD={}", config.password);
    println!("cargo::rustc-env=MQTT_PREFIX={}", config.prefix);
{%- if ota == "true" %}
    // `cmd/reboot` перезагружает плату: без входа на брокере его может
    // прислать кто угодно, кто до брокера дотянулся.
    if config.user.is_empty() {
        println!(
            "cargo::warning=mqtt.toml: user пуст — cmd/reboot примет любой клиент брокера; \
             ограничьте доступ ACL (docs/development.md)"
        );
    }
{%- endif %}
}
{%- endif %}
