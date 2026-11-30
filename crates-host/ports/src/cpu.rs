//! Порт чипа: ассоциированные типы его периферии и единственный `split(self)`.
//! Реализация — `crates-cross/cpu`; `bsp` видит только этот трейт.

use crate::Reboot;

/// Чип и его распиновка: периферия, разложенная по рычагам.
///
/// Трейт, а не конкретный тип, потому что `bsp` — плата — не знает ни одной
/// периферии чипа и не зависит от `embassy-stm32`; прошивка собирает её над
/// этим портом. Реализация одна (`crates-cross/cpu`), но без трейта `bsp` не
/// выразить: `domain` и `bsp` не видят друг друга, а типы полей `Board` —
/// периферии чипа.
pub trait Cpu {
    /// Сведения о чипе: имя, заводской номер, объём flash, частота `sys`.
    type CpuInfo: core::fmt::Debug;
    /// Тип сырого мьютекса: `app`/`boot` задают его одним alias.
    type Mutex;
    /// Сырой драйвер внутреннего флеша — без разделов.
    type Flash;
{%- if external_flash == "true" %}
    /// Сырая шина внешней флеши — без разделов.
    type ExtFlashBus;
{%- endif %}
{%- assign xs = links | split: "," %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- unless f[0] == "tcp" or f[0] == "udp" %}
{%- assign parts = f[4] | split: "_" %}
{%- if f[0] == "uart" %}
    /// UART `{{ f[2] }}` — поток байтов.
{%- elsif f[0] == "can" %}
    /// Шина CAN `{{ f[2] }}`.
{%- else %}
    /// Драйвер USB-блока `{{ f[2] }}`.
{%- endif %}
    type {% for part in parts %}{{ part | capitalize }}{% endfor %};
{%- endunless %}
{%- endfor %}
{%- if has_net == "true" %}
    /// HAL-драйвер Ethernet: трейт драйвера связывает `bsp`, здесь он не назван.
    type Ethernet;
{%- endif %}
    /// Система: перезагрузка МК и причина прошлого сброса.
    type System: Reboot;
{%- if graph == "true" %}
    /// Сторож платы — заряженный, но ещё не запущенный.
    type Watchdog;
{%- endif %}

    /// Наименьший реальный таймаут сторожа, мкс: `HW_TIMEOUT_US` из `cpu::wdg`
    /// при LSI на верхнем пределе семейства.
    ///
    /// С ним, а не с номиналом, сверяет таймауты узлов `const`-assert цепочки в
    /// `app/src/graph.rs`. Без сторожа — ноль: цепочки нет и сравнивать не с чем.
    const WATCHDOG_MIN_TIMEOUT_US: u64;

    /// Заводской номер экземпляра чипа — 96 бит, не меняется.
    ///
    /// Отдельным методом, а не полем `CpuInfo`: плате он нужен до `split`
    /// (серийные номера USB-устройств), а поля ассоциированного типа она не
    /// видит.
    fn uid(&self) -> [u8; 12];

    /// Потребляет чип и отдаёт всю его периферию по именам.
    ///
    /// Поля [`CpuParts`] названы как поля `bsp::Board`: сведения о чипе, сырые
    /// флеши, периферия транспортов в порядке `links`, Ethernet, система,
    /// сторож, затравка стека. Порядок полей — не контракт: перестановка двух
    /// рычагов одного типа не компилируется.
    #[must_use]
    fn split(self) -> CpuParts<Self>
    where
        Self: Sized;
}

/// Периферия чипа, разложенная по рычагам: то, что [`Cpu::split`] отдаёт плате.
///
/// Именованные поля вместо кортежа: у двух рычагов одного типа перестановка
/// молчалива, и порядок пришлось бы держать в голове между `ports`, `cpu` и
/// `bsp`.
pub struct CpuParts<C: Cpu> {
    /// Сведения о чипе: имя, заводской номер, объём flash, частота `sys`.
    pub cpu_info: C::CpuInfo,
    /// Сырой флеш чипа — без разделов.
    pub flash: C::Flash,
{%- if external_flash == "true" %}
    /// Сырая шина внешней флеши — без разделов.
    pub ext_flash_bus: C::ExtFlashBus,
{%- endif %}
{%- assign xs = links | split: "," %}
{%- for l in xs %}
{%- assign f = l | split: ":" %}
{%- unless f[0] == "tcp" or f[0] == "udp" %}
{%- assign parts = f[4] | split: "_" %}
    /// Периферия транспорта `{{ f[4] }}` (`{{ f[2] }}`).
    pub {{ f[4] }}: C::{% for part in parts %}{{ part | capitalize }}{% endfor %},
{%- endunless %}
{%- endfor %}
{%- if has_net == "true" %}
    /// HAL-драйвер Ethernet.
    pub ethernet: C::Ethernet,
{%- endif %}
    /// Система: перезагрузка МК и причина прошлого сброса.
    pub system: C::System,
{%- if graph == "true" %}
    /// Сторож платы — заряженный, но ещё не запущенный.
    pub watchdog: C::Watchdog,
{%- endif %}
{%- if has_net == "true" %}
    /// Затравка случайных чисел стека (порты, номера последовательностей TCP).
    pub seed: u64,
{%- endif %}
}

// Вручную: у рычагов чипа `Debug` есть не у всех, а печатать целый чип незачем.
impl<C: Cpu> core::fmt::Debug for CpuParts<C> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("CpuParts").finish_non_exhaustive()
    }
}
