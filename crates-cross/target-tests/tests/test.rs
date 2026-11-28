//! Тесты, исполняемые на самом устройстве (`cargo xtask test target`).
//!
//! Средний этап трёхэтапной модели: host-тесты (`cargo xtask test host`)
//! гоняют логику `domain` на хосте и про железо ничего не знают, а
//! host-target тесты смотрят на готовое устройство снаружи, через его протокол.
//! Здесь — только железо: тактирование, драйвер времени и запись/чтение флеша.
//! Логику поверх железа (OTA, настройки, протокол) проверяют host- и
//! host-target-тесты, и библиотеку `app` этот бинарник не линкует: иначе в
//! одном образе оказались бы два `#[panic_handler]` — свой у `app` и свой у
//! `embedded-test`.
//!
//! Как это работает: `probe-rs run` (он же runner в `crates-cross/.cargo/config.toml`)
//! вычитывает список тестов прямо из ELF, заливает его один раз, а дальше на
//! каждый тест сбрасывает МК и говорит прошивке через semihosting, какой
//! именно тест выполнять — поэтому у каждого теста своя, чистая инициализация,
//! и `#[init]` ниже вызывается для каждого из них заново (иначе повторный
//! `cpu::init` паниковал бы).
//!
//! Тесты ниже — минимальный каркас: они проверяют то, что верно для любой
//! платы, и потому переживают генерацию под любой чип. Настоящие проверки
//! драйверов (UART отвечает, датчик отдаёт правдоподобные значения) дописывать
//! сюда же, по мере того как `Board` начнёт отдавать реальную периферию.

#![no_std]
#![no_main]

// Транспорт тот же, что в `app` (см. crates-cross/app/src/panic.rs), а паникёр —
// нет: здесь его даёт сам `embedded-test`, и это принципиально. Его
// `#[panic_handler]` заканчивается `semihosting::process::abort()`, который
// `probe-rs run` читает как «этот тест упал» и переходит к следующему;
// `panic-probe` вместо этого делает `udf()`, то есть HardFault, и один
// провалившийся `assert!` унёс бы с собой весь прогон.
use defmt_rtt as _;

#[embedded_test::tests]
mod tests {
    use embassy_time::{Duration, Instant, Timer};
{%- if flash_test == "true" %}
    use embedded_storage::nor_flash::{NorFlash, ReadNorFlash};
{%- endif %}

    /// Частота, которую вы задумали для этой платы, в герцах. `None` —
    /// проверка выключена, тест только печатает фактическое тактирование
    /// (дамп делает `cpu::init`) и следит за инвариантами ниже.
    ///
    /// Шаблон не может подставить сюда число: он знает чип, но не знает вашу
    /// плату — есть ли кварц, на какую частоту вы её считали. Заполняется один
    /// раз, когда тактирование настроено (`embassy_stm32::Config` в
    /// `config()` в `cpu/src/cpu.rs`): после этого любая правка PLL, которая
    /// изменила результат, роняет тест вместо того, чтобы всплыть через
    /// неделю кривым битрейтом.
    const EXPECTED_SYS_HZ: Option<u32> = None;
{%- if flash_test == "true" %}

    /// Чем читается стёртая страница флеша этого чипа.
    ///
    /// Подставляется при генерации из того же признака, по которому у
    /// `embassy-boot` включается фича `flash-erase-zero`: у L0/L1 стёртое
    /// состояние нулевое, у остальных семейств — `0xFF`.
    const ERASED: u8 = {% if erase_zero == "true" %}0x00{% else %}0xFF{% endif %};

    /// Заведомо НЕ стёртые байты — инверсия стёртого состояния.
    ///
    /// Именно инверсия, а не литерал: тест пачкает ими раздел, чтобы отличить
    /// работающее стирание от заглушки, и `0x00` на чипе со стиранием в ноль
    /// мусором не является. Длина кратна `WRITE_SIZE` самых крупных чипов (у
    /// H7 это 32 байта) — короче раздел записи не принимает.
    const DIRTY: [u8; 32] = [!ERASED; 32];
{%- endif %}

    /// Плата над чипом этого проекта — тот же `Board`, что у прошивки.
    type Board = bsp::Board<cpu::Cpu<cpu::ThreadModeRawMutex>>;
{%- if flash_test == "true" %}

    /// Границы раздела, который тест трогает: `DFU` при OTA во внутренней
    /// флеши, иначе `CONFIG`. Оба не входят в исполняемый образ, поэтому их
    /// можно стирать.
    #[expect(
        unsafe_code,
        reason = "границы — символы memory.x; объявить их можно только в `unsafe extern`"
    )]
    fn region() -> (u32, u32) {
{%- if ota == "true" and ota_store != "external" %}
        unsafe extern "C" {
            /// Начало `DFU` — смещение от базы флеша (или банка 2, если `DFU` в нём).
            static __bootloader_dfu_start: u8;
            /// Конец `DFU`.
            static __bootloader_dfu_end: u8;
        }
        (
            value(&raw const __bootloader_dfu_start),
            value(&raw const __bootloader_dfu_end),
        )
{%- else %}
        unsafe extern "C" {
            /// Начало раздела настроек — смещение от базы флеша.
            static __config_start: u8;
            /// Конец раздела настроек.
            static __config_end: u8;
        }
        (
            value(&raw const __config_start),
            value(&raw const __config_end),
        )
{%- endif %}
    }

    /// Значение символа линкера — его адрес (адресное пространство МК 32-битное).
    fn value(symbol: *const u8) -> u32 {
        symbol as u32
    }

    /// Стирает раздел, пишет в него и читает обратно — на настоящем драйвере.
    ///
    /// Сначала стирание и сверка прочитанного со стёртым значением чипа: это
    /// тот же признак `erase_zero`, по которому настраивается `embassy-boot`.
    /// Потом запись и чтение обратно. В конце — стирание, чтобы не оставлять
    /// в разделе мусор.
    fn erase_write_read<F: NorFlash>(flash: &mut F, from: u32, to: u32) {
        flash.erase(from, to).expect("раздел должен стираться");

        let mut read = [!ERASED; 32];
        ReadNorFlash::read(flash, from, &mut read).expect("стёртый раздел должен читаться");
        assert_eq!(
            read, [ERASED; 32],
            "стёртый флеш читается не тем значением, которое ждёт embassy-boot: \
             проверьте фичу flash-erase-zero и признак erase_zero в chip-select.rhai"
        );

        flash
            .write(from, &DIRTY)
            .expect("раздел должен принимать запись");
        ReadNorFlash::read(flash, from, &mut read).expect("записанное должно читаться");
        assert_eq!(read, DIRTY, "запись не читается обратно");

        flash
            .erase(from, to)
            .expect("раздел должен стираться после теста");
    }
{%- endif %}

    /// Выполняется перед каждым тестом (устройство между ними сброшено) и
    /// отдаёт результат тесту параметром.
    #[init]
    fn init() -> Board {
        Board::new(cpu::init())
    }

    /// Драйвер времени реально тикает. Проверка дешёвая, но ловит целый класс
    /// молчаливых поломок конфигурации (не тот источник тактирования, не
    /// включённый таймер): прошивка при этом стартует и «работает», а любой
    /// `Timer::after` висит вечно.
    #[test]
    async fn time_driver_advances(_board: Board) {
        let start = Instant::now();
        Timer::after(Duration::from_millis(10)).await;
        assert!(Instant::now() - start >= Duration::from_millis(10));
    }

    /// Тактирование получилось таким, каким задумано.
    ///
    /// С заполненной `EXPECTED_SYS_HZ` — единственная проверка в проекте,
    /// которая ловит расхождение «заказали одно — получили другое»:
    /// компилятор про частоты не знает ничего, а embassy проверяет только
    /// верхние границы шин (`assert!(hclk <= hclk_max)`). Конфигурация,
    /// дающая USB 47.5 вместо 48 мегагерц или UART с ошибкой по битрейту,
    /// стартует молча. С `None` тест только печатает дамп и предупреждает,
    /// что проверка выключена.
    ///
    /// Проверяется только `sys` — единственный домен, который заполняют все
    /// семейные реализации `rcc` в embassy; остальной состав `Clocks`
    /// генерируется под чип и в шаблоне неизвестен.
    #[test]
    #[expect(
        clippy::needless_pass_by_value,
        reason = "`embedded-test` отдаёт состояние `#[init]` по значению"
    )]
    fn clocks_match_intent(board: Board) {
        // Частота приходит данными из `Board::cpu_info`: `cpu::init` считал её у
        // HAL сам, пока владел `RCC`.
        let sys = board
            .cpu_info
            .sys_hz
            .expect("частота ядра должна быть посчитана");

        if let Some(expected) = EXPECTED_SYS_HZ {
            assert_eq!(
                sys, expected,
                "тактирование разошлось с задуманным (EXPECTED_SYS_HZ)"
            );
        } else {
            // Пока константа не заполнена, тест по сути только печатает дамп,
            // и зелёная галочка без этого предупреждения означала бы
            // «проверено», хотя не проверено ничего.
            defmt::warn!(
                "clocks_match_intent: EXPECTED_SYS_HZ не заполнена — проверка выключена, sys = {} Гц",
                sys,
            );
        }
    }

{%- if flash_test == "true" %}
    /// Флеш стирается, принимает запись и читает её обратно.
    ///
    /// Стирается раздел, которого нет в исполняемом образе: `DFU` при OTA во
    /// внутренней флеши или `CONFIG` при настройках во внутренней флеши.
    /// Проверяется именно железо: стирание, запись, чтение и стёртое значение
    /// чипа. Логику обновления и настроек поверх этих разделов проверяют
    /// host-тесты и `cargo xtask test host-target`.
    #[test]
    #[expect(
        clippy::needless_pass_by_value,
        reason = "`embedded-test` отдаёт состояние `#[init]` по значению"
    )]
    fn flash_erases_writes_and_reads(board: Board) {
        let (from, to) = region();
{%- if ota == "true" and ota_store != "external" %}
{%- if dfu_bank == "true" %}
        board.flash.bank2.lock(|cell| {
            erase_write_read(&mut *cell.borrow_mut(), from, to);
        });
{%- else %}
        board.flash.lock.lock(|cell| {
            erase_write_read(&mut *cell.borrow_mut(), from, to);
        });
{%- endif %}
{%- else %}
        board.flash.lock.lock(|cell| {
            erase_write_read(&mut *cell.borrow_mut(), from, to);
        });
{%- endif %}
    }
{%- endif %}
}
