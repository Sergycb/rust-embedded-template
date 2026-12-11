//! Узел `NET`: ведёт сетевой стек `embassy-net`.
//!
//! Стек — это сокеты, которыми пользуются протоколы, и фоновая работа,
//! которая гоняет пакеты между ними и устройством: `Runner::run`. Её нужно
//! где-то исполнять, и место ей — узел, как любой задаче проекта.
//! Порядок старта, исход и сторож у узлов графа общие для всех.
//! Узел не знает, что за устройство под стеком (Ethernet платы или
//! заглушка) — это параметр контекста.
//!
//! `Runner::run` не возвращается; упасть узел может только паникой.

pub use embassy_net::{Runner, Stack};

use defmt_or_log::info;
use embassy_net::driver::Driver;

/// Контекст узла `NET`: фоновая работа стека.
///
/// `<R>` — `Runner` стека над устройством платы, которого `domain` не видит
/// (`Runner<'static, bsp::net::Device>`): параметром — сам `Runner`, а не
/// устройство, потому что `Runner<'_, D>` требует `D: Driver`, и граница
/// живёт в сигнатуре задачи. Устройство вправе быть `!Send` (DMA,
/// периферия) — задаче это не помеха.
///
/// Без `watchdog:`: узлу нечем отметиться, `Runner::run` не отдаёт
/// управление наружу.
#[expect(
    missing_debug_implementations,
    reason = "объекты платы в контексте (`Stack`, `Tcp`, `Updater`, шина, поток) не реализуют Debug"
)]
pub struct NetCtx<R> {
    /// Фоновая работа стека `embassy-net` над устройством платы.
    pub runner: R,
}

/// Узел `NET`: исполняет стек, пока жива прошивка; не возвращается.
///
/// `Runner::run` не отдаёт управление наружу, поэтому узел — ровно
/// «сообщить о старте и гнать пакеты»: ни состояний, ни цикла.
pub async fn task<D: Driver>(mut ctx: NetCtx<Runner<'static, D>>) {
    info!("net: узел запущен");
    ctx.runner.run().await;
}

#[cfg(test)]
mod tests {
    //! Тесты узла `NET`.

    use core::pin::pin;
    use core::task::{Context, Waker};

    use embassy_net::{Config, StackResources};

    use super::{NetCtx, task};

    /// Узел гоняет стек и не возвращается: над устройством без линка он
    /// ждёт.
    #[test]
    fn drives_the_stack_forever() {
        let device = adapters_hw::net::stub::Device::new([2, 0, 0, 0, 0, 1]);
        let resources = Box::leak(Box::new(StackResources::<2>::new()));
        let (_stack, runner) = embassy_net::new(device, Config::default(), resources, 1);
        let ctx = NetCtx { runner };
        let mut cx = Context::from_waker(Waker::noop());
        let mut task = pin!(task(ctx));
        assert!(task.as_mut().poll(&mut cx).is_pending());
        assert!(task.poll(&mut cx).is_pending());
    }
}
