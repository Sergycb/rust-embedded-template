//! RNG чипа: затравка сетевого стека{% if net_services contains "ssh" %} и случайность для SSH{% endif %}.
//!
//! **Точки входа.** `seed` зовёт `cpu::init` и отдаёт 64 бита затравки
//! `embassy-net`{% if net_services contains "ssh" %}; генератор остаётся бэкендом `getrandom`
//! (символ `__getrandom_v03_custom`){% else %}; генератор дропается сразу{% endif %}.
//! **Инварианты.** Клок `RNG` даёт `config()` в `cpu::init`: без него `seed`
//! паникует или виснет в `Rng::new`. Клок не ниже AHB/16 — иначе блок не
//! выдаёт слов.
{%- if net_services contains "ssh" %}
//! Байты `getrandom` выдаются кусками по [`CHUNK`] под критической секцией;
//! крейтам на `rand_core` 0.6/0.9 нужна обёртка над `getrandom::fill`.
{%- endif %}
{%- if rng_irq != "RNG" %}
//! Прерывание `{{rng_irq}}` общее с соседним блоком: оба обработчика — в одном
//! `bind_interrupts!` здесь же, второй с тем же именем линкер отвергнет.
{%- endif %}
//! **Куда смотреть.** `config()` в `cpu.rs`, `docs/hardware.md`{% if net_services contains "ssh" %}, `docs/development.md` (SSH){% endif %}.
{%- if net_services contains "ssh" %}

use core::cell::RefCell;
{%- endif %}

use embassy_stm32::peripherals::RNG;
use embassy_stm32::{bind_interrupts, rng};
{%- if net_services contains "ssh" %}
use embassy_sync::blocking_mutex::Mutex;
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
{%- endif %}

bind_interrupts!(struct Irqs {
    {{rng_irq}} => rng::InterruptHandler<RNG>;
});
{%- if net_services contains "ssh" %}

/// Сколько байт выдаётся под одной критической секцией. Блок отдаёт слово
/// за десятки тактов своего клока, и весь запрос под одной секцией держал бы
/// прерывания (USB, Ethernet) выключенными, пока не заполнен буфер любой длины.
const CHUNK: usize = 32;
{%- endif %}

/// Генератор случайных чисел платы. Блок включён, пока объект жив, и
/// выключается, когда его дропают: клок ему дан конфигом HAL (`config()` в
/// `cpu::cpu`).
type Rng = rng::Rng<'static, RNG>;
{%- if net_services contains "ssh" %}

/// Генератор платы после затравки сетевого стека — бэкенд `getrandom`.
///
/// `CriticalSectionRawMutex`, а не неблокирующий: `getrandom` — глобальная
/// функция, и откуда её позовут, решает чужой крейт. Так этот мьютекс не
/// входит в допущение «один исполнитель» (`docs/hardware.md`).
static GENERATOR: Mutex<CriticalSectionRawMutex, RefCell<Option<Rng>>> =
    Mutex::new(RefCell::new(None));

/// Затравка сетевого стека — 64 бита (два слова) генератора; сам генератор остаётся
/// бэкендом `getrandom` — случайность для SSH. Зовёт `cpu::init`, один раз.
pub(crate) fn seed(resources: crate::wiring::RngResources) -> u64 {
    let mut rng = Rng::new(resources.rng, Irqs);
    let seed = rng.next_u64();
    GENERATOR.lock(|cell| *cell.borrow_mut() = Some(rng));
    seed
}

/// Бэкенд `getrandom` 0.4 (имя символа у него с 0.3 не менялось).
///
/// Оба пути крипто-крейтов к случайности сходятся сюда (модуль, «Случайность
/// для криптографии: `getrandom`»).
///
/// Генератора ещё нет — `UNEXPECTED`: `cpu::init` ставит его до первого
/// узла, так что это ошибка сборки прошивки, а не случай в поле.
#[expect(
    unsafe_code,
    reason = "внешний символ, который ищет `getrandom`, и запись по его указателю \
              (`crates-cross/Cargo.toml`, `[workspace.lints.rust]`)"
)]
#[unsafe(no_mangle)]
unsafe extern "Rust" fn __getrandom_v03_custom(
    dest: *mut u8,
    len: usize,
) -> Result<(), getrandom::Error> {
    // SAFETY: `getrandom` передаёт `len` байт по `dest`, доступных на запись, но,
    // возможно, неинициализированных: срез над ними — только после обнуления.
    let dest = unsafe {
        core::ptr::write_bytes(dest, 0, len);
        core::slice::from_raw_parts_mut(dest, len)
    };
    for chunk in dest.chunks_mut(CHUNK) {
        GENERATOR
            .lock(|cell| cell.borrow_mut().as_mut().map(|rng| rng.fill_bytes(chunk)))
            .ok_or(getrandom::Error::UNEXPECTED)?;
    }
    Ok(())
}
{%- else %}

/// Затравка сетевого стека — 64 бита (два слова) генератора. Блок выключается, когда
/// генератор дропается на выходе: больше он прошивке не нужен (бэкенд
/// `getrandom` над ним заводит служба `ssh`).
pub(crate) fn seed(resources: crate::wiring::RngResources) -> u64 {
    Rng::new(resources.rng, Irqs).next_u64()
}
{%- endif %}
