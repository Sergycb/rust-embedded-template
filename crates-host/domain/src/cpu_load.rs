//! Узел `CPU_LOAD`: загрузка процессора в процентах по двум счётчикам тиков —
//! сколько прошло и сколько исполнитель проспал в `WFE`.
//!
//! **Точки входа.** [`run`](crate::cpu_load::run) — ручной цикл исполнителя из `main`; [`SleepTicks`](crate::cpu_load::SleepTicks),
//! [`sleep_ticks`](crate::cpu_load::sleep_ticks) и [`record_sleep_ticks`](crate::cpu_load::record_sleep_ticks) — счётчик сна; `load::CpuLoad` —
//! арифметика замера; {% if graph == "true" %}`CPU_LOAD_FRAG` и [`task`](crate::cpu_load::task) публикуют процент{% else %}[`log_load`](crate::cpu_load::log_load) пишет
//! процент в лог{% endif %}.
//!
//! **Инварианты.** `main` держит ручной цикл, а не `#[embassy_executor::main]`:
//! у макроса `WFE` спрятан внутри `Executor::run`, счётчик сна перестаёт расти, и
//! загрузка показывает 100% — молча, без ошибок компилятора и тестов. Первый
//! снимок не публикуется: сравнивать не с чем. Счётчик живёт здесь
//! (`cpu_load::sleep_ticks`), пополняет его [`run`](crate::cpu_load::run).
//!
//! **Куда смотреть.** `crates-cross/app/src/main.rs` — запуск; `load` — host-тесты;
//! {% if graph == "true" %}`crates-cross/app/src/graph.rs` — подписчик{% else %}`crates-cross/app/src/tasks.rs` — спавн{% endif %};
//! `docs/architecture.md` — «Узлы не падают».

/// Загрузка процессора по двум счётчикам тиков: чистая арифметика без
/// времени, железа и каналов — см. модуль.
pub mod load;

/// Период замера, счётчик сна и его снимок — то, на чём стоит замер,
/// см. модуль.
mod sampling;

pub use sampling::SleepTicks;
pub use sampling::{record_sleep_ticks, run, sleep_ticks};
// {%- if graph == "true" %}
pub use sampling::WATCHDOG;
// {%- else %}
pub use sampling::log_load;
// {%- endif %}

// {%- if graph == "true" %}
use embassy_time::Timer;

use load::CpuLoad;
use sampling::{SAMPLE_INTERVAL, snapshot};

// Вход узла — `IdleMeter`: структуру эмитит сам фрагмент (`boot: …
// struct`). Собирает её compose-site из того, что знает
// приложение (счётчик лежит здесь же, в `domain::cpu_load`).
//
// Тип объявлен здесь, а не назван графом, по правилу фрагментов
// `supervisor`: подсистема говорит, что ей нужно, приложение это
// конструирует — зависимость направлена от приложения к подсистеме и никогда
// наоборот.
//
// Узел объявлен здесь же, где лежит его задача, — как `HEARTBEAT_FRAG` в
// `domain::heartbeat`; compose-site (`crates-cross/app/src/graph.rs`) только
// перечисляет фрагмент, называет узел (`as CPU_LOAD`) и кормит его входом.
//
// `ctx:` — по той же причине, что в `domain::heartbeat`: контекст [`CpuLoadCtx`]
// эмитит фрагмент здесь, в `domain`, а не compose-site, и автомат стоит на нём
// рядом с узлом. Поле слота в нём — `&mut &'static SleepTicks`, поле
// публикации — `watch::Sender` из `sync-unsized`.
//
// `boot: inputs:` — собственная привязка фрагмента: compose-site пишет
// `fragments: [::domain::CPU_LOAD_FRAG as CPU_LOAD = ::domain::cpu_load::IdleMeter { sleep_ticks: … }]`,
// а `spawn_all` связывает её первой строкой пролога, и инициализатор слота ниже
// читает её поле. Так фрагмент не видит `Board` вовсе — только то, что ему
// дали, и счётчик не может «забыться» при заполнении: без него узел не
// собрался бы.
//
// `SLEEP_TICKS` — ресурсный слот, а не `shared:`, потому что значение пришло
// извне и принадлежит не узлу, а циклу исполнителя: слот отдаёт его на время
// прогона и забирает назад, `shared` просто делил бы ссылку. `&'static` в
// типе слота — ровно то, что нужно, чтобы ссылка пережила создание
// статика.
//
// `PERCENT: u8; 1` — количество подписчиков задано явно, потому что в свежем
// проекте их ноль, а без числа макрос такое объявление не принимает. Один
// слот — это не «один подписчик», а «место для одного»: кто первым позовёт
// `cpu_load_percent_receiver()` в `graph.rs`, тот и займёт его.
//
// `watchdog:` — с отметкой после измерения, поэтому узел наблюдаем (`observe`):
// замерзающее измерение тише ненаблюдаемого, но не безопаснее, а сброса
// жалко. Без `observe` просрочка ушла бы в аппаратный сброс здоровой платы.
supervisor::supervisor_fragment! {
    name: CPU_LOAD_FRAG;
    boot: inputs: struct $crate::cpu_load::IdleMeter;

    node resources: [
            /// Счётчик тиков сна, который ведёт цикл исполнителя.
            SLEEP_TICKS: &'static $crate::cpu_load::SleepTicks = inputs.sleep_ticks
        ],
        publish: [PERCENT: u8; 1],
        watchdog: $crate::cpu_load::WATCHDOG observe,
        ctx: $crate::cpu_load::CpuLoadCtx,
        task: $crate::cpu_load::task;
}

/// Узел `CPU_LOAD` графа: раз в `SAMPLE_INTERVAL` публикует занятость
/// процессора в процентах.
///
/// `ctx.percent` — отправитель, который граф создал из
/// `publish: [PERCENT: u8; 1]` во фрагменте выше. `Watch` хранит последнее
/// значение, так что подписчик получит и пропущенные интервалы, лишь показав
/// последний из них: счётчик знает «сколько сейчас», а не «сколько было когда».
///
/// Отметка у сторожа — ПОСЛЕ пробуждения и до измерения: «узел жив» здесь
/// значит ровно «узел дождался своего интервала», а не «future опрашивают».
/// Автоматической отметки по факту опроса нет намеренно — иначе сторож
/// сторожил бы исполнитель, а не работу (см. `domain::heartbeat`).
///
/// Первый снимок уходит в никуда (сравнивать не с чем) — так и задумано,
/// см. `CpuLoad::sample`.
///
/// У узла нет выхода: узел не падает (docs/architecture.md, «Узлы не падают»),
/// и `task` не возвращается.
pub async fn task(ctx: CpuLoadCtx<'_>) {
    let mut load = CpuLoad::new();
    loop {
        // `Timer::after` считает интервал от завершения прошлого замера:
        // пропущенные такты не догоняются пачкой, а процент считается по
        // фактическому приросту тиков между снимками.
        Timer::after(SAMPLE_INTERVAL).await;
        ctx.heartbeat.feed();
        if let Some(percent) = load.sample(snapshot(ctx.sleep_ticks)) {
            ctx.percent.send(percent);
        }
    }
}
// {%- endif %}
