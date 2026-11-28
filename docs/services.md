# Связь и службы: протокол, транспорты, службы и секреты

Тема файла — протокол и транспорты проекта, сетевые службы, консоли и правила обращения с их секретами.

{%- if interface != "none" %}

## Протокол связи и транспорты

При генерации выбраны {% if protocol != "none" %}протокол `{{protocol}}` и {% endif %}транспорты{% if protocol != "none" %} — по узлу на каждый
транспорт с протоколом, все работают параллельно над одними данными{% endif %}. Стек
других протоколов и интерфейсов в проект не попал.

| Транспорт | Узел ({% if graph == "true" %}в графе{% else %}задача в `crates-cross/app/src/tasks/`{% endif %}) | Заглушка до драйвера |
|---|---|---|
{%- assign xs = links | split: "," %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
| `{{ f[4] }}` — {% if f[0] == "uart" %}UART{% elsif f[0] == "can" %}CAN{% elsif f[0] == "usb" %}USB CDC ACM{% elsif f[0] == "tcp" %}TCP{% else %}UDP{% endif %} `{{ f[2] }}` | {% if f[3] == "modbus" %}`MODBUS_{{ f[4] | upcase }}`{% elsif f[3] == "protobuf" %}`PROTOBUF_{{ f[4] | upcase }}`{% elsif f[3] == "canopen" %}`CANOPEN_{{ f[4] | upcase }}`{% elsif f[3] == "cli" %}`CONSOLE` — консоль{% else %}протокола нет — объект ждёт ваш узел{% endif %}{% if f[0] == "usb" %}, `USB_{{ f[4] | upcase }}`{% endif %}{% if f[0] == "tcp" or f[0] == "udp" %}, `NET`{% endif %} | `crates-cross/cpu/src/{% if f[0] == "uart" %}com{% elsif f[0] == "can" %}can{% elsif f[0] == "usb" %}usb{% else %}eth{% endif %}.rs` (`docs/modules/{% if f[0] == "uart" %}cpu-com{% elsif f[0] == "can" %}cpu-can{% elsif f[0] == "usb" %}bsp-usb{% else %}bsp-ethernet{% endif %}.md`) |
{%- endfor %}

{%- if protocol != "none" and protocol != "cli" %}

Что править проекту:
{%- if protocol == "modbus" %} карту регистров `crates-host/domain/src/modbus/map.rs` и её
тип в `crates-cross/app/src/registers.rs` (псевдоним `Map` и начальное значение): карта одна на
все узлы `MODBUS_*`, каждый получает ручку к ней (`domain::modbus::SharedRegisters`), так
что запись по одному транспорту видна чтению по другому. Slave отвечает на функции
1–6, 15, 16 (coils, discrete inputs, holding и input registers) и 43/14 Read Device
Identification (производитель и модель — `crates-host/domain/src/modbus/slave.rs`,
ревизия — `build::PKG_VERSION` прошивки); на остальные — Illegal Function.{% if modbus_rtu == "true" %} По RTU
это так для всех открытых функций спецификации; кадр пользовательской функции
(65–72, 100–110), MEI, кроме 14, и FC08/00 длиннее двух байт данных slave
пропускает молча: длину кадра по коду функции не вывести, а без неё не
проверить CRC (`adapters_logic::modbus::Rtu`).{% endif %}
{%- elsif protocol == "protobuf" %} схему `crates-host/proto` и обработчики `crates-host/domain/src/protobuf/service.rs`.
{%- else %} словарь объектов `crates-host/canopen/device.toml`.
{%- endif %}
{%- if protocol_link == "true" %} Канал протокола (кадрирование, сокет) строит `app` над рычагом
платы конкретным типом: тип канала, его буферы и порт — {% if graph == "true" %}в привязке узла в
`crates-cross/app/src/graph.rs`{% else %}в задаче протокола `crates-cross/app/src/tasks/{{ protocol }}.rs`{% endif %} (`docs/modules/app.md`).{% else %} Шину CAN узел берёт как есть, без адаптера.{% endif %}
{%- endif %}

Выводы шаблон не выбирает: в поле `Board`{% if has_usb == "true" or has_net == "true" %} ({% if has_usb == "true" %}у USB — под устройство
`embassy-usb`{% if has_net == "true" %}, {% endif %}{% endif %}{% if has_net == "true" %}у Ethernet — под стек `embassy-net`{% endif %}; их собирает плата){% endif %} встаёт заглушка в модуле `bsp` транспорта, с которой проект
собирается и запускается, но узел ждёт впустую (`docs/architecture.md`). Подставить своё железо —
правка в модуле `bsp` транспорта по рецепту из таблицы
(`cargo xtask pins <БЛОК> --snippet`).
{%- if modbus_master == "true" %} Master Modbus —
не узел, а функции `domain::modbus::master` поверх `ports::ModbusClient`: что и как
часто опрашивать, решает узел приложения.
{%- endif %}
{%- if net_services contains "rest" %}

## REST API

Узлы `HTTP` (`crates-host/domain/src/http.rs`) — HTTP-сервер `picoserve` на порту 80,
по сокету стека на соединение (`HTTP_CONNECTIONS` в `[env]` `crates-cross/.cargo/config.toml`, пул `HTTP[{{ http_connections }}]` в графе).
`GET /api/info` — сведения об устройстве текстом{% if ota == "true" %}, `POST /api/reboot` — перезагрузка
командой узлу OTA{% endif %}; свои маршруты — в `router()` (`crates-host/domain/src/http/api.rs`).

```
curl -H "Authorization: Bearer $(cat rest-token.txt)" http://<адрес платы>/api/info
```

Токен — `rest-token.txt` в корне проекта: его создаёт `cargo xtask`, если файла
нет (`build`, `lint cross` и перед прошивкой), и он **коммитится**. Прятать его
незачем: прошивка вшивает токен (`crate::net::rest::TOKEN`), и он лежит открыто в
каждом образе, а по сети идёт открытым текстом — HTTP без TLS. От случайного
доступа он защищает, от того, кто слушает сеть или держит в руках `app.bin`, —
нет. Сменить токен — удалить файл и пересобрать; токен один на все платы — ниже,
«Секреты служб».
{%- endif %}
{%- if net_services contains "ssh" %}

## Консоль SSH

Узел `SSH` (`crates-host/domain/src/ssh.rs`) — сервер `sunset` на порту 22, одно
соединение, пользователь `admin`. Команды: `help`, `info`{% if ota == "true" %}, `reboot yes`{% endif %}, `exit`; свои — вариантами
enum `Command` (`crates-host/domain/src/console/shell.rs`), а `help`, историю, автодополнение
и редактирование строки строит `bareminal`. `shell` и `exec` оба работают:
`shell` — интерактивный (ANSI: стрелки, история, Tab) и рассчитан на PTY обычного
`ssh`; `exec` — без ANSI, для скриптов.

```
ssh admin@<адрес платы>
ssh admin@<адрес платы> info
```

Вход — по паролю (ниже, «Пароль консоли»).

{% if ssh_host_key == "config" -%}
Ключ хоста плата создаёт при первом старте и хранит в разделе настроек: у каждой
платы свой, и сброс его не меняет. Клиент запоминает ключ в `known_hosts` один раз;
стирание раздела `CONFIG` даёт новый ключ — и одно предупреждение клиента.
{%- else -%}
Ключ хоста — `ssh-host-key.bin` в корне проекта: его создаёт `cargo xtask`, если
файла нет (`build`, `lint cross` и перед прошивкой), и он коммитится. Один на все платы с этой прошивкой и открыт в образе: кто держит
`app.bin`, может выдать себя за плату (ниже, «Секреты служб»).{% if has_canopen == "true" %} Плата не хранит его сама потому, что раздел
настроек целиком забирает узел CANopen.{% endif %}
{%- endif %}

SSH тяжёлый: около 165 KiB флеша, 19 KiB статической RAM и ещё около 40 KiB стека
(обмен ключами ML-KEM) — `sunset` с ed25519, x25519, ML-KEM и ChaCha20-Poly1305, а
консоль `bareminal` (команды, `help`, история, автодополнение) добавляет ещё около
27 KiB флеша, поэтому генерация предлагает SSH только с разделом
приложения от 320 KiB. Случайность криптографии — аппаратный RNG через `getrandom`
(`crates-cross/cpu/src/rng.rs`). Попыток входа на соединение — не больше шести
и 30 секунд на вход: `sunset` их не считает, ограничивает узел. Консоль, в которой
15 минут ничего не вводили, закрывается: соединение у платы одно, и забытое окно
терминала не держит его вечно.
{%- endif %}
{%- if has_cli == "true" %}

## Консоль `cli`

Узел `CONSOLE` (`crates-host/domain/src/console.rs`) — консоль `bareminal` поверх
{% assign xs = links | split: "," %}{% for l in xs %}{% assign f = l | split: ":" %}{% if f[3] == "cli" %}`{{ f[4] }}` ({% if f[0] == "usb" %}USB CDC ACM{% else %}UART{% endif %}){% endif %}{% endfor %}.
Команды те же, что в SSH: `help`, `info`{% if ota == "true" %}, `reboot yes`{% endif %}, `exit`; свои — вариантами
enum `Command`. Терминалу нужен ANSI (стрелки, история, Tab): `picocom`, `minicom`,
PuTTY. Сначала консоль спрашивает пароль (`password:`, без эха; ниже, «Пароль
консоли»): неверный — отказ и секунда паузы до нового запроса. Срока молчания
нет: `exit` или Ctrl-D возвращают к паролю.

Консоль в проекте одна: с `cli` генерация не предлагает ни второй `cli`, ни SSH
(`net_services=ssh` с `cli` — ошибка). Порог раздела приложения — 128 KiB.
{%- endif %}
{%- if has_console == "true" %}

## Пароль консоли

Вход в консоль — всегда по паролю{% if net_services contains "ssh" %} (пользователь SSH — `admin`){% endif %}. Пароль задаёт
`post-script.rhai` при `cargo generate`: это **имя проекта плюс `00`**, например
`my-project00`. В прошивку (`domain::console::PASSWORD`) попадает только константа
`crates-host/domain/src/console/password.rs` — 16 байт соли и SHA-256(соль ‖ пароль);
файлов `console-password.*` в проекте нет. Плата сверяет предъявленный пароль с
хэшем за постоянное время.

Пароль — не секрет: он выводится из имени репозитория и одинаков у всех, кто это
имя знает. Для шаблона, стенда и закрытой сети этого достаточно; для устройства в
поле смените `console/password.rs` на случайный пароль (хэш — SHA-256 с солью) или
уберите консоль из сборки. Пароль один на все платы с этой прошивкой — ниже,
«Секреты служб».
{%- endif %}
{%- if net_services contains "mqtt" %}

## Клиент MQTT

Узел `MQTT` (`crates-host/domain/src/mqtt.rs`) подключается к брокеру из `mqtt.toml`
в корне проекта (адрес IPv4, порт, вход, префикс тем): публикует `status`, `info` и
раз в 10 с `telemetry` под `<prefix>/<uid>/`{% if ota == "true" %}, принимает `cmd/reboot`{% endif %}.
Файл создаёт `cargo xtask`, если его нет (`build`, `lint cross` и перед прошивкой), **впишите в него адрес
брокера** и закоммитьте: пароль лежит в образе открыто, TLS нет. Доступ к командам
ограничивает ACL брокера. Темы, ACL, как добавить поле и команду —
`docs/modules/app-mqtt.md`. Вход на брокер одинаков у всех плат — ниже, «Секреты служб».
{%- endif %}
{%- capture service_secrets %}{% if net_services contains "rest" %}, токен REST (`rest-token.txt`){% endif %}{% if net_services contains "ssh" %}{% if ssh_host_key == "file" %}, ключ хоста SSH (`ssh-host-key.bin`){% endif %}{% endif %}{% if net_services contains "mqtt" %}, вход на брокер MQTT (`mqtt.toml`){% endif %}{% endcapture %}
{%- if service_secrets != "" %}

## Секреты служб — одни на все устройства

Секреты служб этого проекта — {{ service_secrets | remove_first: ", " }} — сборка
вшивает в образ. Они лежат открыто в каждом `app.bin` и одинаковы на всех
устройствах, собранных из проекта: кто достал секрет из одной платы (отладочный
порт, дамп флеша) или из образа, тот знает его для всех, а сменить его можно только
перепрошивкой каждой. Для стенда и закрытой сети это допустимо. Устройствам в поле
нужен секрет на устройство: уникальное значение, которое производство записывает
каждой плате (раздел настроек, OTP) и прошивка читает при старте вместо
вшитого{% if net_services contains "ssh" %}{% if ssh_host_key == "config" %} (так в этом проекте уже устроен ключ хоста SSH){% endif %}{% endif %}.
Отладочный порт при этом закрывают защитой чтения (RDP). Шаблон этого не делает:
как выдавать и где хранить секреты, решает проект.
{%- endif %}

{%- else %}

В этом проекте транспортов и служб нет: протокол и интерфейсы не выбраны при генерации.

{%- endif %}
