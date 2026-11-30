//! Заглушка для сборки шаблона: настоящий порт — `cpu.rs.liquid`, который
//! `cargo-generate` рендерит поверх этого файла.
//!
//! Liquid на уровне items в `.rs` не переживает `cargo fmt --check` и `clippy`
//! самого шаблона: файл с `{% if %}` между `type` — не валидный Rust. Host-код
//! шаблона `Cpu` не использует, поэтому заглушке довольно имён из `lib.rs`.

use core::marker::PhantomData;

/// Чип и его распиновка: в шаблоне — только имя, полный трейт — в `cpu.rs.liquid`.
pub trait Cpu {}

/// Периферия чипа, разложенная по рычагам: в шаблоне — только имя, полное
/// определение — в `cpu.rs.liquid`.
pub struct CpuParts<C: Cpu> {
    cpu: PhantomData<C>,
}

impl<C: Cpu> core::fmt::Debug for CpuParts<C> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("CpuParts").finish_non_exhaustive()
    }
}
