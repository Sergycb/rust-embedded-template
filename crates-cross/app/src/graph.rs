//! Граф узлов проекта — единственное место, где появляются задачи.
//!
//! `supervisor_graph!` разворачивает файл в приватный модуль библиотеки;
//! наружу `lib.rs` отдаёт `spawn_all`{% if ota == "true" %} и `boot:`-объект `Boot`{% endif %}. Задача `start`
//! бинарника отдаёт ему плату{% if ota == "true" %} и свойства образа{% endif %}.
//!
//! **Блоки.** `boot:` — плата, из которой инициализаторы берут поля частичным
//! move; `watchdog:` — аппаратный сторож, тикер `WATCHDOG_CHECK_EVERY` и
//! `observe:`; `fragments:` — узлы: фрагмент из `domain` плюс привязка входов,
//! памяти (`static T`) и очереди `inbox:`. Порядок фиксированный:
//! `boot:` → `watchdog:` → `fragments:`. Имя узла даёт запись списка
//! (`as HEARTBEAT`), а не фрагмент.
//!
//! **Инвариант.** Голый `spawner.spawn(..)` рядом с графом заводит вторую,
//! неуправляемую ветку — без `deps:` и `watchdog:`. Сторож взводится в прологе
//! `spawn_all`, до спавна узлов, поэтому отказ спавна — паника, а не `let _ =`:
//! железо уже тикает, а кормить его некому. Своя логика сюда не пишется — она
//! в `domain`.
//!
//! **Куда смотреть.** `docs/architecture.md` (фрагменты), `docs/hardware.md`
//! (сторож и цепочка таймаутов), `domain` (сами узлы).
// `pub fn`, `publish:` и `provide_*` от макроса — ручки к полям графа для
// проекта; подписчиков нет, и без `allow` свежий проект ронял бы
// `cargo xtask lint cross` на `-D warnings` там, где ничего не сломано.
#![allow(
    dead_code,
    reason = "граф генерируется целиком: часть функций без читателей, пока нет подписчиков"
)]

{%- if graph == "true" %}
{%- comment %} Плата — `boot:`-объект графа целиком, а с OTA — его поле `board`: рядом едут свойства образа (`Boot`). {% endcomment %}
{%- if ota == "true" %}{% assign board = "boot.board" %}{% else %}{% assign board = "board" %}{% endif %}
{%- capture device %}domain::device::DeviceInfo {
                        chip: {{ board }}.cpu_info.chip,
                        uid: {{ board }}.cpu_info.uid,
                        flash_size: {{ board }}.cpu_info.flash_size,
                        sys_hz: {{ board }}.cpu_info.sys_hz,
                    }{% endcapture %}
{%- capture app_info %}domain::device::AppInfo {
                        version: {% if ota == "true" %}boot.image.text{% else %}crate::build::PKG_VERSION{% endif %},
                        commit: crate::build::SHORT_COMMIT,
                        reset: crate::panic::reset_cause(),
                        last_panic: crate::panic::last()
                            .map(|message| domain::device::panic_brief(message, domain::device::PANIC_BRIEF)),
                    }{% endcapture %}
use defmt::{info, warn};
use supervisor::{Duration, Liveness, supervisor_graph};

supervisor_graph! {
    // Узлы приезжают из `domain` фрагментами (docs/architecture.md, «Узлы —
    // фрагменты в `domain`»), а здесь остаётся то, что знает про железо:
    // `boot:`-объект, блок `watchdog:` и список фрагментов. Растёт проект —
    // растёт список, а не тело графа.
    //
    // Порядок items фиксированный: `boot:` → `watchdog:` → `fragments:`
    // последним. Имя узлу даёт запись списка (`as HEARTBEAT`), не фрагмент: тот
    // же фрагмент под двумя `as` — два узла. Всё остальное, что объявляет
    // фрагмент (слоты, `provide_*`), получает префикс этого имени.
{%- if ota == "true" %}
    // `boot:`-объект — плата и свойства образа (`Boot` ниже): их отдаёт задача
    // `start` бинарника{% if test_image == "true" %}, у рабочего и тестового образа они свои{% endif %}.
    boot: boot: Boot;
{%- else %}
    boot: board: crate::Board;
{%- endif %}

    watchdog: cpu::wdg::BoardWatchdog = {{ board }}.watchdog.arm(),
        check_every: WATCHDOG_CHECK_EVERY, observe: report_liveness;

    fragments: [
        ::domain::HEARTBEAT_FRAG as HEARTBEAT,

        // Узел `CPU_LOAD` меряет загрузку процессора. Вход — счётчик тиков сна,
        // который ведёт ручной цикл исполнителя в `main` бинарника
        // (crates-host/domain/src/cpu_load.rs); фрагменту нужна только ссылка на
        // него: тип входа объявляет подсистема (`domain::cpu_load::IdleMeter`),
        // а значение собирает приложение.
        //
        // Подписчика в шаблоне нет: слот `PERCENT` объявлен явно, единицей, и
        // первым его занимает тот, кто первым позовёт
        // `cpu_load_percent_receiver()`. Само значение в лог не идёт — читатель
        // должен быть, иначе процент некуда девать.
        ::domain::CPU_LOAD_FRAG as CPU_LOAD = ::domain::cpu_load::IdleMeter {
            sleep_ticks: ::domain::cpu_load::sleep_ticks(),
        },
{%- if ota == "true" %}

        // Фрагмент OTA — с параметрами и своей привязкой. Параметры
        // (`<Updater, Reboot, …>`) — типы его слотов: слот — `static`, тип ему
        // нужен, а знает его только эта сторона; третий, число, — места ожидания
        // входа `CMD` (`OTA_CMD_PARKED` ниже). Привязка (`= …`) — вход узла
        // (`domain::ota::OtaWiring`): адаптер обновления над разделами, которые строит
        // `crate::storage::ota` из ручек чипа, сброс МК
        // `cpu::System` и свойства этого образа из `boot.image` (защита от
        // отката: образ не новее неё узел отвергает). Образ узел принимает командами на свой вход
        // `CMD`{% if has_modbus != "true" and has_protobuf != "true" and has_canopen != "true" %}: клиента (`::domain::ota::Client` над `ota_cmd_requester()`) получает ваш
        // протокол — без него узел только подтверждает образ{% else %} — их шлют узлы протоколов ниже, каждый со своим номером
        // транспорта (сессию приёма держит один клиент, остальным — `Busy`){% endif %}{% if has_canopen == "true" %}; узлы
        // CANopen — на вход `ASK`, не дожидаясь исхода (ребро `asks:` в их фрагменте){% endif %}; алгоритм обновления — в
        // `domain::ota`. Вычисляется привязка в прологе `spawn_all` первой
        // строкой — раньше инициализатора блока `watchdog:`, как бы они ни стояли
        // в тексте, — частичным move: `flash` уезжает в слот узла, `watchdog`
        // следом забирает сторож, остаток `boot` дропается в конце пролога.
        ::domain::OTA_FRAG<::domain::ota::Updater<crate::storage::Ota>, cpu::System, OTA_CMD_PARKED> as OTA = ::domain::ota::OtaWiring {
            flash: ::domain::ota::Updater::new(crate::storage::ota({{ board }}.flash{% if external_flash == "true" %}, {{ board }}.ext_flash_bus{% endif %})),
            reboot: cpu::System,
            running_version: boot.image.version,
            // `confirmed` — из свойств образа бинарника{% if test_image == "true" %}: тестовый
            // `test-ota` начинает «уже подтверждённым» и `mark_booted` не
            // зовёт, следующий сброс его откатывает (`cargo xtask test
            // host-target`, docs/hardware.md){% endif %}.
            confirmed: boot.image.confirmed,
        },
{%- endif %}
{%- assign xs = links | split: "," %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- assign parts = f[4] | split: "_" %}
{%- if f[0] == "usb" %}

        // Узел `USB_{{ f[4] | upcase }}` — фоновая работа устройства `embassy-usb` (`domain::usb`),
        // которое собрала плата (`{{ board }}.{{ f[4] }}.device`, `bsp::usb::{{ f[4] }}`): без него хост
        // не видит устройства, а поток CDC — ни одного пакета.
        ::domain::USB_FRAG<crate::{% for part in parts %}{{ part | capitalize }}{% endfor %}Device> as USB_{{ f[4] | upcase }} =
            ::domain::usb::UsbWiring { device: {{ board }}.{{ f[4] }}.device },
{%- endif %}
{%- endfor %}
{%- if has_net == "true" %}

        // Узел `NET` — фоновая работа стека `embassy-net` (`domain::net`) над
        // устройством чипа (`crate::EthernetDevice`): без него сокеты протоколов не
        // получают ни одного пакета. Один на `tcp` и `udp`: стек у них общий.
        ::domain::NET_FRAG<::domain::net::Runner<'static, crate::EthernetDevice>> as NET =
            ::domain::net::NetWiring { runner: {{ board }}.ethernet.runner },
{%- endif %}
{%- comment %} Номер клиента OTA — порядковый номер транспорта с протоколом в `links`, тот же, что у задачи без графа (`crate::tasks`). {% endcomment %}
{%- assign client = 0 %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- assign parts = f[4] | split: "_" %}
{%- comment %} Канал — конкретным типом прямо в привязке: тип (`ty`) и конструктор (`link`) над рычагом платы в памяти, которую объявляет граф (`static T`). {% endcomment %}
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
        ::domain::CONSOLE_FRAG<{{ srct }}> as CONSOLE =
            ::domain::console::ConsoleWiring {
                io: {{ src }},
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
            },
{%- elsif f[3] == "modbus" %}
{%- if f[0] == "tcp" %}
{%- capture ty %}::adapters_logic::modbus::Tcp<::adapters_logic::net::Server>{% endcapture %}
{%- capture link %}::adapters_logic::modbus::Tcp::new(::adapters_logic::net::Server::new(
                    {{ board }}.ethernet.stack,
                    {{ port }},
                    static [u8; SOCKET_BUFFER],
                    static [u8; SOCKET_BUFFER],
                )){% endcapture %}
{%- elsif f[0] == "udp" %}
{%- capture ty %}::adapters_logic::modbus::Udp<::adapters_logic::net::UdpLink>{% endcapture %}
{%- capture link %}::adapters_logic::modbus::Udp::new(::adapters_logic::net::UdpLink::new(
                    {{ board }}.ethernet.stack,
                    {{ port }},
                    static ::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>,
                    static [u8; SOCKET_BUFFER],
                    static ::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>,
                    static [u8; SOCKET_BUFFER],
                    static [u8; ::adapters_logic::modbus::DATAGRAM],
                )){% endcapture %}
{%- else %}
{%- capture ty %}::adapters_logic::modbus::Rtu<{{ srct }}>{% endcapture %}
{%- capture link %}::adapters_logic::modbus::Rtu::new({{ src }}){% endcapture %}
{%- endif %}
{%- elsif f[3] == "protobuf" %}
{%- if f[0] == "udp" %}
{%- capture ty %}::adapters_logic::net::UdpLink{% endcapture %}
{%- capture link %}::adapters_logic::net::UdpLink::new(
                    {{ board }}.ethernet.stack,
                    {{ port }},
                    static ::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>,
                    static [u8; SOCKET_BUFFER],
                    static ::core::mem::MaybeUninit<[::embassy_net::udp::PacketMetadata; 4]>,
                    static [u8; SOCKET_BUFFER],
                    static [u8; ::domain::protobuf::REQUEST_MAX],
                ){% endcapture %}
{%- else %}
{%- if f[0] == "tcp" %}
{%- capture src %}::adapters_logic::net::Server::new(
                        {{ board }}.ethernet.stack,
                        {{ port }},
                        static [u8; SOCKET_BUFFER],
                        static [u8; SOCKET_BUFFER],
                    ){% endcapture %}
{%- capture srct %}::adapters_logic::net::Server{% endcapture %}
{%- endif %}
{%- capture ty %}::adapters_logic::cobs::Cobs<'static, {{ srct }}>{% endcapture %}
{%- capture link %}::adapters_logic::cobs::Cobs::new(
                    {{ src }},
                    static [u8; ::ports::cobs::rx_len(::domain::protobuf::REQUEST_MAX)],
                    static [u8; ::ports::cobs::tx_len(::domain::protobuf::RESPONSE_MAX)],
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

        // Узел `MODBUS_{{ f[4] | upcase }}` — Modbus slave (`domain::modbus::MODBUS_FRAG`
        // с обработчиком `domain::modbus::Slave`): канал (кадрирование{% if f[0] == "tcp" or f[0] == "udp" %}, сокет{% endif %}) строится здесь{% if f[0] == "uart" or f[0] == "usb" %} над рычагом
        // платы{% endif %} в памяти, которую объявляет граф (`static T`); карта регистров
        // одна на все узлы Modbus: ручку `crate::registers::handle()` (`Copy`) получает каждый, а
        // тип карты проект меняет в одном месте — `crate::registers::Map`.
        // Адрес slave'а — `unit`{% if f[0] == "tcp" or f[0] == "udp" %}: по сети устройство адресуется по IP, и
        // slave отвечает на любой адрес в MBAP{% endif %}.{{ sizes }}
{%- if ota == "true" %}
        // Карта обёрнута окном OTA (`domain::modbus::OtaRegisters`): записи FC16
        // по `OTA_BASE` уходят узлу `OTA` командами — клиентом его входа `CMD`
        // (`Client` с номером этого транспорта), остальное — карте проекта.
        ::domain::MODBUS_FRAG<
            {{ ty }},
            ::domain::modbus::OtaRegisters<crate::registers::Handle>,
        > as MODBUS_{{ f[4] | upcase }} =
            ::domain::modbus::ModbusWiring {
                link: {{ link }},
                handler: ::domain::modbus::Slave::new(
                    1,
                    ::domain::modbus::OtaRegisters::new(
                        crate::registers::handle(),
                        ::domain::ota::Client::new(
                            ota_cmd_requester(),
                            ::domain::ota::ClientId({{ client }}),
                        ),
                    ),
                    boot.image.text,
                ),
            },
{%- else %}
        ::domain::MODBUS_FRAG<{{ ty }}, crate::registers::Handle> as MODBUS_{{ f[4] | upcase }} =
            ::domain::modbus::ModbusWiring {
                link: {{ link }},
                handler: ::domain::modbus::Slave::new(1, crate::registers::handle(), crate::build::PKG_VERSION),
            },
{%- endif %}
{%- elsif f[3] == "canopen" %}

        // Узел `CANOPEN_{{ f[4] | upcase }}` — узел CANopen (стек `zencan`) на шине CAN платы `{{ board }}.{{ f[4] }}`
        // (заглушка, пока проект не подставит свой контроллер — crates-cross/cpu/src/can.rs)
        // и словаре объектов из `crates-host/canopen` (`device.toml`). Адрес узла в
        // сети — `node_id`, 1..=127. Хранилище — {% if config == "true" %}раздел настроек платы: в нём узел сохраняет
        // объекты по команде `save` и адрес, назначенный по LSS (ключи
        // `domain::canopen::{OBJECTS_KEY, NODE_ID_KEY}`){% else %}раздела настроек нет — объекты и адрес не сохраняются{% endif %}.
        ::domain::CANOPEN_FRAG<cpu::can::{{ f[4] }}::Can, ::domain::settings::Settings<{% if config == "true" %}crate::storage::ConfigFlash{% else %}::domain::settings::NoFlash{% endif %}>> as CANOPEN_{{ f[4] | upcase }} =
            ::domain::canopen::CanOpenWiring {
                bus: {{ board }}.{{ f[4] }},
                node_id: 1,
                dictionary: ::domain::canopen::dictionary(),
                settings: {% if config == "true" %}Some(crate::storage::settings({{ board }}.flash{% if external_flash == "true" %}, {{ board }}.ext_flash_bus{% endif %})){% else %}None{% endif %},
                // Серийный номер идентичности (0x1018:04) — из заводского номера чипа.
                serial: ::domain::canopen::serial({{ board }}.cpu_info.uid),
{%- if ota == "true" %}
                // Команды объекта OTA словаря (0x4F00) узел шлёт на вход `ASK`
                // узла `OTA` (ребро `asks:` фрагмента) с номером этого транспорта.
                ota_client: ::domain::ota::ClientId({{ client }}),
{%- endif %}
            },
{%- elsif f[3] == "protobuf" %}

        // Узел `PROTOBUF_{{ f[4] | upcase }}` — сообщения protobuf от хоста (`domain::protobuf`): канал
        // строится здесь{% if f[0] == "uart" or f[0] == "usb" %} над рычагом платы{% endif %}, память канала и буфер ответа объявляет граф (`static T`);
        // обработчик `domain::protobuf::Service` над схемой `crates-host/proto` —
        // логика приложения, проект правит его в `domain`.{% if ota == "true" %} Команды обновления
        // обработчик шлёт узлу `OTA` на вход `CMD` своим клиентом (номер этого
        // транспорта) и отвечает хосту их исходом.{% endif %}{{ sizes }}
        ::domain::PROTOBUF_FRAG<{{ ty }}> as PROTOBUF_{{ f[4] | upcase }} =
            ::domain::protobuf::ProtobufWiring {
                link: {{ link }},
                // Ответ кодируется сюда, а не в буфер канала: там может лежать
                // недочитанный кадр, и ответ уходит через `send_from`.
                response: static [u8; ::domain::protobuf::RESPONSE_MAX],
                service: ::domain::protobuf::Service::new(
                    {{ device }},
                    {{ app_info }},
{%- if ota == "true" %}
                    ::domain::ota::Client::new(ota_cmd_requester(), ::domain::ota::ClientId({{ client }})),
{%- endif %}
                ),
            },
{%- endif %}
{%- if f[3] != "none" %}{% assign client = client | plus: 1 %}{% endif %}
{%- endfor %}
{%- if net_services contains "rest" %}

        // Узлы `HTTP` — REST API (`domain::http`): пул, по копии на соединение
        // (`crate::net::rest::CONNECTIONS`), у каждой свой сокет на стеке
        // `{{ board }}.ethernet.stack` и свои буферы (слоты `= static` фрагмента).
        // Токен — `crate::net::rest::TOKEN` (файл `rest-token.txt`).{% if ota == "true" %}
        // Перезагрузку узлы просят у узла `OTA` каждый своим клиентом — номера
        // следом за транспортами: сессия приёма у OTA — одного клиента.{% endif %}
        ::domain::HTTP_FRAG as HTTP[{{ http_connections }}] = core::array::from_fn(|{% if ota == "true" %}i{% else %}_{% endif %}| ::domain::http::HttpWiring {
            stack: {{ board }}.ethernet.stack,
            info: {{ device }},
            app: {{ app_info }},
            token: crate::net::rest::TOKEN,
{%- if ota == "true" %}
            ota: ::domain::ota::Client::new(
                ota_cmd_requester(),
                ::domain::ota::ClientId(
                    {% if rest_ota_client != "0" %}{{ rest_ota_client }} + {% endif %}u8::try_from(i).expect("копий пула HTTP меньше 256"),
                ),
            ),
{%- endif %}
        }),
{%- endif %}
{%- if net_services contains "ssh" %}

        // Узел `SSH` — консоль (`domain::ssh`): своё соединение на стеке
        // `{{ board }}.ethernet.stack`, буферы — слоты `= static` фрагмента. Вход —
        // по паролю, `domain::console::PASSWORD`; ключ хоста — {% if ssh_host_key == "config" %}создаётся платой при первом старте и
        // хранится в разделе настроек (`domain::ssh::Stored`){% else %}вшит из `ssh-host-key.bin`
        // (`crate::net::ssh::HOST_KEY`){% endif %}.{% if ota == "true" %} `reboot` — командой узлу `OTA` своим
        // клиентом, номер следом за остальными.{% endif %}
        ::domain::SSH_FRAG{% if ssh_host_key == "config" %}<::domain::ssh::Stored<crate::storage::ConfigFlash>>{% endif %} as SSH =
            ::domain::ssh::SshWiring {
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
            },
{%- endif %}
{%- if net_services contains "mqtt" %}

        // Узел `MQTT` — клиент брокера (`domain::mqtt`): адрес и префикс тем
        // — из `mqtt.toml` (`crate::net::mqtt::BROKER`, `PREFIX`),
        // соединение — TCP-клиент на стеке `{{ board }}.ethernet.stack` в буферах, которые
        // объявляет граф (`static T`), буферы `minimq` — слоты
        // `= static` фрагмента.{% if ota == "true" %} `cmd/reboot` — командой узлу `OTA` своим
        // клиентом, номер следом за остальными.{% endif %}
        ::domain::MQTT_FRAG as MQTT =
            ::domain::mqtt::MqttWiring {
                stack: {{ board }}.ethernet.stack,
                info: {{ device }},
                app: {{ app_info }},
                prefix: crate::net::mqtt::PREFIX,
                broker: crate::net::mqtt::BROKER,
                link: ::domain::mqtt::Tcp::new(
                    {{ board }}.ethernet.stack,
                    static [u8; crate::net::mqtt::TCP_BUFFER],
                    static [u8; crate::net::mqtt::TCP_BUFFER],
                ),
{%- if ota == "true" %}
                ota: ::domain::ota::Client::new(
                    ota_cmd_requester(),
                    ::domain::ota::ClientId({{ mqtt_ota_client }}),
                ),
{%- endif %}
            },
{%- endif %}
    ];
}
{%- if net_services contains "rest" %}

// Пул `HTTP[N]` в `fragments:` — литерал: DSL не берёт константу. Генерация
// пишет его тем же числом, что `HTTP_CONNECTIONS` в `[env]`; ручная правка
// одного без другого — ошибка здесь, а не нехватка сокетов на плате.
const _: () = assert!(
    crate::net::rest::CONNECTIONS == {{ http_connections }},
    "копий HTTP в графе столько же, сколько HTTP_CONNECTIONS в [env]"
);
{%- endif %}
{%- if protocol_sockets != "0" %}

/// Буфер сокета протокола в каждую сторону, байт — с запасом на {% if modbus_mbap == "true" %}самый
/// длинный кадр Modbus TCP (260 байт){% endif %}{% if modbus_mbap == "true" and has_protobuf == "true" %} и {% endif %}{% if has_protobuf == "true" %}сообщение protobuf (`domain::protobuf::REQUEST_MAX`,
/// `RESPONSE_MAX`){% endif %}. Одно число на все сокеты протоколов в `fragments:` выше.
const SOCKET_BUFFER: usize = 1024;
{%- endif %}
{%- if ota == "true" %}

// Мест ожидания входа `CMD` узла `OTA` (`RpcService`) — по его клиентам, а не
// умолчание `sync-request` (4): иначе ждущие сверх четырёх будят друг друга
// по кругу. Клиентов — {{ ota_cmd_clients }}: узлы протоколов, кроме CANopen
// (тот на `ASK`), копии `HTTP`, `SSH`, `MQTT`; число считает генерация.
// Подключили к `CMD` своего клиента — прибавьте его к числу здесь. Константа, а не
// выражение в `fragments:`: аргумент фрагмента — литерал или одно имя.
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
// Таймауты всех узлов с `watchdog:` в списке `fragments:` выше. Новый фрагмент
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
/// Инициализаторы `fragments:` и `watchdog:` забирают из него поля частичными
/// move.
pub struct Boot {
    /// Плата целиком: её поля делят узлы.
    pub board: crate::Board,
    /// Свойства образа: версия и подтверждение — узлу OTA, версия текстом —
    /// в сведения об устройстве{% if has_modbus == "true" %} и Modbus{% endif %}.
    pub image: domain::ota::Image,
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

{%- endif %}
