# AGENTS.md

Embedded-проект на STM32 (Rust, `no_std`, [Embassy](https://embassy.dev)), собранный из
шаблона [rust-embedded-template](https://github.com/Sergycb/rust-embedded-template).
Файл — для ИИ-сессий: инварианты-формы, запреты и обязательный порядок проверки.
Обоснования, процедуры и значения — у файлов-владельцев; перечень документации —
в «Карте документации» ниже.

## Для кого этот файл

- **Репозиторий шаблона** (признак — каталог `chip-data-gen/` и файл `chip-select.rhai` в корне):
  в файлах шаблона живёт Liquid, `crates-cross/` в самом репозитории не собирается —
  `maintenance/MAINTAINING.md`. В сгенерированные проекты этот файл не копируется.
- **Сгенерированный проект**: после разрешения Liquid остаются только активные ветки;
  файл применим как есть.

Liquid-ветки `if` ниже — ветки генерации. Общие идиомы Rust здесь не описаны: файл
фиксирует только решения этого шаблона и осознанные отступления от общих рекомендаций.

## Границы и раскладка кода

- `domain` не знает про железо и `embassy-stm32` и тестируется на хосте —
  [docs/architecture.md](docs/architecture.md).
- `cross` в `domain` ходит только через `app`; `bsp` от `domain` не зависит{% if ota == "true" %};
  исключение — `boot` ради одной функции над разделами{% endif %} —
  [docs/architecture.md](docs/architecture.md).
- Нужен чип — `cpu`; обёртка над железом без чипа — `adapters-hw`; реализации портов,
  когда их несколько, — `adapters-logic`; остальное — `domain` —
  [docs/architecture.md](docs/architecture.md).
- Трейт — только в `ports` и только под несколько реализаций; исключение — рычаг платы,
  который зовёт узел, потому что `domain` не видит `bsp` —
  [docs/architecture.md](docs/architecture.md).
- В `ports` — трейты и то, без чего их не выразить; команды узлам и ошибки их операций —
  в `domain`, подмодулем рядом с узлом —
  [docs/architecture.md](docs/architecture.md).
- Стек протокола существует только в проекте, где протокол выбран —
  [docs/architecture.md](docs/architecture.md).
- Узел объявляется в графе одной строкой `instance!`, а в `domain` живут тело задачи и
  её контекст (`*Ctx`): тип одного аргумента, имена внутри полным путём, невидимые типы —
  параметрами — [docs/architecture.md](docs/architecture.md).
- Каждая задача узла — цикл на своём контексте: периодический, по событию или гонка
  источников; проекция аргументов не пишется —
  [docs/architecture.md](docs/architecture.md).
- Объект, который узел держит ссылкой, живёт в `static` графа (`StaticCell`), а не в кадре
  `spawn_all` — [docs/architecture.md](docs/architecture.md).
- Узлы не падают: `restart` у узла нет, задача возвращает `()`, отказ связи — запись в лог
  и продолжение цикла — [docs/architecture.md](docs/architecture.md).
- Кто строит адаптер, тот держит его память; узел получает адаптер готовым в контексте —
  [docs/architecture.md](docs/architecture.md).
- `domain` зависит от `supervisor` и `embassy-executor` напрямую, но не от
  `embassy-stm32` — [docs/architecture.md](docs/architecture.md).
- `Board` отдаёт рычаги платы и данные о чипе и ничего не настраивает; заглушка периферии
  живёт в модуле своего транспорта —
  [docs/architecture.md](docs/architecture.md).
- `Board::new()` отдаёт один `Board`; поля не `Option`, половина пары не уходит в
  `static` — [docs/architecture.md](docs/architecture.md).
- `cpu::init` поднимает HAL, кэши и option bytes; `bsp` ничего не инициализирует —
  [docs/hardware.md](docs/hardware.md).
- `cpu` зависит от HAL и `ports`; `bsp` — от `ports` и того, из чего собирает рычаги, но
  не от `domain` — [docs/architecture.md](docs/architecture.md).
- Liquid в корневом workspace — только внутри комментариев и строковых литералов `.rs`
  или в файлах `.liquid`, которые `cargo-generate` рендерит поверх `.rs`; иначе шаблон
  не переживёт собственный `cargo fmt --check` —
  [crates-host/ports/src/cpu.rs](crates-host/ports/src/cpu.rs).

## Порядок проверки перед коммитом

Порядок обязателен, каждая команда — отдельным запуском до `EXIT=0`:

```
cargo xtask lint          # domain: fmt --check + clippy -D warnings + cargo doc
cargo xtask test host     # domain: cargo nextest + doc-тесты

cargo xtask lint cross    # cross: fmt --check + clippy -D warnings
cargo xtask build         # cross: debug + release
```

- В репозитории шаблона `lint cross` и `build` невыполнимы (Liquid в `crates-cross`);
  вместо них — `template-check`, уровень по `maintenance/MAINTAINING.md`, «Какой уровень когда».
- В сгенерированном проекте сюда же `rumdl check .` — [docs/development.md](docs/development.md).
- Описание команд и таблицы — [README.md](README.md).

## Запреты

- Не прошивать плату и не трогать её отладчиком (`cargo flash`, `cargo run` в `crates-cross`,
  `test target`, `test host-target`, `panic-info`, `probe-rs`, MCP `embedded-debugger` и
  `serial`) без явного разрешения пользователя — необратимо и требует железа.
- Не запускать `cargo xtask setup` и `cargo install` без разрешения — меняет систему —
  [docs/development.md](docs/development.md).
- Не добавлять зависимости без разрешения —
  [docs/development.md](docs/development.md).
- Не менять версию в `rust-toolchain.toml` и версию `flip-link` без разрешения и не иначе
  как везде разом — [docs/development.md](docs/development.md).

## Инварианты, которые не ловит компилятор

- Тип, уезжающий в `#[embassy_executor::task]`, получает псевдоним: задачи `embassy` не
  могут быть generic — [docs/architecture.md](docs/architecture.md).
- Паникёр у каждого бинарника свой; у `app` его выбирает профиль через
  `#[cfg(debug_assertions)]`, а не Cargo-фича; «один `#[panic_handler]` и один активный
  `#[global_logger]` на бинарник» проверяет сборка —
  [docs/hardware.md](docs/hardware.md).
- Паникёр, обработчик `HardFault` с причиной и ловушка деления — в `app`, не в `bsp`; у
  `target-tests` паникёр свой; сброс МК — рычаг `cpu::System` —
  [docs/hardware.md](docs/hardware.md).
- `app` про `embassy-stm32` не знает; ядро берёт напрямую, без обёрток в `bsp` и `cpu` —
  [docs/hardware.md](docs/hardware.md).
- Логирование только `defmt`; `log` в прошивке не используется —
  [docs/hardware.md](docs/hardware.md).
- Флаги сброса `RCC` читает и снимает только `main` приложения, первым делом и один раз
  за запуск — [docs/hardware.md](docs/hardware.md).
- `lib.rs` только объявляет: атрибуты, `//!`, `mod`, `pub use`, псевдонимы типов и
  `shadow!`; функций и `impl` там нет — [docs/development.md](docs/development.md).
{%- if ota == "true" %}
- `prepare` адаптера обновления зовётся один раз перед приёмом образа, а запись сектор не
  стирает — [docs/hardware.md](docs/hardware.md).
- Узел OTA держит одного клиента-транспорт и отвечает `Busy` чужому приёму; МК сбрасывается
  только командой `Reboot`, а отказы до стирания остаются до `Transfer::start` —
  [docs/hardware.md](docs/hardware.md).
- Хвост образа содержит раскладку и версию; узел OTA сверяет отпечаток на `Finish`, а
  сменившаяся раскладка требует перепрошивки `boot` по проводу —
  [docs/hardware.md](docs/hardware.md).
- Подтверждение образа — не раньше исполнителя, один раз за запуск и не после принятого
  образа; тестовый образ себя не подтверждает —
  [docs/hardware.md](docs/hardware.md).
- Свойства образа объявляет константа `IMAGE` каждого бинарника, а версию из ELF читает
  `cargo xtask`; фич и глобальных символов для этого нет —
  [crates-cross/app/README.md](crates-cross/app/README.md).
{%- endif %}
{%- if ota == "true" and ota_store == "external" %}
- `EXT_PAGE_SIZE` — одно число на `boot` и `cpu::external`, и стирание драйвера обязано
  его делить — [docs/hardware.md](docs/hardware.md).
- Bootloader грузит образ мимо `prepare` только по нечитаемому `STATE` или отказу флеша,
  но не на журнале после прочитанной магии —
  [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if shared_flash == "true" or ota == "true" or config_store == "flash" or external_flash == "true" %}
- `ThreadModeRawMutex` у мьютексов флеша — допущение «один исполнитель»; он из
  `embassy-sync` 0.8, потому что 0.8 держат `embassy-embedded-hal` и `embassy-boot`;
  у служб `sync-request` в графе свой, `CriticalSectionRawMutex` из 0.9 —
  [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if has_modbus == "true" %}
- Карта регистров Modbus в допущение «один исполнитель» не входит: у неё свой мьютекс —
  [«Modbus: одна карта на все узлы `MODBUS_*`»](crates-cross/app/README.md).
{%- endif %}
{%- if swap_paged == "true" %}
- `SWAP_PAGE_SIZE` — страница обмена крупнее физической, одно число на `boot` и
  `cpu::flash` — [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if ota == "true" and ota_store != "external" %}
- `STATE_ERASE_SIZE` — страница сектора `STATE`, одно число на `boot` и приложение —
  [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if config_store == "flash" %}
- `CONFIG_ERASE_SIZE` — страница сектора `CONFIG`: литерал в `app/src/storage.rs` и тот же литерал
  в `ASSERT` границ `CONFIG` в `memory.x`, менять только вместе —
  [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if ota == "true" %}
- Разделы обновления плата отдаёт нарезанными по символам `memory.x`; узел OTA собирает
  над ними `domain::ota::Updater` — [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if ota == "true" or config_store == "flash" or config_store == "external" or dma_nc == "true" %}
- Границы разделов и регионов памяти — символы `memory.x`, читают их `app::layout`,
  `boot::layout`, `cpu::dma_nc` и `target-tests`; проверки — `ASSERT` в `memory.x`, а не `const`-assert;
  символы есть в `memory.x` каждого бинарника, который их читает. Карта приложения и
  тестов на устройстве одна — `crates-cross/cpu/memory.x`, её каталог печатают в `-L` их
  `build.rs`; у `boot` своя, а `cpu/build.rs` каталог не печатает нарочно — иначе
  `boot` получил бы чужую карту —
  [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if bank_switch != "" %}
- `cpu::banks::ensure_single_bank()` — первой строкой {% if ota == "true" %}и в `boot`, и в {% endif %}`cpu::init`,
  до любого `Flash::new` — [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if dfu_bank == "true" %}
- `DFU` — во втором банке: `boot` и `bsp` пишут через `Bank2Region`, символы отсчитаны от
  начала банка — менять только вместе — [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if cache != "" %}
- `cpu::cache::enable()` — в `cpu::init` сразу за инициализацией HAL; DMA-буфер кладётся в
  отдельную некешируемую секцию, не в обычный `static` — [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if cpu_freq_boost == "true" %}
- `cpu::clocks::ensure_cpu_freq_boost()` — первой строкой `cpu::init`, до инициализации
  HAL — [docs/hardware.md](docs/hardware.md).
{%- endif %}
{%- if has_net == "true" and rng_irq != "" %}
- Клок блока `RNG` даёт `config()` в `cpu::init`; без него прошивка паникует или виснет;
  генератор наружу из `cpu` не выходит —
  [«Случайность для криптографии: `getrandom`»](crates-cross/cpu/src/rng.rs).
{%- endif %}
{%- if protocol == "canopen" %}
- Буфер объектов CANopen, колбэки стека и сам стек — локальные задачи `domain::canopen`;
  в `static` или слот их не переносить — [docs/architecture.md](docs/architecture.md).
{%- endif %}
{%- if config == "true" %}
- Хранилище настроек — `domain::settings` над любым async `NorFlash`, на весь его объём;
  носитель отдаёт плата рычагом `NorFlash`, `Settings::whole` собирается на compose-site
  узла-потребителя — [docs/hardware.md](docs/hardware.md).
{%- endif %}
- Цикл исполнителя — ручной, в `domain::cpu_load::run`; `#[embassy_executor::main]` вернуть
  нельзя — молча ломается замер загрузки —
  [«Почему цикл исполнителя в `main` написан руками»](crates-host/domain/src/cpu_load.rs).
{%- if protocol_link == "true" %}
- Канал протокола — конкретный тип над рычагом платы; его буферы и порт выбирает `app`,
  модуля-обёртки в `app` нет, обработчик протокола — не порт —
  [crates-cross/app/README.md](crates-cross/app/README.md).
{%- endif %}
- `#![allow(dead_code)]` в начале `crates-cross/app/src/graph.rs` — условие `-D warnings`;
  снимать нельзя, пока у графа нет читателей, своей логики в файле нет —
  [crates-cross/app/src/graph.rs](crates-cross/app/src/graph.rs).
- Таймауты узла связаны цепочкой «период отметок < таймаут узла < аппаратный минимум
  минус проверка»; новый узел с `watchdog:` встаёт в `const`-assert графа —
  [docs/hardware.md](docs/hardware.md).
- Сторож взводится в прологе `spawn_all`, а не в `Board::new` —
  [docs/hardware.md](docs/hardware.md).
{%- if net_services != "" or has_console == "true" %}
- Секреты служб и консоли лежат в файлах проекта, которые коммитятся; путь, создание и
  правило коммита — [docs/development.md](docs/development.md).{% if ssh_host_key == "config" %}
  Исключение — ключ хоста SSH: при `ssh_host_key=config` его создаёт плата и хранит в
  разделе настроек.{% endif %}
{%- endif %}
{%- if has_console == "true" %}
- Вход в консоль — всегда по паролю, способа без пароля нет —
  [docs/development.md](docs/development.md).
{%- endif %}
{%- if has_cli == "true" %}
- Консоль в проекте одна и вместо SSH; поток консоли — рычаг платы, в контексте узла —
  ссылкой на `StaticCell` графа — [docs/development.md](docs/development.md).
{%- endif %}
- Новую зависимость для `cross` нельзя считать рабочей на тёплом кеше —
  [docs/development.md](docs/development.md).
- `bsp` не знает `domain`, а входы узлов из полей `Board` заполняет compose-site в `app` —
  [docs/architecture.md](docs/architecture.md).

## Карта документации

`docs/` — три руководства: `architecture.md` (границы и куда класть код), `hardware.md`
(тактирование, flash, OTA, сторож, диагностика, распиновка), `development.md` (первый узел, тесты, службы, конвенции); механика шаблона — `maintenance/MAINTAINING.md` (только репозиторий шаблона).

## Перед тем как отчитаться

Не сообщать о завершении задачи, пока все команды порядка проверки не прошли (`EXIT=0`) —
по одной, чтобы видно было, какая упала. В репозитории шаблона вместо `lint cross` и
`build` — `template-check`, уровень по `maintenance/MAINTAINING.md`.
