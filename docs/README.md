# Документация проекта

Документация — набор файлов-владельцев: каждый факт сформулирован полностью в одном файле,
остальные ссылаются на него. Здесь — единственный индекс и обоснование такого устройства;
правила и порядок проверки — [AGENTS.md](../AGENTS.md), знакомство и команды —
[README.md](../README.md).

## Темы

| Файл | О чём | Когда открывать |
|---|---|---|
| [architecture.md](architecture.md) | границы `domain`/`cross`, слои, «куда класть код», адаптеры и порты | добавляете код и не знаете, в какой крейт |
| [first-node.md](first-node.md) | свой узел по шагам: фрагмент и задача в `domain`, фича слова DSL `supervisor`, {% if graph == "true" %}запись в графе, сторож{% else %}модуль задачи в `app`{% endif %}, тест на хосте | заводите новую подсистему со своей задачей |
| [clocks.md](clocks.md) | дамп частот, `EXPECTED_SYS_HZ`, кэши и `DMA_NC`, ядро (фолты, ловушка деления), `CPU_FREQ_BOOST`, пороги размера | трогаете тактирование, кэши, обработчик фолтов или порог проверки |
{%- if ota == "true" %}
| [ota.md](ota.md) | приём образа, подпись, защита от отката, тест полного цикла | трогаете `domain::ota::Updater`, {% if shared_flash == "true" %}`cpu::flash`, {% endif %}`domain::ota` или `domain::ota::transfer` |
{%- endif %}
| [flash.md](flash.md) | {% if ota == "true" %}стёртое состояние (`0xFF` против `0x00`), {% endif %}{% if config == "true" %}раздел настроек, {% endif %}{% if shared_flash == "true" %}один `Flash` на всех, {% endif %}банки flash{% if ota_store == "external" %}, OTA с разделами на внешней флеши{% endif %} | трогаете {% if config == "true" %}`domain::settings`, {% endif %}{% if erase_page == "true" %}`flash_page`, {% endif %}{% if shared_flash == "true" %}`cpu::flash`, {% endif %}{% if ota == "true" %}`domain::ota`{% if graph == "true" %} (его `local`-слоты связаны с типом мьютекса){% endif %}, {% endif %}раскладку памяти |
{%- if graph == "true" %}
| [watchdog.md](watchdog.md) | связанные цепочкой таймауты узлов, почему узел `observe`, почему взводится в `spawn_all`, а не в `Board::new` | трогаете сторож или тайминги графа задач |
{%- endif %}
| [diagnostics.md](diagnostics.md) | паникёр по профилю, регион `PANIC`, причина сброса, чего в диагностике нет ({% if ota == "true" %}причины падений bootloader'а, {% endif %}замера стека) | трогаете паникёр, флаги сброса, `cargo xtask panic-info` или раскладку RAM |
| [testing.md](testing.md) | этапы `host`, `target`, `host-target`, граница между ними, что запускает CI | выбираете этап проверки или правите джоб |
| [services.md](services.md) | протокол и транспорты, REST, SSH, консоль `cli`, MQTT, секреты служб | подключаете службу или меняете транспорт |
| [conventions.md](conventions.md) | feature-флаги, правила добавления зависимостей, host-тесты только через nextest, правило `lib.rs`, фейки (`mod fake`), порядок объектов в модуле, инструменты, осознанные ограничения (тулчейн, воспроизводимый релиз) | добавляете зависимость или фичу, поднимаете тулчейн, тест с часами нестабилен, пишете фейк для теста, ищете инструмент |
| [resources.md](resources.md) | `assign_resources!`: какие группы уже есть, как добавить свою и собрать из неё рычаг `Board` | заполняете распиновку своей платы |
| [buffers.md](buffers.md) | рецепт zero-copy DMA-буфера на `bbqueue` (зависимости в шаблоне нет), чем он не `embassy_sync::Pipe` | заводите статический буфер под периферию |

## Заметки модулей

`modules/` — документация модулей. Большая часть заметок подключена в код через
`#![doc = include_str!(...)]` и правится вместе с кодом модуля; остальные — отдельные
файлы. Заголовков `#` в заметках нет, поэтому ссылки на них файловые.{% if net_services contains "mqtt" %} `app-mqtt.md` — отдельный, без `include_str!`.{% endif %}{% if ota == "true" %} `boot/` — [ota.md](ota.md).{% endif %}

| Модуль | О чём | Когда открывать |
|---|---|---|
| [app.md](modules/app.md) | app-оркестрация, `main`, `spawn_all` | правите app-entry/оркестрацию |
| [app-cpu-load.md](modules/app-cpu-load.md) | замер загрузки, цикл исполнителя | правите замер/тайминги |
{%- if graph == "true" %}
| [app-graph.md](modules/app-graph.md) | граф узлов, слоты, `static`, watchdog | правите граф/сборку узлов |
{%- endif %}
{%- if net_services contains "mqtt" %}
| [app-mqtt.md](modules/app-mqtt.md) | MQTT: темы, `mqtt.toml`, ACL, добавление полей/команд | правите MQTT (отдельный, без `include_str!`) |
{%- endif %}
| [app-layout.md](modules/app-layout.md) | `app::layout`{% if ota == "true" %} и `boot::layout`{% endif %}: символы `memory.x`, разделы, fingerprint | правите раскладку/OTA |
| [board.md](modules/board.md) | `Board<C>`, `cpu::CpuInfo`, сборка рычагов, граница `cpu`/`bsp` → `app` | правите board/рычаги платы |
{%- if has_net == "true" %}
| [bsp-ethernet.md](modules/bsp-ethernet.md) | сеть: стек и сокеты платы | правите сеть |
{%- endif %}
{%- if has_usb == "true" %}
| [bsp-usb.md](modules/bsp-usb.md) | USB/CDC, пары | правите USB |
{%- endif %}
| [cpu.md](modules/cpu.md) | чип: `cpu::init`, `Cpu`, `wiring`, `split` | правите инициализацию чипа |
{%- if has_can == "true" %}
| [cpu-can.md](modules/cpu-can.md) | CAN-рычаг, заглушка до драйвера платы | правите CAN |
{%- endif %}
{%- if config_store == "eeprom" %}
| [cpu-eeprom.md](modules/cpu-eeprom.md) | внутренняя EEPROM как носитель настроек | правите настройки на EEPROM |
{%- endif %}
{%- if external_flash == "true" %}
| [cpu-external.md](modules/cpu-external.md) | внешняя флеш W25Q, init, заглушка шины | правите внешнюю флеш |
{%- endif %}
| [cpu-flash.md](modules/cpu-flash.md) | флеш чипа: замок, сырая ручка, разделы | правите флеш/раскладку |
{%- if has_net == "true" and rng_irq != "" %}
| [cpu-rng.md](modules/cpu-rng.md) | RNG, затравка, getrandom | правите RNG/сеть/SSH |
{%- endif %}
{%- if has_uart == "true" %}
| [cpu-com.md](modules/cpu-com.md) | UART/транспорты, заглушка | правите UART |
{%- endif %}
| [cpu-system.md](modules/cpu-system.md) | `cpu::System`: сброс, причина сброса, `Reboot` | правите reset/паникёр |
{%- if graph == "true" %}
| [cpu-wdg.md](modules/cpu-wdg.md) | сторож, арма, таймауты | правите watchdog |
{%- endif %}
| [fault.md](modules/fault.md) | HardFault, ловушка деления | правите обработку фолтов |
| [panic.md](modules/panic.md) | паникёр `app`, panic-persist, дефолтный транспорт | правите паникёр/диагностику |

## Почему документация устроена так

- **Один индекс.** Перечень файлов — только здесь: искать документацию начинают с одного
  места, а не с трёх хабов. Каждое имя — ссылка, поэтому переименование файла ловит
  `rumdl`, а не читатель.
- **Хабы отделены от тем.** `AGENTS.md` держит правила и запреты, `README.md` — знакомство,
  быстрый старт и команды, `MAINTAINING.md` — сопровождение шаблона, а обоснования и
  процедуры живут в тематических файлах. Хаб отвечает на вопрос «что можно и что делать»,
  тематический файл — «почему так и как устроено».
- **Ссылка вместо пересказа.** Ссылка не содержит чисел и пересказа цели, поэтому не
  устаревает вместе с ней; правка нужна только при переименовании файла или заголовка.
  Пересказ в хабе запрещён: он экономит один переход и создаёт вторую копию факта.
- **Значения — у владельцев.** Размеры страниц, номера каналов, имена выводов и версии
  меняются при обычной разработке; в хабах остаются только формы правил («одно число на
  `boot` и `cpu::flash`»), а сами значения — в файле-владельце.
- **Деление — по теме, не по размеру.** Файл делится, когда в нём появляется вторая
  независимая тема; крупные однотемные файлы остаются целыми, иначе правка ссылок при
  каждом переходе дороже выигрыша.
