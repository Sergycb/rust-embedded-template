//! Паникёр и транспорт лога приложения: оба ровно по одному на бинарник.
//!
//! **Профили.** В dev — `panic-probe`: паника печатается в RTT, МК остаётся в
//! `HardFault` под отладчиком. В release — свой `#[panic_handler]`: дамп в
//! регион `PANIC` (`cargo xtask panic-info`), лог, `cpu::System::reset_now()`.
//! Флаг `PANICKING` — от повторного входа: паника внутри `defmt` вернулась бы
//! сюда же и замяла бы первую причину.
//!
//! **Инвариант.** Ровно один активный `#[global_logger]` и один
//! `#[panic_handler]` на бинарник: логгер линкер ищет по имени символа и на
//! двух даёт `symbol multiply defined`. Транспорт сейчас — `defmt-rtt`; замена
//! на UART — `docs/hardware.md`, и `defmt-rtt` тогда остаётся только под
//! `#[cfg(debug_assertions)]`.
//!
//! **Куда смотреть.** `src/main.rs` (порядок запуска), `src/fault.rs` (фолты),
//! `docs/hardware.md` (регион `PANIC`).

/// В dev-сборке паника печатается в RTT и оставляет МК в `HardFault` — под отладчиком.
#[cfg(debug_assertions)]
use panic_probe as _;

// RTT остаётся дефолтным транспортом в обоих профилях — шаблон не знает,
// какой конкретный USART на плате пользователь отведёт под лог без пробника.
// Паттерн замены (UART, без RTT/пробника) для release — в
// docs/hardware.md, подключается по мере готовности платы (`Board`
// должен будет отдавать рычаг UART под лог).
use defmt_rtt as _;

use core::cell::Cell;

use cortex_m::interrupt::Mutex;

/// Сообщение паники прошлого запуска: пишет [`take`], читает [`last`].
static LAST: Mutex<Cell<Option<&'static str>>> = Mutex::new(Cell::new(None));

/// Причина сброса этого запуска (`cpu::System::take_cause`): пишет
/// [`set_reset`], читает [`reset_cause`].
static RESET: Mutex<Cell<&'static str>> = Mutex::new(Cell::new("unknown"));

/// Запоминает причину сброса этого запуска для сведений об устройстве.
/// Зовёт `main` бинарника сразу за `cpu::System::take_cause`, до `cpu::init`.
pub fn set_reset(cause: &'static str) {
    cortex_m::interrupt::free(|cs| RESET.borrow(cs).set(cause));
}

/// Причина сброса, которую запомнил [`set_reset`]; до неё — `"unknown"`.
#[must_use]
pub fn reset_cause() -> &'static str {
    cortex_m::interrupt::free(|cs| RESET.borrow(cs).get())
}

/// Читает сообщение паники прошлого запуска и запоминает его для [`last`];
/// зовёт один раз `main`, до `cpu::init`. В dev — всегда `None`.
///
/// Один раз: `panic-persist` при чтении стирает свою магию, и второй вызов
/// `get_panic_message_utf8` вернул бы `None`. Строка живёт в регионе `PANIC`,
/// который до следующей паники никто не пишет, — отсюда `'static`.
#[must_use = "прочитать причину можно один раз — её печатают сразу"]
pub fn take() -> Option<&'static str> {
    // Паникёр dev-сборки — `panic-probe`: дамп никто не пишет, читать нечего.
    let last = if cfg!(debug_assertions) {
        None
    } else {
        panic_persist::get_panic_message_utf8()
    };
    cortex_m::interrupt::free(|cs| LAST.borrow(cs).set(last));
    last
}
{%- if has_protobuf == "true" or net_services != "" or has_cli == "true" %}

/// Сообщение, которое прочитал [`take`], — для сведений об устройстве; до
/// него — `None`.
#[must_use]
pub fn last() -> Option<&'static str> {
    cortex_m::interrupt::free(|cs| LAST.borrow(cs).get())
}
{%- endif %}

/// Пишет панику в переживающий сброс регион `PANIC` и в RTT, затем сбрасывает МК.
///
/// Сначала дамп, потом лог: дамп — то, ради чего обработчик существует, и
/// ничто в печати не должно ему помешать. Сама печать не блокируется (у
/// `defmt-rtt` фича `disable-blocking-mode`): не влезла в буфер — теряется,
/// и МК всё равно сбрасывается. Флаг — от повторного входа: паника внутри самого
/// defmt (чужой `Format`, логгер уже занят) вернула бы сюда же, затёрла бы
/// первую причину и паниковала бы снова, пока не кончится стек.
#[cfg(not(debug_assertions))]
#[panic_handler]
fn panic(info: &core::panic::PanicInfo) -> ! {
    use core::sync::atomic::{AtomicBool, Ordering};

    static PANICKING: AtomicBool = AtomicBool::new(false);

    cortex_m::interrupt::disable();
    // load/store, а не swap: на thumbv6m нет CAS, а прерывания уже выключены.
    if !PANICKING.load(Ordering::Relaxed) {
        PANICKING.store(true, Ordering::Relaxed);
        panic_persist::report_panic_info(info);
        defmt::error!("panic: {}", defmt::Display2Format(info));
    }
    cpu::System.reset_now()
}
