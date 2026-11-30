# {{project-name}}

Прошивка для `{{chip}}` на Rust (`no_std`, [Embassy](https://embassy.dev)), созданная
из шаблона [rust-embedded-template](https://github.com/Sergycb/rust-embedded-template):
трёхэтапное тестирование и одна точка входа для сборки, тестов и проверок —
`cargo xtask`. Состав проекта и раскладка памяти выбраны при генерации.
{%- comment %}

Ниже — введение самого шаблона: в сгенерированный проект оно не попадает.

`cargo-generate` шаблон для embedded-проектов на STM32 (Rust, `no_std`, [Embassy](https://embassy.dev)),
с трёхэтапной моделью тестирования и единой точкой входа для сборки/тестов через `xtask`.

```sh
cargo install cargo-generate --locked   # нужна 0.26 или новее
cargo generate --git https://github.com/Sergycb/rust-embedded-template
```

Сначала вопросы про CI-провайдера и адрес git-репозитория `rust-lib` (в шаблон он не
зашит — задаётся при генерации, см. «Быстрый старт»), затем каскадный выбор конкретного STM32. Потом вопросы о составе проекта по порядку, и каждый предлагает
только то, что для выбранного чипа возможно: чего у чипа нет, в меню не показывается.
Положили на внешнюю флеш OTA или настройки — генерация спросит ещё адрес git-репозитория
`hw-drivers` (драйвер W25Q).
OTA или раздел настроек, которые на чип не помещаются по памяти, остаются в меню с пометкой
«DOES NOT FIT»: выбрав их, вы получаете ручную раскладку памяти (`memory.x` и числа в
`[env]` заполняете сами). Транспорт, которому по оценке не хватит RAM, помечается
«DOES NOT FIT in RAM» — это лишь предупреждение. Скриптам и CI подходит `--define` с ответами на те же
вопросы: он строгий — опечатка и невозможное для чипа значение дают ошибку с
объяснением, а не подстановку. По выбранному чипу шаблон сам подставит идентификаторы
`probe-rs`/`embassy-stm32`, целевой triple, фичу банковой схемы и — главное — посчитает
раскладку памяти: разделы flash и RAM по реальным границам секторов вашего чипа. Подробности — в MAINTAINING.md.
{%- endcomment %}

## Быстрый старт

Часть зависимостей — `supervisor`{% if graph == "true" %}, `watchdog`{% endif %}{% if ota == "true" and graph != "true" %}, `sync-request`{% endif %} — git-крейты
[rust-lib]({{rust_lib}}) (адрес выбирается по `ci`/`library_source`; форк —
`--define rust_lib=…`): без доступа к этому репозиторию проект не соберётся ни
локально, ни в CI, если источник приватный; публичному зеркалу доступ не нужен.{% if ci == "github" %}
Приватному источнику в `.github`-джобах нужен секрет `RUST_LIB_TOKEN` (см.
[docs/development.md](docs/development.md)).{% elsif ci == "gitlab" %} Приватному источнику в
`.gitlab-ci.yml` нужен `RUST_LIB_TOKEN` и шаг `insteadOf` — шаблон его не
добавляет.{% endif %}{% if external_flash == "true" %} Драйвер внешней
флеши `w25q` — git-крейт из [hw-drivers]({{hw_drivers}}), адрес — по тому же
`ci`/`library_source`: без доступа к нему проект тоже не соберётся.{% endif %}

```sh
cargo xtask setup        # тулчейн, probe-rs, flip-link и cargo-плагины (CI и ручные)
cargo xtask lint         # проверить, что окружение на месте
cargo xtask test host    # тесты domain — железо не нужно
cargo xtask build        # собрать прошивку{% if ota == "true" %}; первая сборка создаёт ключи подписи — без них bootloader не примет ни одного образа{% endif %}

# дальше нужна плата, подключённая через отладочный пробник:
cd crates-cross
{%- if ota == "true" %}
cargo flash -p boot --release --chip {{chip}}   # bootloader (всегда release), первым
{%- endif %}
cargo run -p app                    # прошить приложение и смотреть defmt-лог
```

Первые сборки создадут lock-файлы — корневой `Cargo.lock`, `crates-cross/Cargo.lock`
и (после `cargo xtask pins`) `crates-host/chip-info/Cargo.lock` — **закоммитьте их**,
а не принимайте за мусор сборки.
Из шаблона они не приезжают намеренно: состав зависимостей зависит от ответов при
генерации, и один файл на все варианты был бы
неверен для остальных{% if ci != "none" %} — а `cargo fetch --locked` в CI на таком падает. Пока lock не
закоммичен, CI резолвит версии заново на каждом прогоне и говорит об этом
предупреждением{% endif %}.

Свежесгенерированный проект собирается и запускается как есть: `main` в `crates-cross/app/src/main.rs` поднимает
`Board`, печатает версию и коммит, из которого собран образ, и
{%- if graph == "true" %} спавнит граф задач — узел `HEARTBEAT`,
который сообщает о старте и ждёт, и узел `CPU_LOAD`, который меряет загрузку
процессора. Это каркас: оба уже стоят в графе под сторожем, и дописывать
свою работу вы будете внутрь `HEARTBEAT`, а не с нуля. Загрузку же читать уже вам:
`CPU_LOAD` только публикует процент (`crates-host/domain/src/cpu_load.rs`).
{%- else %} спавнит задачи: замер загрузки процессора `CPU_LOAD`, который
пишет процент в лог (`crates-host/domain/src/cpu_load.rs`), и узлы проекта —
`tasks::spawn_all` (`crates-cross/app/src/tasks.rs`, подмодуль на задачу над
`domain::*::task`). Сторожа и перезапусков нет: узлы не падают, а зависший
остаётся зависшим.
{%- endif %}

Цикл исполнителя в `main` приложения поднят руками, а не макросом
`#[embassy_executor::main]`, — ради того самого измерения
(`crates-host/domain/src/cpu_load.rs`).

Наполнять проект — в таком порядке:

| Что | Где | Зачем |
|---|---|---|
| Распиновка платы | `crates-cross/cpu/src/wiring.rs` | `assign_resources!` разложит `Peripherals` по именованным группам — из них `cpu` соберёт драйверы; наружу уходит не периферия, а объект платы под трейтом (`docs/hardware.md`) |
{%- capture app_mods %}{% if net_services != "" %}, `net`{% endif %}{% if graph == "true" %}, `graph.rs`{% else %}, `tasks`{% endif %}{% endcapture %}
| Сборка адаптеров | `crates-cross/app/src/` ({{ app_mods | remove_first: ", " }}) | типы и буферы каналов протоколов и служб{% if ota == "true" or config == "true" %}; {% if ota == "true" %}адаптер обновления{% if config == "true" %} и {% endif %}{% endif %}{% if config == "true" %}хранилище настроек{% endif %} над кусками флеша платы — их тип назван прямо во входе узла{% endif %} |
{%- if graph == "true" %}
| Граф задач | `crates-cross/app/src/graph.rs` | `supervisor_graph!`: порядок старта, watchdog, обмен между задачами |
{%- endif %}
| Логика и узлы | `crates-host/domain/` | всё, что не про регистры: протоколы, конфигурация, а также объявления узлов (`supervisor_fragment!`) и их работа ({% if graph == "true" %}`domain::heartbeat::task`, `domain::cpu_load::task` — циклы и typestate-состояния на контексте узла{% else %}циклы и typestate-состояния на контексте узла{% endif %}) — тестируется на хосте; логика вне задач — функции над портами |
{%- if adapters_hw == "true" %}
{%- capture hw_list %}{% if has_usb == "true" %}, устройство USB с потоком CDC ACM над `embassy-usb` (`adapters_hw::usb`){% endif %}{% if has_net == "true" %}, стек `embassy-net` с фоновой работой (`adapters_hw::net`){% endif %}{% if config_store == "eeprom" %}, EEPROM как `NorFlash` (`adapters_hw::eeprom`){% endif %}{% endcapture %}
| Обёртки над железом без чипа | `crates-host/adapters-hw/` | то, из чего `bsp` собирает рычаги, когда чип не нужен{% if hw_list != "" %}: {{ hw_list | remove_first: ", " }}{% endif %}; заглушки платы (`stub`) и фейки host-тестов (`fake`) — модулями рядом с тем, что они подменяют |
{%- endif %}
{%- if adapters_logic == "true" %}
{%- capture logic_list %}{% if cobs_used == "true" %}, кадрирование потока COBS + CRC (`adapters_logic::cobs`){% endif %}{% if protocol == "modbus" %}, протокол Modbus и каналы (`adapters_logic::modbus`){% endif %}{% if has_net == "true" %}, транспорты над сокетами `embassy-net` (`adapters_logic::net`){% endif %}{% endcapture %}
| Реализации портов | `crates-host/adapters-logic/` | реализации трейтов `ports`, когда их несколько: {{ logic_list | remove_first: ", " }} — тестируется на хосте |
{%- endif %}
{%- if protocol == "protobuf" %}
| Схема protobuf | `crates-host/proto/` | `.proto` и типы, сгенерированные `micropb-gen` в `build.rs` (схему разбирает `protox`, системный `protoc` не нужен); пример — конверт `Request`/`Response` с `request_id`, проект заменяет своим. Обрабатывает узел `domain::PROTOBUF_FRAG`: `domain::protobuf::Service` разводит команды по обработчикам `domain::protobuf::service`{% if ota == "true" %} и `domain::protobuf::service::OtaHandler`{% endif %} |
{%- endif %}
{%- if protocol == "canopen" %}
| Описание устройства CANopen | `crates-host/canopen/` | `device.toml` — идентичность, PDO, объекты приложения; `build.rs` (`zencan-build`) генерирует из него словарь объектов и `static`-объекты узла (`NODE_MBOX`, `NODE_STATE`, `OD_TABLE`), которые compose-site передаёт узлу `domain::CANOPEN_FRAG`; пример — проект заменяет своим |
{%- endif %}

Первый свой узел — от модуля в `domain` до {% if graph == "true" %}записи в графе{% else %}модуля задачи в `app`{% endif %} и теста на хосте —
по шагам в `docs/development.md`.

{% if graph == "true" %}Граф и модули{% else %}Модули{% endif %} `cpu` и `bsp` уже содержат рабочие примеры в doc-комментариях.

`cpu::init()` — единственное место, где начинается владение железом: он поднимает
HAL и отдаёт `Cpu`. `Board::new(cpu)` раскладывает его по полям, а наружу плата
отдаёт не периферию, а рычаги платы — объекты под трейтами{% if has_usb == "true" or has_net == "true" %} (пары, которые порознь
не собрать, — {% if has_usb == "true" %}USB-устройство с потоком CDC{% if has_net == "true" %} и {% endif %}{% endif %}{% if has_net == "true" %}сетевой стек с его фоновой работой{% endif %}, — собранными){% endif %}.
Протоколы приложения над ними строит `app`{% if protocol_link == "true" or has_app_net == "true" %} ({% if protocol_link == "true" %}{% if graph == "true" %}`crates-cross/app/src/graph.rs`{% else %}`crates-cross/app/src/tasks/`{% endif %}{% if has_app_net == "true" %}, {% endif %}{% endif %}{% if has_app_net == "true" %}`crates-cross/app/src/net.rs`{% endif %}){% endif %}, и
ни приложение, ни домен про регистры не знают — `embassy-stm32` нет даже в
манифесте `app`. Подробно — docs/architecture.md, «`Board` отдаёт рычаги платы,
а не периферию и не протоколы».
{%- if graph == "true" %}

Сторож (`board.watchdog`) отдаётся собранным, но не запущенным; запускает его
инициализатор блока `watchdog:` в самом графе (`= board.watchdog.arm()`), и
забыть запуск компилятор не даст. Почему так — `docs/hardware.md`.
{%- endif %}

## Структура проекта

Два Cargo workspace: `crates-host/` собирается под хост, `crates-cross/` — под target
прошивки; третий, `chip-info`, стоит особняком. Почему так и где что лежит —
[docs/architecture.md](docs/architecture.md).

Дальше по тексту `domain` и `cross` — это имена крейта и воркспейса, а `crates-host/` и
`crates-cross/` — каталоги, в которых они лежат:

```
├── crates-host/          # Всё, что собирается под хост
│   ├── domain/            # Бизнес-логика, no_std
│   ├── ports/             # Все трейты проекта и форматы, общие с реализацией
{%- if adapters_hw == "true" %}
│   ├── adapters-hw/       # Обёртки над железом без чипа, драйверы-заглушки
{%- endif %}
{%- if adapters_logic == "true" %}
│   ├── adapters-logic/    # Реализации портов, когда их несколько
{%- endif %}
{%- if flash_page == "true" %}
│   ├── flash-page/        # Страница стирания раздела (общая у bsp и boot)
{%- endif %}
{%- if has_canopen == "true" %}
│   ├── canopen/           # Словарь объектов CANopen
{%- endif %}
{%- if has_protobuf == "true" %}
│   ├── proto/             # Сообщения protobuf
{%- endif %}
│   ├── host-target-tests/ # Тесты, гоняющие хост против прошитого устройства
│   ├── xtask/             # Единая точка входа для сборки, проверок и тестов
│   └── chip-info/         # Справочник по чипу (`cargo xtask pins`), свой workspace
├── Cargo.toml            # Корневой workspace: все крейты crates-host/, кроме chip-info
├── docs/                 # три руководства: архитектура, железо, разработка
│
└── crates-cross/         # Отдельный workspace, аппаратная часть (thumbv7em-none-eabihf и т.п.)
    ├── .cargo/config.toml # target, раннер probe-rs, [env]: числа раскладки для компилятора
    ├── app/               # Основная прошивка (bin)
{%- if ota == "true" %}
    ├── boot/              # Bootloader (bin, embassy-boot)
{%- endif %}
    ├── bsp/               # Board support package (lib)
    ├── target-tests/      # Тесты, исполняемые прямо на устройстве
    └── Cargo.toml
```

`domain` не входит в workspace `cross` (у него другой target) и подключается туда
path-зависимостью; почему границы такие — [docs/architecture.md](docs/architecture.md).

## Архитектура и когда что применять

Границы `domain`/`cross`, слои, «куда класть код», адаптеры и порты, `chip-info` и
`pins` — [docs/architecture.md](docs/architecture.md). Настройки во flash{% if ota == "true" %},
обновление прошивки и подпись образа{% endif %} — [docs/hardware.md](docs/hardware.md),
выпуск релиза по тегу — [docs/development.md](docs/development.md).

## Трёхэтапное тестирование

Этапы `host`, `target` и `host-target`, граница между ними и то, что из этого запускает CI —
[docs/development.md](docs/development.md).

{%- if interface != "none" %}

## Связь и службы

Протокол, транспорты, REST, SSH, консоль и MQTT — [docs/development.md](docs/development.md).
{%- endif %}

## Тактирование: дамп при старте и контракт платы

Дамп частот, `EXPECTED_SYS_HZ`, кэши и пороги — [docs/hardware.md](docs/hardware.md).

## Команды `xtask`

```
cargo xtask setup                  # тулчейн, probe-rs-tools, flip-link, cargo-плагины (CI и ручные)
cargo xtask build                  # cross: debug + release{% if ota == "true" %}, app.bin, размер (в т.ч. зона bootloader), подпись{% else %}, размер{% endif %}
{%- if ota == "true" %}
cargo xtask sign                   # подписать уже собранный app.bin (так подписывает релиз)
{%- endif %}
cargo xtask lint [cross]           # fmt --check + clippy -D warnings (host или cross; у host ещё cargo doc)
cargo xtask test [host|target|host-target|all]
cargo xtask pins [БЛОК|ПИН]        # справочник по чипу
cargo xtask panic-info             # причина последнего падения, снятая с платы
```

Ошибка у `cargo xtask test` без этапа — намеренная: в скрипте это не должно выглядеть
как пройденные тесты.

Отдельной команды прошивки нет: это `cargo flash`/`cargo run` в `crates-cross` (см.
«Быстрый старт»). Этапы `test target` и `test host-target` заливают нужные образы
сами{% if ota == "true" %}, сначала bootloader{% endif %} (`host-target` — только если есть пробник), и оба оставляют на
плате рабочую прошивку — release{% if ota == "true" %}-пару bootloader со сторожем и `app`: `test target`
гоняет тесты над bootloader'ом без сторожа (`no-watchdog`) и после них, даже упавших,
заливает пару{% else %} `app`: `test target` после тестов, даже упавших, заливает её{% endif %}. `test all` эту заливку
пропускает — её тут же делает `test host-target`, — так что каждый образ шьётся по разу.
Начало образа приложения с началом раздела из `memory.x` сверяют `build` и каждая
заливка рабочей прошивки из `xtask`, а `test host-target` — всегда, и без пробника тоже
(это проверка сборки). Сам тестовый образ `test target` заливает через `probe-rs run`
без этой сверки, а то, что `memory.x` тестов совпадает с `memory.x` приложения,
проверяет `lint cross`.

Здесь только то, что одной командой `cargo` не делается: две сборки подряд, два
воркспейса с разными наборами флагов, прошивка{% if ota == "true" %} в правильном порядке (сначала
bootloader){% endif %}, тесты, которым нужна залитая плата. Всё остальное про устройство —
напрямую через `probe-rs`, он и так стоит:

```sh
probe-rs attach --chip {{chip}} crates-cross/target/{{target}}/debug/app   # defmt-лог живой платы
probe-rs reset --chip {{chip}}
probe-rs erase --chip {{chip}} --connect-under-reset              # снять плату, зациклившуюся на панике
```

После прерванного OTA в `BOOTLOADER_STATE` может остаться `Swap`: `cargo
flash`/`cargo run` его не стирают и bootloader обменяет залитый образ с прежним
`DFU`. Перед такой прошивкой — `probe-rs erase --connect-under-reset`.

`build` не только собирает: он печатает, сколько release-образ занимает от раздела, в
который линкуется (`app: 12.8 KiB из 128.0 KiB {% if ota == "true" %}ACTIVE{% else %}FLASH{% endif %} (10.0%)`){% if ota == "true" %}, кладёт рядом с ELF сырой
`app.bin` для доставки по OTA и создаёт при первой сборке
ключевую пару и подписывает образ (почему одной сборкой — `docs/hardware.md`){% endif %}.

### `pins`: справочник по чипу

`pins` отвечает на три вопроса, на которые компилятор ответить не может: какие выводы
вообще умеют нужный сигнал, не занимаете ли вы отладочный порт или выводы кварца, и от
чего тактируется блок. Всё остальное про распиновку проверяют типы — `SpiSck<SPI1>`
для чужого пина не реализован, а `Peri` не `Copy`, поэтому один вывод нельзя отдать
двум задачам, — поэтому генерации распиновки здесь нет и не планируется.

```sh
cargo xtask pins                  # какие блоки на этом чипе вообще имеют выводы
cargo xtask pins SPI1             # выводы с AF, DMA-каналы, источник тактирования, прерывания
cargo xtask pins PA9              # что умеет конкретный вывод
cargo xtask pins I2C1 --snippet   # заготовка bind_interrupts! и assign_resources!
cargo xtask pins --check          # не занят ли распиновкой отладочный порт
```

`--snippet` печатает (именно печатает, а не пишет файл) готовый к вставке фрагмент с
правильными типами обработчиков прерываний — там, где ошибиться легче всего: у `I2C`
обработчика два и они разные (`EventInterruptHandler` и `ErrorInterruptHandler`), у
FDCAN свои `IT0`/`IT1`, а у `SPI` и таймеров их нет вовсе. Выводы подставляются
реальные, свободные — служебные уезжают в конец списка альтернатив.

`--check` — единственная проверка распиновки, которую не делает компилятор: заняли
`PA13`/`PA14` — команда завершается ошибкой (после прошивки плата перестанет отвечать
пробнику), заняли выводы кварца, MCO или JTAG — предупреждает, но не падает: на вашей
плате кварца может и не быть.

Данные — из `stm32-metapac`, то есть из того же `stm32-data`, по которому
`embassy-stm32` генерирует свои типы: разойтись справочник и компилятор не могут.
Живёт это в отдельном крейте `crates-host/chip-info/` со своим `[workspace]`, потому что чип там
выбирается Cargo-фичей, подставляемой при генерации. Сменили чип в `crates-cross/Cargo.toml` —
поправьте фичу и в `crates-host/chip-info/Cargo.toml`; команда предупредит о расхождении, но
данные покажет старые.

## Что происходит при падении

Паникёр по профилю, регион `PANIC`, причина сброса и что делать с зависшей платой —
[docs/hardware.md](docs/hardware.md).

## Инструменты и зависимости

Что ставит `cargo xtask setup`, ручные инструменты, проверки документации и обновление
зависимостей — [docs/development.md](docs/development.md).
