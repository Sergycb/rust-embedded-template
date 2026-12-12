//! `cargo xtask lint` — fmt, clippy и rustdoc с нужными фичами.

use xshell::cmd;

use crate::project::{host_features, root_dir};

pub fn lint(sh: &xshell::Shell) -> Result<(), anyhow::Error> {
    // В репозитории шаблона `crates-cross` содержит Liquid и не собирается;
    // его проверяет `template-check` на сгенерированных проектах.
    if root_dir().join("chip-select.rhai").exists() {
        println!(
            "репозиторий шаблона: cross не собирается из-за Liquid; проверяю host, cross — template-check"
        );
        return lint_host(sh);
    }
    lint_host(sh)?;
    lint_cross(sh)
}

fn lint_host(sh: &xshell::Shell) -> Result<(), anyhow::Error> {
    let _p = sh.push_dir(root_dir());
    let features = host_features();
    cmd!(sh, "cargo fmt --check").run()?;
    cmd!(
        sh,
        "cargo clippy --workspace --all-targets --features {features} -- -D warnings"
    )
    .run()?;
    // {%- if ota == "true" %}
    // `domain` без фичи `boot` — как его собирает `app` (проверка подписи —
    // только в `boot`): иначе этот вариант нигде не собирался бы. Только
    // clippy — тесты и doc без `boot` время не стоят.
    cmd!(
        sh,
        "cargo clippy --workspace --all-targets --features domain/log -- -D warnings"
    )
    .run()?;
    // {%- endif %}
    // Битые ссылки в документации ломали бы `cargo doc` у пользователя крейта.
    // `--document-private-items` — иначе ссылки в приватных доках (а их в
    // `domain` большинство) не проверяются вовсе. `redundant_explicit_links`
    // на приватном проходе отключён: явные цели в приватных доках часто нужны,
    // чтобы сослаться на элемент, которого нет в области видимости.
    cmd!(
        sh,
        "cargo doc --no-deps --workspace --exclude host-target-tests --features {features} --document-private-items"
    )
    .env(
        "RUSTDOCFLAGS",
        "-D warnings -D rustdoc::unescaped_backticks -A rustdoc::redundant_explicit_links",
    )
    .run()?;
    Ok(())
}

/// Только cross: внутренняя команда `template-check`, когда host уже проверен.
pub fn lint_cross(sh: &xshell::Shell) -> Result<(), anyhow::Error> {
    // {%- if net_services contains "rest" or net_services contains "mqtt" or ssh_host_key == "file" %}
    // clippy компилирует `app`, а тот вшивает секреты служб (`include_str!`).
    crate::secrets::ensure(&root_dir())?;
    // {%- endif %}
    let _p = sh.push_dir(root_dir().join("crates-cross"));
    cmd!(sh, "cargo fmt --check").run()?;
    // `--all-targets` — та же команда, что зовёт rust-analyzer: заодно
    // линтятся тесты на устройстве (`target-tests`, свой harness). Цели
    // unit-тестов у `bsp`/`cpu` нет (`test = false` в их манифестах): ей нужен
    // крейт `test`, а его для `thumbv*-none-*` не существует (E0463).
    cmd!(sh, "cargo clippy --workspace --all-targets -- -D warnings").run()?;
    // Второй проход, только release: профиль release выключает
    // `debug-assertions`/`overflow-checks`, поэтому всё, что за `debug_assert!`
    // или `#[cfg(not(debug_assertions))]` (паникёр release в
    // `app/src/panic.rs`), проверяется только здесь. `bsp` и `cpu` линтуются
    // вместе с `app`, чтобы получить фичи `app` (`cpu` — в том числе
    // `time-driver`). В `target-tests` такого кода нет — повторный проход над
    // ними повторил бы первый.
    // {%- if ota == "true" %}
    cmd!(
        sh,
        "cargo clippy -p app -p bsp -p cpu --release -- -D warnings"
    )
    .run()?;
    // `boot` — отдельным вызовом: в одном с `app` cargo объединил бы фичи, и
    // `cpu` пришёл бы к нему с `time-driver`, которого у настоящего
    // bootloader'а нет (он всегда release, `docs/architecture.md`).
    cmd!(sh, "cargo clippy -p boot --release -- -D warnings").run()?;
    // Bootloader под тесты на плате (`cargo xtask test target`) собирается с
    // фичей `no-watchdog`: эта ветка нигде больше не компилируется.
    cmd!(
        sh,
        "cargo clippy -p boot --release --features no-watchdog -- -D warnings"
    )
    .run()?;
    // {%- else %}
    //{{newline}}    cmd!({{newline}}        sh,{{newline}}        "cargo clippy -p app -p bsp -p cpu --release -- -D warnings"{{newline}}    ){{newline}}    .run()?;
    // {%- endif %}
    Ok(())
}
