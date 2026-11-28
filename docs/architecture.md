# Архитектура: границы крейтов и что пересекает границу

## Главный принцип: domain — логика, cross — железо

Два независимых Cargo workspace:

- **`domain`** (корень репозитория) — вся бизнес-логика. `no_std`, не знает про
  `embassy-stm32` и ни про какое железо, тестируется на host (`cargo xtask test host`).
- **`crates-cross/`** — аппаратная прошивка STM32 (`cpu`, `bsp`, `app`{% if ota == "true" %}, `boot`{% endif %}, тесты на плате
  `target-tests`). Собирается под
  `{{target}}` (или другой ARM target), подключает `domain` как обычную
  path-зависимость.

Отдельный workspace нужен потому, что `cross` собирается под другой target и не может
делить `Cargo.lock` и профили с host-частью. Версии зависимостей у корня и `cross`
объявлены раздельно и не реэкспортируются друг через друга: `domain` не должен быть
фасадом для инфраструктурных крейтов (`static_cell`, `heapless`), которые `cross`
использует для оркестрации задач.

**Правило**: `cross` должен оставаться минимальным. `cpu` знает чип: HAL,
распиновку (`assign_resources!`), драйверы блоков, сырые ручки флеша и систему.
`bsp` — рычаги платы: объекты под трейтами и портами, которыми можно управлять
(потоки, шины, {% if graph == "true" %}сторож, {% endif %}USB-устройство, стек сети),
и DMA-буферы, которые нужны железу.
`app` — оркестрация задач (`Spawner`{% if graph == "true" %}, supervisor-графы, watchdog{% endif %}) и статики,
которые домен получает ссылками: буферы узлов и транспортов{% if has_modbus == "true" %}, общая карта
Modbus{% endif %}{% if net_services != "" %}, секреты служб{% endif %}. Адаптер, чей тип или память выбирает приложение,
строит `app` и отдаёт узлу готовым; адаптер, без которого рычаг не собрать, —
сама плата (ниже). Вся остальная логика — в `domain`, даже если она асинхронная и типа
выглядит «системной» (стейтчарты, RPC, синхронизация задач).
{%- if ota == "true" %}

**Исключение — `boot`.** `app` подключает `domain` целиком, а bootloader
(`crates-cross/boot`) — только ради одной свободной функции над блокирующими
разделами — `domain::ota::boot::screen_update` (проверка подписи перед
обменом). В образ попадает только она: `lto = "fat"` и `--gc-sections`
выбрасывают всё, на что нет ссылок (узлы, `supervisor`, `embassy-executor`). Типы
решения bootloader'а — `Screening`, `ScreenFailure` — живут там же, в
`domain::ota::boot`; логика решения остаётся в `domain` и тестируется на хосте, а не
копируется в `boot`. `bsp` и `cpu` по-прежнему `domain` не зависят (см. ниже).

От `cpu` bootloader зависит всегда: {% if bank_switch != "" %}переключение банков (`cpu::banks`), {% endif %}подъём
HAL (`cpu::init` — на умолчаниях `embassy-stm32`, не на конфиге
платы), константы раскладки ({% if shared_flash == "true" %}`cpu::flash`{% if external_flash == "true" %}, {% endif %}{% endif %}{% if external_flash == "true" %}`cpu::external`{% endif %}{% if graph == "true" %},
`cpu::wdg::HW_TIMEOUT_US`{% endif %}){% if ota_store == "external" %}, шина внешней флеши и её конец
(`cpu::external::Bus`, `app::layout`){% endif %}, сброс МК в паникёре (`cpu::System`).
Своих копий этих констант у `boot` нет. Точка входа
(`cortex-m-rt`) и паникёр у него свои: паника и фолт — решение прошивки, а не
рычаг платы, и у `boot` это сброс МК без сообщения, а у `app` — дамп в
`PANIC` и обработчик `HardFault` с причиной (`app/src/panic.rs`,
`app/src/fault.rs`). У `target-tests` паникёр свой — от `embedded-test`: тестам
на железе библиотека `app` не нужна. Всё, что в `cpu` нужно только бинарнику
с исполнителем, — за фичей, которую включает `app`, а `boot` нет: `time-driver`
(драйвер времени
запускал бы TIM и оставлял его прерывание размаскированным на момент прыжка в
приложение). Фичи сливаются по всем крейтам одного вызова cargo, поэтому `boot`
собирается своим (`cargo build -p boot --release`).
{%- endif %}
Тесты на плате (`target-tests`) проверяют только железо: тактирование, драйвер
времени и, где есть свободный от образа раздел, запись/чтение флеша. `domain`
они не зовут — логику поверх железа проверяют host-тесты и
`cargo xtask test host-target`.

Как решить, куда класть новую зависимость/код:

- Знает имя чипа или блока, поднимает HAL, держит распиновку, создаёт буфер
  под DMA, строит объект драйвера микросхемы → `cpu`.
- Собирает из рычагов `cpu` то, что плата отдаёт приложению, о чипе не зная
  (USB-устройство, стек сети над драйвером) → `bsp`.
- Обёртка над железом или стеком драйвера без чипа — то, из чего плата
  собирает рычаг (устройство USB, стек сети, EEPROM как флеш), заглушки
  драйверов до железа (`stub`) и фейки для host-тестов (`fake`) → `adapters-hw`.
- Реализация порта, когда реализаций несколько (каналы протоколов над потоком
  и датаграммой, транспорты Modbus) → `adapters-logic`; реализация, которая
  сама логика приложения (карты регистров Modbus — `Registers`), → `domain`.
- Трейт — любой, если у него несколько реализаций → `ports`; трейта с одной
  реализацией нет вовсе (ниже, «Трейт — только под несколько реализаций»).
- Заводит память, которую домен получает ссылкой (буфер канала, сокета,
  клиента), строит адаптер, чей тип или память выбирает приложение
  (кадрирование, клиент, хранилище), требует `Spawner` → `app`.
- Всё остальное (FSM, конкурентные примитивы, конфигурация, коллекции, RPC-протокол
  между задачами, конкретные типы логики{% if ota == "true" or settings_port == "true" or net_services contains "mqtt" %} —
  {% assign sep = "" %}{% if ota == "true" %}{{ sep }}адаптер обновления `domain::ota::Updater`{% assign sep = ", " %}{% endif %}{% if settings_port == "true" %}{{ sep }}хранилище настроек `settings::Settings`{% assign sep = ", " %}{% endif %}{% if net_services contains "mqtt" %}{{ sep }}клиент брокера `mqtt::Tcp`{% endif %}{% endif %}) → `domain`,
  даже если результат используется только из `cross`.

### Узлы — фрагменты в `domain`

Узлы и их тела — тоже `domain`. Подсистема объявляет свой узел
`supervisor_fragment!`-ом рядом со своим кодом — самодостаточным модулем: задача,
{% if graph == "true" %}таймаут сторожа, {% endif %}слоты, при необходимости собственная `boot:`-привязка
({% if graph == "true" %}`domain::heartbeat::HEARTBEAT_FRAG`{% else %}`domain::<узел>::<УЗЕЛ>_FRAG`{% endif %}{% if ota == "true" %}; `domain::ota::OTA_FRAG`, виден как
`::domain::OTA_FRAG`{% endif %}). Всё, что фрагмент называет, пишется полным путём
(`$crate::…`, `::supervisor::…`): токены `macro_rules!` резолвятся на
compose-site, а не в крейте, где фрагмент написан, и голое имя искалось бы там
и падало бы с `E0425`. `$crate::` указывает в крейт фрагмента и переживает
переименование зависимости в чужом манифесте, а `crate::` означал бы крейт,
который фрагмент вызывает. Тип, которого фрагмент назвать не может (адаптер над
рычагом в слоте), — его параметр{% if ota == "true" %} (`name: OTA_FRAG<F, R, const PARKED: usize>`){% endif %}. Слово DSL без своей фичи
`supervisor` не компилируется: новое слово во фрагменте — фича в
`crates-host/domain/Cargo.toml`.
{%- if graph == "true" %}

Граф собственных узлов не объявляет: `crates-cross/app/src/graph.rs`
— compose-site, то есть `boot:`-объект, блок `watchdog:` и список `fragments:`,
который перечисляет фрагменты и даёт узлам имена (`HEARTBEAT_FRAG as HEARTBEAT`{% if ota == "true" %}, `OTA_FRAG<…> as OTA`{% endif %})
— ровно то, что знает про железо. Имя узлу даёт запись `fragments:`, а не
фрагмент; тот же фрагмент под другим `as` — второй узел (`docs/modules/app-graph.md`).
Держится это на двух возможностях `supervisor`: фрагмент раскрывается в один
`#[macro_export] macro_rules!`-ретранслятор (ни задач, ни статиков, ни `spawn_all` —
всё это делает compose-site), а узел с `ctx:` получает структуру контекста, которую
фрагмент эмитит в своём же крейте, — поэтому сигнатура задачи не называет ничего из
крейта с графом. Так же устроен и рабочий пример в самом `supervisor`
(`supervisor-logic-fixture`).
{%- else %}

Compose-site — модули задач (подмодули `crates-cross/app/src/tasks.rs`): они
подставляют типы и раздают поля платы.
{%- endif %}

### Каждая задача узла — цикл на контексте фрагмента

Задача — `pub async fn task(ctx: <Узел>Ctx<'_>)` на контексте, который эмитит
фрагмент ({% if graph == "true" %}`ctx: $crate::heartbeat::HeartbeatCtx, task: $crate::heartbeat::task;`{% else %}`ctx: $crate::<узел>::<Узел>Ctx, task: $crate::<узел>::task;`{% endif %}). Внутри — по смыслу узла:
периодический цикл «подожди такт, поработай» (`heartbeat`, `cpu_load`;
тактовая сетка — `domain::tick`), цикл «подожди событие, обработай»
(`modbus`, `protobuf`, `mqtt`), одно бесконечное действие (`net`, `usb`,
`http`, `ssh`, `console`), гонка источников с приоритетом порядка (`canopen` —
вложенные `select`: такт важнее исхода OTA важнее кадров) или
typestate-состояния (`ota`: `Idle`/`Receiving`/`Ready` — типы, переход —
consuming-метод текущего состояния, разводка (состояние × команда) —
`State::on_command`). Не пишется проекция аргументов (`task: f(ctx.поле)` —
контекста она не даёт, циклу стоять не на чем); состоянию, которое
заимствует данные из кадра задачи, их дают локальными переменными и ссылками
(`begin(&persisted, &mut callbacks, &mut node)`{% if has_canopen == "true" %}, как у
`domain::canopen`{% endif %}), а не `static`. То, чем узел владеет всю жизнь и что приходит снаружи (рычаг платы,
адаптер из входа, большой объект в `static`), — `resources:` узла{% if graph != "true" %}: слоты объявляет фрагмент, а заполняет модуль задачи
локальными переменными своего кадра{% endif %}; всё, что рождается внутри цикла, — локальные
переменные и поля структур-состояний.{% if graph != "true" %} Исключение одно: замер загрузки (`cpu_load::log_load`) — не
узел, контекста у него нет, и он остаётся простой функцией.{% endif %}

### Узлы не падают

`restart:` нет ни у одного узла, задача возвращает `()`. Отказ связи (канал,
шина, транспорт) — запись в лог и продолжение цикла (возврат к ожиданию
события или переход в начальное состояние), а не выход и перезапуск{% if graph == "true" %} графом{% endif %};
отдельного состояния восстановления нет.

### Логика — функции над портами и конкретными типами; трейты — только в `ports`

{% if ota == "true" %}Приём образа (`ota::Transfer` — данные состояния `Receiving`, шаги — его
методы), применение обновления (`ota::apply`),
версия (`ota::version::*`), решение bootloader'а (`ota::boot::*`) — функции, а циклы узлов зовут их. {% endif %}`ports` —
все трейты проекта (каждый — под несколько реализаций, ниже) и то, без чего
контракт не выразить: типы из сигнатур трейтов{% if link_port == "true" %} (`LinkError`){% endif %} и форматы,
которые обязаны одинаково понимать обе стороны{% if ota == "true" %} (`Partitions` отдаёт плата,
`PendingImage` читает bootloader, `layout_fingerprint` считает и `cargo xtask
build`){% endif %}. В `domain` трейтов нет. Всё, что нужно только логике, — в `domain`,
подмодулем рядом с узлом, которому оно нужно{% if ota == "true" %}: команды узлу OTA и исходы
(`ota::commands`), ошибки приёма и применения (`ota::DownloadError`,
`ota::UpdateError`){% endif %}{% if modbus_master == "true" %}; ошибка запроса master'а
(`modbus::master::RequestError`) — тоже здесь, в `ports` — только то, что
сверяет транспорт (`MasterError`){% endif %}. Причина — реализация такие типы не видит:
в `ports` всякая их правка задевала бы `adapters-logic` и `bsp` зря. Там же,
в `domain`, — контексты узлов{% if graph == "true" %} (их эмитит фрагмент), состояния
узлов (typestate-типы) и входы фрагментов ({% if ota == "true" %}`OtaWiring`, {% endif %}`IdleMeter`){% else %} и состояния узлов{% endif %}{% if protocol != "none" and protocol != "cli" %},
включая обработчик протокола{% if graph == "true" %} на этом входе{% endif %}: {% if protocol == "protobuf" %}`protobuf::Service` (разводит команды по обработчикам `protobuf::service`{% if ota == "true" %} и `protobuf::service::OtaHandler`{% endif %}){% elsif protocol == "modbus" %}`modbus::Slave` над картой
`modbus::EmptyRegisters` (карта одна на все узлы `MODBUS_*` — `docs/modules/app.md`){% else %}`canopen::dictionary` (словарь объектов){% endif %} — логика приложения,
которую проект правит под себя, поэтому живёт в `domain`, а не в `app`{% endif %}.
Состояние внутри одного вызова функции живёт в её локальных переменных, а не в
структуре; то, что переживает вызов, — данные состояния узла{% if ota == "true" %}
(`ota::Transfer` у `Receiving`: длина, записанное, хвост до слова флеша){% endif %}.

### Адаптеры делятся по одному признаку — нужен ли чип

Нужен чип — `cpu`; сборка рычагов платы без чипа — `bsp`; обёртка над железом
без чипа — `adapters-hw`; реализации
портов, когда их несколько, — `adapters-logic`; остальное — `domain`; трейты —
только `ports`.
{%- capture hw_list %}{% if has_usb == "true" %}, устройство USB с потоком CDC (`adapters_hw::usb::Usb::new`){% endif %}{% if has_net == "true" %}, стек сети с фоновой работой (`adapters_hw::net::Net`){% endif %}{% if config_store == "eeprom" %}, EEPROM как `NorFlash`
(`adapters_hw::eeprom::Eeprom`){% endif %}{% endcapture %}
{%- capture logic_list %}{% if cobs_used == "true" %}, кадрирование потока (`adapters_logic::cobs::Cobs`){% endif %}{% if has_modbus == "true" %}, протокол Modbus
и каналы (`adapters_logic::modbus`){% endif %}{% if has_net == "true" %}, транспорты над сокетами `embassy-net` (`adapters_logic::net`){% endif %}{% endcapture %}
{%- if hw_list != "" %} Обёртки над железом в проекте: {{ hw_list | remove_first: ", " }}.{% endif %}
{%- if logic_list != "" %} Реализации портов: {{ logic_list | remove_first: ", " }}.{% endif %}
{%- if adapters_hw == "true" or adapters_logic == "true" %}
{% if adapters_hw == "true" and adapters_logic == "true" %}Оба крейта хостовые и тестируются{% elsif adapters_hw == "true" %}`adapters-hw` хостовый и тестируется{% else %}`adapters-logic` хостовый и тестируется{% endif %} на хосте на фейках драйверов
(модули `fake` рядом с подменяемым кодом — `docs/conventions.md`, «Фейки»{% if ota == "true" or settings_port == "true" %}; флеш в памяти
для host-тестов `domain` — `adapters_hw::flash::fake::MemFlash`{% endif %}){% if has_net == "true" %} и на кабеле между двумя стеками в памяти{% endif %}.
{%- endif %}

**Кто строит адаптер, тот держит его память.** Адаптер, без которого рычаг не
собрать, строит плата в `Board::new`, и его память — статики `bsp` (ниже).
Адаптер, чей тип или память
выбирает приложение, строит **compose-site** — место, где фрагмент получает
типы и входы, — а не узел и не `bsp`: {% if graph == "true" %}привязка узла в `fragments:` графа — одним выражением над рычагом
платы (`link({% if ota == "true" %}boot.{% endif %}board.net.stack, static [u8; N], …)`{% if ota == "true" %}, `Updater::new(boot.app::storage::ota(boot.board.flash))`{% endif %}),
а память адаптера объявляет там же `static T`: ячейка на вхождение, в `.bss`,
мимо стека{% else %}модуль задачи (подмодуль `crates-cross/app/src/tasks.rs`) над рычагом платы, память — его
статики{% endif %}. Узел получает адаптер готовым во входе и только читает поле
(`LINK: local L = inputs.link`). Трейта сборки и структур буферов у таких адаптеров нет:
`static` нужного размера можно объявить только там, где тип адаптера
конкретен, — на compose-site.
{%- if net_services contains "rest" or net_services contains "ssh" %} Сервер
службы ({% if net_services contains "rest" %}`domain::http`{% if net_services contains "ssh" %}, {% endif %}{% endif %}{% if net_services contains "ssh" %}`domain::ssh`{% endif %}) адаптера не получает: стек сети приходит к
узлу рычагом (`STACK: local $crate::net::Stack`), сокет узел открывает сам —
библиотека службы зовётся в `domain` прямо, — а буферы сокета — слоты
`= static` фрагмента.{% endif %}
{%- if net_services contains "mqtt" %} Клиент MQTT — конкретный тип домена:
`domain::mqtt::Tcp` над стеком строит compose-site, буферы сокета — его
`static`.{% endif %}
{%- assign sep = "" %}
{%- capture types %}
{%- if protocol_link == "true" %}{{ sep }}канал протокола (`adapters_logic::…`, `docs/modules/app.md`){% assign sep = ", " %}{% endif %}
{%- if ota == "true" %}{{ sep }}`domain::ota::storage<app::storage::Ota>`{% assign sep = ", " %}{% endif %}
{%- if config == "true" %}{{ sep }}`domain::settings::Settings<app::storage::ConfigFlash>`{% assign sep = ", " %}{% endif %}
{%- endcapture %}
{%- if types != "" %} Тип адаптера —
{% if graph == "true" %}параметр фрагмента{% else %}в модуле задачи{% endif %}: {{ types }}.
{%- endif %} Та реализация, которой
нужны `embassy_stm32::peripherals` или регистр, — в `crates-cross/cpu`: сброс МК
(`cpu::system`){% if graph == "true" %}, сторож над IWDG (`cpu::wdg`){% endif %}
{%- if shared_flash == "true" or external_flash == "true" %}, куски флеша со своими страницами ({% if shared_flash == "true" %}`cpu::flash`{% if external_flash == "true" %},
{% endif %}{% endif %}{% if external_flash == "true" %}`cpu::external`{% endif %}){% endif %}
{%- if has_uart == "true" or has_can == "true" or has_usb == "true" or has_net == "true" or external_flash == "true" %}, а также заглушки в полях `Board`, пока
нет драйвера (в модуле `cpu`/`bsp` своего транспорта): место под драйвер платы{% endif %}{% if erase_page == "true" %}. Страница раздела
(`flash_page::ErasePage`) — свой хостовый крейт{% if boot_partitioned == "true" %}, общий у `cpu` и `boot`{% endif %}: это
геометрия флеша, а не адаптер{% if ota == "true" %}, и обмен `embassy-boot` над ней проверяется на
хосте{% endif %}{% endif %}. HAL-объект, который уже реализует нужный трейт, `cpu` отдаёт
псевдонимом типа; своя структура в `cpu` — только обёртка там, где реализации
трейта нет.
{%- assign sep = "" %}
{%- capture wrappers %}
{%- if has_usb == "true" %}{{ sep }}пару USB (`adapters_hw::usb`){% assign sep = ", " %}{% endif %}
{%- if has_net == "true" %}{{ sep }}пару сети (`adapters_hw::net::Net`){% assign sep = ", " %}{% endif %}
{%- if config_store == "eeprom" %}{{ sep }}EEPROM как `NorFlash`
(`adapters_hw::eeprom::Eeprom`){% assign sep = ", " %}{% endif %}
{%- endcapture %}
{%- if wrappers != "" %} Обратная зависимость есть: `bsp` берёт из `adapters-hw` обёртки,
без которых рычаг не собрать, и строит их сама плата в `Board::new` — {{ wrappers }}{% if has_usb == "true" or has_net == "true" %}; их память ({% if has_usb == "true" %}буферы класса CDC{% if has_net == "true" %}, {% endif %}{% endif %}{% if has_net == "true" %}`StackResources`
стека{% endif %}) — статики `bsp`: кто строит адаптер, тот держит и его память{% endif %}; от `domain` `bsp` не зависит.
{%- else %} От `domain` `bsp` не зависит.
{%- endif %}{% if ota == "true" %} Разделы обновления `app::storage` отдаёт контрактом из `ports`
(`ports::Partitions`): адаптер над ними — тип домена.{% endif %}

### Трейт — только под несколько реализаций

Трейт заводится, только если одна логика работает с разными реализациями в
сгенерированном проекте. Варианты генерации шаблона — не повод: в проекте из
них остаётся один, и узел называет его конкретным типом, а ветки различаются
Liquid'ом в коде логики (ниже, «Liquid в корневом workspace — внутри
комментариев»). Одна реализация — конкретный тип без трейта. Все трейты живут в `ports`; в `domain` трейтов нет. Исключение из
мерки одно — граница зависимостей: `domain` не видит `bsp`/`cpu`, и рычаг платы,
который зовёт логика узла, приходит к ней трейтом даже при одной реализации
на плате{% if ota == "true" %} (`Reboot`){% endif %}.
{%- assign sep = "" %}
{%- capture traits %}
{%- if has_protobuf == "true" or has_modbus == "true" or has_udp == "true" %}{{ sep }}`FrameLink`{% if has_protobuf == "true" %}/`FrameDuplex`{% endif %} — канал протокола над потоком и датаграммой (в одной прошивке
бывают оба){% assign sep = "; " %}{% endif %}
{%- if has_modbus == "true" %}{{ sep }}`Registers` — карта slave'а: карта проекта, {% if ota == "true" %}окно OTA поверх неё, {% endif %}общая ручка на
все узлы `MODBUS_*` вложены друг в друга{% assign sep = "; " %}{% endif %}
{%- if modbus_master == "true" %}{{ sep }}`ModbusClient` — транспорт master'а (RTU, MBAP-TCP, MBAP-UDP){% assign sep = "; " %}{% endif %}
{%- if has_can == "true" %}{{ sep }}`CanBus` — шина CAN: заглушка платы (`cpu::can::<транспорт>::Can`) и свой тип над
контроллером, который ставит проект (`docs/modules/cpu-can.md`){% assign sep = "; " %}{% endif %}
{%- if ota == "true" %}{{ sep }}`Reboot` — сброс МК: реализация на плате (`cpu::system`), за границей, которую `domain` не видит{% assign sep = "; " %}{% endif %}{%- endcapture %}
{%- if traits != "" %} В этом проекте: {{ traits }}.{% endif %}

Одна реализация — конкретный тип прямо в узле, и тест идёт над ним же
{%- assign sep = " (" %}
{%- if ota == "true" %}{{ sep }}`domain::ota::Updater` — над разделами в памяти с отказами по заказу{% assign sep = ", " %}{% endif %}
{%- if settings_port == "true" %}{{ sep }}`settings::Settings` — над флешем в памяти{% assign sep = ", " %}{% endif %}
{%- if net_services contains "mqtt" %}{{ sep }}`mqtt::Tcp` — по кабелю между двумя стеками{% assign sep = ", " %}{% endif %}
{%- if has_modbus == "true" %}{{ sep }}узел протокола — над настоящим `modbus::Slave`{% assign sep = ", " %}{% endif %}
{%- if sep == ", " %}){% endif %}: фейк трейта, которого нет, тестов не держит, а
отказ, нужный тесту, разыгрывает флеш или сокет под настоящим типом.
Библиотека с одной реализацией зовётся в `domain` прямо
{%- assign sep = " (" %}
{%- if has_protobuf == "true" %}{{ sep }}`micropb`{% assign sep = ", " %}{% endif %}
{%- if net_services contains "mqtt" %}{{ sep }}`minimq`{% assign sep = ", " %}{% endif %}
{%- if net_services contains "ssh" %}{{ sep }}`sunset`{% assign sep = ", " %}{% endif %}
{%- if net_services contains "rest" %}{{ sep }}`picoserve`{% assign sep = ", " %}{% endif %}
{%- if has_canopen == "true" %}{{ sep }}`zencan`{% assign sep = ", " %}{% endif %}
{%- if settings_port == "true" %}{{ sep }}`sequential-storage`{% assign sep = ", " %}{% endif %}
{%- if ota == "true" %}{{ sep }}`embassy-boot`{% assign sep = ", " %}{% endif %}
{%- if sep == ", " %}){% endif %}. Цены у трейта в прошивке нет — обобщённый код
мономорфизуется, косвенных вызовов не появляется, — так что решает только то,
есть ли за ним вторая реализация.

Та же мерка — для датчиков и микросхем, которых в шаблоне ещё нет: объект
драйвера строит `cpu` и отдаёт полем `Board` (рычаг платы), а тип драйвера —
`adapters-hw` или внешний крейт, пока ему хватает трейтов `embedded-hal` (нужен
чип — `cpu`); трейт в `ports` — если датчиков одного назначения несколько и
логика над ними одна. Светодиоду, у которого реализация одна, хватает трейта
`embedded-hal`: свой трейт ему не нужен.
{%- if graph == "true" %}

### Фрагменты графа: цифры, типы слотов, большие объекты

Цифры узла — тоже в `domain`: `domain::heartbeat::WATCHDOG` фрагмент называет
полным путём `$crate::heartbeat::…`, так что от compose-site он не требует ни
одного объявления. Как они связаны с таймаутом железа и где какое звено
цепочки проверяется — `docs/watchdog.md`.
{%- if ota == "true" %}

**Типы ресурсных слотов** узла OTA — параметры фрагмента: `name: OTA_FRAG<F, R, const PARKED: usize>`,
а compose-site подставляет их в `fragments:` угловыми скобками
(`::domain::OTA_FRAG<::domain::ota::storage<app::storage::Ota>, cpu::System, OTA_CMD_PARKED>`). Слот — `static`, тип ему
нужен, а конкретный тип знает только `cross`; generic-`static` не бывает, и
параметр — единственный способ фрагмента назвать тип, которого он не видит.
Bound'ов у параметров нет намеренно: их держит сигнатура `ota::task`, и rustc
проверяет её, а не копию в DSL. Слот адаптера (`FLASH`) к тому же помечен
`local` — `Updater` не `Send` (`docs/modules/app-graph.md`, «OTA: узел уже в
графе…»); это допущение «один исполнитель» — `docs/flash.md`. Третий параметр,
`PARKED`, — не тип, а число мест ожидания входа `CMD`: его клиентов знает
compose-site, а не фрагмент (там же).
{%- endif %}

**Большой объект — слот `&'static mut T = static`, а не по значению**
(от килобайта): почему и как — `docs/modules/app-graph.md`.
{%- endif %}

### Цена решения «узлы — в `domain`»

`domain` зависит от `supervisor` ради контекста узла
в сигнатуре задачи, а вместе с ним транзитивно от `embassy-executor`,
`embassy-time` и `embassy-sync`. Прежнее правило «в `domain` нет embassy» отменено
сознательно — иначе задача либо оставалась бы в `cross` (то есть логика жила бы рядом с
железом), либо разговаривала с {% if graph == "true" %}графом{% else %}`supervisor`{% endif %} через собственные порты-обёртки, которых нужно по
одной на каждое поле контекста. Что НЕ отменено: `embassy-stm32` в `domain` по-прежнему
нет и быть не может, и host-тесты `domain` обязаны оставаться зелёными — платформу для
исполнителя и драйвер времени им дают dev-зависимости (`platform-std`, `mock-driver`,
см. `crates-host/domain/Cargo.toml`).

Если сомневаетесь — смотрите прецедент (обоснование целиком в doc-комментарии, не
повторяется здесь): `domain::ota` (typestate-состояния `Idle`/`Receiving`/`Ready`) —
раздел «Стейтчарты сюда не входят» в
`docs/modules/app.md`.{% if graph == "true" %} Пограничный случай в обратную сторону — `watchdog`: сам
по себе он чистая логика без HAL (из зависимостей — только `embassy-time`), но объявлен в `cross`, потому что
существует ради драйва аппаратного IWDG и без реализации его трейтов под конкретный
МК бесполезен.{% endif %}

{%- if ota == "true" or config == "true" or link_port == "true" or has_modbus == "true" or has_protobuf == "true" or has_canopen == "true" %}

### Что это значит в этом проекте

{% if ota == "true" -%}
- Адаптер обновления — конкретный тип `domain::ota::Updater`, его строит `app` над
  разделами флеша, которые отдаёт `Board` (`ports::Partitions`); порт перезагрузки
  `Reboot` для узла OTA реализует `cpu::system`.
{%- endif %}
{%- if config == "true" %}
- Хранилище настроек — конкретный тип `domain::settings::Settings`, его строит `app`
  над носителем, который отдаёт `Board`.
{%- endif %}
{%- if link_port == "true" %}
- `FrameLink` — канал целых кадров, который держит свой буфер (один на приём и
  ответ).{% if has_modbus == "true" %} Узел протокола `domain::MODBUS_FRAG` обслуживает его Modbus slave'ом
  (`domain::modbus::Slave`): обработчик один, трейта под него нет.{% endif %}
{%- if has_modbus == "true" or has_protobuf == "true" %}
- {% if graph == "true" %}Граф называет{% else %}Модули задач называют{% endif %} узел по протоколу и транспорту
  ({% if has_modbus == "true" %}`MODBUS_<транспорт>`{% if has_protobuf == "true" %}, {% endif %}{% endif %}{% if has_protobuf == "true" %}`PROTOBUF_<транспорт>`{% endif %}).
{%- endif %}
{%- if has_protobuf == "true" %}
{%- capture pb_links %}{% if has_uart == "true" or has_usb == "true" %}, адаптер
  кадрирования `adapters_logic::cobs::Cobs` поверх потока ({% if has_uart == "true" %}UART{% if has_usb == "true" %}, {% endif %}{% endif %}{% if has_usb == "true" %}USB CDC{% endif %}){% endif %}{% if has_tcp == "true" %}, тот же `Cobs`
  поверх TCP-сервера{% endif %}{% if has_udp == "true" %}, UDP-сокет `adapters_logic::net::UdpLink`{% endif %}{% endcapture %}
- Канал protobuf — {{ pb_links | remove_first: ", " }}; это `FrameDuplex`:
  брошенный приём не теряет кадр, ответ уходит из чужого буфера.
{%- endif %}
{%- if has_can == "true" and has_canopen != "true" %}
- Шина CAN — свой порт `CanBus`.
{%- endif %}
{%- endif %}
{%- if protocol == "modbus" %}
- `ports::Registers` — данные устройства, видимые по Modbus: его реализуют карта
  проекта в `domain` и обёртки над ней (общая ручка{% if ota == "true" %}, окно OTA{% endif %}), а кадры к нему
  переводит обработчик `domain::modbus::Slave` (адрес, широковещание, исключения).
{%- capture mb_links %}{% if modbus_rtu == "true" %}, `adapters_logic::modbus::Rtu` (RTU поверх потока
  {% if has_uart == "true" %}UART{% if has_usb == "true" %} или {% endif %}{% endif %}{% if has_usb == "true" %}USB CDC{% endif %}){% endif %}{% if modbus_tcp == "true" %}, `adapters_logic::modbus::Tcp` (MBAP поверх потока TCP){% endif %}{% if modbus_udp == "true" %}, `adapters_logic::modbus::Udp` (MBAP в датаграмме){% endif %}{% endcapture %}
- Канал slave'а — `FrameLink` с кадром «адрес и PDU»: {{ mb_links | remove_first: ", " }}.
{%- if modbus_master == "true" %}
- Те же каналы реализуют порт master'а `ModbusClient`, но рабочий master из
  коробки — только `Rtu` над UART{% if has_usb == "true" %} (над USB CDC — нет `ReadReady` — master'ом он не
  собирается){% endif %}; TCP- и UDP-каналы шаблона серверные — пишут тому, кто
  подключился или прислал последнюю датаграмму, а не выбранному slave'у (doc модуля
  `adapters_logic::modbus`).
{%- endif %}
{%- endif %}
{%- if protocol == "protobuf" %}
- Сообщения protobuf от хоста разбирает узел `domain::PROTOBUF_FRAG`, а в свои
  проверенные типы переводит обработчик подсистемы: `domain::protobuf::service` —
  сведения{% if ota == "true" %}, `domain::protobuf::service::OtaHandler` — команды обновления{% endif %}. Разводит их
  `domain::protobuf::Service` — логика приложения, а не порт.{% if ota == "true" %} Команды обновления
  обработчик отдаёт узлу OTA на вход `CMD` и отвечает хосту их исходом.{% endif %}
{%- endif %}
{%- if protocol == "canopen" %}
- `CanBus` — шина CAN под узлом CANopen `domain::CANOPEN_FRAG` (стек `zencan`): его
  реализует плата поверх CAN-контроллера чипа (`cpu::can`), а на хосте узел
  проверяется над фейком шины.
{%- endif %}
{%- endif %}

## Третий workspace: `chip-info` (справочник по чипу)

`crates-host/chip-info/` — хостовый инструмент, `cargo xtask pins [БЛОК|ПИН]`: выводы с
альтернативными функциями, DMA-каналы, источник тактирования и прерывания
выбранного чипа. Данные — `stm32_metapac::metadata::METADATA`, тот же
`stm32-data`, из которого `embassy-stm32` генерирует типы.

Два решения здесь осознанные, не переигрывать без запроса:

1. **Свой `[workspace]`, а не член корневого.** `stm32-metapac` выбирает чип
   Cargo-фичей (его `build.rs` паникует, если фич `stm32*` не ровно одна, —
   env-переменной это не обойти), фича подставляется при генерации, то есть в
   `[dependencies]` живёт Liquid. Манифест с Liquid не резолвится `cargo
   metadata`, и будь крейт членом корневого workspace, в самом репозитории
   шаблона сломались бы `cargo xtask lint` и `test host`. По этой же причине
   `cargo xtask pins` в репозитории шаблона намеренно падает с объяснением.
2. **Никакой генерации кода — только запросы к данным.** Описывать плату в
   `board.toml` и генерировать распиновку не нужно: распиновку проверяет
   компилятор (`SpiSck<SPI1>` для чужого пина
   не реализован, `Peri` не `Copy` — один вывод не отдать двум задачам,
   чип-фича `stm32-metapac` пакетная — пина не из корпуса нет и в типах).
   Генератор дублировал бы эти проверки и завёл второй источник правды.
   Справочник закрывает ровно то, чего компилятор не знает: какие выводы умеют
   нужный сигнал, не занят ли отладочный порт или кварц, от чего тактируется
   блок.

   `cargo xtask pins БЛОК --snippet` этому не противоречит: он **печатает**
   заготовку `bind_interrupts!`/`assign_resources!` в терминал, а не пишет
   файл. Вставляет её человек, дальше она обычный код проекта — второго
   источника правды не появляется. Таблица обработчиков прерываний
   (`HANDLERS` в `chip-info`) сверена с `embassy-stm32` 0.6 и при её
   обновлении требует перечитывания; это подсказка, решает компилятор.

   `cargo xtask pins --check` читает текстом все исходники
   `crates-cross/cpu/src` (`assign_resources!` — макрос, до раскрытия там
   токены, а не дерево; каталогом, а не одним файлом, потому что объявить
   группы проект волен где угодно) и ловит единственное, что не ловит
   компилятор: занятый отладочный порт (ненулевой код возврата) и выводы
   кварца/MCO (предупреждение).

Чип выбирается при генерации и прошит в проекте во многих местах, среди них: чип-фича
(`crates-cross/Cargo.toml`, `crates-host/chip-info/Cargo.toml`, `CHIP_FEATURE`
в `crates-host/chip-info/src/drift.rs`), имя и target (`CHIP`/`TARGET` в
`crates-host/xtask/src/project.rs`, `target` и `runner` в
`crates-cross/.cargo/config.toml`, `targets` в `rust-toolchain.toml`,
`CpuInfo::chip` в `crates-cross/cpu/src/cpu.rs`), раскладка (`memory.x` у
`app`{% if ota == "true" %}, `boot`{% endif %} и `target-tests`{% if ota == "true" %}, страницы в `[env]`{% endif %}). Сменить чип надёжнее
перегенерацией проекта с переносом своего кода. `chip-info` предупреждает только
об одном: в `crates-cross/Cargo.toml` нет чип-фичи, под которую он собран.

## `Board` отдаёт рычаги платы, а не периферию и не протоколы

Границу `cpu`/`bsp` → `app` пересекают рычаги платы — объекты, которыми можно
управлять, под трейтами:
{%- if has_uart == "true" or has_usb == "true" %} `embedded-io-async` ({% if has_uart == "true" %}поток UART{% if has_usb == "true" %}, {% endif %}{% endif %}{% if has_usb == "true" %}поток CDC{% endif %}),{% endif %}
{%- if ota == "true" or config == "true" %}
`embedded-storage(-async)` ({% if ota == "true" %}флеш под обновлением{% if config == "true" %}, {% endif %}{% endif %}{% if config == "true" %}носитель настроек{% endif %}),{% endif %}{% if graph == "true" %} трейт крейта
сторожа (`watchdog::HardwareWatchdog`),{% endif %} порты из
`crates-host/ports` там, где стандартного трейта нет{% if has_can == "true" or ota == "true" %} ({% if has_can == "true" %}`CanBus`{% if ota == "true" %}, {% endif %}{% endif %}{% if ota == "true" %}`Reboot`{% endif %}){% endif %}, — и объекты драйверов микросхем платы
({% if external_flash == "true" %}внешняя флеш W25Q; так же лягут{% else %}так лягут{% endif %} датчики и светодиоды; тип драйвера —
`adapters-hw` или внешний крейт{% if external_flash == "true" %}, как `w25q`{% endif %}, а строит объект
`cpu`). `Peripherals`, отдельные пины и группы `assign_resources!` наружу из
`cpu`/`bsp` не выходят: их потребляет `cpu::init`, собирая драйверы, и
`Board::new`, собирая рычаги. Приложение работает через трейты
и про регистры не знает.

Протоколов приложения над рычагами `bsp` не собирает: кадрирование транспорта, буферы
сообщений{% if has_net == "true" %}, сокеты протоколов{% if net_services contains "mqtt" %} и клиента MQTT{% endif %}{% endif %}{% if ota == "true" %}, адаптер обновления{% endif %}{% if config == "true" %}, хранилище настроек{% endif %} —
решение проекта, а не свойство платы. Их строит `app` (выше) в своей памяти:
захотел проект другой буфер или порт — правится
`app`{% if protocol_link == "true" or has_app_net == "true" %} ({% if protocol_link == "true" %}{% if graph == "true" %}`crates-cross/app/src/graph.rs`{% else %}`crates-cross/app/src/tasks/`{% endif %}{% if has_app_net == "true" %}, {% endif %}{% endif %}{% if has_app_net == "true" %}`crates-cross/app/src/net.rs`{% endif %}){% endif %}, плата не меняется. Буфер
заводится там, где решают его размер, — в `app`, — а узел получает ссылку.
{%- if has_usb == "true" or has_net == "true" %} Память, без которой рычаг не собрать
({% if has_usb == "true" %}буферы класса CDC{% if has_net == "true" %}, {% endif %}{% endif %}{% if has_net == "true" %}`StackResources` стека{% endif %}), — наоборот, у платы:
адаптер над ней строит она (выше).{% endif %}
{%- if has_uart == "true" or has_can == "true" or has_usb == "true" or has_net == "true" or external_flash == "true" %}

**Выводов шаблон не выбирает — до драйвера в поле `Board` стоит заглушка
(в модуле `cpu`/`bsp` своего транспорта).** Какой блок и на каких ножках, знает только плата. Пока драйвер не
подставлен, проект с заглушкой собирается и запускается: приём ждёт вечно (узел
спит, не занимая исполнитель), а передача молча выбрасывает данные. Заглушка —
часть платы, а не приложения: «железо, которого пока нет». Заменить её —
поменять псевдоним в модуле блока на драйвер `embassy-stm32`{% if has_can == "true" %} (у CAN — свой тип
над контроллером, реализующий `ports::CanBus`){% endif %}; рецепт — `docs/modules/cpu-*.md`
и `bsp-*.md` модуля блока.
{%- endif %}

`Board` один (`Board::new(cpu) -> Board`)
{%- if has_usb == "true" or has_net == "true" %}, и пары, которые нельзя собрать порознь,
собирает сама плата:{% if has_usb == "true" %} USB — `board.<транспорт>: bsp::usb::<транспорт>::Usb {
device, cdc }` (классы `embassy-usb` регистрируются до постройки устройства;
устройство — узлу `USB_*`, поток CDC — транспорту протокола){% endif %}{% if has_usb == "true" and has_net == "true" %} и{% endif %}{% if has_net == "true" %} сеть —
`board.ethernet: bsp::ethernet::Net { runner, stack }` (их рождает один `embassy_net::new`;
фоновая работа — узлу `NET`, стек — сокетам узлов). Стек строит плата, поэтому
и счёт сокетов у неё (`bsp::ethernet::SOCKETS`, `docs/modules/bsp-ethernet.md`).{% if rng_irq != "" %} Затравка стека{% if net_services contains "ssh" %} и бэкенд
`getrandom`{% endif %} над RNG — тоже `cpu` (`cpu::rng`).{% endif %}{% else %}.{% endif %}
{%- else %}.
{%- endif %} {% if graph == "true" %}Граф берёт `Board`
`boot:`-объектом ({% if ota == "true" %}`boot: boot: Boot;` — плата и рядом свойства образа от бинарника,
`boot.board.<поле>`{% else %}`boot: board: bsp::Board;`{% endif %}) и делит по полям{% if has_usb == "true" or has_net == "true" %}
({% if has_usb == "true" %}`board.<транспорт>.device`/`.cdc`{% if has_net == "true" %}, {% endif %}{% endif %}{% if has_net == "true" %}`board.net.runner`/`.stack`{% endif %}){% endif %}{% else %}Целиком
`Board` берёт `tasks::spawn_all(spawner, board{% if ota == "true" %}, IMAGE{% endif %})`{% endif %}. Отвергнуто: `Option`-поля в
`Board` (тип врёт, ошибка уходит в рантайм){% if has_usb == "true" %}, передача половины пары через
`static` (поток CDC не `Send`){% endif %} и отдельные `Drivers` с парами, собранными в
`app`: тогда `app` строил бы объекты, которые по смыслу — рычаг
платы. Прямое следствие того же правила: `embassy-stm32` нет и в манифесте `app` —
даже драйвер времени (`time-driver-any`) приложение включает фичей
`cpu/time-driver`.
{%- if graph == "true" %}

Сторож (поле `watchdog`) отдаётся **заряженным, но не запущенным** (`wdg::UnarmedBoardWatchdog`), а
запускает его инициализатор блока `watchdog:` графа — `= board.watchdog.arm()`;
почему там и почему забыть нельзя — `docs/watchdog.md`.
{%- endif %}
{%- if ota == "true" %}

Узел OTA получает `app::storage::Ota` (`ports::Partitions`: разделы `DFU` и
`STATE` со своими страницами, предел образа, равный `ACTIVE`, и отпечаток
раскладки). {% if graph == "true" %}Compose-site кладёт его во вход узла,
`domain::ota::OtaWiring { flash: Updater::new(boot.app::storage::ota(boot.board.flash)), reboot: cpu::System, running_version, confirmed }`,
прямо в `fragments:`{% else %}Носитель строит `app` из ручки `board.flash`{% endif %};
адаптер (`domain::ota::Updater` — конкретный тип домена, трейта нет) — над ним.
Разделы режет `app::storage` по символам
`memory.x` (`app::layout`), тем же, что читает bootloader: где они лежат, знает
раскладка, а она — дело приложения. Сам `cpu` про `domain` не знает: логика приёма и
применения образа живёт в `domain::ota` и видит только `Partitions`; host-тесты подают
адаптеру разделы в памяти, а саму нарезку проверяет сборка `crates-cross`. Образ приходит не по каналу,
а командами узла протокола на вход узла `CMD` ({% if graph == "true" %}`request:` графа, клиент —
`ota_cmd_requester()`{% else %}`static` в `crate::tasks::ota`{% endif %}; `docs/ota.md`). Вместимость раздела отдаёт сам
адаптер (`Updater::capacity`). Версия образа — свойство прошивки, а не
платы: её задаёт бинарник приложения (константа `IMAGE`, `domain::ota::Image`) во входе
узла (`running_version`){% if graph == "true" %} прямо в `fragments:`{% endif %}; ключ подписи — в
bootloader'е (`crates-cross/boot`), который подпись и проверяет.
{%- endif %}

**`cpu::init` — единственное место, где поднимается HAL**, и ничего «на будущее»
не настраивает: `embassy_stm32::init` (иначе `Peripherals` взять негде), кэши,
option bytes, распиновка; дальше — `Board::new(cpu)`, который только раскладывает
готовые объекты по полям. {% if graph == "true" %}Ни сторож не
взводится, ни периферия не{% else %}Периферия не{% endif %} конфигурируется «на будущее»:
что делать с объектом, решает приложение.
{%- if bank_switch != "" or cpu_freq_boost == "true" or cache != "" or core_baseline != "true" %}

{% if bank_switch != "" or cpu_freq_boost == "true" %}Исключения — option bytes ({% if bank_switch != "" %}`cpu::banks::ensure_single_bank()`{% if cpu_freq_boost == "true" %}, {% endif %}{% endif %}{% if cpu_freq_boost == "true" %}`cpu::clocks::ensure_cpu_freq_boost()`{% endif %}){% if cache != "" %} и{% else %}.{% endif %}{% elsif cache != "" %}Исключение —{% endif %}{% if cache != "" %} `cpu::cache::enable()`: он включает
кэши чипа сразу за `init` (`docs/clocks.md`, «Кэши»). Это не «на будущее»: с
завода кэши выключены, а знает, что есть у этого ядра, только `cpu`; периферию
ядра (`SCB`) он берёт через `steal()`, не трогая флаг `take()`.{% endif %}{% if core_baseline != "true" %} Ловушку
деления включает не плата, а `app` (`app/src/fault.rs`, первой строкой `main`).{% endif %}
{%- endif %}
{%- if external_flash == "true" %}

И внешняя флеш: микросхему опознаёт `cpu::external::init` — читает JEDEC ID{% if ext_flash_bus != "spi" %} и ставит
бит QE{% endif %}: без этого драйвер не знает объёма и не годится ни для одной
операции. `init` ждёт микросхему (до 2 с, если она ещё стирает после сброса)
таймерами `embassy_time`, поэтому зовёт его первая задача исполнителя (`start` в
`main` бинарника — `crates-cross/app/src/main.rs`{% if test_image == "true" %} и `src/bin/test-ota.rs`{% endif %}), а не
`block_on`: встроенной очереди таймеров нужен waker исполнителя. Не прошёл —
строка в лог, и флеш отказывает, а не паникует (docs/modules/cpu-external.md).
{%- endif %}

**Данные — сведения о чипе, и только они.** `cpu_info: C::CpuInfo` — имя,
заводской UID, объём flash, частота `sys` — лежит полем `Board`, хотя порта не
реализует: это то, что приложение сообщает о себе наружу (лог старта, ответ
хосту), а знает это только `cpu`. Тип объявлен в `cpu`, а не
в `ports`: домен его не читает, а порт заводится под то, чем пользуется
логика (раздел «Трейт — только под несколько реализаций» выше).
Понадобятся эти сведения домену — тогда тип и переедет в `ports`. По той же
мерке у `Board` нет метода под причину прошлой паники: домену она не нужна,
это диагностика старта, и её печатает `main` напрямую из `panic-persist`.

Целиком `rcc::Clocks` полем не хранится: это тип HAL, и состав его полей
генерируется под чип. `cpu::init` печатает его в лог при старте, а `sys`
числом кладёт в `CpuInfo` — их читает target-тест `clocks_match_intent`, см. `docs/clocks.md`.

{%- if ota == "true" %}

**Применение обновления — методы адаптера.** `mark_updated` — метод
`Updater`; запись о подписи (`ports::PendingImage`) кладётся обычным
`write` в запасную страницу `DFU`, отдельного трейта под подпись нет. Порядок
проверок перед вызовом — `domain::ota::apply`, и он
host-тестируем. Саму подпись
проверяет bootloader (`domain::ota::boot::screen_update`) — `docs/ota.md`.
{%- endif %}

**Метод — один, у самого типа.** У конкретного типа без трейта
(`Updater`, `Settings`, `Tcp`) методы — собственные; заводить рядом трейт с теми
же именами «на будущее» нельзя: собственный метод перекрыл бы трейтовый при
вызове, и вторая реализация, ради которой трейт заводят, работала бы мимо него.

**Liquid в корневом workspace — внутри комментариев.** Все члены корневого
workspace (`members` корневого `Cargo.toml`) и сам корневой `Cargo.toml`
компилируются и тестируются в самом репозитории шаблона (`cargo xtask lint`/`test
host`), поэтому их исходник обязан оставаться разбираемым Rust и TOML:

- теги `if`/`endif` — только в строках-комментариях: `//` в `.rs`, `#` в `.toml`;
- плейсхолдер (имя в двойных фигурных скобках) — только внутри строкового
  литерала (`pub const CHIP: &str = "…"` в `crates-host/xtask/src/project.rs`;
  так же `crates-host/xtask/src/pins.rs`{% if protocol == "canopen" %}, `crates-host/canopen/build.rs`{% endif %}) или в
  строке-комментарии, которую генерация превращает в код (приём с
  переменной `newline`: в проекте перевод строки отрывает текст от `//`/`#`).

Условное подключение — то, что зависит от ответа при генерации (невыбранный
протокол уходит вместе со своим крейтом и ссылками на него), — пишется этими двумя приёмами.
В репозитории это обычные комментарии и строки, и проверяются все ветки
сразу; в проекте Liquid вырезает невыбранное, а файлы и крейты целиком удаляет генерация.
Исключение — ветки, которые определяют одно имя по-разному (тип ресурса узла,
параметры фрагмента, сигнатура задачи, как у ключа хоста в `domain::ssh`):
компилируется первая, остальные — строки-комментарии с `newline`, и их
проверяет только `template-check`. Стек
протокола связи — порт, адаптер, узел, крейт примера и их зависимости — есть только в
проекте, где протокол выбран, и только его: проект без протокола не несёт ничего
из них. Модуль, который нужен любому проекту, объявлен безусловно
(`domain::cpu_load` есть в каждом).

**Задачи embassy не могут быть generic.** Если объект уезжает в задачу, его типу
нужен псевдоним — в сигнатуре `#[embassy_executor::task]`{% if graph == "true" %} и у слота узла{% endif %} нужен
конкретный тип.
{%- assign sep = "" %}
{%- capture levers %}
{%- if has_uart == "true" %}{{ sep }}`pub type Serial = ...`{% assign sep = ", " %}{% endif %}
{%- if has_usb == "true" %}{{ sep }}`bsp::usb::<транспорт>::Device`/`Cdc`{% assign sep = ", " %}{% endif %}
{%- if has_net == "true" %}{{ sep }}`bsp::ethernet::Stack`{% assign sep = ", " %}{% endif %}
{%- if ota == "true" %}{{ sep }}`app::storage::Ota`{% assign sep = ", " %}{% endif %}
{%- if config == "true" %}{{ sep }}`app::storage::ConfigFlash`{% assign sep = ", " %}{% endif %}
{%- endcapture %}
{%- assign sep = "" %}
{%- capture concrete %}
{%- if protocol_link == "true" %}{{ sep }}канал протокола из `adapters_logic` (`docs/modules/app.md`){% assign sep = ", " %}{% endif %}
{%- if ota == "true" %}{{ sep }}`domain::ota::storage<app::storage::Ota>`{% assign sep = ", " %}{% endif %}
{%- if config == "true" %}{{ sep }}`domain::settings::Settings<app::storage::ConfigFlash>`{% assign sep = ", " %}{% endif %}
{%- endcapture %} Рычагу платы его даёт `bsp` ({% if levers != "" %}{{ levers }}{% else %}`pub type X = ...`{% endif %})
{%- if concrete != "" %}, адаптеру — конкретный тип прямо {% if graph == "true" %}во входе узла{% else %}в задаче{% endif %} ({{ concrete }} — модуля
под одну строку `app` не заводит){% endif %}.
