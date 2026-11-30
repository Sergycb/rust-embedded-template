# Разработка: новый узел, тесты, службы, конвенции

## Первый свой узел

Узел — подсистема со своей задачей: объявление, задача и тесты живут в `domain`,
в `cross` остаётся только compose-site. Границы — [architecture.md](architecture.md).

1. **Модуль в `domain`** — `crates-host/domain/src/<узел>.rs` и строка
   `pub mod <узел>;` в `crates-host/domain/src/lib.rs`.
2. **Фрагмент** — `supervisor_fragment!` в том же модуле:
   `ctx: $crate::<узел>::<Узел>Ctx`, `task: $crate::<узел>::task`; всё, что
   фрагмент называет, — полным путём.
3. **Задача** — `pub async fn task(ctx: <Узел>Ctx<'_>)` с циклом по смыслу узла:
   периодическим, по событию, гонкой источников или typestate-состояниями.
4. **Новое слово DSL** — требует фичи `supervisor` в
   `crates-host/domain/Cargo.toml`: без неё слово не компилируется и называет фичу
   в ошибке; какие уже включены — `[features]` этого крейта.
5. **Compose-site** — {% if graph == "true" %}строка в `fragments:` файла
   `crates-cross/app/src/graph.rs`: `::domain::<УЗЕЛ>_FRAG as <УЗЕЛ>`. Имя узлу
   даёт эта запись. Узел со входом получает его там же —
   `… as <УЗЕЛ> = ::domain::<узел>::<Вход> { … }`; узел с параметрами — типы в
   угловых скобках{% else %}модуль задачи `crates-cross/app/src/tasks/<узел>.rs`,
   `mod <узел>;` в `crates-cross/app/src/tasks.rs` и вызов `spawn` в
   `spawn_all`. Задача embassy не бывает generic: её аргументы — рычаги `bsp` и
   типы `app`, а контекст собирается из локальных переменных кадра, по `&mut` на
   слот. Входы `request:` — `static` модуля задачи{% endif %}.
6. **Сторож** — {% if graph == "true" %}только если узел обещает прогресс. Поле
   `watchdog:` фрагмента и `const WATCHDOG` рядом с узлом; новый узел встаёт в
   `const`-assert в `crates-cross/app/src/graph.rs`, иначе цепочка таймаутов не
   проверяется. Узел, который ждёт события, которого может не быть всю жизнь
   платы, сторожем не отмечается.{% else %}сторожа в этом проекте нет — шаг
   пропускается.{% endif %}
7. **Железо — через рычаг платы.** Узел не берёт периферию сам: `bsp` отдаёт
   рычаг полем `Board`, а адаптер над ним, чей тип или память выбирает
   приложение, строит compose-site и отдаёт узлу во входе.
8. **Host-тест** — `mod tests` в модуле узла, не отдельным файлом.
   `supervisor::stand!` строит контекст и порты узла, время двигает `MockDriver`;
   гоняется только `cargo xtask test host`.
9. **Перед коммитом** — `cargo xtask lint`, `cargo xtask test host`,
   `cargo xtask lint cross`, `cargo xtask build`; узел обязан собираться и в
   `domain`, и в `crates-cross`.

## Тестирование

| Этап | Где | Команда | Нужна плата |
|---|---|---|---|
| host | `cargo nextest`, логика `domain` | `cargo xtask test host` | нет |
| target | внутри МК, `embedded-test` + `probe-rs` | `cargo xtask test target` | да |
| host-target | готовое устройство по протоколу проекта | `cargo xtask test host-target` | да, на связи |

`cargo xtask test all` идёт по этапам подряд; `cargo xtask test` без аргумента
печатает список и падает, ничего не запуская.

- Target-тесты (`crates-cross/target-tests/tests/test.rs`) проверяют только
  железо: `Board::new(cpu::init())` доходит до конца, драйвер времени тикает,
  флеш стирается, принимает запись и читает её. Логику поверх железа проверяют
  host и host-target.
- `crates-host/host-target-tests` говорит с устройством только через транспорт и
  протокол проекта. Адрес — `HOST_TARGET_ADDR` (ip, `ip:порт`, `udp://…`) или
  `HOST_TARGET_PORT` (COM-порт), скорость — `HOST_TARGET_BAUD`. Не задан — сценарии
  пропускаются, и `xtask` пишет, сколько и почему. Пробник нужен только для
  прошивки перед прогоном.
- Проверка частоты ядра выключена, пока не задана `EXPECTED_SYS_HZ`
  ([hardware.md](hardware.md)).
{%- if ci != "none" %}

- CI гоняет то же, что вы локально: `cargo xtask lint` и `test host`,
  `lint cross` и `build`. Этапы с платой на обычных раннерах не идут: джоб для
  платы включается переменной `HIL` и берёт раннер с меткой `stm32`.
- Сверх четырёх команд: `cargo hack check --feature-powerset` (каждое сочетание
  фич), `cargo deny check` по `deny.toml` и по `crates-cross/Cargo.lock`,
  `typos`, `rumdl check .` по **сгенерированному** проекту, покрытие
  `cargo llvm-cov` (порога нет, только подсказка) и дельта размера образа.
- Джоб `Pins`/`pins:check` идёт, только когда правили `crates-cross/cpu/src/`,
  `crates-host/chip-info/` или `crates-cross/Cargo.toml`: он ловит занятые выводы
  отладочного порта. Обязательной проверкой его делать нельзя — PR без
  распиновки его не запустит.
- Локально — те же команды, что в CI, их ставит `cargo xtask setup`.{% if ota == "true" %}
  Пуш тега `v*` запускает релизную сборку, ту же `cargo xtask build`.{% endif %}
{%- endif %}

## Связь и службы
{%- if interface != "none" %}

Транспорты и протокол выбраны при генерации; узел на каждый транспорт, все
работают параллельно над одними данными.

| Транспорт | Узел ({% if graph == "true" %}в графе{% else %}задача в `crates-cross/app/src/tasks.rs`{% endif %}) | Заглушка до драйвера |
|---|---|---|
{%- assign xs = links | split: "," %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
| `{{ f[4] }}` — {% if f[0] == "uart" %}UART{% elsif f[0] == "can" %}CAN{% elsif f[0] == "usb" %}USB CDC ACM{% elsif f[0] == "tcp" %}TCP{% else %}UDP{% endif %} `{{ f[2] }}` | {% if f[3] == "modbus" %}`MODBUS_{{ f[4] | upcase }}`{% elsif f[3] == "protobuf" %}`PROTOBUF_{{ f[4] | upcase }}`{% elsif f[3] == "canopen" %}`CANOPEN_{{ f[4] | upcase }}`{% elsif f[3] == "cli" %}`CONSOLE` — консоль{% else %}протокола нет — объект ждёт ваш узел{% endif %}{% if f[0] == "usb" %}, `USB_{{ f[4] | upcase }}`{% endif %}{% if f[0] == "tcp" or f[0] == "udp" %}, `NET`{% endif %} | `crates-cross/cpu/src/{% if f[0] == "uart" %}com{% elsif f[0] == "can" %}can{% elsif f[0] == "usb" %}usb{% else %}eth{% endif %}.rs` |
{%- endfor %}

- Выводы шаблон не выбирает: в поле `Board` стоит заглушка модуля своего
  транспорта. Проект собирается и запускается, приём ждёт впустую; подставить
  железо — правка в модуле по рецепту `cargo xtask pins <БЛОК> --snippet`.
- Канал протокола{% if protocol != "none" and protocol != "cli" %} {% if protocol_link == "true" %}строит
  `app` конкретным типом над рычагом платы: тип, буферы и порт — в
  {% if graph == "true" %}`crates-cross/app/src/graph.rs`{% else %}модуле задачи
  `crates-cross/app/src/tasks.rs`{% endif %}{% else %}берётся как есть, без
  адаптера{% endif %}{% else %} не нужен: протокола в проекте нет{% endif %}.
{% if protocol == "modbus" %}- Modbus: карта регистров — `crates-host/domain/src/modbus/map.rs`, её тип и
  начальное значение — `crates-cross/app/src/registers.rs`. Карта одна на все
  узлы `MODBUS_*`, каждый получает ручку (`domain::modbus::SharedRegisters`),
  поэтому запись по одному транспорту видна чтению по другому. Slave отвечает на
  функции 1–6, 15, 16 и 43/14, на остальные — Illegal Function. Master — функции
  `domain::modbus::master` поверх `ports::ModbusClient`, а не узел.
{% endif %}{% if protocol == "protobuf" %}- Protobuf: схема — `crates-host/proto`, обработчики —
  `crates-host/domain/src/protobuf/service.rs`; разводит их
  `domain::protobuf::Service`.
{% endif %}{% if protocol == "canopen" %}- CANopen: словарь объектов — `crates-host/canopen/device.toml`, стек и
  колбэки — локальные задачи `domain::canopen`.
{% endif %}{% if net_services contains "rest" %}
- **REST.** Узел `HTTP` (`crates-host/domain/src/http.rs`) — сервер `picoserve`
  на порту 80, сокет на соединение (`HTTP_CONNECTIONS` в `[env]`); `GET /api/info` —
  сведения об устройстве{% if ota == "true" %}, `POST /api/reboot` — перезагрузка
  командой узлу OTA{% endif %}. Свои маршруты — в `crates-host/domain/src/http/api.rs`.
  Токен — `rest-token.txt` в корне: создаёт `cargo xtask`, файл коммитится; по сети
  он идёт открытым текстом (HTTP без TLS).
{% endif %}{% if net_services contains "ssh" %}
- **SSH.** Узел `SSH` (`crates-host/domain/src/ssh.rs`) — `sunset` на порту 22, одно
  соединение, пользователь `admin`; `shell` — интерактивный ANSI, `exec` — для
  скриптов, свои команды — варианты `Command` из
  `crates-host/domain/src/console/shell.rs`. Ключ хоста
  {% if ssh_host_key == "config" %}плата создаёт при первом старте и хранит в
  разделе настроек{% else %}лежит в `ssh-host-key.bin` в корне, создаётся
  `cargo xtask` и коммитится{% endif %}. Шесть попыток входа, 30 секунд на вход,
  15 минут молчания закрывают консоль.
{% endif %}{% if has_cli == "true" %}
- **`cli`.** Узел `CONSOLE` (`crates-host/domain/src/console.rs`) — `bareminal`
  поверх потока консоли, команды те же; нужен ANSI-терминал. Консоль одна и вместо
  SSH, вход по паролю.
{% endif %}{% if net_services contains "mqtt" %}
- **MQTT.** Узел `MQTT` (`crates-host/domain/src/mqtt.rs`) — брокер из `mqtt.toml`
  в корне: публикует `status`, `info` и раз в 10 с `telemetry` под
  `<prefix>/<uid>/`{% if ota == "true" %}, принимает `cmd/reboot`{% endif %}. Файл
  создаёт `cargo xtask`; пароль в образе открыт, команды ограничивает ACL брокера.
{% endif %}{% if has_console == "true" %}
- **Пароль консоли.** Вход всегда по паролю. Пароль задаёт `post-script.rhai` при
  генерации (имя проекта плюс `00`); в прошивке — только соль и SHA-256 в
  `crates-host/domain/src/console/password.rs`. Пароль выводится из имени
  репозитория, секретом не является: для поля смените константу.
{% endif %}{% if net_services contains "rest" or net_services contains "ssh" or net_services contains "mqtt" or has_console == "true" %}
- **Секреты.** Секреты служб и консоли — одни на все устройства: сборка вшивает их
  в образ, и кто достал секрет из одной платы или из `app.bin`, знает его для всех.
  Для стенда и закрытой сети годится; устройству в поле нужен секрет на устройство
  (раздел настроек, OTP) и защита чтения отладочного порта — решает проект.
{%- endif %}

{%- else %}

В этом проекте транспортов и служб нет: протокол и интерфейсы не выбраны при
генерации.

{%- endif %}

## Конвенции

- **Зависимости.** Новую зависимость для `cross` нельзя считать рабочей на тёплом
  кеше: проверять `rm -rf crates-cross/target && cargo xtask build` из корня.
  Крейты `rust-lib` объявляются в том workspace, где используются, и все
  git-зависимости запинены на одну ревизию — поднимать во всех строках разом.
  Библиотека без компилируемого примера документируется `//!` модуля, где она
  применяется.
- **Host-тесты — только nextest.** Часы `MockDriver` одни на процесс; nextest
  запускает каждый тест отдельным процессом, а `cargo test` и IDE — потоками
  одного, и тесты двигают время друг другу.
- **Фичи.** У `app`, `bsp`{% if ota == "true" %} и `boot`{% endif %} нет фич
  `debug`/`release`, `log` и `defmt`: `defmt` включён всегда, `log` в прошивке не
  используется. Выбор ядра — Liquid при генерации, а не Cargo-фича. Фичи
  `supervisor` включаются точечно, по словам DSL.
- **`lib.rs` только объявляет:** атрибуты крейта, `//!`, `mod`, `pub use`,
  псевдонимы типов и `shadow!`. Функций и `impl` в нём нет.
- **Фейки** — `mod fake` в конце подменяемого модуля, перед `mod tests`; заглушка,
  которая едет в прошивку, — `pub mod stub` в `adapters-hw`.
- **Порядок в модуле:** `mod`, `use`, макросы, `const`, типы, `static`, функции,
  `mod fake`, `mod tests`; внутри вида публичное выше приватного. Группы 1–7
  держит clippy (`arbitrary_source_item_ordering`).
{%- if ota == "true" and ci != "none" %}
- **Релиз** — пуш тега `v1.2.3`, совпадающего с `version` в
  `crates-cross/Cargo.toml`; собирает `cargo xtask build`, подписывает
  `cargo xtask sign`, закрытый ключ приходит секретом CI. Lock-файлы закоммичены.
{%- endif %}
- **Инструменты.** `cargo xtask setup` ставит target, `probe-rs`, `flip-link`,
  `nextest` и то, что гоняет CI. `rumdl check .` запускать в сгенерированном
  проекте: в шаблоне в доках живёт Liquid. Дополнительно вручную: `cargo insta`,
  `cargo mutants`, `cargo bloat`, `cargo machete`, `taplo check`.
- **Ограничения, не баги.** Тактирование шаблон не настраивает — частоты
  выставляет проект; тулчейн запинен в `rust-toolchain.toml` ради
  воспроизводимого релиза, версию поднимают руками везде разом; образ у другого
  пользователя побайтно другой (абсолютные пути в метаданных) — сознательно.
