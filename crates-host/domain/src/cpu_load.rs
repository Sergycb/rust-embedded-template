//! Узел `CPU_LOAD`: загрузка процессора в процентах по двум счётчикам тиков —
//! сколько прошло и сколько исполнитель проспал в `WFE`.
//!
//! **Точки входа.** [`run`](crate::cpu_load::run) — ручной цикл исполнителя из `main`; [`SleepTicks`](crate::cpu_load::SleepTicks),
//! [`sleep_ticks`](crate::cpu_load::sleep_ticks) и [`record_sleep_ticks`](crate::cpu_load::record_sleep_ticks) — счётчик сна; `load::CpuLoad` —
//! арифметика замера; [`CpuLoadCtx`](crate::cpu_load::CpuLoadCtx) и [`task`](crate::cpu_load::task) публикуют процент.
//!
//! **Инварианты.** `main` держит ручной цикл, а не `#[embassy_executor::main]`:
//! у макроса `WFE` спрятан внутри `Executor::run`, счётчик сна перестаёт расти, и
//! загрузка показывает 100% — молча, без ошибок компилятора и тестов. Первый
//! снимок не публикуется: сравнивать не с чем. Счётчик живёт здесь
//! (`cpu_load::sleep_ticks`), пополняет его [`run`](crate::cpu_load::run).
//!
//! **Куда смотреть.** `crates-cross/app/src/main.rs` — запуск; `load` — host-тесты;
//! `crates-cross/app/src/graph.rs` — подписчик; `docs/architecture.md` —
//! «Узлы не падают».

/// Загрузка процессора по двум счётчикам тиков: чистая арифметика без
/// времени, железа и каналов — см. модуль.
pub mod load;

/// Период замера, счётчик сна и его снимок — то, на чём стоит замер,
/// см. модуль.
mod sampling;

pub use sampling::SleepTicks;
pub use sampling::{WATCHDOG, record_sleep_ticks, run, sleep_ticks};

use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::watch;
use embassy_time::Timer;
use supervisor::Heartbeat;

use load::CpuLoad;
use sampling::{SAMPLE_INTERVAL, snapshot};

/// Контекст узла `CPU_LOAD` — то, что граф даёт задаче.
///
/// Тип объявлен здесь, а не в графе: подсистема говорит, что ей нужно,
/// приложение это конструирует — зависимость направлена от приложения к
/// подсистеме и никогда наоборот. Счётчик сна лежит здесь же
/// ([`sleep_ticks`]), отметку у сторожа даёт атрибут `watchdog:` графа, а
/// `Watch` с процентом объявлен `static` в блоке `instance!` — оттуда и
/// отправитель.
///
/// Одно место `Watch` — это не «один подписчик», а «место для одного»: кто
/// первым возьмёт `CPU_LOAD::PERCENT.receiver()` в `graph.rs`, тот его и
/// займёт.
#[expect(
    missing_debug_implementations,
    reason = "объекты платы в контексте (`Stack`, `Tcp`, `Updater`, шина, поток) не реализуют Debug"
)]
pub struct CpuLoadCtx {
    /// Счётчик тиков сна, который ведёт цикл исполнителя.
    pub sleep_ticks: &'static SleepTicks,
    /// Отметка у сторожа — после пробуждения и до измерения.
    ///
    /// Узел наблюдаем (`observe`): замерзающее измерение тише
    /// ненаблюдаемого, но не безопаснее, а сброса жалко. Без `observe`
    /// просрочка ушла бы в аппаратный сброс здоровой платы.
    pub heartbeat: Heartbeat,
    /// Последнее измеренное значение — для подписчика.
    pub percent: watch::Sender<'static, CriticalSectionRawMutex, u8, 1>,
}

/// Узел `CPU_LOAD` графа: раз в `SAMPLE_INTERVAL` публикует занятость
/// процессора в процентах.
///
/// `ctx.percent` — отправитель, который граф создал из
/// `static PERCENT` в блоке `instance!` графа. `Watch` хранит последнее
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
pub async fn task(ctx: CpuLoadCtx) {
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
