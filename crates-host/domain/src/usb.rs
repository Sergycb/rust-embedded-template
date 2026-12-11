//! Узел `USB`: ведёт USB-устройство `embassy-usb`.
//!
//! Устройство — это классы (CDC ACM под протоколом) и фоновая работа,
//! которая отвечает хосту на управляющие запросы и гоняет пакеты:
//! `UsbDevice::run`. Её место — узел графа: порядок старта и исход — общие
//! для всех задач. Узел не знает, что за драйвер под устройством (USB-блок
//! платы или заглушка), — это параметр контекста.
//!
//! `UsbDevice::run` не возвращается.

pub use embassy_usb::UsbDevice;

use defmt_or_log::info;
use embassy_usb::driver::Driver;

/// Контекст узла `USB`: само устройство.
///
/// `<U>` — `UsbDevice<'static, D>` над драйвером платы, которого `domain` не
/// видит: `UsbDevice<'_, D>` требует `D: Driver`, поэтому граница — в
/// сигнатуре задачи. Драйвер вправе быть `!Send` (периферия), и это не
/// помеха: задача живёт на исполнителе, который её спавнит.
///
/// Без `watchdog:` — `run` не отдаёт управление наружу, отметиться нечем.
///
/// С OTA устройство встаёт на шину после подтверждения образа (`deps:
/// [OTA ready]` графа): первая загрузка нового или откаченного образа стирает
/// `STATE`, ядро на это время может стоять на выборке инструкций, и
/// перечисление, попавшее на стирание, хост бракует до переподключения
/// (`domain::ota`, `begin`).
#[expect(
    missing_debug_implementations,
    reason = "объекты платы в контексте (`Stack`, `Tcp`, `Updater`, шина, поток) не реализуют Debug"
)]
pub struct UsbCtx<U> {
    /// USB-устройство с классами протокола над драйвером платы.
    pub device: U,
}

/// Узел `USB`: исполняет устройство, пока жива прошивка; не возвращается.
///
/// `UsbDevice::run` не отдаёт управление наружу, поэтому узел — ровно
/// «сообщить о старте и отвечать хосту»: ни состояний, ни цикла.
pub async fn task<D: Driver<'static>>(mut ctx: UsbCtx<UsbDevice<'static, D>>) {
    info!("usb: узел запущен");
    ctx.device.run().await;
}

#[cfg(test)]
mod tests {
    //! Тесты узла `USB`.

    use core::pin::pin;
    use core::task::{Context, Waker};

    use embassy_usb::{Builder, Config};

    use super::{UsbCtx, task};

    fn leak<T>(value: T) -> &'static mut T {
        Box::leak(Box::new(value))
    }

    /// Узел исполняет устройство и не возвращается: над драйвером без шины
    /// он ждёт.
    #[test]
    fn drives_the_device_forever() {
        let device = Builder::new(
            adapters_hw::usb::stub::UsbDriver::default(),
            Config::new(0xC0DE, 0xCAFE),
            leak([0; 64]),
            leak([0; 64]),
            &mut [],
            leak([0; 64]),
        )
        .build();
        let ctx = UsbCtx { device };
        let mut cx = Context::from_waker(Waker::noop());
        let mut task = pin!(task(ctx));
        assert!(task.as_mut().poll(&mut cx).is_pending());
        assert!(task.poll(&mut cx).is_pending());
    }
}
