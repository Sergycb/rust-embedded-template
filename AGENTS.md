# AGENTS.md

Embedded-проект на STM32 (Rust, `no_std`, [Embassy](https://embassy.dev)), собранный из
шаблона [rust-embedded-template](https://github.com/Sergycb/rust-embedded-template).
Этот файл — для ИИ-сессий, работающих с репозиторием: что здесь нельзя нарушать и почему.
Человеко-читаемое описание архитектуры и таблицы зависимостей — в README.md, разделе
«Архитектура и когда что применять». Обоснование выбора каждой конкретной библиотеки — в
doc-комментариях (`//!`) над её примером использования, а для модулей `crates-cross`
(заголовочная `//!`-документация переехала) — в `docs/modules/*.md`; см. ссылки в
README — не дублируется здесь.

## Для кого этот файл

- **Репозиторий шаблона** (признак — каталог `chip-data-gen/` и файл `chip-select.rhai` в корне): описывает то, что шаблон раздаёт проектам. Механика раздачи (каскад выбора чипа, плейсхолдеры, генерация `memory.x`) — в `MAINTAINING.md`. В сгенерированные проекты этот файл **не копируется**. Правило: **в файлах шаблона живёт Liquid** — `crates-cross/` в самом репозитории не собирается, проверяется генерацией (`--bin template-check`).
- **Сгенерированный проект**: после разрешения Liquid остаются только активные ветки. `AGENTS.md` применим как есть, без сырых Liquid-веток.

Все Liquid-ветки `if` ниже — ветки генерации. В сгенерированном проекте остаётся только активная ветка.

Общие идиомы Rust (структура workspace, naming, типы, ошибки, async cancel-safety,
embedded/`no_std` паттерны — Embassy, HAL, BSP, DMA, MPU, watchdog) здесь не описаны (у
Claude Code их покрывает skill `rust-engineering`, см. `CLAUDE.md`). Этот файл фиксирует
только решения, специфичные для данного шаблона, и осознанные отступления от общих
рекомендаций.

## Граница `domain`/`cross`

Два независимых workspace:

- Корневой workspace проекта покрывает host-часть (`crates-host/*`: `domain`, `ports`, `adapters-*`, `proto`, `canopen`, `flash-page`, `xtask`, `host-target-tests`). `domain` лежит в `crates-host/domain/`, `no_std`, не знает про `embassy-stm32` и ни про какое железо, тестируется на host (`cargo xtask test host`).
- `crates-cross/` — отдельный workspace с аппаратной прошивкой (`bsp`, `app`{% if ota == "true" %}, `boot`{% endif %}), собирается под `{{target}}`, подключает `crates-host/domain` как обычную path-зависимость.

{%- if ota == "true" %}
**Исключение — `boot`:** bootloader зависит от `bsp` ({% if bank_switch != "" %}банки, {% endif %}HAL, константы
раскладки; фича `time-driver` ему не включается — `docs/architecture.md`; точка
входа и паникёр у него свои) и от `domain` ради одной свободной функции над
блокирующими разделами, `domain::ota::boot::screen_update`; в образ попадает
только она (`lto` + `--gc-sections` выбрасывают остальное). Типы — `Screening`,
`ScreenFailure` — тоже в `domain::ota::boot`. Больше `cross` в `domain` ходит только
через `app`; `target-tests` проверяют железо без `domain` и без библиотеки `app`;
`bsp` от `domain` не зависит — `docs/architecture.md`.
{%- else %}
`cross` в `domain` ходит только через `app`; `target-tests` проверяют железо без
`domain` и без библиотеки `app`; `bsp` от `domain` не зависит — `docs/architecture.md`.
{%- endif %}

Полное описание границ, «куда класть код», трейты/порты/адаптеры — `docs/architecture.md`. Источник истины по границам `domain`/`cross` и распределению кода — `docs/architecture.md`.

Куда класть код (пограничные случаи — `docs/architecture.md`, «Адаптеры делятся
по одному признаку — нужен ли чип» и «Трейт — только под несколько реализаций»):

- **нужен чип — `cpu`**: HAL-объект `cpu` отдаёт псевдонимом, своя
  структура в `cpu` — только обёртка там, где реализации трейта нет;
- **обёртка над железом без чипа — `adapters-hw`; реализации портов, когда их
  несколько, — `adapters-logic`**{% if adapters_hw != "true" or adapters_logic != "true" %} (в этом проекте {% if adapters_hw != "true" and adapters_logic != "true" %}крейтов `adapters-hw` и
  `adapters-logic`{% elsif adapters_hw != "true" %}крейта `adapters-hw`{% else %}крейта `adapters-logic`{% endif %} нет: генерации нечего было туда положить, крейт
  заводят вместе с первой такой обёрткой или реализацией){% endif %};
- **остальное — `domain`** (ниже);
- **трейты — только в `ports` и только под несколько реализаций** в
  сгенерированном проекте. Варианты генерации — не повод: ветки различаются
  Liquid'ом в логике. Одна реализация — конкретный тип без трейта, тест — над
  ним же. Исключение — рычаг платы, который зовёт логика узла: трейт в `ports`
  и при одной реализации, потому что `domain` не видит `bsp`;
- **в `ports` — трейты и то, без чего их не выразить** (типы из сигнатур,
  форматы, общие у реализации и логики); нужное только логике (команды узлам,
  ошибки её операций) — в `domain`, подмодулем рядом с узлом — `docs/architecture.md`,
  «Логика — функции над портами и конкретными типами; трейты — только в `ports`»;
- **кто строит адаптер, тот держит его память**: адаптер, без которого рычаг не
  собрать, — плата в `Board::new`; адаптер, чей тип или память выбирает
  приложение, — compose-site ({% if graph == "true" %}привязка узла в `fragments:` графа, память —
  `static [u8; N]` там же{% else %}модуль задачи, память — его статики{% endif %}), и узел получает его готовым во входе;
- стек протокола (порт, адаптер, узел, крейт примера и их зависимости) есть
  только в проекте, где протокол выбран.

Всё остальное — даже асинхронное и «системное» на вид (стейтчарты, RPC, синхронизация
задач) — живёт в `domain`, а не в `cross`, и узлы тоже (всё — `docs/architecture.md`):

- подсистема объявляет узел `supervisor_fragment!`-ом рядом со своей задачей —
  самодостаточным модулем: один узел без имени, все имена внутри полным путём
  (`$crate::…`, `::supervisor::…`), типы, которых он не видит, — параметрами;
  новое слово DSL — фича в `crates-host/domain/Cargo.toml`{% if graph == "true" %};
  `crates-cross/app/src/graph.rs` собственных узлов не объявляет — только `boot:`,
  блок `watchdog:` и `fragments:` с именами узлов{% endif %} — «Узлы — фрагменты в `domain`»;
- **каждая задача узла — цикл на контексте фрагмента**: периодический
  («подожди такт, поработай»), «подожди событие, обработай», гонка
  источников вложенными `select` с приоритетом порядка или typestate-
  состояния по образцу `domain::ota`; проекция аргументов
  (`task: f(ctx.поле)`) не пишется{% if graph != "true" %} (исключение —
  `cpu_load::log_load`, не узел){% endif %}. Состояние
  дольше прогона — `resources:` узла, буферы кадра задачи — локальные и
  ссылки — «Каждая задача узла — цикл на контексте фрагмента»;
{%- if graph == "true" %}
- объект от килобайта в слот по значению не кладётся: слот
  `&'static mut T = static` — `docs/modules/app-graph.md`;
{%- endif %}
- **узлы не падают:** `restart:` нет, задача возвращает `()`, отказ связи —
  лог и продолжение цикла (возврат к ожиданию события) — «Узлы не
  падают»;
- цена — зависимость `domain` от `supervisor` (транзитивно и от
  `embassy-executor`); `embassy-stm32` в `domain` нет — «Цена решения…».

## Команды

Рабочий каталог для всех команд ниже — в сгенерированном проекте корень проекта, в репозитории шаблона корень репозитория; `cargo xtask` сам передаёт нужные манифесты, заходить в `crates-cross/` не надо.

### Без платы

| Команда | Что делает |
|---|---|
| `cargo xtask lint` | `domain`: `fmt --check` + `clippy -D warnings` + `cargo doc` без предупреждений |
| `cargo xtask test host` | `domain`: `cargo nextest` + doc-тесты |
| `cargo xtask lint cross` | `crates-cross`: `fmt --check` + `clippy -D warnings` |
| `cargo xtask build` | `crates-cross`: debug + release,{% if ota == "true" %} `app.bin`,{% endif %} размер образа{% if ota == "true" %}, подпись{% endif %} |
{%- if ota == "true" %}
| `cargo xtask sign` | подписать уже собранный `app.bin` ключом `ota-signing-key.bin`; так подписывает релиз — ключ появляется после сборки |
{%- endif %}
| `typos` | опечатки в коде и документации; исключения — `.typos.toml`. Нужен `typos-cli` (ставит `cargo xtask setup`){% if ci != "none" %}, гоняется в CI отдельным джобом{% endif %} |
| `rumdl check .` | Markdown и Markdown внутри `///`/`//!` по `.rumdl.toml`: формат, якоря, относительные пути. Нужен `rumdl` (ставит `cargo xtask setup`){% if ci != "none" %}, гоняется в CI отдельным джобом{% endif %}. В репозитории шаблона запускать на сгенерированном проекте: в сырых доках Liquid |
| `cargo deny check` | лицензии (только пермиссивные{% if has_canopen == "true" %}; исключение — MPL-2.0 у `zencan`{% endif %}{% if protobuf_serial == "true" %}; исключение — MPL-2.0 у `serialport` клиента `host-target-tests`{% endif %}), источники, уязвимости зависимостей по `deny.toml`; для прошивки — с `--manifest-path crates-cross/Cargo.toml`. Нужен `cargo-deny` (ставит `cargo xtask setup`){% if ci != "none" %}, гоняется в CI{% endif %} |
| `cargo xtask pins [БЛОК\|ПИН]` | справочник по чипу `{{chip}}`: выводы, альтернативные функции, DMA, тактирование |
| `cargo xtask pins --check` | распиновка во всём `crates-cross/cpu/src`: занятый отладочный порт — ошибка, выводы кварца и MCO — предупреждение |

### С платой — не запускать без явного разрешения пользователя

| Команда | Что делает |
|---|---|
| {% if ota == "true" %}`cargo flash -p boot --release --chip {{chip}}`, затем {% endif %}`cargo run -p app` (исключение из правила выше: запускать в `crates-cross/`) | прошивка руками — необратимо; отдельной команды в `xtask` нет{% if ota == "true" %}. Перед первой прошивкой bootloader'а — `cargo xtask build` из корня: он создаёт ключ подписи, а bootloader, собранный без `ota-public-key.bin`, получает нулевой ключ и отвергает любой образ{% endif %}. Начало образа с `memory.x` здесь не сверяется — это делает `cargo xtask build` |
| `cargo xtask test target` | тесты железа внутри МК (`embedded-test` + `probe-rs run`): тактирование, драйвер времени, запись/чтение флеша; логику поверх железа проверяют host/host-target{% if ota == "true" %}; сам заливает bootloader{% if graph == "true" %} без сторожа{% endif %}{% endif %}, после тестов — рабочую {% if ota == "true" %}пару (bootloader{% if graph == "true" %} со сторожем{% endif %} и `app`){% else %}прошивку (`app`){% endif %}, release |
| `cargo xtask test host-target` | {% if has_protobuf == "true" %}хост проверяет готовое устройство по протоколу проекта (адрес — `HOST_TARGET_ADDR` или `HOST_TARGET_PORT`, без него сценарии пропускаются){% else %}сценарии хоста написаны только под protobuf, под протокол этого проекта их нет (`crates-host/host-target-tests`) — прогон пустой{% endif %}; начало приложения с `ORIGIN` раздела из `memory.x` сверяет всегда, release-образы шьёт, только если есть пробник{% if has_protobuf == "true" %} (нет — тесты идут против прошитого){% endif %}{% if test_image == "true" %}; собирает и грузит по протоколу тестовый образ `test-ota`{% endif %} |
| `cargo xtask test all` | `test host`, затем обе строки выше, каждый образ — по разу; без пробника этап `target` пропускается с `ВНИМАНИЕ` |
| `cargo xtask panic-info` | читает регион `PANIC` с живой платы через `probe-rs` |
| `probe-rs attach --chip {{chip}} crates-cross/target/{{target}}/debug/app` | лог живой платы |
| `probe-rs erase --chip {{chip}} --connect-under-reset` | снять плату, зациклившуюся на панике |

### Порядок проверки перед коммитом

```
cargo xtask lint          # domain: fmt --check + clippy -D warnings + cargo doc
cargo xtask test host     # domain: cargo nextest + doc-тесты

cargo xtask lint cross    # cross: fmt --check + clippy -D warnings
cargo xtask build         # cross: debug + release
```

В сгенерированном проекте сюда же `rumdl check .` — Markdown и doc-комментарии;
в репозитории шаблона его гоняйте на сгенерированном проекте, не на сырых файлах
(Liquid).

{% if ci != "none" %}Это основа CI — там host и cross разнесены по разным джобам, которые идут
параллельно и с раздельными кешами. Сверх этих четырёх CI гоняет `cargo deny
check`, `cargo hack --feature-powerset`, покрытие (`cargo llvm-cov`), `typos`
и `rumdl`: все пять ставит `cargo xtask setup`, и при правке зависимостей или
фич первые три стоит прогнать и локально.{% else %}CI в проекте нет, поэтому эти четыре гоняются руками. Сверх них —
`cargo deny check`, `cargo hack --feature-powerset`, покрытие (`cargo llvm-cov`),
`typos` и `rumdl`: все пять ставит `cargo xtask setup`, и при правке зависимостей
или фич первые три стоит прогнать.{% endif %}{% if ci == "github" %} Отдельно от `ci.yml`: `pins.yml` (Pins) —
`chip-info --check` по фильтру путей (распиновка и справочник), `audit.yml` (Audit) —
`cargo deny check advisories` по обоим lock-файлам каждую ночь, `links.yml` (Links) —
`lychee` по внешним ссылкам раз в неделю{% if ota == "true" %}, `release.yml`
(Release) — `cargo xtask build` и подпись по тегу `v*`{% endif %}.{% elsif ci == "gitlab" %} В `.gitlab-ci.yml` отдельно:
`pins:check` — `chip-info --check` по фильтру путей (распиновка и справочник),
`audit` — `cargo deny check advisories` по обоим lock-файлам по расписанию,
`links:audit` — `lychee` по внешним ссылкам по тому же расписанию,
`renovate` — обновления зависимостей по тому же расписанию{% if ota == "true" %},
`release:build`/`release:publish` — `cargo xtask build` и подпись по тегу `v*`{% endif %}.{% endif %}{% if ci == "github" %} Джобы
с `cargo fetch` начинаются с `./.github/actions/private-deps`: на приватном
источнике нужен секрет `RUST_LIB_TOKEN`, на публичном зеркале шаг ничего не
делает.{% elsif ci == "gitlab" %} В `.gitlab-ci.yml` шага авторизации нет:
публичное зеркало работает без него, а приватному нужны `RUST_LIB_TOKEN` и
`insteadOf` в джобах с `cargo fetch`.{% endif %}{% if ci != "none" %} Полный
перечень и что нужно для зелёного CI — README, «Что проверяет CI». Добавили шаг
в CI — допишите его сюда, компилятор такого расхождения не увидит.{% endif %}

Lock-файлы (корневой, `crates-cross/`, `crates-host/chip-info/`) проект считает
сам первой сборкой. **Их надо закоммитить**, а не принять за мусор сборки —
README, «Быстрый старт».

Что нужно каждой команде:

- `lint` и `test host` железа не требуют вовсе; `lint cross` и `build` — только
  тулчейн с целевым target'ом и `flip-link` (линкер прошивки; оба ставит
  `cargo xtask setup`);
- `test target` — пробник; `test host-target` — связь по транспорту проекта
  (пробник — только чтобы прошить); обе — из таблицы «С платой».

В `xtask` намеренно только то, что не делается одной командой `cargo`: две сборки
подряд, два воркспейса с разными наборами флагов и этапы тестирования (вместе с
прошивкой перед ними{% if ota == "true" %} в правильном порядке — сначала bootloader{% endif %}).

- Обёрток над `probe-rs` (`run`, `attach`, `size`, `reset`, `erase`) не заводить:
  они ничего не добавляли к прямому вызову (таблица выше), а `probe-rs` в
  проекте всё равно обязателен.
- `panic-info` и `pins` — не такие обёртки, не удалять. `panic-info` вместо
  ручного `probe-rs read` находит адрес региона `PANIC` в
  `crates-cross/app/memory.x` и разбирает формат `panic-persist` (магия
  `0x0FACADE0`, длина, байты); у `pins` путь к манифесту `chip-info`
  относительный — прямой вызов работал бы только из корня проекта.

## Запреты

- Не прошивать плату (`cargo flash`, `cargo run` в `crates-cross`, `test target`,
  `test host-target` — он шьёт, если видит пробник{% if test_image == "true" %}, и грузит тестовый образ по
  протоколу{% endif %}, — `panic-info`, `probe-rs`) без явного разрешения
  пользователя — необратимо и требует железа.
- Не запускать `cargo xtask setup` и `cargo install` без разрешения пользователя —
  меняет систему (что ставит `setup` — README, «Инструменты»).
- Не добавлять зависимости без разрешения пользователя — правила см. `docs/conventions.md`.
- Не менять версию в `rust-toolchain.toml` без разрешения пользователя{% if ci == "gitlab" %} и без
  образов `rust:` в `.gitlab-ci.yml`{% endif %} — от неё зависит воспроизводимость
  релиза; версию `flip-link` — тоже только везде разом — `docs/conventions.md`,
  «Тулчейн запинен».

## Инварианты, которые не ловит компилятор

- Задачи `embassy` не могут быть generic: тип, уезжающий в `#[embassy_executor::task]`,
  получает псевдоним (`pub type X = ...`): рычаг — от `bsp`{% if ota == "true" or config == "true" %} ({% if ota == "true" %}`app::storage::Ota`{% if config == "true" %},
  {% endif %}{% endif %}{% if config == "true" %}`app::storage::ConfigFlash`{% endif %}){% endif %}, адаптер — от `app` или
  конкретным типом прямо {% if graph == "true" %}в графе{% else %}в задаче{% endif %}{% if ota == "true" %} (`domain::ota::Updater<app::storage::Ota>`){% endif %}
  — `docs/architecture.md`.
- Паникёр у каждого бинарника свой; у `app` его выбирает профиль —
  `#[cfg(debug_assertions)]` на `use … as _;` в `crates-cross/app/src/panic.rs`, а не
  Cargo-фича: Cargo гейтить зависимости по профилю не умеет. Правило «ровно один
  `#[panic_handler]` и один активный `#[global_logger]` на бинарник» проверяет уже
  сборка — `docs/diagnostics.md`, «Два паникёра, один на сборку».
{%- if ota == "true" %}
- `prepare(len)` адаптера `domain::ota::Updater` зовётся один раз перед приёмом образа
  (внутри `domain::ota::Transfer::start`), `write()` сектор не
  стирает — `docs/ota.md`.
{%- endif %}
- `lib.rs` только объявляет: атрибуты, `//!`, `mod`, `pub use` — определения
  живут в модулях — `docs/conventions.md`.
{%- if ota == "true" %}
- Узел OTA — `docs/ota.md`, «Команды: образ приходит через протокол»:
  - своего канала у OTA нет: узел протокола переводит сообщения в
    `domain::ota::Command` на вход `CMD` (запрос с ответом) или `ASK` (исход —
    из `reply()`), и каждая команда получает исход `domain::ota::Reply`;
  - приём держит один клиент-транспорт (`domain::ota::ClientId`,
    `domain::ota::Client`), чужим `Start`/`Chunk`/`Finish` — `Busy`;
  - МК сбрасывается только командой `Reboot` (`ports::Reboot`), не по `Finish`:
    хост узнаёт исход до сброса;
  - отказы до стирания обязаны оставаться такими: `Busy` и отсутствие подписи —
    до `Transfer::start`, длина — внутри него, до `prepare`.
- Хвост образа — `[образ][раскладка u32 LE][версия u32 LE]` (`cargo xtask build`);
  отпечаток раскладки узел OTA сверяет на `Finish` до `mark_updated`, и сменилась
  раскладка `memory.x` — `boot` перешивается по проводу, а не образом —
  `docs/ota.md`, «Подпись OTA-образа».
{%- endif %}
{%- if shared_flash == "true" or ota == "true" or config_store == "flash" or external_flash == "true" %}
- `ThreadModeRawMutex` у мьютексов флеша{% if graph == "true" %} и `local`-слоты узлов графа{% if ota == "true" %} (у OTA — `FLASH`){% endif %}{% endif %} — одно допущение
  «один исполнитель», менять вместе — `docs/flash.md`.{% if has_modbus == "true" %} Карта регистров Modbus
  (`domain::modbus::MapMutex`, `CriticalSectionRawMutex`) в него не входит —
  `docs/modules/app.md`, «Modbus: одна карта на все узлы `MODBUS_*`».{% endif %}
{%- endif %}
{%- if ota == "true" %}
- Подтверждение образа (`mark_booted`) — `docs/ota.md`, «Подтверждение образа —
  в узле OTA, один раз за запуск»:
  - не раньше исполнителя (не в `main`), один раз за запуск и не после
    принятого образа;
  - шаблон зовёт его в стартовом действии узла OTA (`begin`); перенести позже,
    туда, где устройство доказало работоспособность, можно{% if has_usb == "true" %} — вместе с
    готовностью: узел `USB` встаёт на шину только после этой попытки{% endif %};
{%- if test_image == "true" %}
  - исключение — тестовый образ `test-ota` (свой бинарник, его грузит
    `cargo xtask test host-target`): он себя не подтверждает вовсе (`confirmed`
    во входе узла — из свойств образа `IMAGE` его бинарника,
    `crates-cross/app/src/bin/`), чтобы сброс его откатил; в `cargo xtask build`
    и релиз он не попадает — `docs/ota.md`, «Тесты OTA по протоколу (host-target)».
{%- endif %}
- Свойства образа (`domain::ota::Image`: версия для защиты от отката,
  версия текстом, `confirmed`) объявляет константой `IMAGE` каждый бинарник
  `app` и отдаёт в `app::spawn_all`{% if graph == "true" %} (`boot:`-объект `app::Boot`){% endif %}; рядом у
  каждого бинарника свой символ `FW_VERSION_IN_IMAGE` — его читает `cargo xtask`
  из собранного ELF. Фич Cargo, глобальных переменных и символов, которые
  библиотека читала бы у бинарника, для этого нет — `docs/modules/app.md`.
{%- endif %}
{%- if ota == "true" and ota_store == "external" %}
- С `ext_flash=yes` (`DFU`/`STATE` на внешней флеши):
  - `EXT_PAGE_SIZE` — одно число на `boot` и `cpu::external`, и стирание
    драйвера обязано его делить — `docs/flash.md`;
  - bootloader грузит текущий образ мимо `prepare`, только если `STATE` не
    читается или флеш отказала при проверке подписи, но не на журнале после
    прочитанной магии `Swap` (`Screening::JournalUnreadable` — паника и сброс);
    иначе — строгий `prepare`, не `try_prepare` — `docs/ota.md`, «Bootloader и
    внешняя флеш».
{%- endif %}
{%- if swap_paged == "true" %}
- `SWAP_PAGE_SIZE` ({{page_size}}) — страница обмена крупнее физической, одно число на
  `boot` и `cpu::flash`; `ACTIVE` и `DFU` стоят на `ErasePage<_, SWAP_PAGE_SIZE>` —
  `docs/flash.md`, «Страница раздела — не всегда страница чипа».
{%- endif %}
{%- if ota == "true" and ota_store != "external" %}
- `STATE_ERASE_SIZE` — страница сектора `STATE`, одно число на `boot` и
  приложение (`cpu::flash::STATE_ERASE_SIZE`) —
  `docs/flash.md`, «Страница раздела — {% if erase_page == "true" %}не всегда {% endif %}страница чипа».
{%- endif %}
{%- if config_store == "flash" %}
- `CONFIG_ERASE_SIZE` — страница сектора `CONFIG`: литерал генерации в
  `cpu::flash` и тот же литерал в `ASSERT` границ `CONFIG` в `memory.x`; менять
  только вместе — `docs/flash.md`, «Страница раздела — {% if erase_page == "true" %}не всегда {% endif %}страница чипа».
{%- endif %}
{%- if ota == "true" %}
- Разделы обновления плата отдаёт нарезанными (`app::storage::ota(board.flash):
  app::storage::Ota` = `ports::Partitions`: `DFU`/`STATE` со своими
  страницами, размер `ACTIVE`, отпечаток раскладки). Режет их `cpu::flash`
  по символам `memory.x` (`app::layout::{dfu, state}`) — тем же, что читает
  `from_linkerfile` в bootloader'е; узел OTA собирает над ними
  `domain::ota::Updater`. Нарезку проверяет только `cargo xtask lint cross`/`build`,
  host-тесты подают адаптеру разделы в памяти — `docs/ota.md`.
{%- endif %}
{%- if ota == "true" or config_store == "flash" or config_store == "external" or dma_nc == "true" %}
- Границы разделов и регионов памяти, нужные рычагам платы, — символы
  `memory.x`, и читает их только `app::layout`; проверки над ними — `ASSERT` в
  `memory.x`, не `const`-assert; в `[env]` — только числа, нужные компилятору;
  символы обязаны быть в `memory.x` каждого бинарника, который их читает —
  `docs/flash.md`, «Символы раскладки».
{%- endif %}
{%- if bank_switch != "" %}
- `cpu::banks::ensure_single_bank()` стоит первой строкой {% if ota == "true" %}и в `boot`, и в
  `cpu::init`{% else %}`cpu::init`{% endif %} — до любого `Flash::new`; не переносить ниже и не убирать —
  `docs/flash.md`, «Банки flash».
{%- endif %}
- Паникёр, обработчик `HardFault` с причиной и ловушка деления — в `app`
  (`crates-cross/app/src/panic.rs`, `fault.rs`), не в `bsp`: с LTO обработчик
  попал бы в любой бинарник, линкующий `bsp`. У `target-tests` паникёр свой —
  от `embedded-test`, и библиотеку `app` тесты не линкуют; иначе в одном
  образе оказались бы два `#[panic_handler]` — `docs/clocks.md`, «Ядро: фолты
  и ловушка деления». Сброс МК — рычаг `cpu::System`.
- `app` про `embassy-stm32` не знает — ни `use`, ни строки в манифесте; ядро
  берёт напрямую (`cortex-m-rt` — точка входа и `HardFault`, `cortex-m` —
  свободные функции ядра), без обёрток в `bsp` и `cpu` — там же.
- Логирование только `defmt`; `log` в прошивке не используется.
- Флаги сброса `RCC` читает и снимает только `main` приложения — первым делом,
  до `cpu::init` (`cpu::System::take_cause`), один раз за запуск —
  `docs/diagnostics.md`, «Причина сброса».
{%- if cache != "" %}
- `cpu::cache::enable()` — в `cpu::init` сразу за `embassy_stm32::init`{% if cache contains "scb_d" %}; буфер
  DMA кладите в `#[link_section = ".dma_nc"]`{% if bdma_nc == "true" %} (BDMA — `".bdma_nc"`){% endif %}, не в обычный `static`:
  кэш данных M7 DMA не видит{% endif %} — `docs/clocks.md`, «Кэши».
{%- endif %}
{%- if cpu_freq_boost == "true" %}
- `cpu::clocks::ensure_cpu_freq_boost()` — первой строкой `cpu::init`, до
  `embassy_stm32::init` — `docs/clocks.md`, «`CPU_FREQ_BOOST`».
{%- endif %}
{%- if has_net == "true" %}
{%- if rng_irq != "" %}
- Клок блока `RNG` даёт `config()` в `crates-cross/cpu/src/cpu.rs` — меняете
  тактирование, сохраните его: без клока прошивка паникует или виснет в
  `cpu::init`. Генератор наружу из `cpu` не выходит{% if net_services contains "ssh" %}: SSH берёт байты только
  через `getrandom`{% endif %} — `docs/modules/cpu-rng.md`.
{%- endif %}
{%- endif %}
{%- if protocol == "canopen" %}
- Буфер сохранённых объектов CANopen, колбэки стека над ним и сам стек
  (`Node`) — локальные `domain::canopen::task`: `begin` получает их
  ссылками (`ctx.begin(&persisted, &mut callbacks, &mut node)`), а в цикле
  живёт `Running<'f>` — ссылки на них. Не переносить их в `static` или слот: тип
  замыкания там не назвать, а колбэки `zencan` своих данных не получают.
  Ключи `OBJECTS_KEY` и `NODE_ID_KEY` хранилища настроек заняты узлом{% if config == "true" %}, и носитель
  (`app::storage::settings(…, board.flash)`) уходит ему — хранилищем над ним (`Settings::whole`) во входе, и
  своим настройкам проекта нужен общий доступ через него{% endif %} —
  `domain::canopen`.
{%- endif %}
{%- if dfu_bank == "true" %}
- `DFU` — во втором банке: `boot` и `bsp` пишут его через `Bank2Region`, а
  символы `__bootloader_dfu_*` отсчитаны от начала банка 2; менять только
  вместе — `docs/flash.md`, «Банки flash».
{%- endif %}
{%- if config == "true" %}
- Хранилище настроек — `domain::settings` над любым async `NorFlash`, на весь
  его объём. Носитель отдаёт плата рычагом `NorFlash`
  (`app::storage::settings(…, board.flash): app::storage::ConfigFlash`): {% if config_store == "eeprom" %}EEPROM L0/L1 (доступ — `embedded_storage::Storage`, обёртку
  `adapters_hw::eeprom::Eeprom` собирает сама плата){% elsif config_store == "external" %}внешняя флеш W25Q (драйвер
  `w25q` в `cpu::external`, шина — заглушка `cpu::external::StubBus`, пока проект не
  подставит выводы){% else %}раздел `CONFIG` внутреннего
  флеша{% endif %}. Само хранилище — `Settings::whole(app::storage::settings(…, board.flash))` на compose-site
  узла-потребителя; тип — `domain::settings::Settings<app::storage::ConfigFlash>` прямо {% if graph == "true" %}в
  графе{% else %}в задаче{% endif %}{% if config_store == "eeprom" %}. EEPROM под хранилищем инвертирована: без
  этого заводские нули выглядели бы для `sequential-storage` закрытыми
  страницами{% endif %} — `docs/flash.md`.
{%- endif %}
{%- if graph == "true" %}
- У каждого узла с `watchdog:` цепочка таймаутов (период отметок < таймаут
  узла < `cpu::wdg::HW_TIMEOUT_MIN_US` минус `WATCHDOG_CHECK_EVERY`; справа —
  наименьший реальный таймаут IWDG при самом быстром LSI, а не номинал
  `HW_TIMEOUT_US`) — менять только вместе; новый узел с `watchdog:` обязан встать
  в список `const`-assert'а в `crates-cross/app/src/graph.rs` — `docs/watchdog.md`.
- Сторож запускается в прологе `spawn_all` (`= {% if ota == "true" %}boot.{% endif %}board.watchdog.arm()`), а не в
  `Board::new`{% if ota == "true" %}; в release его раньше запускает bootloader с тем же таймаутом, и путь
  от прыжка до `spawn_all` обязан в него уложиться{% endif %} — `docs/watchdog.md`.
{%- elsif ota == "true" %}
- Сторожа нет ни в `boot`, ни в приложении: зависший до `mark_booted` образ сам
  не откатится.
{%- endif %}
- Цикл исполнителя — ручной, но живёт в домене: `main` бинарника
  (`crates-cross/app/src/main.rs`{% if test_image == "true" %} и
  `src/bin/test-ota.rs` — запуск у каждого свой{% endif %}) поднимает
  `embassy_executor::raw::Executor` и отдаёт его в `domain::cpu_load::run`, а
  не `#[embassy_executor::main]`: возврат к макросу молча ломает замер
  загрузки — `docs/modules/app-cpu-load.md`, «Почему цикл исполнителя в `main`
  написан руками».
{%- if protocol_link == "true" %}
- Канал протокола — конкретный тип из `adapters-logic` над рычагом платы; строит его
  {% if graph == "true" %}привязка узла в `fragments:` графа (тип — параметр фрагмента, память —
  `static T` там же){% else %}задача протокола `crates-cross/app/src/tasks/<протокол>.rs` (рычаг —
  псевдоним `Source`, память — статики модуля){% endif %}; модуля-обёртки над каналами в
  `app` нет. Размер буфера и порт — решение `app`, `bsp` их не знает; обработчик
  протокола — не порт{% if has_protobuf == "true" %}; канал `PROTOBUF` — `ports::FrameDuplex`, ответ —
  `send_from` из своего буфера{% endif %} — `docs/modules/app.md`, «Канал протокола —
  конкретным типом там, где строится».
{%- endif %}
{%- if net_services contains "rest" %}
- Токен REST API — `rest-token.txt` в корне проекта: создаёт `cargo xtask`
  (`secrets::ensure`), и он **коммитится**, а не уходит в `.gitignore` —
  README, «REST API». Число соединений — `HTTP_CONNECTIONS` в `[env]`; пул
  `HTTP[{{ http_connections }}]` в `graph.rs` — литерал того же числа (`const`-assert там же):
  правите руками число — правьте и литерал.
{%- endif %}
{%- if net_services contains "ssh" %}
- Консоль SSH (`domain::ssh`, узел `SSH`): вход — по паролю консоли (ниже){% if ssh_host_key == "file" %}; ключ
  хоста — `ssh-host-key.bin`: создаёт `cargo xtask` (`secrets::ensure`), и он
  **коммитится**{% endif %} — README, «Консоль SSH».{% if ssh_host_key == "config" %}
  Ключ хоста плата создаёт при первом старте (ключ настроек
  `domain::ssh::HOST_KEY_ID`) — хранилище настроек забирает узел `SSH`, своим
  настройкам проекта нужен общий доступ через него.{% endif %} Случайность `sunset`
  берёт через `getrandom` (`docs/modules/cpu-rng.md`): без бэкенда ключи сессий
  предсказуемы. Код `sunset` — около 165 KiB, отсюда порог раздела приложения в
  генерации (`SSH_MIN_PARTITION`).
{%- endif %}
{%- if has_cli == "true" %}
- Консоль `cli` (узел `CONSOLE`, `domain::console::CONSOLE_FRAG`) — одна на
  проект и вместо SSH: второй `cli` или SSH рядом с ней генерация не даёт. Поток
  консоли — рычаг платы, слот `IO` — `local` (`RefCell` в `shell` делает future
  `!Send`). Порог раздела приложения — `CLI_MIN_PARTITION` в генерации — README,
  «Консоль `cli`».
{%- endif %}
{%- if has_console == "true" %}
- Вход в консоль — всегда по паролю, способа без пароля нет. Пароль —
  имя проекта плюс `00`; `post-script.rhai` при генерации кладёт в
  `crates-host/domain/src/console/password.rs` соль и хэш, файлов
  `console-password.*` нет. В прошивку попадает только хэш
  (`domain::console::PASSWORD`) — README, «Пароль консоли».
{%- endif %}
{%- if net_services contains "mqtt" %}
- Брокер MQTT (`domain::mqtt`, узел `MQTT`) — `mqtt.toml` в корне проекта:
  создаёт `cargo xtask` (`secrets::ensure`), он **коммитится**, вшивает его
  `crates-cross/app/build.rs` (README, «Клиент MQTT»). Паузы перед попытками
  `dial` держит клиент `domain::mqtt::Tcp`{% if ota == "true" %}; клиент входа `CMD` узла OTA — номер `{{ mqtt_ota_client }}`{% endif %}; доступ к `cmd/` —
  только ACL брокера — `docs/modules/app-mqtt.md`.
{%- endif %}
{%- if graph == "true" %}
- `#![allow(dead_code)]` в начале `crates-cross/app/src/graph.rs` — не
  украшение, а условие `-D warnings`: файл целиком генерируемый, а
  `*_receiver()`/`provide_*`/`*_take()` в свежем проекте никто не зовёт, потому
  что подписчиков нет. Снимать allow нельзя, пока у графа нет читателей; писать
  в `graph.rs` свою логику — тоже.
{%- endif %}
- `Board` отдаёт рычаги платы — объекты под трейтами — и данные о чипе
  (`cpu::CpuInfo`) и ничего не настраивает: ни `Peripherals`, ни периферии
  ядра, ни `Clocks` в полях нет; протоколов приложения над рычагами и их буферов
  в `bsp` нет — их строит `app`. Заглушка периферии до драйвера живёт в модуле
  своего транспорта (`cpu::com`, `cpu::can`, `bsp::usb`, `bsp::ethernet`,
  `cpu::external`) —
  `docs/architecture.md`, «`Board` отдаёт рычаги платы, а не периферию и не протоколы».
- `bsp` ничего не инициализирует сверх подъёма HAL: конструкторы зовутся `new`
  и только создают объекты; всё, что запускает железо{% if graph == "true" %} (`arm()` у сторожа){% endif %},
  делает тот, кто этим железом распоряжается. Исключения — `ensure_*` для
  option bytes и `cpu::cache::enable()` (кэши чипа) — `docs/clocks.md`{% if external_flash == "true" %}; и опознание
  внешней флеши в `cpu::external::init` (ниже){% endif %}.
{%- if external_flash == "true" %}
- Внешняя флеш — W25Q, драйвер `w25q` (hw-drivers, `rev` закреплён) в
  `cpu::external` — `docs/modules/cpu-external.md`:
  - шина под ним — заглушка `cpu::external::StubBus`, пока плата не подставит
    свою (рецепт — там же);
  - микросхему опознаёт `cpu::external::init` (`init` драйвера — до 2 с, если
    она дотирает стирание), ждёт таймерами `embassy_time`, поэтому его зовёт
    первая задача исполнителя (`start` в `main.rs`{% if test_image == "true" %} и `bin/test-ota.rs`{% endif %} —
    `crates-cross/app/src/`, и `boot`), а не `block_on` до неё — там таймер
    паникует{% if graph == "true" %}; путь до `spawn_all` обязан уложиться в таймаут сторожа{% endif %};
  - не прошёл `init` или микросхема меньше конца разделов (символ `memory.x`
    `__ext_flash_end`, `app::layout::ext_flash_end`) — строка в лог, флеш
    отказывает, а не паникует.
{%- endif %}
- `Board::new()` отдаёт один `Board`{% if has_usb == "true" or has_net == "true" %}; пары, которые нельзя собрать порознь
  ({% if has_usb == "true" %}`bsp::usb::<транспорт>::Usb { device, cdc }`{% if has_net == "true" %}, {% endif %}{% endif %}{% if has_net == "true" %}`bsp::ethernet::Net { runner, stack }`{% endif %}), собирает плата{% endif %}.
  {% if graph == "true" %}Граф берёт {% if ota == "true" %}`boot: boot: Boot;` (плата и свойства образа){% else %}`boot: board: bsp::Board;`{% endif %} и делит по полям{% else %}Поля делит `app::spawn_all(spawner, board{% if ota == "true" %}, IMAGE{% endif %})`{% endif %}. Не делать поля
  `Board` `Option`{% if has_usb == "true" or has_net == "true" %} и не передавать половину пары через `static`{% endif %} — там же.
{%- capture bsp_deps %}{% if flash_page == "true" %}, `flash-page`{% endif %}{% if has_usb == "true" or has_net == "true" or config_store == "eeprom" %}, обёртки `adapters-hw`{% endif %}{% endcapture %}
- `cpu` зависит от HAL и `ports`; `bsp` — от `ports` и того, из чего собирает
  свои рычаги{% if bsp_deps != "" %} ({{ bsp_deps | remove_first: ", " }}){% endif %}, но не от `domain`: входы узлов из полей `Board`
  заполняет compose-site в `app` — `docs/architecture.md`, «Адаптеры делятся по
  одному признаку — нужен ли чип».
- Liquid в корневом workspace (все его члены и корневой `Cargo.toml`) — только
  внутри комментариев и строковых литералов: в репозитории шаблона эти крейты
  компилируются целиком — `docs/architecture.md`.
- Новую зависимость для `cross` нельзя считать рабочей на тёплом кеше — проверять
  `rm -rf crates-cross/target && cargo xtask build` (кеш прошивки — в
  `crates-cross/target`, а не в корневом `target`) — `docs/conventions.md`.

## Карта документации

«Почему так решено» — по темам, не здесь: `docs/README.md`.{% if ota == "true" or net_services contains "mqtt" %} Исключения: {% if ota == "true" %}`boot/` описан в `README.md` и `docs/ota.md`{% endif %}{% if ota == "true" and net_services contains "mqtt" %}, {% endif %}{% if net_services contains "mqtt" %}`app-mqtt.md` — в `docs/modules/` без `include_str!`{% endif %}.{% endif %}

## Перед тем как отчитаться

Не сообщать о завершении задачи, пока все четыре команды из «Порядок проверки
перед коммитом» не прошли (`EXIT=0`) — по одной: так видно, какая именно упала.
В репозитории самого шаблона `lint cross` и `build` невыполнимы (Liquid в
`crates-cross`): вместо них — `template-check`, уровень по `MAINTAINING.md`,
«Какой уровень когда».
