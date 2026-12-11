# rust-embedded-template

`cargo-generate` шаблон для прошивок STM32 на Rust (`no_std`, [Embassy](https://embassy.dev)):
домен, который тестируется на хосте, адаптеры железа, OTA и граф задач; одна точка
входа для сборки, тестов и проверок — `cargo xtask`.

[![Template](https://github.com/Sergycb/rust-embedded-template/actions/workflows/template.yml/badge.svg)](https://github.com/Sergycb/rust-embedded-template/actions/workflows/template.yml)

## Что генерируется

- Чип выбирается каскадом по символам; меню предлагает только то, что есть у чипа.
- Раскладка flash и RAM считается по реальным секторам чипа из `stm32-metapac`.
- OTA, настройки, транспорты и протоколы — по ответам; не влезающее помечается
  «DOES NOT FIT».
- `domain` не знает про железо и тестируется на хосте; `cpu`/`bsp`/`app` — адаптеры
  и точка сборки.
- `cargo xtask` — сборка, тесты, проверки, прошивка и `pins`.

## Быстрый старт

```sh
cargo install cargo-generate --locked   # 0.26 или новее
cargo generate --git https://github.com/Sergycb/rust-embedded-template
```

> [!IMPORTANT]
> Адрес `rust-lib` (`supervisor`, `watchdog`, `sync-request`) в шаблон не зашит: генерация спрашивает
> его текстом. Это ваш git-репозиторий с этими крейтами; без него проект не соберётся.

Дальше генерация спросит CI-провайдера, чип и состав проекта. Для скриптов и CI есть
строгий `--define`: опечатка и невозможное для чипа значение дают ошибку с объяснением.
Полная механика — [maintenance/MAINTAINING.md](maintenance/MAINTAINING.md).

## Проверки

```sh
cargo xtask lint
cargo xtask test host
cargo run --manifest-path chip-data-gen/Cargo.toml --bin template-check -- --quick
```

Перед вливанием в `master` — полный `template-check`; уровни и время — в
[maintenance/MAINTAINING.md](maintenance/MAINTAINING.md).

## Документация

- [docs/architecture.md](docs/architecture.md) — границы крейтов и куда класть код.
- [docs/hardware.md](docs/hardware.md) — тактирование, flash, OTA, сторож.
- [docs/development.md](docs/development.md) — первый узел, тесты, службы.
- [maintenance/MAINTAINING.md](maintenance/MAINTAINING.md) — механика шаблона.

## Лицензия

MIT — [LICENSE.md](LICENSE.md).
