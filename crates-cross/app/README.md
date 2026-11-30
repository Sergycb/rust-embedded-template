Крейт `app` — запуск прошивки и всё, что живёт рядом с ним в `cross`:
библиотека пакета и `#[entry]` бинарник{% if test_image == "true" %}ов{% endif %}.
{%- if test_image == "true" %}
Бинарников два: рабочий `app` (`src/main.rs`) и тестовый `test-ota`
(`src/bin/test-ota.rs`, `cargo xtask test host-target`) — запуск у них общий,
различаются только свойства образа (`IMAGE`). Правите запуск в `main.rs` —
правьте и там, иначе тест проверит обмен на другой прошивке.
{%- endif %}

**Библиотека.** `src/lib.rs` держит всё, что не запуск: модуль узлов
({% if graph == "true" %}`graph`{% else %}`tasks`{% endif %}), паникёр и логгер (`panic`), обработчик `HardFault`
(`fault`), границы разделов (`layout`) и их носители (`storage`), псевдонимы
чипа и платы (`Chip`, `Board`, `Mutex`) и `spawn_all`.

**Порядок запуска** (`main` бинарника):

1. ловушка деления на ноль (`fault::enable_div_0_trap`) — раньше всего прочего;
2. баннер: версия и коммит (`build::PKG_VERSION`, `build::SHORT_COMMIT`);
3. причина сброса (`cpu::System::take_cause`) — до `cpu::init`;
4. причина прошлого падения (`panic::take`) — читается один раз за запуск;
5. свой исполнитель (`raw::Executor` в `static`), не `#[embassy_executor::main]`;
6. цикл `domain::cpu_load::run(executor, wfe)`.

Первая задача `start` собирает плату (`bsp::Board::new(cpu::init())`) и зовёт
`app::spawn_all`; до неё в цикле не выполняется ничего.
{%- if ota == "true" %}
Свойства образа — константа `IMAGE` (версия и подтверждение): их получает
`spawn_all`{% if graph == "true" %} в `boot:`-объекте{% endif %}, а баннер печатает `IMAGE.text`.
{%- endif %}
{%- if graph == "true" %}
Граф получает плату целиком, так что узлы забирают её поля частичным move;
отказ спавна — паника: сторож уже тикает, кормить его некому.
{%- endif %}

Ручной цикл нужен ради замера сна: `WFE` у макроса спрятан внутри
`Executor::run`, и без своего цикла `domain::cpu_load` видит ноль тиков.

**Куда добавлять.** Узел — фрагмент в `crates-host/domain` плюс
{% if graph == "true" %}запись в `fragments:` графа (`src/graph.rs`){% else %}спавн в `src/tasks/`{% endif %}.
Канал протокола — конкретный тип в той же точке сборки, его `static`-память там
же. Рычаг платы — `bsp::Board`: `app` его только передаёт и не настраивает.

**Границы.** `app` про `embassy-stm32` не знает: периферия приходит из `bsp` и
`cpu`, логика — из `domain`. `main.rs` только запускает. Слои и правила —
`docs/architecture.md`; узел с нуля, службы и тесты — `docs/development.md`.
