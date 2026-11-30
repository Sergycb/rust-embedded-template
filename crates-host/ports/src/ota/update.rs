//! Контракт обновления прошивки с платой и bootloader'ом: разделы обновления,
//! запись о подписи для bootloader'а и отпечаток раскладки.
//!
//! [`Partitions`](crate::Partitions) — разделы, которые плата отдаёт адаптеру
//! обновления (`domain::ota::Updater`). Трейта над адаптером нет: реализация
//! одна, и логика OTA зовёт её прямо.
//!
//! [`PendingImage`](crate::PendingImage) — то, что приложение оставляет
//! bootloader'у о принятом подписанном образе; пишет его `domain::ota::transfer`,
//! читает `domain::ota::boot::screen_update` в bootloader'е. Формат здесь, потому
//! что обе стороны обязаны понимать его одинаково.
//!
//! [`layout_fingerprint`](crate::layout_fingerprint) — отпечаток раскладки
//! памяти, который `cargo xtask build` кладёт в хвост образа, а приложение
//! сверяет со своим на `Finish`. Формула здесь по той же причине: считают её
//! обе стороны.

/// Границы разделов из `memory.x`, по которым считается отпечаток раскладки,
/// — в этом порядке.
///
/// Только они: это ровно то, что обязаны одинаково понимать приложение и
/// bootloader (`embassy-boot` читает те же символы в обоих). Размеры страниц
/// не входят: они у пары и так общие (число из генерации в `[env]`), а
/// различие в них — не другая раскладка, а другой чип.
pub const LAYOUT_SYMBOLS: [&str; 6] = [
    "__bootloader_state_start",
    "__bootloader_state_end",
    "__bootloader_active_start",
    "__bootloader_active_end",
    "__bootloader_dfu_start",
    "__bootloader_dfu_end",
];

/// Самое широкое слово записи флеша среди STM32 — тридцать два байта (H7).
///
/// Буфер под слово держится на этот максимум, а флешу отдаётся срез нужной
/// длины: так адаптер обновления (`embassy-boot` требует буфер ровно в
/// `STATE::WRITE_SIZE` байт с выравниванием флеша), буферизация образа до
/// слова (`domain::ota::transfer`) и решение bootloader'а
/// (`domain::ota::boot`) остаются generic и не знают слова конкретного чипа.
pub const MAX_WRITE_SIZE: usize = 32;

/// Разделы обновления — то, что плата отдаёт адаптеру обновления
/// (`domain::ota::Updater`): раздел `DFU`, куда принимается образ, журнал
/// обмена `BOOTLOADER_STATE`, самый длинный образ и отпечаток раскладки.
///
/// Нарезает их плата по символам `memory.x` (`cpu::flash`, `cpu::external`), а приложение — разделы
/// и отдаёт полем `Board`; адаптер над ними строит compose-site узла OTA. Тип
/// здесь, а не у адаптера: это контракт платы с логикой, и `bsp` от `domain`
/// не зависит.
#[derive(Debug)]
pub struct Partitions<D, S> {
    dfu: D,
    state: S,
    capacity: u32,
    layout: u32,
}

impl<D, S> Partitions<D, S> {
    /// Собирает разделы: `dfu`, `state`, длину самого длинного образа
    /// (`capacity`, размер `ACTIVE`) и отпечаток раскладки (`layout`).
    ///
    /// Поля закрыты: разделы и их границы приходят из `memory.x` одной
    /// генерацией, и собирать их по частям в другом месте незачем.
    #[must_use]
    pub fn new(dfu: D, state: S, capacity: u32, layout: u32) -> Self {
        Self {
            dfu,
            state,
            capacity,
            layout,
        }
    }

    /// Раздел `DFU` — только чтение.
    #[must_use]
    pub fn dfu(&self) -> &D {
        &self.dfu
    }

    /// Раздел `DFU` — для записи.
    pub fn dfu_mut(&mut self) -> &mut D {
        &mut self.dfu
    }

    /// Раздел `BOOTLOADER_STATE` — только чтение.
    #[must_use]
    pub fn state(&self) -> &S {
        &self.state
    }

    /// Раздел `BOOTLOADER_STATE` — для записи.
    pub fn state_mut(&mut self) -> &mut S {
        &mut self.state
    }

    /// Оба раздела сразу: апдейтеру нужны `&mut` на `DFU` и `STATE` в одной
    /// конфигурации, а по отдельности заимствование не видит, что это разные
    /// поля.
    pub fn split_mut(&mut self) -> (&mut D, &mut S) {
        (&mut self.dfu, &mut self.state)
    }

    /// Самый длинный принимаемый образ — размер `ACTIVE`, а не `DFU`: у схемы
    /// с обменом приёмник по построению больше активного, и образ, влезший
    /// в приёмник, может не поместиться туда, где ему предстоит исполняться.
    #[must_use]
    pub fn capacity(&self) -> u32 {
        self.capacity
    }

    /// Отпечаток раскладки, под которую собрана эта прошивка
    /// ([`layout_fingerprint`]).
    #[must_use]
    pub fn layout(&self) -> u32 {
        self.layout
    }
}

/// Что приложение оставляет bootloader'у о принятом подписанном образе: длину
/// и подпись.
///
/// Лежит в запасной странице раздела обновления — по смещению
/// [`Partitions::capacity`] (размер `ACTIVE`). `DFU` по построению на
/// страницу больше `ACTIVE` (`assert_partitions` в `embassy-boot`), и эта
/// страница нужна только самому обмену как черновик: до него она свободна, а
/// первый же шаг обмена её затирает — к этому моменту bootloader запись уже
/// проверил. Своё место в разделе, а не отдельная запись: подпись должна
/// пережить перезагрузку между приёмом и проверкой, а состояние bootloader'а
/// `embassy-boot` стирает сам.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "defmt", derive(defmt::Format))]
pub struct PendingImage {
    len: u32,
    signature: [u8; 64],
}

impl PendingImage {
    /// Размер записи во флеше: магия (8), длина (4), резерв (4), подпись (64)
    /// — 80 байт, дополненные до 96: запись идёт одним куском, и на любом
    /// STM32 она обязана быть кратна слову (до 32 байт у H7).
    pub const LEN: usize = 96;

    /// Запись о принятом образе: длина и подпись.
    ///
    /// Длину с вместимостью сверяет [`Updater::apply`](crate::Partitions) —
    /// сама запись `capacity` не знает.
    #[must_use]
    pub fn new(len: u32, signature: [u8; 64]) -> Self {
        Self { len, signature }
    }

    /// Длина образа в байтах — сколько начальных байт раздела покрывает
    /// подпись.
    #[must_use]
    pub fn len(&self) -> u32 {
        self.len
    }

    /// Запись без образа — нулевая длина.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Подпись ed25519 над SHA-512 образа — так её ставит `cargo xtask build`.
    #[must_use]
    pub fn signature(&self) -> [u8; 64] {
        self.signature
    }

    /// Магия записи — отличает её от стёртой страницы и от остатков чужих
    /// данных.
    const MAGIC: [u8; 8] = *b"OTA-SIG1";

    /// Запись в том виде, в каком она ложится во флеш.
    #[must_use]
    pub fn to_bytes(self) -> [u8; Self::LEN] {
        let mut out = [0xFF; Self::LEN];
        out[..8].copy_from_slice(&Self::MAGIC);
        out[8..12].copy_from_slice(&self.len.to_le_bytes());
        out[16..80].copy_from_slice(&self.signature);
        out
    }

    /// Разбирает прочитанное из флеша; `None` — записи нет (нет магии).
    #[must_use]
    pub fn from_bytes(bytes: &[u8; Self::LEN]) -> Option<Self> {
        if bytes[..8] != Self::MAGIC {
            return None;
        }
        let mut len = [0; 4];
        len.copy_from_slice(&bytes[8..12]);
        let mut signature = [0; 64];
        signature.copy_from_slice(&bytes[16..80]);
        Some(Self {
            len: u32::from_le_bytes(len),
            signature,
        })
    }
}

// Запись идёт одним куском: её длина обязана быть кратна самому широкому слову.
const _: () = assert!(PendingImage::LEN.is_multiple_of(MAX_WRITE_SIZE));

/// Отпечаток раскладки: FNV-1a 32 над границами [`LAYOUT_SYMBOLS`], каждая
/// — `u32` little-endian.
///
/// Считают его `cargo xtask build` (значения символов в ELF) и прошивка
/// (адреса тех же символов в рантайме), поэтому формула одна и здесь. Хеш, а
/// не сами границы: в хвосте образа на них места нет, а защищается он не от
/// подделки (это дело подписи), а от образа, собранного под другую раскладку.
#[must_use]
pub const fn layout_fingerprint(bounds: [u32; 6]) -> u32 {
    /// Параметры FNV-1a 32: начальное значение и простое число.
    const OFFSET_BASIS: u32 = 0x811C_9DC5;
    const PRIME: u32 = 0x0100_0193;

    let mut hash = OFFSET_BASIS;
    let mut i = 0;
    while i < bounds.len() {
        let bytes = bounds[i].to_le_bytes();
        let mut j = 0;
        while j < bytes.len() {
            hash ^= bytes[j] as u32;
            hash = hash.wrapping_mul(PRIME);
            j += 1;
        }
        i += 1;
    }
    hash
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Вектор закреплён литералом: формулу считают и xtask, и прошивка, и
    /// молча поменять её значит отвергать все уже собранные образы.
    #[test]
    fn layout_fingerprint_is_pinned() {
        assert_eq!(layout_fingerprint([0; 6]), 0xE2BA_14A5);
        assert_eq!(
            layout_fingerprint([0x4000, 0x6000, 0x8000, 0x4_0000, 0x4_0000, 0x7_8000]),
            0xF953_808A
        );
    }

    /// Порядок границ входит в отпечаток: раскладка с переставленными
    /// разделами — другая раскладка.
    #[test]
    fn swapping_two_bounds_changes_the_fingerprint() {
        let bounds = [0x4000, 0x6000, 0x8000, 0x4_0000, 0x4_0000, 0x7_8000];
        let mut swapped = bounds;
        swapped.swap(2, 4);
        assert_ne!(layout_fingerprint(bounds), layout_fingerprint(swapped));
    }

    #[test]
    fn pending_image_round_trips() {
        let image = PendingImage::new(0x0001_2345, [0xA5; 64]);
        let bytes = image.to_bytes();
        assert_eq!(bytes.len(), PendingImage::LEN);
        assert_eq!(PendingImage::from_bytes(&bytes), Some(image));
    }

    #[test]
    fn foreign_magic_and_erased_flash_are_not_a_record() {
        let mut bytes = PendingImage::new(1, [7; 64]).to_bytes();
        bytes[0] ^= 1;
        assert_eq!(PendingImage::from_bytes(&bytes), None, "чужая магия");
        assert_eq!(
            PendingImage::from_bytes(&[0xFF; PendingImage::LEN]),
            None,
            "стёртая страница"
        );
    }
}
