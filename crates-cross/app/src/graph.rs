//! Граф узлов проекта — единственное место, где появляются задачи.
//!
//! `supervisor_graph!` разворачивает файл в приватный модуль библиотеки;
//! наружу `lib.rs` отдаёт `spawn_all`{% if ota == "true" %} и `boot:`-объект `Boot`{% endif %}. Задача `start`
//! бинарника отдаёт ему плату{% if ota == "true" %} и свойства образа{% endif %}.
//!
//! **Узел.** `instance!(ИМЯ, тело, ТипCtx, выражение-контекста, атрибуты…)` —
//! имя, задача из `domain`, тип и значение её единственного аргумента. Что
//! узел делает, решает `domain`; граф говорит только «кто на каком
//! исполнителе и в каком порядке». Блок `{ … }` после `instance!` держит
//! `static`-ы узла: они эмитятся модулем с его именем, и другие узлы берут их
//! по пути (`OTA::CMD`, `CPU_LOAD::PERCENT`).
//!
//! **Блоки.** `boot:` — тип объекта, из которого контексты берут поля
//! частичным move; `watchdog:` — аппаратный сторож, тикер `WATCHDOG_CHECK_EVERY`
//! и `observe:`. Порядок фиксированный: `boot:` → `watchdog:` → `instance!`.
//!
//! **Инвариант.** Голый `spawner.spawn(..)` рядом с графом заводит вторую,
//! неуправляемую ветку — без `deps:` и `watchdog:`. Сторож взводится в прологе
//! `spawn_all`, до спавна узлов, поэтому отказ спавна — паника, а не `let _ =`:
//! железо уже тикает, а кормить его некому. Своя логика сюда не пишется — она
//! в `domain`.
//!
//! **Куда смотреть.** `docs/architecture.md` (контекст узла), `docs/hardware.md`
//! (сторож и цепочка таймаутов), `domain` (сами узлы).
// `pub fn`, модули узлов и их статики — ручки для проекта; подписчиков у
// `PERCENT` нет, и без `allow` свежий проект ронял бы `cargo xtask lint cross`
// на `-D warnings` там, где ничего не сломано.
#![allow(
    dead_code,
    reason = "граф генерируется целиком: часть статиков и функций без читателей, пока нет подписчиков"
)]

{%- comment %} Плата — `boot:`-объект графа целиком, а с OTA — его поле `board`: рядом едут свойства образа (`Boot`). {% endcomment %}
{%- if ota == "true" %}{% assign board = "board.board" %}{% else %}{% assign board = "board" %}{% endif %}
{%- capture device %}domain::device::DeviceInfo {
                        chip: {{ board }}.cpu_info.chip,
                        uid: {{ board }}.cpu_info.uid,
                        flash_size: {{ board }}.cpu_info.flash_size,
                        sys_hz: {{ board }}.cpu_info.sys_hz,
                    }{% endcapture %}
{%- capture app_info %}domain::device::AppInfo {
                        version: {% if ota == "true" %}board.image.text{% else %}crate::build::PKG_VERSION{% endif %},
                        commit: crate::build::SHORT_COMMIT,
                        reset: crate::panic::reset_cause(),
                        last_panic: crate::panic::last()
                            .map(|message| domain::device::panic_brief(message, domain::device::PANIC_BRIEF)),
                    }{% endcapture %}
use defmt::{info, warn};
{%- if ota == "true" or has_modbus == "true" or has_protobuf == "true" or has_canopen == "true" or has_cli == "true" or net_services contains "rest" or net_services contains "ssh" or net_services contains "mqtt" %}
use static_cell::StaticCell;
{%- endif %}
// Мьютекс и примитивы `embassy-sync` 0.9 — через `supervisor`: своя копия
// `embassy-sync` у прошивки 0.8 (её держат `embassy-embedded-hal` и
// `embassy-boot`), а службы `sync-request` и `Watch` требуют 0.9. Путь через
// `__private` гарантирует ту же версию, с которой собрана библиотека.
use supervisor::__private::embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex as SyncMutex;
use supervisor::__private::embassy_sync::watch::Watch;
use supervisor::{Duration, Liveness, supervisor_graph};

supervisor_graph! {
    // Узлы приезжают из `domain` (docs/architecture.md, «Узлы: контекст в
    // `domain`, объявление в графе»), а здесь остаётся то, что знает про
    // железо: `boot:`-объект,
    // блок `watchdog:` и список `instance!`. Растёт проект — растёт список.
    {%- if ota == "true" %}
    //
    // `Boot` — плата и свойства образа: их отдаёт задача `start` бинарника
    // {%- if test_image == "true" %}, у рабочего и тестового образа они свои{% endif %}.
    // Параметр `spawn_all` называется `board` (так его называет макрос),
    // поэтому плата в контекстах — `board.board`.
    boot: Boot;
    {%- else %}
    boot: crate::Board;
    {%- endif %}

    watchdog: cpu::wdg::BoardWatchdog = {{ board }}.watchdog.arm(),
        check_every: WATCHDOG_CHECK_EVERY, observe: report_liveness;

    // Каркас под работу вашего устройства. `heartbeat` — отметка у сторожа,
    // её связывает атрибут `watchdog:`; больше у узла ничего нет.
    instance!(HEARTBEAT, ::domain::heartbeat::task, ::supervisor::Heartbeat, heartbeat,
        watchdog: ::domain::heartbeat::WATCHDOG observe);

    // Узел `CPU_LOAD` меряет загрузку процессора. Вход — счётчик тиков сна,
    // который ведёт ручной цикл исполнителя в `main` бинарника
    // (crates-host/domain/src/cpu_load.rs). `PERCENT` объявлен явно, одним
    // местом: подписчика в шаблоне нет, и первым его займёт тот, кто первым
    // позовёт `CPU_LOAD::PERCENT.receiver()`. Само значение в лог не идёт —
    // читатель должен быть, иначе процент некуда девать.
    instance!(CPU_LOAD, ::domain::cpu_load::task, ::domain::cpu_load::CpuLoadCtx,
        ::domain::cpu_load::CpuLoadCtx {
            sleep_ticks: ::domain::cpu_load::sleep_ticks(),
            heartbeat,
            percent: CPU_LOAD::PERCENT.sender(),
        },
        watchdog: ::domain::cpu_load::WATCHDOG observe)
    {
        static PERCENT: Watch<SyncMutex, u8, 1> = Watch::new();
    }
    {%- if ota == "true" %}

    // Узел OTA: адаптер обновления над разделами, которые строит
    // `crate::storage::ota` из ручек чипа, сброс МК `cpu::System` и свойства
    // этого образа из `board.image` (защита от отката: образ не новее неё узел
    // отвергает). Образ узел принимает командами на вход `CMD`
    {%- if has_modbus != "true" and has_protobuf != "true" and has_canopen != "true" %}: клиента
    // (`::domain::ota::Client` над `ota_cmd_requester()`) получает ваш
    // протокол — без него узел только подтверждает образ
    {%- else %} — их шлют узлы протоколов ниже, каждый со своим номером
    // транспорта (сессию приёма держит один клиент, остальным — `Busy`)
    {%- endif %}{% if has_canopen == "true" %}; узлы CANopen — на вход `ASK`, не дожидаясь
    // исхода{% endif %}. Алгоритм обновления — в `domain::ota`.
    //
    // `ready` — образ подтверждён (или попытка была): стирания `STATE` при
    // старте в этом запуске уже не будет (см. `begin`), и этого ждут узлы с
    // `deps: [OTA ready]`.
    //
    // `FLASH` — `StaticCell`, потому что задача живёт вечно и держит вход
    // ссылкой: инициализатор вычисляется в прологе `spawn_all`, частичным
    // move забирая `flash` из платы. `CMD` и `ASK` — службы «запрос — ответ»
    // (`sync-request`): протокол получает исход именно своей команды, а
    // CANopen шлёт, не дожидаясь исхода.
    instance!(OTA, ::domain::ota::task,
        ::domain::ota::OtaCtx<
            'static,
            ::domain::ota::Updater<crate::storage::Ota>,
            cpu::System,
        >,
        ::domain::ota::OtaCtx {
            flash: OTA::FLASH.init(::domain::ota::Updater::new(crate::storage::ota(
                {{ board }}.flash{% if external_flash == "true" %}, {{ board }}.ext_flash_bus{% endif %}
            ))),
            reboot: cpu::System,
            running_version: board.image.version,
            // `confirmed` — из свойств образа бинарника{% if test_image == "true" %}: тестовый
            // `test-ota` начинает «уже подтверждённым» и `mark_booted` не
            // зовёт, следующий сброс его откатывает (`cargo xtask test
            // host-target`, docs/hardware.md){% endif %}.
            confirmed: board.image.confirmed,
            cmd: OTA::CMD.server().expect("вход CMD узла OTA занят"),
            ask: OTA::ASK.server().expect("вход ASK узла OTA занят"),
            ready,
        },
        ready)
    {
        static FLASH: StaticCell<::domain::ota::Updater<crate::storage::Ota>> =
            StaticCell::new();
        static CMD: ::sync_request::RpcService<
            ::domain::ota::Mutex,
            ::domain::ota::Request,
            ::domain::ota::Reply,
            { ::domain::ota::CMD_BYTES },
            { OTA_CMD_PARKED },
        > = ::sync_request::RpcService::new();
        {%- if has_canopen == "true" %}
        // Очередь `ASK` — сумма квот рёбер: одно ребро узла CANopen, одна
        // команда в нём.
        static ASK: ::sync_request::ask::AskService<
            ::domain::ota::Mutex,
            ::domain::ota::Request,
            ::domain::ota::Reply,
            1,
            1,
            { ::domain::ota::CMD_BYTES },
        > = ::sync_request::ask::AskService::new();
        {%- else %}
        // Спрашивающих нет: служба нужна ради `server()`, а он ничего не
        // резервирует.
        static ASK: ::sync_request::ask::AskService<
            ::domain::ota::Mutex,
            ::domain::ota::Request,
            ::domain::ota::Reply,
            0,
            0,
            { ::domain::ota::CMD_BYTES },
        > = ::sync_request::ask::AskService::new();
        {%- endif %}
    }
    {%- endif %}
{%- assign xs = links | split: "," %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- assign parts = f[4] | split: "_" %}
{%- if f[0] == "usb" %}

    // Узел `USB_{{ f[4] | upcase }}` — фоновая работа устройства `embassy-usb` (`domain::usb`),
    // которое собрала плата (`{{ board }}.{{ f[4] }}.device`, `bsp::usb::{{ f[4] }}`): без него хост
    // не видит устройства, а поток CDC — ни одного пакета.
    instance!(USB_{{ f[4] | upcase }}, ::domain::usb::task,
        ::domain::usb::UsbCtx<crate::{% for part in parts %}{{ part | capitalize }}{% endfor %}Device>,
        ::domain::usb::UsbCtx {
            device: {{ board }}.{{ f[4] }}.device,
        },{% if ota == "true" %}
        deps: [OTA ready],{% endif %});
{%- endif %}
{%- endfor %}
{%- if has_net == "true" %}

    // Узел `NET` — фоновая работа стека `embassy-net` (`domain::net`) над
    // устройством чипа (`crate::EthernetDevice`): без него сокеты протоколов не
    // получают ни одного пакета. Один на `tcp` и `udp`: стек у них общий.
    instance!(NET, ::domain::net::task,
        ::domain::net::NetCtx<::domain::net::Runner<'static, crate::EthernetDevice>>,
        ::domain::net::NetCtx {
            runner: {{ board }}.ethernet.runner,
        });
{%- endif %}
{%- comment %} Номер клиента OTA — порядковый номер транспорта с протоколом в `links`, тот же, что у задачи без графа (`crate::tasks`). {% endcomment %}
{%- assign client = 0 %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- assign parts = f[4] | split: "_" %}
{%- comment %} Канал — конкретным типом прямо в привязке: тип (`ty`) и конструктор (`link`) над рычагом платы в памяти, которую объявляет граф (`static` в блоке узла). {% endcomment %}
{%- assign port = "502" %}
{%- if f[3] == "protobuf" %}{% assign port = "5000" %}{% endif %}
{%- if f[0] == "uart" %}
{%- capture src %}{{ board }}.{{ f[4] }}{% endcapture %}
{%- capture srct %}cpu::com::{{ f[4] }}::Serial{% endcapture %}
{%- elsif f[0] == "usb" %}
{%- capture src %}{{ board }}.{{ f[4] }}.cdc{% endcapture %}
{%- capture srct %}crate::{% for part in parts %}{{ part | capitalize }}{% endfor %}Cdc{% endcapture %}
{%- endif %}
{%- if f[3] == "cli" %}

    // Узел `CONSOLE` — консоль `bareminal` поверх UART/USB (`domain::console`).
    // Поток — рычаг платы; вход — по паролю `domain::console::PASSWORD`;
    // сеть показывает MAC и адрес в `info`, если она есть.
    instance!(CONSOLE, ::domain::console::task,
        ::domain::console::ConsoleCtx<'static, {{ srct }}>,
        ::domain::console::ConsoleCtx {
            io: CONSOLE::IO.init({{ src }}),
            info: {{ device }},
            app: {{ app_info }},
            login: domain::console::PASSWORD,
            {%- if has_net == "true" %}
            stack: Some({{ board }}.ethernet.stack),
            {%- endif %}
            {%- if ota == "true" %}
            ota: ::domain::ota::Client::new(
                ota_cmd_requester(),
                ::domain::ota::ClientId({{ client }}),
            ),
            {%- endif %}
        })
    {
        static IO: StaticCell<{{ srct }}> = StaticCell::new();
    }
{%- elsif f[3] == "modbus" %}
{%- assign node = f[4] | upcase %}
{%- if f[0] == "tcp" %}
{%- capture ty %}::adapters_logic::modbus::Tcp<::adapters_logic::net::Server>{% endcapture %}
{%- capture link %}::adapters_logic::modbus::Tcp::new(::adapters_logic::net::Server::new(
                {{ board }}.ethernet.stack,
                {{ port }},
                MODBUS_{{ node }}::RX.init([0; SOCKET_BUFFER]),
                MODBUS_{{ node }}::TX.init([0; SOCKET_BUFFER]),
            )){% endcapture %}
{%- elsif f[0] == "udp" %}
{%- capture ty %}::adapters_logic::modbus::Udp<::adapters_logic::net::UdpLink>{% endcapture %}
{%- capture link %}::adapters_logic::modbus::Udp::new(::adapters_logic::net::UdpLink::new(
                {{ board }}.ethernet.stack,
                {{ port }},
                MODBUS_{{ node }}::RX_META.init(::core::mem::MaybeUninit::uninit()),
                MODBUS_{{ node }}::RX.init([0; SOCKET_BUFFER]),
                MODBUS_{{ node }}::TX_META.init(::core::mem::MaybeUninit::uninit()),
                MODBUS_{{ node }}::TX.init([0; SOCKET_BUFFER]),
                MODBUS_{{ node }}::DATAGRAM.init([0; ::adapters_logic::modbus::DATAGRAM]),
            )){% endcapture %}
{%- else %}
{%- capture ty %}::adapters_logic::modbus::Rtu<{{ srct }}>{% endcapture %}
{%- capture link %}::adapters_logic::modbus::Rtu::new({{ src }}){% endcapture %}
{%- endif %}
{%- elsif f[3] == "protobuf" %}
{%- assign node = f[4] | upcase %}
{%- if f[0] == "udp" %}
{%- capture ty %}::adapters_logic::net::UdpLink{% endcapture %}
{%- capture link %}::adapters_logic::net::UdpLink::new(
                {{ board }}.ethernet.stack,
                {{ port }},
                PROTOBUF_{{ node }}::RX_META.init(::core::mem::MaybeUninit::uninit()),
                PROTOBUF_{{ node }}::RX.init([0; SOCKET_BUFFER]),
                PROTOBUF_{{ node }}::TX_META.init(::core::mem::MaybeUninit::uninit()),
                PROTOBUF_{{ node }}::TX.init([0; SOCKET_BUFFER]),
                PROTOBUF_{{ node }}::REQUEST.init([0; ::domain::protobuf::REQUEST_MAX]),
            ){% endcapture %}
{%- else %}
{%- if f[0] == "tcp" %}
{%- capture src %}::adapters_logic::net::Server::new(
                    {{ board }}.ethernet.stack,
                    {{ port }},
                    PROTOBUF_{{ node }}::SOCKET_RX.init([0; SOCKET_BUFFER]),
                    PROTOBUF_{{ node }}::SOCKET_TX.init([0; SOCKET_BUFFER]),
                ){% endcapture %}
{%- capture srct %}::adapters_logic::net::Server{% endcapture %}
{%- endif %}
{%- capture ty %}::adapters_logic::cobs::Cobs<'static, {{ srct }}>{% endcapture %}
{%- capture link %}::adapters_logic::cobs::Cobs::new(
                {{ src }},
                PROTOBUF_{{ node }}::COBS_RX.init([0; ::ports::cobs::rx_len(::domain::protobuf::REQUEST_MAX)]),
                PROTOBUF_{{ node }}::COBS_TX.init([0; ::ports::cobs::tx_len(::domain::protobuf::RESPONSE_MAX)]),
            ){% endcapture %}
{%- endif %}
{%- endif %}
{%- comment %} Что значат числа канала — одной строкой над узлом. {% endcomment %}
{%- capture sizes %}
{%- if f[0] == "tcp" or f[0] == "udp" %}
    // Порт {{ port }} — {% if f[3] == "modbus" %}стандартный порт Modbus TCP и UDP{% else %}выбран шаблоном, у protobuf стандартного нет{% endif %}; буферы сокета —
    // `SOCKET_BUFFER` (ниже){% if f[0] == "udp" %};
    // очередь — 4 датаграммы в каждую сторону, буфер канала — {% if f[3] == "modbus" %}самая длинная датаграмма{% else %}запрос{% endif %}{% endif %}.
{%- endif %}
{%- if f[3] == "protobuf" and f[0] != "udp" %}
    // Буфер канала — закодированные сообщение и CRC (`rx_len`), кадр передачи —
    // худший случай COBS от самого длинного ответа (`tx_len`).
{%- endif %}
{%- endcapture %}
{%- if f[3] == "modbus" %}

    // Узел `MODBUS_{{ node }}` — Modbus slave (`domain::modbus`) с обработчиком
    // `domain::modbus::Slave`: канал (кадрирование{% if f[0] == "tcp" or f[0] == "udp" %}, сокет{% endif %}) строится здесь{% if f[0] == "uart" or f[0] == "usb" %} над рычагом
    // платы{% endif %} в памяти, которую объявляет граф (`static` в блоке узла);
    // карта регистров одна на все узлы Modbus: ручку `crate::registers::handle()`
    // (`Copy`) получает каждый, а тип карты проект меняет в одном месте —
    // `crate::registers::Map`. Адрес slave'а — `unit`{% if f[0] == "tcp" or f[0] == "udp" %}: по сети устройство
    // адресуется по IP, и slave отвечает на любой адрес в MBAP{% endif %}.{{ sizes }}
    {%- if ota == "true" %}
    // Карта обёрнута окном OTA (`domain::modbus::OtaRegisters`): записи FC16
    // по `OTA_BASE` уходят узлу `OTA` командами — клиентом его входа `CMD`
    // (`Client` с номером этого транспорта), остальное — карте проекта.
    instance!(MODBUS_{{ node }}, ::domain::modbus::task,
        ::domain::modbus::ModbusCtx<
            'static,
            {{ ty }},
            ::domain::modbus::OtaRegisters<crate::registers::Handle>,
        >,
        ::domain::modbus::ModbusCtx {
            link: MODBUS_{{ node }}::LINK.init({{ link }}),
            handler: ::domain::modbus::Slave::new(
                1,
                ::domain::modbus::OtaRegisters::new(
                    crate::registers::handle(),
                    ::domain::ota::Client::new(
                        ota_cmd_requester(),
                        ::domain::ota::ClientId({{ client }}),
                    ),
                ),
                board.image.text,
            ),
        })
    {%- else %}
    instance!(MODBUS_{{ node }}, ::domain::modbus::task,
        ::domain::modbus::ModbusCtx<'static, {{ ty }}, crate::registers::Handle>,
        ::domain::modbus::ModbusCtx {
            link: MODBUS_{{ node }}::LINK.init({{ link }}),
            handler: ::domain::modbus::Slave::new(
                1,
                crate::registers::handle(),
                crate::build::PKG_VERSION,
            ),
        })
    {%- endif %}
    {
        static LINK: StaticCell<{{ ty }}> = StaticCell::new();
        {%- if f[0] == "tcp" %}
        static RX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        static TX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        {%- elsif f[0] == "udp" %}
        static RX_META: StaticCell<::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>> = StaticCell::new();
        static RX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        static TX_META: StaticCell<::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>> = StaticCell::new();
        static TX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        static DATAGRAM: StaticCell<[u8; ::adapters_logic::modbus::DATAGRAM]> = StaticCell::new();
        {%- endif %}
    }
{%- elsif f[3] == "canopen" %}
{%- assign node = f[4] | upcase %}

    // Узел `CANOPEN_{{ node }}` — узел CANopen (стек `zencan`) на шине CAN платы `{{ board }}.{{ f[4] }}`
    // (заглушка, пока проект не подставит свой контроллер — crates-cross/cpu/src/can.rs)
    // и словаре объектов из `crates-host/canopen` (`device.toml`). Адрес узла в
    // сети — `node_id`, 1..=127. Хранилище — {% if config == "true" %}раздел настроек платы: в нём узел сохраняет
    // объекты по команде `save` и адрес, назначенный по LSS (ключи
    // `domain::canopen::{OBJECTS_KEY, NODE_ID_KEY}`){% else %}раздела настроек нет — объекты и адрес не сохраняются{% endif %}.
    instance!(CANOPEN_{{ node }}, ::domain::canopen::task,
        ::domain::canopen::CanOpenCtx<
            'static,
            cpu::can::{{ f[4] }}::Can,
            ::domain::settings::Settings<{% if config == "true" %}crate::storage::ConfigFlash{% else %}::domain::settings::NoFlash{% endif %}>,
        >,
        ::domain::canopen::CanOpenCtx {
            bus: CANOPEN_{{ node }}::BUS.init({{ board }}.{{ f[4] }}),
            node_id: 1,
            dictionary: ::domain::canopen::dictionary(),
            settings: CANOPEN_{{ node }}::SETTINGS.init({% if config == "true" %}Some(crate::storage::settings({{ board }}.flash{% if external_flash == "true" %}, {{ board }}.ext_flash_bus{% endif %})){% else %}None{% endif %}),
            // Серийный номер идентичности (0x1018:04) — из заводского номера чипа.
            serial: ::domain::canopen::serial({{ board }}.cpu_info.uid),
            {%- if ota == "true" %}
            // Команды объекта OTA словаря (0x4F00) узел шлёт на вход `ASK`
            // узла `OTA` (ребро ниже) с номером этого транспорта.
            ota_client: ::domain::ota::ClientId({{ client }}),
            ota_ask: ::domain::ota::Asker::new(
                &CANOPEN_{{ node }}::OTA_ASK_EDGES,
                &CANOPEN_{{ node }}::OTA_ASK_TAGS,
            ),
            {%- endif %}
        })
    {
        static BUS: StaticCell<cpu::can::{{ f[4] }}::Can> = StaticCell::new();
        static SETTINGS: StaticCell<Option<::domain::settings::Settings<{% if config == "true" %}crate::storage::ConfigFlash{% else %}::domain::settings::NoFlash{% endif %}>>> = StaticCell::new();
        {%- if ota == "true" %}
        // Ребро входа `ASK` узла OTA: квота — одна команда, следующую объект
        // не ставит до исхода, поэтому ждать приходится не больше одной.
        static OTA_ASK_EDGES: [::sync_request::ask::Edge<'static, ::domain::ota::Mutex, ::domain::ota::Request, ::domain::ota::Reply>; 1] =
            [OTA::ASK.edge(0, 0, 1)];
        static OTA_ASK_TAGS: ::sync_request::ask::TagStore<::domain::ota::Mutex, (), 1> =
            ::sync_request::ask::TagStore::new();
        {%- endif %}
    }
{%- elsif f[3] == "protobuf" %}
{%- assign node = f[4] | upcase %}

    // Узел `PROTOBUF_{{ node }}` — сообщения protobuf от хоста (`domain::protobuf`): канал
    // строится здесь{% if f[0] == "uart" or f[0] == "usb" %} над рычагом платы{% endif %}, память канала и буфер ответа объявляет граф (`static`);
    // обработчик `domain::protobuf::Service` над схемой `crates-host/proto` —
    // логика приложения, проект правит его в `domain`.{% if ota == "true" %} Команды обновления
    // обработчик шлёт узлу `OTA` на вход `CMD` своим клиентом (номер этого
    // транспорта) и отвечает хосту их исходом.{% endif %}{{ sizes }}
    instance!(PROTOBUF_{{ node }}, ::domain::protobuf::task,
        ::domain::protobuf::ProtobufCtx<'static, {{ ty }}>,
        ::domain::protobuf::ProtobufCtx {
            link: PROTOBUF_{{ node }}::LINK.init({{ link }}),
            // Ответ кодируется сюда, а не в буфер канала: там может лежать
            // недочитанный кадр, и ответ уходит через `send_from`.
            response: PROTOBUF_{{ node }}::RESPONSE.init([0; ::domain::protobuf::RESPONSE_MAX]),
            service: ::domain::protobuf::Service::new(
                {{ device }},
                {{ app_info }},
                {%- if ota == "true" %}
                ::domain::ota::Client::new(
                    ota_cmd_requester(),
                    ::domain::ota::ClientId({{ client }}),
                ),
                {%- endif %}
            ),
        })
    {
        static LINK: StaticCell<{{ ty }}> = StaticCell::new();
        static RESPONSE: StaticCell<[u8; ::domain::protobuf::RESPONSE_MAX]> = StaticCell::new();
        {%- if f[0] == "udp" %}
        static RX_META: StaticCell<::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>> = StaticCell::new();
        static RX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        static TX_META: StaticCell<::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>> = StaticCell::new();
        static TX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        static REQUEST: StaticCell<[u8; ::domain::protobuf::REQUEST_MAX]> = StaticCell::new();
        {%- else %}
        {%- if f[0] == "tcp" %}
        static SOCKET_RX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        static SOCKET_TX: StaticCell<[u8; SOCKET_BUFFER]> = StaticCell::new();
        {%- endif %}
        static COBS_RX: StaticCell<[u8; ::ports::cobs::rx_len(::domain::protobuf::REQUEST_MAX)]> = StaticCell::new();
        static COBS_TX: StaticCell<[u8; ::ports::cobs::tx_len(::domain::protobuf::RESPONSE_MAX)]> = StaticCell::new();
        {%- endif %}
    }
{%- endif %}
{%- if f[3] != "none" %}{% assign client = client | plus: 1 %}{% endif %}
{%- endfor %}
{%- if net_services contains "rest" %}
{%- assign connections = http_connections | plus: 0 %}
{%- assign last = connections | minus: 1 %}
{%- for i in (0..last) %}

    // Узел `HTTP_{{ i }}` — REST API (`domain::http`): пул, по копии на соединение
    // (`crate::net::rest::CONNECTIONS`), у каждой свой сокет на стеке
    // `{{ board }}.ethernet.stack` и свои буферы. Токен — `crate::net::rest::TOKEN`
    // (файл `rest-token.txt`).{% if ota == "true" %}
    // Перезагрузку узел просит у узла `OTA` своим клиентом — номера следом за
    // транспортами: сессия приёма у OTA — одного клиента.{% endif %}
    instance!(HTTP_{{ i }}, ::domain::http::task, ::domain::http::HttpCtx,
        ::domain::http::HttpCtx {
            index: {{ i }},
            stack: {{ board }}.ethernet.stack,
            info: {{ device }},
            app: {{ app_info }},
            token: crate::net::rest::TOKEN,
            {%- if ota == "true" %}
            ota: ::domain::ota::Client::new(
                ota_cmd_requester(),
                ::domain::ota::ClientId({{ rest_ota_client | plus: i }}),
            ),
            {%- endif %}
            rx: HTTP_{{ i }}::RX.init([0; ::domain::http::TCP_RX]),
            tx: HTTP_{{ i }}::TX.init([0; ::domain::http::TCP_TX]),
            http: HTTP_{{ i }}::HTTP.init([0; ::domain::http::HTTP_BUFFER]),
        })
    {
        static RX: StaticCell<[u8; ::domain::http::TCP_RX]> = StaticCell::new();
        static TX: StaticCell<[u8; ::domain::http::TCP_TX]> = StaticCell::new();
        static HTTP: StaticCell<[u8; ::domain::http::HTTP_BUFFER]> = StaticCell::new();
    }
{%- endfor %}
{%- endif %}
{%- if net_services contains "ssh" %}

    // Узел `SSH` — консоль (`domain::ssh`): своё соединение на стеке
    // `{{ board }}.ethernet.stack`, буферы — `static` в блоке узла. Вход —
    // по паролю, `domain::console::PASSWORD`; ключ хоста — {% if ssh_host_key == "config" %}создаётся платой при первом старте и
    // хранится в разделе настроек (`domain::ssh::Stored`){% else %}вшит из `ssh-host-key.bin`
    // (`crate::net::ssh::HOST_KEY`){% endif %}.{% if ota == "true" %} `reboot` — командой узлу `OTA` своим
    // клиентом, номер следом за остальными.{% endif %}
    instance!(SSH, ::domain::ssh::task,
        {%- if ssh_host_key == "config" %}
        ::domain::ssh::SshCtx<::domain::ssh::Stored<crate::storage::ConfigFlash>>,
        {%- else %}
        ::domain::ssh::SshCtx,
        {%- endif %}
        ::domain::ssh::SshCtx {
            stack: {{ board }}.ethernet.stack,
            info: {{ device }},
            app: {{ app_info }},
            login: domain::console::PASSWORD,
            {%- if ssh_host_key == "config" %}
            host_key: ::domain::ssh::Stored(crate::storage::settings({{ board }}.flash{% if external_flash == "true" %}, {{ board }}.ext_flash_bus{% endif %})),
            {%- else %}
            host_key: &crate::net::ssh::HOST_KEY,
            {%- endif %}
            {%- if ota == "true" %}
            ota: ::domain::ota::Client::new(
                ota_cmd_requester(),
                ::domain::ota::ClientId({{ ssh_ota_client }}),
            ),
            {%- endif %}
            tcp_rx: SSH::TCP_RX.init([0; ::domain::ssh::TCP_BUFFER]),
            tcp_tx: SSH::TCP_TX.init([0; ::domain::ssh::TCP_BUFFER]),
            ssh_rx: SSH::SSH_RX.init([0; ::domain::ssh::SSH_BUFFER]),
            ssh_tx: SSH::SSH_TX.init([0; ::domain::ssh::SSH_BUFFER]),
        })
    {
        static TCP_RX: StaticCell<[u8; ::domain::ssh::TCP_BUFFER]> = StaticCell::new();
        static TCP_TX: StaticCell<[u8; ::domain::ssh::TCP_BUFFER]> = StaticCell::new();
        static SSH_RX: StaticCell<[u8; ::domain::ssh::SSH_BUFFER]> = StaticCell::new();
        static SSH_TX: StaticCell<[u8; ::domain::ssh::SSH_BUFFER]> = StaticCell::new();
    }
{%- endif %}
{%- if net_services contains "mqtt" %}

    // Узел `MQTT` — клиент брокера (`domain::mqtt`): адрес и префикс тем
    // — из `mqtt.toml` (`crate::net::mqtt::BROKER`, `PREFIX`),
    // соединение — TCP-клиент на стеке `{{ board }}.ethernet.stack` в буферах, которые
    // объявляет граф, буферы `minimq` — `static` в блоке узла.{% if ota == "true" %} `cmd/reboot` —
    // командой узлу `OTA` своим клиентом, номер следом за остальными.{% endif %}
    instance!(MQTT, ::domain::mqtt::task, ::domain::mqtt::MqttCtx,
        ::domain::mqtt::MqttCtx {
            stack: {{ board }}.ethernet.stack,
            info: {{ device }},
            app: {{ app_info }},
            prefix: crate::net::mqtt::PREFIX,
            broker: crate::net::mqtt::BROKER,
            link: ::domain::mqtt::Tcp::new(
                {{ board }}.ethernet.stack,
                MQTT::TCP_RX.init([0; crate::net::mqtt::TCP_BUFFER]),
                MQTT::TCP_TX.init([0; crate::net::mqtt::TCP_BUFFER]),
            ),
            {%- if ota == "true" %}
            ota: ::domain::ota::Client::new(
                ota_cmd_requester(),
                ::domain::ota::ClientId({{ mqtt_ota_client }}),
            ),
            {%- endif %}
            mqtt_rx: MQTT::MQTT_RX.init([0; ::domain::mqtt::RX_BUFFER]),
            mqtt_tx: MQTT::MQTT_TX.init([0; ::domain::mqtt::TX_BUFFER]),
        })
    {
        static TCP_RX: StaticCell<[u8; crate::net::mqtt::TCP_BUFFER]> = StaticCell::new();
        static TCP_TX: StaticCell<[u8; crate::net::mqtt::TCP_BUFFER]> = StaticCell::new();
        static MQTT_RX: StaticCell<[u8; ::domain::mqtt::RX_BUFFER]> = StaticCell::new();
        static MQTT_TX: StaticCell<[u8; ::domain::mqtt::TX_BUFFER]> = StaticCell::new();
    }
{%- endif %}
}
{%- if net_services contains "rest" %}

// Пул `HTTP_0…` в `instance!` — литералы: имён узлов столько, сколько
// соединений. Генерация пишет их тем же числом, что `HTTP_CONNECTIONS` в
// `[env]`; ручная правка одного без другого — ошибка здесь, а не нехватка
// сокетов на плате.
const _: () = assert!(
    crate::net::rest::CONNECTIONS == {{ http_connections }},
    "копий HTTP в графе столько же, сколько HTTP_CONNECTIONS в [env]"
);
{%- endif %}
{%- if protocol_sockets != "0" %}

/// Буфер сокета протокола в каждую сторону, байт — с запасом на {% if modbus_mbap == "true" %}самый
/// длинный кадр Modbus TCP (260 байт){% endif %}{% if modbus_mbap == "true" and has_protobuf == "true" %} и {% endif %}{% if has_protobuf == "true" %}сообщение protobuf (`domain::protobuf::REQUEST_MAX`,
/// `RESPONSE_MAX`){% endif %}. Одно число на все сокеты протоколов в `instance!` выше.
const SOCKET_BUFFER: usize = 1024;
{%- endif %}
{%- if ota == "true" %}

// Мест ожидания входа `CMD` узла `OTA` (`RpcService`) — по его клиентам, а не
// умолчание `sync-request` (4): иначе ждущие сверх четырёх будят друг друга
// по кругу. Клиентов — {{ ota_cmd_clients }}: узлы протоколов, кроме CANopen
// (тот на `ASK`), копии `HTTP`, `SSH`, `MQTT`; число считает генерация.
// Подключили к `CMD` своего клиента — прибавьте его к числу здесь. Константа, а не
// выражение в `instance!`: аргумент статика — литерал или одно имя.
const OTA_CMD_PARKED: usize = ::domain::ota::cmd_parked({{ ota_cmd_clients }});

// Номера клиентов OTA: узлы протоколов, копии пула HTTP, SSH и MQTT. Дубль
// сделал бы два узла одним клиентом, и `Busy` перестал бы отделять чужой приём.
#[rustfmt::skip]
const OTA_CLIENTS: &[u8] = &[
{%- assign client = 0 %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- if f[3] != "none" %}
    {{ client }},
{%- assign client = client | plus: 1 %}
{%- endif %}
{%- endfor %}
{%- if net_services contains "rest" %}
{%- assign http = http_connections | plus: 0 %}
{%- assign last = http | minus: 1 %}
{%- for i in (0..last) %}
    {{ rest_ota_client | plus: i }},
{%- endfor %}
{%- endif %}
{%- if net_services contains "ssh" %}
    {{ ssh_ota_client }},
{%- endif %}
{%- if net_services contains "mqtt" %}
    {{ mqtt_ota_client }},
{%- endif %}
];

const _: () = {
    let mut i = 0;
    while i < OTA_CLIENTS.len() {
        let mut j = i + 1;
        while j < OTA_CLIENTS.len() {
            assert!(
                OTA_CLIENTS[i] != OTA_CLIENTS[j],
                "клиенты OTA не уникальны: два узла получили один номер"
            );
            j += 1;
        }
        i += 1;
    }
};
{%- endif %}

/// Как часто тикер графа опрашивает сторожей узлов и кормит железо.
///
/// Единственная цифра графа, которая живёт здесь: она про один аппаратный
/// сторож на всех, а не про какой-то узел. Цепочка таймаутов и где какое её
/// звено проверяется — `docs/hardware.md`; правое звено — `const`-assert ниже.
const WATCHDOG_CHECK_EVERY: Duration = Duration::from_millis(100);

// Правое звено цепочки таймаутов, и единственное место в шаблоне, где видны оба
// его конца: таймаут узла живёт в `domain`, аппаратный — в `bsp`. `supervisor`
// намеренно не связывает дедлайн узла с таймаутом железа (граф с длинным
// дедлайном корректен сам по себе), а шаблон — должен: иначе `check_every`
// укладывается, все гейты зелёные, а IWDG сбрасывает МК раньше, чем граф
// заметит застой узла, и сброс приходит от железа — ни один узел не назван причиной, а
// диагностика `supervisor` оказывается мёртвым кодом.
//
// Таймауты всех узлов с `watchdog:` в списке `instance!` выше. Новый узел
// со своим `watchdog:` обязан встать в этот массив — иначе его дедлайн проверит
// один только этот комментарий. `<` на `Duration` в `const` не работает (нет
// const-трейтов), поэтому сравниваются микросекунды — как в `HW_TIMEOUT_US`,
// а не тики, чья частота зависит от фичи `tick-hz-*`.
//
// Справа — не номинал `HW_TIMEOUT_US`, а `HW_TIMEOUT_MIN_US`: таймаут при LSI
// на верхнем пределе семейства. Embassy заряжает IWDG от номинальной частоты
// LSI, а реальная плавает (у F4 до 47 кГц при номинале 32), и на номинале
// цепочка сходилась бы там, где на быстром LSI железо её опережает.
#[rustfmt::skip]
const WATCHDOG_TIMEOUTS: &[Duration] = &[
    ::domain::heartbeat::WATCHDOG,
    ::domain::cpu_load::WATCHDOG,
];

const _: () = {
    let mut i = 0;
    while i < WATCHDOG_TIMEOUTS.len() {
        assert!(
            WATCHDOG_TIMEOUTS[i].as_micros() + WATCHDOG_CHECK_EVERY.as_micros()
                < cpu::wdg::HW_TIMEOUT_MIN_US,
            "таймаут узла плюс WATCHDOG_CHECK_EVERY обязан быть меньше \
             cpu::wdg::HW_TIMEOUT_MIN_US (таймаут IWDG при самом быстром LSI): иначе железо \
             сбросит МК раньше, чем узел заметит зависшую задачу, и сброс придёт от железа, \
             а не от supervisor"
        );
        i += 1;
    }
};

{%- if ota == "true" %}

/// `boot:`-объект графа: что `spawn_all` получает от задачи `start` бинарника.
///
/// Плата — рычаги для узлов, свойства образа — версия и подтверждение
/// (`domain::ota::Image`).
// {%- if test_image == "true" %}
/// Ими рабочий `app` и тестовый `test-ota` и различаются.
// {%- endif %}
/// Контексты узлов забирают из него поля частичными move; параметр
/// `spawn_all` макрос называет `board`, поэтому плата в контекстах —
/// `board.board`.
pub struct Boot {
    /// Плата целиком: её поля делят узлы.
    pub board: crate::Board,
    /// Свойства образа: версия и подтверждение — узлу OTA, версия текстом —
    /// в сведения об устройстве{% if has_modbus == "true" %} и Modbus{% endif %}.
    pub image: domain::ota::Image,
}
{%- endif %}
{%- if ota == "true" %}

/// Requester входа `CMD` узла `OTA` — клиентская ручка для узлов протоколов.
///
/// `static` службы живёт, пока жив граф, поэтому ручка — `'static`: номер
/// клиента каждый узел прибавляет сам (`ClientId`).
fn ota_cmd_requester() -> ::domain::ota::Requester {
    OTA::CMD.requester()
}
{%- endif %}

/// Куда уходит просрочка наблюдаемого узла.
///
/// Наблюдатель — часть декларации графа (`observe:` в блоке `watchdog:`), а не
/// вызов (docs/hardware.md).
///
/// Печатью список действий не исчерпывается, он с неё начинается: что делать
/// с зависшим узлом — деградировать, поднять тревогу, сбросить МК —
/// это доменное знание, которого у сторожа нет.
fn report_liveness(node: &'static str, liveness: Liveness) {
    match liveness {
        Liveness::Stale => warn!("app: узел {} перестал отмечаться", node),
        Liveness::Recovered => info!("app: узел {} отметился снова", node),
    }
}
