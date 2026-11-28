// pre-хук: каскадный посимвольный выбор STM32 (семейство -> линейка -> дальше
// по символу), подставляет chip_feature/chip/cpu/target и производные
// переменные Liquid (`variable::set`), задаёт вопросы про OTA, настройки, граф
// и транспорты, пишет memory.x приложения, target-tests и boot (см.
// MEMORY_LAYOUT ниже) и удаляет файлы, не нужные ответам (`file::delete`).
// Не init-хук — init выполняется ДО того, как cargo-generate резолвит
// `--define` в liquid-объект,
// поэтому `variable::is_set("chip_feature")` ниже не увидел бы значение с CLI
// (проверено эмпирически).
//
// Таблицы чипов лежат в chip-data/ (подключаются `import` ниже) и перегенерируются:
//   cargo run --manifest-path chip-data-gen/Cargo.toml
// при обновлении embassy-stm32 в crates-cross/Cargo.toml (штамп версий —
// шапка chip-data/chips.rhai), stm32-metapac или локально установленной версии
// probe-rs-tools — MAINTAINING.md, «Когда перегенерировать данные».
//
// Порядок блоков (разделители `// ==== N.` ниже; порядок исполнения важен):
//  1. Функции (без `variable::set`) и пороги раскладки
//  2. rust_lib_rev, newline — до выбора чипа; rust_lib — после вопроса о графе
//  3. Таблицы chip-data/ (`import`)
//  4. Ответы `--define` до каскада, меню, оценка RAM
//  5. Отсев чипов и каскад (или `--define chip_feature`)
//  6. Свойства чипа без вопросов: ядро, банки, сторож, кэш, сброс, RNG, раскладка
//  7. Вопросы: ext_flash, ota, config, graph, источник библиотеки, транспорты и протокол, службы, RAM
//  8. Раскладка памяти и memory.x (app, target-tests, boot)
//  9. Производные флаги Liquid и удаление файлов под ответы
// Все переменные Liquid — вызовы `variable::set`, все удаления — `file::delete`.

// ==== 1. Функции и пороги ===================================================

fn family_table() {
    // Ключи отсортированы по убыванию длины — важно для семейств с общим
    // префиксом (wb/wba): "wba52cg" должен смэтчить "wba", а не короткий "wb".
    // Ядро/target зависят не от конкретного чипа, а от семейства — таблица
    // сверена с doctest-матрицей в начале embassy-stm32/Cargo.toml и с
    // документацией ST по ядрам Cortex-M используемых линеек.
    //
    // Двухъядерные чипы (STM32H745/747/755/757 — cm7/cm4, STM32WL54/55 —
    // cm4/cm0p) кодируют выбор ядра суффиксом прямо в чип-фиче
    // (`stm32h745zi-cm7`) — для них таблица ниже не используется вообще,
    // ядро и target берутся из core_override() по этому суффиксу.
    //
    // ОСОЗНАННОЕ ОГРАНИЧЕНИЕ (не забытая деталь, зафиксировано по решению
    // пользователя): для выбранного суффикса каскад выставляет переменную
    // `dual_core` (см. is_dual_core() и конец скрипта), по которой `cpu::init()`
    // в crates-cross/cpu/src/cpu.rs зовёт `embassy_stm32::init_primary()`
    // вместо недоступного на dual-core `init()` — сгенерированный `cross`
    // собирается. Но код пишется только под ОДНО (то, что выбрано в
    // каскаде) ядро: второй образ шаблон не генерирует, взаимодействие с
    // фактическим вторым ядром не оркеструется. Полноценная
    // symmetric/asymmetric AMP-поддержка (второй независимый образ,
    // синхронизация через `SharedData` на реальном втором адресе,
    // раздельная OTA в crates-cross/boot) — отдельная архитектурная задача вне
    // шаблона, не сделана без отдельного запроса пользователя.
    //
    // ВАЖНО для STM32H745/747/755/757 (не относится к STM32WL54/55, см.
    // ниже): с заводскими option bytes (BCM7 = BCM4 = 1, RM0399 Table 20)
    // ВТОРОЕ ядро тоже стартует при сбросе — CM7 с 0x08000000, CM4 с
    // 0x08100000, начала банка 2. Раскладка из MEMORY_LAYOUT место старта
    // второго ядра не занимает (CM7 — банк 1 без первого сектора банка 2,
    // CM4 — банк 2; см. `H7Core` в chip-data-gen), но ядро это не
    // останавливает: оно стартует в стёртую память. Бит второго ядра (BCM4
    // для CM7, BCM7 для CM4) снимают через STM32CubeProgrammer — шаблон
    // этого не делает (docs/flash.md, «Память второго ядра»). У STM32WL54/55
    // наоборот: CPU2 (CM0+) по умолчанию не стартует, пока CPU1 явно не
    // выставит `PWR_CR4.C2BOOT` —
    // там «остаётся в сбросе» после сгенерированной прошивки верно как есть.
    [
        ["wba", "cortex-m33", "thumbv8m.main-none-eabihf"],
        ["h5", "cortex-m33", "thumbv8m.main-none-eabihf"],
        ["l5", "cortex-m33", "thumbv8m.main-none-eabihf"],
        ["u3", "cortex-m33", "thumbv8m.main-none-eabihf"],
        ["u5", "cortex-m33", "thumbv8m.main-none-eabihf"],
        ["f3", "cortex-m4", "thumbv7em-none-eabihf"],
        ["f4", "cortex-m4", "thumbv7em-none-eabihf"],
        ["g4", "cortex-m4", "thumbv7em-none-eabihf"],
        ["l4", "cortex-m4", "thumbv7em-none-eabihf"],
        ["wb", "cortex-m4", "thumbv7em-none-eabihf"],
        ["wl", "cortex-m4", "thumbv7em-none-eabihf"],
        ["f7", "cortex-m7", "thumbv7em-none-eabihf"],
        ["h7", "cortex-m7", "thumbv7em-none-eabihf"],
        ["f1", "cortex-m3", "thumbv7m-none-eabi"],
        ["f2", "cortex-m3", "thumbv7m-none-eabi"],
        ["l1", "cortex-m3", "thumbv7m-none-eabi"],
        ["c0", "cortex-m0plus", "thumbv6m-none-eabi"],
        ["f0", "cortex-m0", "thumbv6m-none-eabi"],
        ["g0", "cortex-m0plus", "thumbv6m-none-eabi"],
        ["l0", "cortex-m0plus", "thumbv6m-none-eabi"],
        ["u0", "cortex-m0plus", "thumbv6m-none-eabi"],
    ]
}

fn watchdog_family_table() {
    // Сторож по семействам: [префикс, верхний предел LSI в Гц, заморозка IWDG
    // при остановленном ядре, такт блока DBGMCU]. Порядок — как в family_table():
    // длинные префиксы раньше (wba раньше wb).
    //
    // Предел LSI — max f_LSI из таблицы «LSI oscillator characteristics»
    // даташита (по полному диапазону температур, где он разбит), а не номинал:
    // таймаут IWDG embassy считает от номинала `LSI_FREQ` (40 кГц у F0/F1/F3,
    // 32 кГц у остальных), а реальный короче в LSI_FREQ / max раз. Даташиты:
    // C0 DS13866, F0 DS9773, F1 DS5319, F2 DS6329, F3 DS9118, F4 DS8626,
    // F7 DocID027590, G0 DS12232, G4 DS12288, H5 DS14258, H7 DS12110,
    // L0 DocID025844 (STM32L053), L1 DocID024330 (STM32L151-A), L4 DS10198,
    // L5 DS12737, U0 DS14463, U3 DS14830, U5 DS13737, WB DS11929 (LSI1: embassy
    // не включает LSI2), WBA DS14127 (до 85 °C), WL DS13293.
    //
    // Заморозка — «регистр:поле» блока `DBGMCU` из
    // `stm32-metapac/src/peripherals/dbgmcu_<семейство>.rs` (аксессор блока и
    // `set_<поле>` его структуры; у WB/WL — регистр CPU1, не `c2…`); такт —
    // «регистр:поле» `RCC` из `rcc_<версия>.rs` тех семейств, где `DBGMCU`
    // без него не пишется (`set_dbgen`/`set_dbgmcuen`), у остальных пусто.
    // Версия `dbgmcu` в метаданных совпадает с префиксом у каждого чипа CHIPS
    // (stm32-metapac 21: исключения — WB0x и `wl5x-cm0p`, их в CHIPS нет).
    [
        ["wba", 33600, "apb1lfzr:dbg_iwdg_stop", ""],
        ["h5", 33600, "apb1lfzr:iwdg_stop", ""],
        ["l5", 34000, "apb1fzr1:iwdg", ""],
        ["u3", 33600, "apb1lfzr:dbg_iwdg_stop", ""],
        ["u5", 33600, "apb1lfzr:dbg_iwdg_stop", ""],
        ["f3", 50000, "apb1fzr:iwdg", "apb2enr:dbgmcuen"],
        ["f4", 47000, "apb1fzr:iwdg", ""],
        ["g4", 34000, "apb1lfzr:iwdg", ""],
        ["l4", 34000, "apb1fzr1:iwdg", ""],
        ["wb", 34000, "apb1fzr1:iwdg", ""],
        ["wl", 34000, "apb1fzr1:iwdg", ""],
        ["f7", 47000, "apb1fzr:iwdg", ""],
        ["h7", 33600, "apb4fzr1:iwdg1", ""],
        ["f1", 60000, "cr:iwdg", ""],
        ["f2", 47000, "apb1_fz:iwdg", ""],
        ["l1", 56000, "apb1_fz:dbg_iwdg_stop", ""],
        ["c0", 34000, "apb1fzr:iwdg", "apbenr1:dbgen"],
        ["f0", 50000, "apb1_fz:iwdg", "apb2enr:dbgmcuen"],
        ["g0", 34000, "apb1fzr:iwdg", "apbenr1:dbgen"],
        ["l0", 56000, "apb1fzr:iwdg", "apb2enr:dbgen"],
        ["u0", 34000, "apb1fzr:dbg_iwdg_stop", "dbgcfgr:dbgen"],
    ]
}

fn core_override(marker) {
    // Суффикс после дефиса, когда он обозначает КОНКРЕТНОЕ ядро (двухъядерные
    // чипы: STM32H745/747/755/757 — cm7/cm4, STM32WL54/55 — cm4/cm0p) —
    // тогда семейство в family_table() даёт не то ядро (например у "h7" по
    // умолчанию cortex-m7, но "-cm4" явно просит второе ядро). Другие
    // суффиксы после дефиса (силиконовая градация вроде "l151c6-a") ядро не
    // переопределяют — для них возвращается "не найдено" (`()`), и
    // используется обычная таблица по семейству.
    switch marker {
        "cm0" => ["cortex-m0", "thumbv6m-none-eabi"],
        "cm0p" => ["cortex-m0plus", "thumbv6m-none-eabi"],
        "cm3" => ["cortex-m3", "thumbv7m-none-eabi"],
        "cm4" => ["cortex-m4", "thumbv7em-none-eabihf"],
        "cm7" => ["cortex-m7", "thumbv7em-none-eabihf"],
        "cm23" => ["cortex-m23", "thumbv8m.base-none-eabi"],
        "cm33" => ["cortex-m33", "thumbv8m.main-none-eabihf"],
        _ => (),
    }
}

fn cpu_and_target(suffix) {
    let dash = suffix.index_of("-");
    if dash >= 0 {
        let over = core_override(suffix.sub_string(dash + 1));
        if over != () {
            return over;
        }
    }
    for row in family_table() {
        if suffix.starts_with(row[0]) {
            return [row[1], row[2]];
        }
    }
    abort("chip-select: неизвестное семейство STM32 для \"" + suffix
        + "\" — добавьте его в family_table() в chip-select.rhai");
}

/// Наименьший раздел приложения, в который граф задач ещё имеет смысл класть.
///
/// Порог эмпирический, и обе точки замерены на реальной сборке шаблона:
/// STM32L011F4 (16 KiB, Cortex-M0+) не собирается вовсе — линкер не досчитывает
/// двух сотен байт; STM32C011D6 (32 KiB, то же ядро) занимает 12.6 KiB из 32,
/// то есть держит запас в шестьдесят процентов под ваш код. Сам `supervisor`
/// стоит порядка полутора килобайт на Cortex-M4 и до пяти на Cortex-M0+ —
/// разброс из-за того, что на Armv6-M крупнее и код, и арифметика времени.
///
/// Порог намеренно консервативный: лучше не дать каркас там, где он влез бы
/// впритык, чем отдать проект, который перестанет собираться от первой же
/// пользовательской задачи.
const GRAPH_MIN_PARTITION = 32768;

/// Ниже какого размера раздела приложения консоль SSH не предлагается.
///
/// `sunset` с криптографией (ed25519, x25519, ML-KEM, ChaCha20-Poly1305) —
/// около 165 KiB кода, консоль `bareminal` (enum команд, разбор, `help`,
/// история, автодополнение) добавляет ещё около 27 KiB release. Debug-образ
/// с консолью не влезает в 256 KiB: ему нужно около 273 KiB (замер на
/// stm32h743zg, где под приложение было 256K). Поэтому порог — 320 KiB:
/// 256K-разделы отсекаются, а 384K (`ssh-ota`) проходят. В 128 KiB
/// (`ACTIVE` stm32f407ve с OTA) не влезает и сам. Замерено, как и `RAM_COST`;
/// вместе с REST и протоколами нужно больше — это покажет сборка.
const SSH_MIN_PARTITION = 327680;

/// Ниже какого размера раздела приложения консоль `cli` на UART/USB не
/// предлагается.
///
/// Консоль `bareminal` (enum команд, разбор, `help`, история, автодополнение)
/// занимает около 27 KiB release и заметно больше в debug — плюс каркас
/// шаблона. Замер `template-check`: F407VE `uart:cli` с OTA без графа —
/// release `app` 68.3 KiB, и debug, и release помещаются в ACTIVE 128 KiB;
/// G474RE `usb:cli` с графом — 86.4 KiB из 236 KiB. Порог — наименьший
/// проверенный раздел; меньше него сборка не проверялась.
const CLI_MIN_PARTITION = 131072;

/// Ниже какого размера раздела `ACTIVE` OTA-схему предлагать нельзя.
///
/// Дело не в самой схеме — её раскладка сходится и на 8 KiB, — а в том, что в
/// такой раздел не помещается даже пустая прошивка шаблона. Замерено сборкой:
/// `f030c8` (15 KiB под приложение) переполняет раздел на 848 байт, `c051c8`
/// (14 KiB) — на 1904, `l051c8` (15.9 KiB) — на 272. Проект генерировался,
/// а собрать его было нельзя вовсе — то есть OTA-схема отбирала flash у
/// прошивки, которая без неё прекрасно помещается в тот же чип целиком.
///
/// Порог стоит между двумя реальными группами чипов: у 160 из них под
/// приложение выходит 16256 байт и меньше, а следующий по величине раздел —
/// уже 36 KiB (STM32WB35CC/WB55xC). Любое значение внутри этого промежутка
/// отсекает ровно неработающие конфигурации, поэтому взято круглое.
const OTA_MIN_ACTIVE = 24576;

/// Меньше этого объёма EEPROM под настройки не годится: `sequential-storage`
/// нужны две страницы, а страница обёртки `adapters_hw::eeprom::Eeprom` — 128
/// байт, то есть минимум две страницы (`Eeprom::PAGE`). У STM32L010F4/K4 EEPROM всего 128 байт — им
/// настройки предлагаются, как всем остальным, во флеше.
const EEPROM_MIN = 256;

/// Раздел настроек на внешней флеши без OTA на ней: два блока по 64 KiB
/// (самое крупное стирание NOR) — столько же, сколько chip-data-gen кладёт
/// за `DFU` (`ext_config_length`) у чипов с сектором до 64 KiB, чтобы проект
/// не зависел от того, с OTA он или нет. У сектора крупнее (F2/F4/F7/H7) за
/// `DFU` выходит два сектора чипа — 256 или 512 KiB.
const EXT_CONFIG_LENGTH = 131072;

/// Размер из таблицы раскладки в байтах: `"128K"`, `"1M"`, `"5376"`.
///
/// Свой разбор, а не готовая функция: в rhai её нет, а формат здесь пишем мы
/// сами — те же строки уходят в `memory.x`, где их читает линкер.
fn size_in_bytes(text) {
    // `trim()` в rhai мутирует строку на месте и возвращает (), поэтому копия
    // и отдельный вызов, а не `let raw = text.trim();`.
    let raw = text;
    raw.trim();
    let last = raw.sub_string(raw.len - 1, 1);
    if last == "K" || last == "k" {
        return parse_int(raw.sub_string(0, raw.len - 1)) * 1024;
    }
    if last == "M" || last == "m" {
        return parse_int(raw.sub_string(0, raw.len - 1)) * 1024 * 1024;
    }
    parse_int(raw)
}

/// Число в том виде, в каком его принимает Rust: без суффиксов `memory.x`
/// (`"32K"` → `"32_768"`), длинные разряды — с подчёркиваниями, чтобы
/// `clippy::unreadable_literal` не ругался на литерал. Так `cpu::dma_nc`
/// получает границы MPU-регионов числами: линкерных символов он не читает.
fn rust_number(text) {
    let raw = text;
    raw.replace("_", "");
    if raw.starts_with("0x") || raw.starts_with("0X") {
        let digits = raw.sub_string(2, raw.len - 2);
        let out = "0x";
        let n = digits.len;
        for i in 0..n {
            if i > 0 && (n - i) % 4 == 0 {
                out += "_";
            }
            out += digits.sub_string(i, 1);
        }
        return out;
    }
    let digits = size_in_bytes(raw).to_string();
    let out = "";
    let n = digits.len;
    for i in 0..n {
        if i > 0 && (n - i) % 3 == 0 {
            out += "_";
        }
        out += digits.sub_string(i, 1);
    }
    out
}

/// Число из таблицы раскладки с разделителями, как в Rust: `"131_072"`; без них
/// (`"131072"`) тоже годится. `parse_int` подчёркиваний не знает.
fn plain_number(text) {
    let raw = text;
    raw.replace("_", "");
    parse_int(raw)
}

/// Где лежат настройки (`config_store`): `"flash"` — раздел во внутреннем
/// флеше, `"eeprom"` — внутренняя EEPROM (объёмом не меньше `EEPROM_MIN`,
/// регионы `EEPROM`/`EEPROM_BANK_n`; закомментированные строки — окна внешних
/// шин, алиасы — начинаются с `/*`, а не с имени), `"external"` — внешняя
/// флеш. Ни внешней флеши, ни EEPROM раскладка flash не нужна.
fn config_store(m, wants_config, wants_external, eeprom_min) {
    let eeprom_size = 0;
    if m.contains("extra_regions") {
        for line in m["extra_regions"] {
            if line.starts_with("    EEPROM") {
                eeprom_size += size_in_bytes(line.split("LENGTH = ")[1]);
            }
        }
    }
    if wants_external {
        "external"
    } else if wants_config && eeprom_size >= eeprom_min {
        "eeprom"
    } else {
        "flash"
    }
}

/// Что получится из ответов на чипе с раскладкой `m`: помещается ли OTA,
/// раздел настроек и граф. Чистая функция — без `print` и без `variable::set`:
/// её зовёт и сам хук (выбранный чип), и фильтр списка чипов (все чипы
/// сразу), и решение обязано быть одно.
///
/// `wants` — ответы пользователя (`ota`, `ext_ota`, `config`, `external`,
/// `graph`), `limits` — пороги `OTA_MIN_ACTIVE`, `GRAPH_MIN_PARTITION` и `EEPROM_MIN`:
/// функция не видит глобальных констант скрипта.
fn plan(m, erase_zero, wants, limits) {
    let store = config_store(m, wants.config, wants.external, limits.eeprom_min);

    // Раздел настроек решается первым: он меняет всю OTA-схему — в хвосте
    // отрезает flash, а в резерве перед ACTIVE (F2/F4/F7) теснит bootloader и
    // STATE. Под это в таблице отдельный набор цифр с префиксом `config_` — см.
    // ConfigPartition в chip-data-gen.
    // `!erase_zero` — то же ограничение, что и у OTA, только у другой
    // библиотеки: `sequential-storage` считает стёртым состоянием 0xFF
    // (`item.rs`: заголовок ищется как «все байты 0xFF», а состояние страницы —
    // по нулевым маркерам), и настраиваемого значения у неё нет. На флеше,
    // стирающемся в ноль, свежая страница выглядит «уже закрытой», и хранилище
    // молча не работает. Раздавать такое нельзя.
    // Раздел во внутреннем флеше — только когда настройки хранятся там.
    let in_flash = wants.config && store == "flash" && m["config"] == "true" && !erase_zero;
    let config = wants.external || (wants.config && store == "eeprom") || in_flash;

    // Дальше партиции берутся по одному из наборов ключей: `key` — раскладка
    // без OTA (весь flash или он без раздела настроек в хвосте), `ota_key` —
    // раскладка с OTA. Внутренняя OTA — те же наборы (`` или `config_`),
    // внешняя — свой (`ext_`). Внутреннего раздела настроек при внешней OTA не
    // бывает: `ext_flash=yes` уводит на внешнюю флеш и настройки
    // (`wants.external`), и `in_flash` тогда ложно.
    let key = if in_flash { "config_" } else { "" };
    let ext_key = "ext_";
    let ota_key = if wants.ext_ota { ext_key } else { key };

    // Схема нужна только если её и хотят, и она помещается. «Помещается» — это
    // две проверки: раскладка вообще сходится (цифры посчитаны заранее) и в
    // разделе `ACTIVE` остаётся место под саму прошивку.
    let ota_fits = m[ota_key + "ota"] == "true"
        && size_in_bytes(m[ota_key + "active_length"]) >= limits.ota_min;
    let ext_fits = m[ext_key + "ota"] == "true"
        && size_in_bytes(m[ext_key + "active_length"]) >= limits.ota_min;
    let ota = wants.ota && ota_fits;
    let ext_ota = ota && wants.ext_ota;

    // Где лежит раздел настроек. Без OTA — в хвосте flash (`config_*`): в
    // начале стоит таблица векторов приложения. С OTA — там, где его положил
    // chip-data-gen (`config_ota_settings_*`): в мелких секторах перед ACTIVE,
    // если так ACTIVE больше (F2/F4/F7), иначе тоже в хвосте. Страница — сектор
    // под разделом (`flash_page::ErasePage` в `app`). Нужен только при
    // `in_flash`, а значит, не при внешней OTA.
    let settings_key = if ota { "config_ota_settings_" } else { "config_" };

    // Граф задач меряется по разделу, в который линкуется приложение: при OTA
    // это ACTIVE, без неё — весь flash за вычетом того, что забрали настройки.
    // Ключ считается один раз и используется и для проверки, и для
    // сообщения: с двумя копиями выбора хук однажды сообщил бы размер,
    // который не измерял.
    let app_length_key = if ota { ota_key + "active_length" } else { key + "flash_length" };
    let graph = wants.graph && size_in_bytes(m[app_length_key]) >= limits.graph_min;

    #{
        store: store,
        in_flash: in_flash,
        config: config,
        key: key,
        ext_key: ext_key,
        ota_key: ota_key,
        ota_fits: ota_fits,
        ext_fits: ext_fits,
        ota: ota,
        ext_ota: ext_ota,
        settings_key: settings_key,
        app_length_key: app_length_key,
        graph: graph,
    }
}

/// Статическая RAM проекта без транспортов по плану `p` (см. `RAM_COST`):
/// ядро, OTA, хранилище настроек и граф.
fn ram_base(costs, p) {
    let total = costs.core;
    if p.ota { total += if p.ext_ota { costs.ota.external } else { costs.ota.internal }; }
    if p.config { total += costs.config[p.store]; }
    if p.graph { total += costs.graph; }
    total
}

/// Оценка статической RAM: `base` (`ram_base`), транспорты `links`
/// (`#{ kind, protocol }`) и сетевые службы `services`. Сетевой стек — один на
/// проект, сколько бы ни было `tcp`/`udp`.
fn ram_estimate(costs, base, links, services) {
    let total = base;
    let net = false;
    for link in links {
        total += costs.links[link.kind + ":" + link.protocol];
        if link.kind == "tcp" || link.kind == "udp" { net = true; }
    }
    if net { total += costs.net_stack; }
    for name in services { total += costs.services[name]; }
    total
}

/// Самый дорогой по RAM протокол поверх вида `kind`: список транспортов
/// показывается до вопроса о протоколе, и пункт оценивается по худшему.
fn worst_protocol(costs, kind, protocol_interfaces) {
    let worst = "none";
    for name in protocol_interfaces.keys() {
        if protocol_interfaces[name].contains(kind)
            && costs.links[kind + ":" + name] > costs.links[kind + ":" + worst]
        {
            worst = name;
        }
    }
    worst
}

/// Байты — в KiB с одним знаком после точки, для сообщений.
fn kib(bytes) {
    let tenths = (bytes * 10 + 512) / 1024;
    (tenths / 10).to_string() + "." + (tenths % 10).to_string() + " KiB"
}

/// Выполняются ли ответы на чипе: каждое «хочу» из `need` должно получиться.
/// План считается по `wants` (все ответы, с умолчаниями), а проверяется по
/// `need` (только то, о чём спросили): так умолчание «да» для вопроса, который
/// не задавался, чипов не отсекает.
fn fits_answers(m, erase_zero, wants, need, limits) {
    let p = plan(m, erase_zero, wants, limits);
    (!need.ota || p.ota) && (!need.ext_ota || p.ext_ota)
        && (!need.config || p.config) && (!need.graph || p.graph)
}

/// Шина внешней флеши чипа — `[метка, блок]`: QSPI, где он выведен в корпусе
/// (`QUADSPI`, иначе `OCTOSPI`) — по четырём линиям данные идут вчетверо
/// быстрее, — иначе SPI; блок — первый из списка чипа (chip-data/instances.rhai),
/// как у транспортов. Пусто — шины нет, и внешней флеши у чипа быть не может.
fn flash_bus(instances) {
    for tag in ["quadspi", "octospi", "spi"] {
        if instances.contains(tag) {
            return [tag, instances[tag][0]];
        }
    }
    []
}

/// Меню из нескольких вариантов: `texts` показываются как есть, а ответ —
/// значение с тем же индексом: `values[i]` соответствует `texts[i]`. Без
/// терминала (`--silent`, CI) `variable::prompt` отвечает ошибкой «not a
/// terminal», и тогда берётся `default_value`: вопрос, который некому задать, не
/// должен ронять генерацию. Любая другая ошибка (прерванный выбор) пробрасывается.
/// `texts` — только ASCII: `dialoguer` меряет ширину пункта в байтах, и лишний
/// по его счёту перенос стирает строки терминала над меню при перерисовке.
fn ask(label, values, texts, default_value) {
    let default_text = texts[0];
    for i in 0..values.len() {
        if values[i] == default_value { default_text = texts[i]; }
    }
    let pick = default_text;
    try {
        pick = variable::prompt(label, default_text, texts);
    } catch (err) {
        if !err.to_string().contains("not a terminal") {
            throw err;
        }
    }
    for i in 0..texts.len() {
        if texts[i] == pick { return values[i]; }
    }
    default_value
}

/// Адрес git-репозитория зависимости: `--define <name>=…` или умолчание
/// `default_url` (его выбирает `library_source`). Хранится без `.git` и
/// завершающего `/`: Cargo.toml дописывает `.git` сам, а allow-git в deny.toml
/// сравнивает адрес без него. Пробелов, кавычек и `\` в адресе быть не может —
/// проверка одна и для ввода, и для `--define`: строка уезжает литералом в
/// TOML (`git = "…"` в Cargo.toml), и кавычка в ней сломала бы манифест.
fn repo_url(name, what, default_url) {
    let url = if variable::is_set(name) {
        variable::get(name)
    } else {
        default_url
    };
    url.trim();
    while url.ends_with("/") {
        url.pop();
    }
    if url.ends_with(".git") {
        url = url.sub_string(0, url.len() - 4);
    }
    if url == "" {
        throw name + ": нужен адрес репозитория " + what + "; задайте --define " + name + "=https://…";
    }
    for bad in [" ", "\t", "\n", "\r", "\"", "\\"] {
        if url.contains(bad) {
            throw name + ": адрес «" + url + "» — без пробелов, кавычек и \\ (он уходит строкой в Cargo.toml)";
        }
    }
    url
}

/// Адрес библиотеки по источнику: `github` — github.com/Sergycb, `gitlab` —
/// example.invalid/lib. Без `.git` и `/` в конце, как его хранит [`repo_url`]:
/// Cargo.toml дописывает `.git` сам.
fn library_url(source, repo) {
    if source == "gitlab" {
        "https://example.invalid/lib/" + repo
    } else {
        "https://github.com/Sergycb/" + repo
    }
}

/// Список с отметками: отмеченные `values` в порядке пунктов. В хуках
/// `cargo-generate` есть только одиночный выбор, поэтому отметка `[x] `/`[ ] `
/// нарисована в тексте пункта (`value — text`), а меню после каждого выбора
/// показывается заново; `done` (оно же умолчание и ответ без терминала)
/// закрывает список.
fn checklist(label, values, texts) {
    checklist(label, values, texts, |value, chosen| "")
}

/// То же с припиской к пункту, которая зависит от уже отмеченных:
/// `note.call(value, chosen)` — строка после текста пункта `value` при
/// отмеченных `chosen`; считается заново при каждой перерисовке.
fn checklist(label, values, texts, note) {
    checklist(label, values, texts, note, false)
}

/// То же, а с `need_one` пункта `done` нет, пока ничего не отмечено: пустой
/// список выбрать нельзя. Без терминала умолчание `done` тогда не в меню, и
/// `ask` отвечает первым пунктом — он и отмечается, а следующий показ уже
/// закрывается `done`. `values` не пуст — иначе показывать нечего.
fn checklist(label, values, texts, note, need_one) {
    let marked = values.map(|value| false);
    loop {
        let chosen = [];
        for i in 0..values.len() {
            if marked[i] { chosen.push(values[i]); }
        }
        let open = need_one && chosen.len() == 0;
        let shown_values = if open { [] } else { ["done"] };
        let shown_texts = if open { [] } else { ["done"] };
        for i in 0..values.len() {
            shown_values.push(values[i]);
            shown_texts.push((if marked[i] { "[x] " } else { "[ ] " }) + values[i] + " - " + texts[i] + note.call(values[i], chosen));
        }
        let pick = ask(label, shown_values, shown_texts, "done");
        if pick == "done" { break; }
        for i in 0..values.len() {
            if values[i] == pick { marked[i] = !marked[i]; }
        }
    }
    let out = [];
    for i in 0..values.len() {
        if marked[i] { out.push(values[i]); }
    }
    out
}

/// Свободные блоки вида `kind`: `#{ tag, block }` по меткам `tags` вида, какие
/// есть у чипа в `have` (в порядке `have`, внутри метки — в порядке `instances`),
/// без блоков, уже отданных транспортам `links` этого вида. `tcp` и `udp` делят
/// один ETH, поэтому блок занят только транспортом того же вида: каждый из них
/// свободен, пока сам не выбран.
fn free_blocks(kind, tags, links, have, instances) {
    let out = [];
    for tag in have {
        if !tags.contains(tag) { continue; }
        if !instances.contains(tag) {
            throw "interface: в chip-data/instances.rhai нет имён блоков " + tag + " — перегенерируйте таблицы (chip-data-gen)";
        }
        for block in instances[tag] {
            let busy = false;
            for link in links {
                if link.kind == kind && link.block == block { busy = true; }
            }
            if !busy { out.push(#{ tag: tag, block: block }); }
        }
    }
    out
}

/// Разбор `--define links=вид[:протокол],…`: `#{ kind, protocol }` в порядке
/// ответа, без протокола — `none`. Пробелы вокруг частей допускаются, пустой
/// элемент — нет. Хватает ли чипу блоков, здесь не проверяется: чип ещё не
/// выбран, это проверяет назначение блоков (и отсев чипов до каскада).
fn parse_links(text, kinds, protocol_interfaces) {
    let out = [];
    // Не-`cli` протокол проекта: он один, как и раньше. `cli` — наложение и
    // считается отдельно: консоль одна на проект.
    let chosen = "none";
    let cli = false;
    for item in text.split(",") {
        let kind = item;
        let protocol = "none";
        let colon = item.index_of(":");
        if colon >= 0 {
            kind = item.sub_string(0, colon);
            protocol = item.sub_string(colon + 1);
            protocol.trim();
        }
        kind.trim();
        if kind == "" && colon < 0 {
            throw "links: пустой элемент в «" + text + "»";
        }
        if !kinds.contains(kind) {
            throw "links: ожидается вид " + listed(kinds) + ", а не «" + kind + "»";
        }
        if !protocol_interfaces.contains(protocol) {
            throw "links: ожидается протокол " + listed(protocol_interfaces.keys()) + ", а не «" + protocol + "»";
        }
        if !protocol_interfaces[protocol].contains(kind) {
            throw "links: протокол " + protocol + " работает поверх " + listed(protocol_interfaces[protocol]) + ", а не «" + kind + "»";
        }
        if protocol == "cli" {
            if cli {
                throw "links: консоль cli одна на проект";
            }
            cli = true;
        } else if protocol != "none" {
            // Статики стека `zencan` — по одному на прошивку.
            if protocol == "canopen" && chosen == "canopen" {
                throw "links: CANopen пока только на одной шине CAN";
            }
            if chosen != "none" && chosen != protocol {
                throw "links: протокол в проекте пока один, а заданы " + chosen + " и " + protocol;
            }
            chosen = protocol;
        }
        out.push(#{ kind: kind, protocol: protocol });
    }
    out
}

/// Сколько транспортов каждого вида запрошено: `#{ вид: число }`.
fn link_counts(links) {
    let counts = #{};
    for link in links {
        counts[link.kind] = if counts.contains(link.kind) { counts[link.kind] + 1 } else { 1 };
    }
    counts
}

/// Значение переменной `links`: `вид:метка:блок:протокол:имя` через запятую.
/// Имя — транспорта в проекте: блок строчными (`usart2`, `usb_otg_hs`), а у
/// `tcp`/`udp`, которые делят один ETH, — сам вид.
fn links_text(links) {
    let out = "";
    for link in links {
        if out != "" { out += ","; }
        let name = if link.kind == "tcp" || link.kind == "udp" { link.kind } else { link.block.to_lower() };
        out += link.kind + ":" + link.tag + ":" + link.block + ":" + link.protocol + ":" + name;
    }
    out
}

/// Ответ «да/нет» из `--define name=…`: только `yes` или `no`, у всех
/// вопросов одинаково (`cargo-generate.toml`, «`--define` … строгий»).
/// `true`/`false` — тоже ошибка: в шаблоне это значения переменных после хука,
/// и принимать их на входе одним вопросам и не принимать другим значило бы
/// держать два правила вместо одного.
fn yes_no_define(name) {
    let answer = variable::get(name);
    if answer != "yes" && answer != "no" {
        throw name + ": ожидается yes или no, а не «" + answer + "»";
    }
    answer == "yes"
}

/// Ответ `modbus_master`: спрашивается один раз, когда в проекте впервые
/// выбран Modbus; `--define` проверяется строго.
fn modbus_master_answer() {
    if variable::is_set("modbus_master") {
        return yes_no_define("modbus_master");
    }
    ask(
        "modbus_master: Modbus master (клиент) в дополнение к slave",
        ["no", "yes"],
        ["no - slave only", "yes - also master (client functions and transports)"],
        "no"
    ) == "yes"
}

/// Значения через запятую — для сообщений об ошибке. `reduce` без начального
/// значения начинает с `()`, и список получил бы ведущую запятую.
fn listed(values) {
    let out = "";
    for v in values {
        if out != "" { out += ", "; }
        out += v;
    }
    out
}

fn is_dual_core(suffix) {
    // Тот же признак, что различает ветки в cpu_and_target(): суффикс после
    // дефиса — это конкретное ядро (core_override() узнаёт его), а не
    // силиконовая градация вроде "-a"/"-x" (для неё core_override() вернёт
    // "не найдено", и суффикс не dual-core).
    let dash = suffix.index_of("-");
    if dash < 0 {
        return false;
    }
    core_override(suffix.sub_string(dash + 1)) != ()
}

// ==== 2. rust_lib_rev, newline ==============================================

// `ci` — единственный плейсхолдер `cargo-generate.toml`: cargo-generate задаёт
// его до хука. По нему выбирается источник git-зависимостей; при `none`
// источник спрашивается после вопроса о графе (rust-lib нужен всегда —
// `supervisor` объявлен безусловно в `domain` и `crates-cross`).
let ci = if variable::is_set("ci") { variable::get("ci") } else { "github" };
// Ревизия rust-lib — одна на все места: проекты не получают lock-файл,
// и без `rev` первый же слом API в main rust-lib ронял бы свежую генерацию
// (так было с supervisor 0.4: слова DSL ушли под фичи). Новую ревизию шаблон
// берёт сознательно, вместе с правками под неё; форку — `--define rust_lib_rev=…`.
// Умолчание равно `rev` в корневом Cargo.toml — сверяет тест
// `rust_lib_rev_default_matches_the_root_manifest` (chip-data-gen/tests/cascade.rs).
let rust_lib_rev = if variable::is_set("rust_lib_rev") { variable::get("rust_lib_rev") } else { "6887070c427ed74044c6b0478d71f4e30e4a1ed0" };
if rust_lib_rev == "" || rust_lib_rev.contains(" ") {
    throw "rust_lib_rev: пустая или с пробелом ревизия rust-lib";
}
variable::set("rust_lib_rev", rust_lib_rev);
// Перевод строки для корневого Cargo.toml: Liquid в корневом workspace живёт в
// `#`-комментариях, и рабочую строку с `{{rust_lib}}` там иначе не получить —
// `#{{newline}}строка` в шаблоне комментарий, а после рендера — `#` и строка
// (MAINTAINING.md, «Значение в корневом workspace»).
variable::set("newline", "\n");

// ==== 3. Таблицы chip-data/ =================================================

let suffix = "";

// Массив нужен и ветке `--define chip_feature=...` (для валидации), и
// каскаду ниже — поэтому объявлен на верхнем уровне скрипта, а не внутри
// одной из веток.
import "chip-data/chips" as chips_data;
const CHIPS = chips_data::CHIPS;

if CHIPS.len() == 0 {
    abort("chip-select: список чипов пуст — запустите "
        + "`cargo run --manifest-path chip-data-gen/Cargo.toml` перед генерацией");
}

// Для чипов с суффиксом-градацией, не обозначающим ядро (например `l151c6-a`
// — автомобильный температурный диапазон STM32L1xx, не путать с `-cm7`/`-cm4`
// у двухъядерных, те решает core_override()), базовая цель probe-rs не
// всегда самая точная — у пробы отдельно бывают корпусировки с другим
// объёмом RAM (`STM32L151C6TxA`/`STM32L151C6UxA` против `STM32L151C6`).
// Ключ — суффикс чипа, значение — все такие цели (длиннее базовой);
// пусто/нет ключа — точнее базовой цели ничего нет.
import "chip-data/packages" as packages_data;
const PACKAGE_CHOICES = packages_data::PACKAGE_CHOICES;

// Чипы, у которых stm32-metapac несёт несколько карт памяти (одно- и
// двухбанковую): для них build.rs самого embassy-stm32 ТРЕБУЕТ фичу
// "single-bank"/"dual-bank" и без неё паникует ("Chip supports single and dual
// bank configuration. No Cargo feature to select one is enabled"), то есть
// проект не собирается вовсе. Для остальных чипов такой фичи нет — хук
// подставляет пустую строку, и {% if %} в crates-cross/Cargo.toml её не выводит.
import "chip-data/bank_mode" as bank_mode_data;
const BANK_MODE = bank_mode_data::BANK_MODE;

// Чипы, у которых раскладка однобанковая, а с завода флеш двухбанковый (G0B/G0C,
// G4 cat3, L4+, L5): режим переключает сама прошивка (crates-cross/cpu/src/banks.rs,
// docs/flash.md). Значение — вариант регистров option bytes.
import "chip-data/bank_switch" as bank_switch_data;
const BANK_SWITCH = bank_switch_data::BANK_SWITCH;

// Как у чипа зовётся блок независимого сторожевого таймера. Нужно затем, что
// `cpu` объявляет поле типа `wdg::Iwdg<peripherals::IWDG…>`, а имя типа в
// embassy-stm32 — ровно то, что стоит в метаданных: у подавляющего
// большинства чипов `IWDG`, у H7 `IWDG1`, у двухъядерных H7 ещё и `IWDG2`
// (первый принадлежит ядру CM7, второй — CM4; метаданные обоих ядер
// перечисляют оба, поэтому выбор делается по уже выбранному каскадом
// суффиксу `-cm4`). Таблица перечисляет только исключения — остальным хук
// подставляет "IWDG", и полная таблица на 1479 чипов повторяла бы одно слово
// полутора тысячами строк.
//
// Значение приходит из метаданных, а НЕ выводится из имени чипа: ровно на
// такой эвристике уже ошибся признак erase_zero (docs/flash.md, «Стёртый
// флеш: 0xFF, но не везде»), и повторять это не надо.
import "chip-data/watchdog" as watchdog_data;
const WATCHDOG = watchdog_data::WATCHDOG;

// Чипы с option byte CPU_FREQ_BOOST (STM32H723/725/730/733/735, RM0468): без
// него потолок ядра на VOS0 — 520 МГц, с ним — 550 МГц. Признак — блок PWR
// версии h7rm0468 в метаданных, по нему же embassy-stm32 выбирает предел
// частоты. Таким чипам `cpu` получает `ensure_cpu_freq_boost()` (docs/clocks.md).
import "chip-data/cpu_freq_boost" as boost_data;
const CPU_FREQ_BOOST = boost_data::CPU_FREQ_BOOST;

// Кэши, которые `cpu` включает сам (`cpu::cache::enable()`, docs/clocks.md):
// теги через пробел — `icen`/`dcen` (кэши акселератора флеша, биты FLASH_ACR),
// `icache` (блок ICACHE). Из метаданных stm32-metapac, не из имени чипа. Кэши
// ядра Cortex-M7 (`scb`) добавляются ниже по `cpu`: ядро уже выбрано каскадом.
import "chip-data/cache" as cache_data;
const CACHE = cache_data::CACHE;

// Флаги сброса `RCC`: у чипа — версия регистров `RCC`, у версии — регистр с
// `RMVF` (`csr`, `csr2` у C0, `rsr` у H5/H7) и пары `поле[,поле]:Причина` в
// порядке проверки. По ним `cpu::System::take_cause` читает причину сброса
// (docs/diagnostics.md). Запись есть у каждого чипа: генератор без неё падает.
import "chip-data/reset" as reset_data;
const RESET = reset_data::RESET;
const RESET_REGS = reset_data::RESET_REGS;

// Интерфейсы связи, выведенные в корпусе чипа (`usart`, `fdcan`, `bxcan`,
// `eth`, `usb`, `otg`) — по ним проверяется ответ об интерфейсе в конце хука.
import "chip-data/interfaces" as interfaces_data;
const INTERFACES = interfaces_data::INTERFACES;
// Имя блока каждого интерфейса (`USART1`, `FDCAN1`, `USB_OTG_HS`...) — для групп
// `wiring.rs`: по метке его не угадать, у части чипов нет и `USART2`, и
// `USB_OTG_FS`.
import "chip-data/instances" as instances_data;
const INSTANCES = instances_data::INSTANCES;

// Аппаратный RNG: [прерывание, клок, источник] — по ним `cpu` заводит
// `cpu::rng` и даёт блоку клок в конфиге HAL (docs/modules/cpu-rng.md). Чипа
// нет в таблице — RNG у него нет или источник клока не проверен.
import "chip-data/rng" as rng_data;
const RNG = rng_data::RNG;

// ==== 4. Ответы --define до каскада, меню, оценка RAM =======================

// Прежнее имя ручной раскладки — `write_size` (переименовано в `swap_buffer`).
// Молча проигнорированный старый `--define` оставил бы проект без раскладки:
// человек был бы уверен, что задал её.
if variable::is_set("write_size") {
    throw "write_size переименован в swap_buffer: задайте --define swap_buffer=…";
}

// Внешняя флеш W25Q на плате (`ext_flash`: `yes`/`no`). Есть — на неё
// уезжает всё, что прошивка хранит во флеше помимо себя: `STATE`/`DFU` OTA и
// раздел настроек; во внутреннем flash остаются bootloader и `ACTIVE`, который
// забирает почти весь чип. Нет — всё во flash чипа (настройки на L0/L1 — в
// EEPROM). Смешанных вариантов («OTA внутри, настройки снаружи») нет: флеш на
// плате либо есть, либо нет. Шину (QSPI или SPI) хук выбирает по чипу.
//
// Через `--define` — до каскада: чипы без выведенного SPI/QSPI тогда не
// предлагаются. В меню — после выбора чипа, первым из вопросов о памяти.
let wants_ext = false;
if variable::is_set("ext_flash") {
    wants_ext = yes_no_define("ext_flash");
}

// Ответ на вопрос про OTA (`--define ota=yes|no`). Дальше по коду `ota`
// перезаписывается уже вычисленной строкой `"true"`/`"false"`: на неё смотрят
// Liquid-условия в шаблоне.
//
// Оба ответа окончательные: «нет» — проверять нечего, а не поместившееся «да»
// не превращается в «нет» — bootloader остаётся, раскладку памяти заполняет
// человек, как при `--define swap_buffer=...` (см. `WANTS_FINAL` ниже). Где лежат
// `DFU` и `STATE` (`ota_store`), решает `ext_flash`.
//
// Незнакомый ответ (опечатка в `--define`) — ошибка, а не «без OTA»: молча
// снятый bootloader заметили бы только на первом обновлении. Прежние
// `internal`/`external` — тоже ошибка, с подсказкой: место хранения теперь
// задаёт `ext_flash`.
let wants_ota = true;
if variable::is_set("ota") {
    let answer = variable::get("ota");
    if answer == "internal" || answer == "external" {
        throw "ota: ожидается yes или no; где лежат DFU и STATE, решает ext_flash (`" + answer + "` — это ext_flash="
            + (if answer == "external" { "yes" } else { "no" }) + " и ota=yes)";
    }
    wants_ota = yes_no_define("ota");
}
let wants_ext_ota = wants_ota && wants_ext;

if !wants_ota {
    print("OTA отключён по вашему выбору: один образ на весь flash, crates-cross/boot в проект не входит");
}

// Раздел под настройки — вопрос того же рода, что и про OTA, и с той же
// механикой ответа (`--define config=yes|no`). Не поместившееся «да» тоже
// уводит раскладку памяти человеку (`WANTS_FINAL` ниже), но раздела во flash
// тогда нет: `config` = false, и хук печатает, что `CONFIG` вписывается в
// memory.x вручную (ветка `swap_buffer` ниже).
//
// Во flash чипа он стоит дороже, чем кажется: две страницы стирания. С OTA
// chip-data-gen кладёт их в мелкие сектора перед ACTIVE, где это выгоднее (на
// F4 — 2×16 KiB), но без OTA это две последние страницы flash по максимальному
// сектору чипа: до 256 KiB на F4/H7, до 512 KiB на F74x–F77x. Поэтому по
// умолчанию «нет», а цена печатается ниже — до того, как пользователь увидит
// собранный проект.
//
// Где лежат настройки (`config_store`, на него смотрят `cpu::flash` и `cpu::external`):
//   "flash"    — раздел во внутреннем флеше (как описано выше);
//   "eeprom"   — внутренняя EEPROM, если она у чипа есть (L0/L1): флеш не
//                тратится вовсе, и это единственное место под настройки на
//                чипах, чей флеш стирается в ноль;
//   "external" — внешняя флеш W25Q (`ext_flash=yes`): драйвер `w25q` в
//                `cpu::external`, шину (выводы) подставляете вы;
//   "none"     — настроек нет.
// Первые два различает сам чип, третий — `ext_flash`.
let wants_config = false;
if variable::is_set("config") {
    let answer = variable::get("config");
    if answer == "internal" || answer == "external" {
        throw "config: ожидается yes или no; где лежат настройки, решает ext_flash (`" + answer + "` — это ext_flash="
            + (if answer == "external" { "yes" } else { "no" }) + " и config=yes)";
    }
    wants_config = yes_no_define("config");
}
let wants_external = wants_config && wants_ext;

// Граф задач. Без ответа он есть, если помещается: решает размер раздела, в
// который линкуется приложение (см. GRAPH_MIN_PARTITION). Не поместившийся
// `--define graph=yes` — ошибка (ниже); в ручной раскладке граф не отсекается.
let wants_graph = true;
if variable::is_set("graph") {
    wants_graph = yes_no_define("graph");
}
if !wants_graph {
    print("Граф задач отключён по вашему выбору: узлы спавнит tasks::spawn_all, без сторожа");
}

// Пороги для `plan()`: функция глобальных констант не видит.
const LIMITS = #{ ota_min: OTA_MIN_ACTIVE, graph_min: GRAPH_MIN_PARTITION, eeprom_min: EEPROM_MIN };
const WANTS = #{
    ota: wants_ota,
    ext_ota: wants_ext_ota,
    config: wants_config,
    external: wants_external,
    graph: wants_graph,
};

// Что из ответов реально задано: в генерации через cargo-generate заданы все
// вопросы (у них есть умолчания), а в прогоне без них «не спрашивали» не
// должно отсекать чипы.
const NEED = #{
    ext_flash: variable::is_set("ext_flash") && wants_ext,
    ota: variable::is_set("ota") && wants_ota,
    ext_ota: variable::is_set("ota") && wants_ext_ota,
    config: variable::is_set("config") && wants_config,
    graph: variable::is_set("graph") && wants_graph,
};

// Блоки чипа (метки chip-data/interfaces.rhai), на которых работает
// интерфейс: CAN — любой из двух контроллеров, имя блока в документации и
// справочнике выбирает `can_kind`.
const INTERFACE_BLOCKS = #{
    "uart": ["usart"],
    "can": ["fdcan", "bxcan"],
    "tcp": ["eth"],
    "udp": ["eth"],
    "usb": ["usb", "otg"],
};

// Какие интерфейсы годятся протоколу. Без протокола («none») годится любой: проект
// получает заглушку транспорта и его фоновый узел (`NET`, `USB`), а протокол —
// ваш. Новый интерфейс добавляется строкой здесь и в `INTERFACE_BLOCKS`.
const PROTOCOL_INTERFACES = #{
    "none": ["uart", "can", "tcp", "udp", "usb"],
    "modbus": ["uart", "tcp", "udp", "usb"],
    "protobuf": ["uart", "tcp", "udp", "usb"],
    "canopen": ["can"],
    // Консоль `bareminal`: одна на проект, только поверх UART/USB.
    "cli": ["uart", "usb"],
};
// Виды транспорта по порядку.
const LINK_KINDS = ["uart", "can", "tcp", "udp", "usb"];
// Пункты списка транспортов по порядку: значение, вид транспорта и описание
// (после `[ ] значение — `). Вид — по одному пункту: второй транспорт того же
// вида задаёт `--define links=...`. У `ethernet` вид — умолчание: TCP или UDP
// спрашивает `ETHERNET_KINDS`.
const TRANSPORT_ITEMS = [
    #{ value: "uart", kind: "uart", text: "UART (RS-485 is the same UART with a DE pin)" },
    #{ value: "can", kind: "can", text: "CAN bus" },
    #{ value: "ethernet", kind: "tcp", text: "Ethernet (network)" },
    #{ value: "usb", kind: "usb", text: "USB CDC ACM (virtual COM port)" },
];
// Вид транспорта под отмеченным `ethernet`: первый — умолчание и ответ без
// терминала. Оба сразу — `--define links=...`.
const ETHERNET_KINDS = #{
    values: ["tcp", "udp"],
    texts: ["tcp - TCP server (connection per client)", "udp - UDP datagrams"],
};
// Сетевые службы поверх стека (`net_services`): не транспорты с протоколом, а
// узлы на своих сокетах общего стека — спрашиваются, только когда отмечен
// Ethernet. SSH — криптография, поэтому только у чипа с RNG и с разделом
// приложения не меньше `min_partition`. MQTT — клиент: сам подключается к
// брокеру (адрес — `mqtt.toml` в корне проекта).
const NET_SERVICE_ITEMS = [
    #{ value: "ssh", text: "SSH console (sunset)", needs_rng: true, min_partition: SSH_MIN_PARTITION },
    #{ value: "rest", text: "REST API over HTTP (picoserve)", needs_rng: false, min_partition: 0 },
    #{ value: "mqtt", text: "MQTT client (minimq)", needs_rng: false, min_partition: 0 },
];
const PROTOCOL_TEXT = #{
    "modbus": "modbus - Modbus slave",
    "protobuf": "protobuf - protobuf messages from the host",
    "canopen": "canopen - CANopen node (zencan stack)",
    "cli": "cli - console over UART/USB (bareminal)",
};

// Статическая RAM (`.data` + `.bss` + `.uninit` release-образа `app`) по частям
// проекта, байт. Числа замерены, а не выведены: строка `ram:` из `cargo xtask
// build` по случаям `template-check`, стоимость части — разность пары сборок
// «с ней / без неё» на одном чипе, из нескольких чипов — наибольшая. Как
// перемерить — MAINTAINING.md, «Оценка RAM». Оценку проверяет `template-check`:
// у каждого случая она не ниже факта.
const RAM_COST = #{
    // Без OTA, настроек, графа и транспортов: stm32f407ve ota=no graph=no — 1344
    // (stm32l011f4 — 1316), плюс задача `start` в `main.rs` (`app::start::POOL` —
    // 56 байт на thumbv6m и thumbv7em): плату собирает она, а не `main`.
    core: 1400,
    // stm32f407ve: 3880 с OTA против 1952 без неё; внешняя — stm32h723ve 3996
    // (ext_flash=yes config=yes) против 2012 (то же с ota=no), с драйвером
    // W25Q над заглушкой шины; плюс 152 — задача `start` держит future
    // `cpu::external::init` внешней флеши (future `start`): `app::start::POOL`
    // 208 байт вместо 56 в `core`. Ещё 24 у обоих — владелец в состоянии
    // `Ready` узла OTA (повтор `Finish`): без графа узел OTA дороже, чем в
    // замере с графом выше, — stm32g474re can-only-no-graph 3344 и stm32f407ve
    // ota-external-no-graph 3544 при прежних оценках 3328 и 3536. И 32 у
    // внутренней — выравнивание, а не данные: с запуском в каждом бинарнике
    // (`EXECUTOR` и `start::POOL` — в `main.rs`, а не в библиотеке) компоновщик
    // кладёт статики в другом порядке, и `.bss` добирает до `.uninit` на 32
    // байта больше при тех же символах — can-only-no-graph 3376 против 3344.
    ota: #{ internal: 1984, external: 2160 },
    // По месту хранения (`config_store`): stm32f407ve 3912 против 3880,
    // stm32l073rz (EEPROM) 3868 против 3860, stm32h723ve 1988 против 1988.
    config: #{ flash: 32, eeprom: 8, external: 0 },
    // stm32g474re 3884 против 3084 без графа (stm32f407ve без OTA — 608).
    graph: 800,
    // Транспорт `вид:протокол` с его узлом, с графом (без графа — дешевле):
    // разность с проектом без транспортов на том же чипе. Для tcp/udp — за
    // вычетом `net_stack`.
    links: #{
        // stm32g474re uart-only 3884 против 3884; Modbus — stm32h743zg два UART и
        // TCP 13940 (по одному — 2168); protobuf — stm32f407ve 6824 против 3880.
        // Modbus RTU держит свой буфер кадра (`adapters_logic::modbus::Rtu`, 256 байт):
        // stm32f407ve modbus-uart-can 6320 = 3880 + 2440 (UART с Modbus).
        "uart:none": 0, "uart:modbus": 2472, "uart:protobuf": 2944,
        // Консоль `bareminal` поверх UART/USB, замер `template-check`:
        // F407VE `uart:cli` без графа — +2520, G474RE `usb:cli` — +2532
        // к `usb:none`.
        "uart:cli": 2560,
        // CANopen — stm32g474re canopen-config 7620 против 3884 + 32 (настройки);
        // с OTA сюда входят ребро и метка входа `ASK` узла OTA.
        "can:none": 0, "can:canopen": 3704,
        // stm32h743zg против 3932: tcp-only 5308, modbus-tcp 9540 (с master и
        // без — одинаково); protobuf — stm32f407ve UART и TCP 13216.
        "tcp:none": 416, "tcp:modbus": 4648, "tcp:protobuf": 5432,
        // stm32h743zg: udp-only 5308, modbus-udp 9700; protobuf — stm32f407ve
        // protobuf-udp 9968 против 3880.
        "udp:none": 416, "udp:modbus": 4808, "udp:protobuf": 5128,
        // stm32g474re usb-only 5244 против 3884; Modbus — stm32f407ve 7464 против
        // 3880; protobuf — stm32f407ve два USB 12656 (по 4388).
        // Modbus по USB — тот же RTU: +272 к замеру до буфера кадра в `Rtu`.
        "usb:none": 1360, "usb:modbus": 3856, "usb:protobuf": 4388,
        "usb:cli": 3904,
    },
    // Стек `embassy-net` и драйвер Ethernet — один раз на tcp/udp: stm32f407ve
    // modbus-tcp-udp 14296 — на 960 меньше, чем TCP и UDP по отдельности.
    net_stack: 960,
    // Сетевые службы (`NET_SERVICE_ITEMS`), с графом. REST — stm32h743zg
    // rest-modbus-tcp 28500 при оценке без REST 9680 (буферы двух соединений,
    // сокеты, futures `picoserve`; тело `/api/info` собирается в последнем
    // звене `write_content`, а не едет буфером `INFO_TEXT` через десяток
    // вложенных future — это сняло 7344 с прежних 26164); SSH — stm32h743zg ssh-config 20100
    // против tcp config=yes 3380 (буферы, ключи, futures `sunset`, статик RNG
    // для `getrandom`) — 16720,
    // но stm32h743zg rest-ssh (ext_flash=yes) 41652 на 608 больше суммы
    // частей: SSH взят с этим запасом — 17328. Консоль `bareminal` — ещё 2176
    // (stm32h743zi ssh-config: 22988 против 20812 с заглушкой), итого 19504.
    // MQTT — stm32h743zg mqtt-modbus-tcp 16436 при оценке без MQTT 9680
    // (буферы `minimq` и сокета, сокет, future узла) — 6756, но
    // rest-ssh-mqtt (ext_flash=yes) 56148 на 676 больше оценки с прежними 6800:
    // взят с этим запасом и округлён вверх до 7500.
    services: #{ ssh: 19504, rest: 18820, mqtt: 7500 },
};
// Сверх статической RAM — под стек: он в `.data`/`.bss` не входит (flip-link
// кладёт его под ними). futures задач `embassy` и буферы транспортов лежат в
// `.bss`, так что на стеке — цепочка `poll` одной задачи, кадры прерываний и
// форматирование паники. Ошибка в меньшую сторону не тихая: под flip-link
// переполнение стека — HardFault, а не порча статиков.
//
// Замер закраской на плате (MAINTAINING.md, «Оценка RAM»), STM32H743ZI, граф,
// без транспортов, минута работы: без OTA — 576 байт, с OTA (internal) — 2352
// (release; dev-профиль — 2336). Разницу даёт один кадр: `poll` задачи узла OTA
// — 2040 байт. Базовый резерв — 1024 (576 с запасом; больше — и Modbus по UART
// не взял бы STM32C011D6, 6 KiB), а части, у которых своя глубокая цепочка, —
// прибавкой (`STACK_EXTRA`, складываются, хоть задачи и не вложены друг в друга).
const STACK_RESERVE = 1024;
// Прибавки к `STACK_RESERVE`. `ota` — до 4 KiB вместе с базой: замер 2352,
// статическая оценка цепочки задачи OTA по дизассемблеру (кадры `push`/`sub sp`
// по прямым вызовам) — 2956 плюс `main` и исполнитель. `ssh` — не замерен (на
// плате без Ethernet обмен ключами не поднять), а оценён так же: цепочка задачи
// `SSH` — 39624 байта, из них кадры `negotiate` (13712) и
// `ml_kem::EncapsulationKey::encapsulate_deterministic` (20552) — обмен ключами
// ML-KEM-768; взято 40 KiB.
const STACK_EXTRA = #{ ota: 3072, ssh: 40960 };
// RAM, на которой `STACK_RESERVE` (замерен на H7, на ядрах M0 кадры другие) уже
// решает, хватит ли стека: у чипов до 8 KiB (L0, F0, C0, младшие F1/G0) хук
// предупреждает, сколько стеку остаётся, и просит проверить прошивку на плате.
// Ссылается сообщение на docs/diagnostics.md проекта: MAINTAINING.md в проект не едет.
const SMALL_RAM = 8192;

// ==== 5. Отсев чипов и каскад ===============================================

// Ответы отсекают чипы ещё до каскада: сетевой стек просит чип с Ethernet,
// OTA — чип, где схема помещается, граф — где он влезает в раздел
// приложения. Каскад по символам тогда предлагает только то, с чем ответы
// выполнимы, а не отказывает в конце, когда выбор уже сделан. Чип, заданный
// напрямую (`--define chip_feature=...`), не фильтруется: там остаются
// прежние отказы с объяснением.
const WANTED_INTERFACE = if variable::is_set("interface") { variable::get("interface") } else { "none" };
// `--define links=...` — несколько транспортов одной строкой, вместо пары
// `interface` + `protocol`. Разбирается до каскада: по нему же отсеиваются чипы.
if variable::is_set("links") && (variable::is_set("interface") || variable::is_set("protocol")) {
    throw "links: задаётся вместо interface и protocol, а не вместе с ними";
}
const WANTED_LINKS = if variable::is_set("links") {
    parse_links(variable::get("links"), INTERFACE_BLOCKS.keys(), PROTOCOL_INTERFACES)
} else {
    []
};
const WANTED_COUNTS = link_counts(WANTED_LINKS);
// Транспорты для отсева по RAM: `links` или пара `interface` + `protocol` — тот же
// список. Без `protocol` — транспорт без протокола: нижняя оценка, чип не
// отсекается по ответу, которого ещё нет. Негодную пару сюда не берём — её
// отвергает проверка после выбора чипа, с объяснением.
const RAM_LINKS = if WANTED_LINKS.len() > 0 {
    WANTED_LINKS
} else {
    let protocol = if variable::is_set("protocol") { variable::get("protocol") } else { "none" };
    if RAM_COST.links.contains(WANTED_INTERFACE + ":" + protocol) {
        [#{ kind: WANTED_INTERFACE, protocol: protocol }]
    } else {
        []
    }
};
let allowed = CHIPS;
if !variable::is_set("chip_feature")
    && (NEED.ext_flash || NEED.ota || NEED.config || NEED.graph || WANTED_INTERFACE != "none" || WANTED_LINKS.len() > 0)
{
    let layouts = #{};
    for chip in CHIPS {
        let family = chip.sub_string(0, 2);
        if !layouts.contains(family) {
            import "chip-data/layout/" + family as family_layout;
            layouts[family] = family_layout::MEMORY_LAYOUT;
        }
    }
    allowed = CHIPS.filter(|chip| {
        // Каждого вида из `links` у чипа должно быть не меньше блоков, чем запрошено.
        let instances = if INSTANCES.contains(chip) { INSTANCES[chip] } else { #{} };
        for kind in WANTED_COUNTS.keys() {
            if free_blocks(kind, INTERFACE_BLOCKS[kind], [], INTERFACES[chip], instances).len() < WANTED_COUNTS[kind] {
                return false;
            }
        }
        if WANTED_INTERFACE != "none" && INTERFACE_BLOCKS.contains(WANTED_INTERFACE) {
            let have = INTERFACES[chip];
            let any_block = false;
            for tag in INTERFACE_BLOCKS[WANTED_INTERFACE] {
                if have.contains(tag) { any_block = true; }
            }
            if !any_block { return false; }
        }
        let m = layouts[chip.sub_string(0, 2)][chip];
        // И транспорты (`RAM_LINKS`) должны поместиться в RAM. База — только из
        // заданных ответов (`NEED`): умолчание «да» для OTA и графа чипов не
        // отсекает, а невлезающее с итоговыми ответами отвергнет проверка после
        // них. С ручной раскладкой (`swap_buffer`) оценки нет.
        if RAM_LINKS.len() > 0 && !variable::is_set("swap_buffer") {
            let asked = #{ ota: NEED.ota, ext_ota: NEED.ext_ota, config: NEED.config, external: NEED.config && wants_external, graph: NEED.graph };
            let p = plan(m, m["erase_zero"] == "true", asked, LIMITS);
            let stack = STACK_RESERVE + if p.ota { STACK_EXTRA.ota } else { 0 };
            if ram_estimate(RAM_COST, ram_base(RAM_COST, p), RAM_LINKS, []) + stack > size_in_bytes(m["ram_length"]) {
                return false;
            }
        }
        // Внешней флеши нужна шина — SPI или QSPI, выведенный в корпусе.
        if NEED.ext_flash && flash_bus(instances).len() == 0 {
            return false;
        }
        fits_answers(m, m["erase_zero"] == "true", WANTS, NEED, LIMITS)
    });
    if allowed.len() == 0 {
        throw "ни один из " + CHIPS.len() + " чипов не подходит под ответы ("
            + (if WANTED_LINKS.len() > 0 { "links=" + variable::get("links") } else { "interface=" + WANTED_INTERFACE })
            + ", ext_flash=" + (if wants_ext { "yes" } else { "no" })
            + ", ota=" + (if wants_ota { "yes" } else { "no" })
            + ", config=" + (if wants_config { "yes" } else { "no" })
            + ", graph=" + (if wants_graph { "yes" } else { "no" })
            + ") — смягчите ответы: чип поменьше берёт ota=no и graph=no";
    }
    if allowed.len() < CHIPS.len() {
        print("Под ваши ответы подходит " + allowed.len() + " из " + CHIPS.len() + " чипов; остальные не показываются."
            + " Нужен чип поменьше — ответьте ota=no / graph=no (или interface=none).");
    }
}

if variable::is_set("chip_feature") {
    // Значение уже задано через `--define chip_feature=...` — каскад не
    // нужен, chip/cpu/target выводятся из него напрямую.
    let cf = variable::get("chip_feature");
    if !cf.starts_with("stm32") || cf.len() <= 5 {
        abort("chip-select: chip_feature должен быть вида \"stm32xxxxxx\", получено \""
            + cf + "\"");
    }
    suffix = cf.sub_string(5);
    if !CHIPS.contains(suffix) {
        abort("chip-select: chip_feature \"" + cf + "\" не входит в список валидных "
            + "чипов — проверьте опечатку, либо, если это новый чип, перегенерируйте "
            + "список: `cargo run --manifest-path chip-data-gen/Cargo.toml`");
    }
} else {
    let prefix = "";
    loop {
        let candidates = allowed.filter(|c| c.starts_with(prefix));

        if candidates.len() == 1 {
            prefix = candidates[0];
            break;
        }

        let choices = [];
        if candidates.contains(prefix) {
            // prefix сам по себе уже валидный чип, но у него есть и более
            // длинные продолжения — явный вариант "остановиться здесь".
            choices.push(prefix);
        }

        let next_chars = [];
        for c in candidates {
            if c.len() > prefix.len() {
                let nc = c.sub_string(prefix.len(), 1);
                if !next_chars.contains(nc) {
                    next_chars.push(nc);
                }
            }
        }
        next_chars.sort();
        for nc in next_chars {
            choices.push(prefix + nc);
        }

        if choices.len() == 1 {
            // Единственный вариант продолжения — нечего выбирать, не
            // переспрашивать (возможно только когда prefix ещё не сам
            // валидный чип, иначе он был бы вторым вариантом в choices).
            prefix = choices[0];
        } else {
            let label = "Выберите STM32 (" + ("stm32" + prefix).to_upper() + "...)";
            let pick = variable::prompt(label, choices[0], choices);
            if pick == prefix {
                // Выбран сам prefix — вариант "остановиться здесь". Без
                // этой проверки prefix не менялся бы, choices на следующей
                // итерации получались бы теми же, и цикл зависал бы
                // навсегда на одном и том же вопросе (актуально для
                // чипов, чей суффикс — строгий префикс другого, например
                // "l151c6" при живом "l151c6-a").
                break;
            }
            prefix = pick;
        }
    }
    suffix = prefix;
}

// ==== 6. Свойства чипа без вопросов =========================================

let family = cpu_and_target(suffix);
let dual_core = is_dual_core(suffix);

variable::set("chip_feature", "stm32" + suffix);
// `chip`/`cpu`/`target` можно переопределить отдельно через `--define` (не
// только через `chip_feature`).
if !variable::is_set("chip") {
    // Двухъядерные чипы (STM32H745/747/755/757, STM32WL54/55) кодируют
    // выбор ядра прямо в фиче embassy-stm32 (`h745zi-cm7` / `h745zi-cm4`),
    // но probe-rs об этом суффиксе не знает — у него одна цель на весь чип
    // (`STM32H745ZI`), ядро выбирается отдельно при прошивке/отладке, не
    // именем цели.
    let dash = suffix.index_of("-");
    let chip_id = if dash < 0 { suffix } else { suffix.sub_string(0, dash) };
    let default_chip = "STM32" + chip_id.to_upper();

    // Силиконовые градации (не ядра — те выше) могут иметь более точную,
    // чем default_chip, цель probe-rs (PACKAGE_CHOICES) — например у
    // `l151c6-a` (10 KiB RAM у общей "STM32L151C6") находится настоящая
    // automotive-цель с 16 KiB. Кандидатов может быть несколько (разная
    // корпусировка — `TxA`/`UxA`/...), но между ними не выбираем: они
    // отличаются только буквой корпуса, а не памятью/ядром/чем-либо, что
    // видит probe-rs (проверено по `probe-rs chip info` для всех случаев
    // при разработке) — берём первый (список отсортирован, стабильно).
    if PACKAGE_CHOICES.contains(suffix) {
        default_chip = PACKAGE_CHOICES[suffix][0];
    }

    variable::set("chip", default_chip);
}
if !variable::is_set("cpu") {
    variable::set("cpu", family[0]);
}
if !variable::is_set("target") {
    variable::set("target", family[1]);
}
// Читается Liquid-ом в crates-cross/cpu/src/cpu.rs: на двухъядерном чипе
// `cpu::init()` зовёт `init_primary()` вместо `init()` (Cargo-фичи под это
// у `cpu`/`boot` нет — ядро выбирает сама чип-фича `embassy-stm32`).
// Без переопределения через --define (в отличие от chip/cpu/target/
// swap_buffer): значение полностью выводится из chip_feature, легитимной
// причины расходиться с ним нет.
variable::set("dual_core", if dual_core { "true" } else { "false" });

// Банковая схема (см. BANK_MODE выше) — фича embassy-stm32, без которой
// многоконфигурационные чипы не собираются вовсе. Без переопределения через
// --define, как и dual_core: значение целиком выводится из chip_feature.
variable::set("bank_mode", if BANK_MODE.contains(suffix) { BANK_MODE[suffix] } else { "" });

// Переключение в однобанковый режим (см. BANK_SWITCH выше): вариант регистров или пустая
// строка. Без переопределения через --define, как и bank_mode.
// Значение таблицы — «вариант:бит» (`g4:22`): бит FLASH_OPTR двухбанкового режима у L4+ и
// L5 зависит от объёма (см. `bank_switch_bits` в chip-data-gen).
let bank_switch = "";
let dual_bank_bit = "";
if BANK_SWITCH.contains(suffix) {
    let parts = BANK_SWITCH[suffix].split(":");
    bank_switch = parts[0];
    dual_bank_bit = parts[1];
}
variable::set("bank_switch", bank_switch);
variable::set("dual_bank_bit", dual_bank_bit);
if bank_switch == "" {
    file::delete("crates-cross/cpu/src/banks.rs");
}

// Имя блока сторожевого таймера (см. WATCHDOG выше) — подставляется в тип
// поле `Board::watchdog` в bsp и графовый блок `watchdog:` в app. Без
// переопределения через --define, как dual_core и bank_mode: значение целиком
// выводится из chip_feature.
variable::set("watchdog_peripheral", if WATCHDOG.contains(suffix) { WATCHDOG[suffix] } else { "IWDG" });

// Сторож по семейству (см. watchdog_family_table()): верхний предел LSI — им
// `cpu::wdg` поправляет таймаут в цепочке; заморозка IWDG при остановленном ядре —
// её dev-сборка ставит при взводе. Ключ — самый длинный префикс, как в
// family_table(). У `IWDG2` (ядро CM4 двухъядерных H7) бита заморозки в
// `stm32-metapac` нет — заморозки нет (docs/watchdog.md).
let watchdog_family = ();
for row in watchdog_family_table() {
    if suffix.starts_with(row[0]) {
        watchdog_family = row;
        break;
    }
}
if watchdog_family == () {
    abort("chip-select: нет строки сторожа для \"" + suffix
        + "\" — добавьте семейство в watchdog_family_table() в chip-select.rhai");
}
variable::set("lsi_max_hz", watchdog_family[1].to_string());
variable::set("dbgmcu_freeze", if variable::get("watchdog_peripheral") == "IWDG2" { "" } else { watchdog_family[2] });
variable::set("dbgmcu_clock", watchdog_family[3]);

// Option byte CPU_FREQ_BOOST (см. CPU_FREQ_BOOST выше): включает в cpu модуль
// `clocks` с `ensure_cpu_freq_boost()`. Без переопределения через --define:
// значение целиком выводится из chip_feature.
variable::set("cpu_freq_boost", if CPU_FREQ_BOOST.contains(suffix) { "true" } else { "false" });
if !CPU_FREQ_BOOST.contains(suffix) {
    file::delete("crates-cross/cpu/src/clocks.rs");
}

// Ядра Armv6-M/Armv8-M Baseline (Cortex-M0, M0+, M23): без счётчика циклов `DWT`,
// без регистров причины фолта (`CFSR`/`HFSR`) и без ловушки деления `CCR.DIV_0_TRP`.
// По этому признаку `app` собирает ветки `fault`.
let cpu_core = variable::get("cpu");
let core_baseline = cpu_core == "cortex-m0" || cpu_core == "cortex-m0plus" || cpu_core == "cortex-m23";
variable::set("core_baseline", if core_baseline { "true" } else { "false" });

// Кэши (см. CACHE выше). Без переопределения через --define: значение целиком
// выводится из chip_feature и cpu. Теги `scb` (кэш инструкций ядра M7) и `scb_d`
// (кэш данных ядра M7 вместе с регионом `DMA_NC`, см. ниже) добавляются тут и
// после раскладки; в плейсхолдер `cache` итог уходит там же, после неё.
let cache = if CACHE.contains(suffix) { CACHE[suffix] } else { "" };
if variable::get("cpu") == "cortex-m7" {
    // M7 с кэшем флеша не бывает, но склейка не должна на этом держаться.
    cache += if cache == "" { "scb" } else { " scb" };
}

// Флаги сброса (см. RESET выше). Без переопределения через --define.
if !RESET.contains(suffix) {
    throw "chip-data/reset.rhai: нет флагов сброса для " + suffix + " — перегенерируйте chip-data";
}
let reset_reg = RESET_REGS[RESET[suffix]];
variable::set("reset_reg", reset_reg[0]);
variable::set("reset_flags", reset_reg[1]);

// RNG (см. RNG выше). Без переопределения через --define: значение целиком
// выводится из chip_feature.
let rng = if RNG.contains(suffix) { RNG[suffix] } else { ["", "", ""] };
variable::set("rng_irq", rng[0]);
variable::set("rng_clock", rng[1]);
variable::set("rng_source", rng[2]);
// Файлы модуля удаляются ниже, после проверки interface: RNG заводится только
// под tcp/udp (сид стека `embassy-net`) и только там, где он есть у чипа.

// Готовые адреса/размеры для memory.x. Строится из метаданных stm32-metapac
// (реальные границы секторов чипа), не гадание — см. chip-data-gen/src/layout.rs,
// compute_memory_layout(). У каждой записи есть "ota":
//   "true"  — OTA-схема embassy-boot помещается: есть BOOTLOADER/ACTIVE/DFU/
//             BOOTLOADER_STATE, crates-cross/boot собирается и прошивается;
//   "false" — не помещается (слишком мелкий flash или слишком крупные сектора,
//             причина в "note"): один образ на весь flash, crates-cross/boot из
//             сборки исключается.
// "swap_buffer" — const generic BootLoader::prepare::<_,_,_,N>, размер буфера
// подкачки (НЕ PAGE_SIZE: тот embassy-boot вычисляет сам из ERASE_SIZE флеша).
// "page_size" — физическая страница чипа; страница обмена (PAGE_SIZE embassy-boot)
// лежит в "swap_page_size" и бывает крупнее — "swap_paged" = "true": тогда ACTIVE
// и DFU прошивка оборачивает в ErasePage ради малого журнала STATE.
//
// Таблица разложена по файлам семейств — первые два символа суффикса, тот же
// ключ, что `layout_family` в chip-data-gen: целиком она ~75 тысяч строк, а
// нужна одна запись.
import "chip-data/layout/" + suffix.sub_string(0, 2) as layout_data;
const MEMORY_LAYOUT = layout_data::MEMORY_LAYOUT;
// Запись есть у каждого чипа из CHIPS: без неё chip-data-gen падает, не
// записав каталог. Нет записи — значит хук и chip-data/ разошлись (другое
// правило семейства у `layout_family`, недоперегенерированный каталог).
if !MEMORY_LAYOUT.contains(suffix) {
    abort("chip-select: в chip-data/layout/ нет раскладки для \"" + suffix + "\" — "
        + "перегенерируйте: `cargo run --manifest-path chip-data-gen/Cargo.toml`");
}

// Стёртая страница читается 0x00, а не 0xFF: от этого зависят фича
// `flash-erase-zero` у `embassy-boot` и раздел настроек (см. `plan`). Признак —
// `erase_value` из метаданных (поле `erase_zero` в MEMORY_LAYOUT), а НЕ имя чипа:
// эвристика по `l0`/`l1` пропускала WB10CC/WB15CC — docs/flash.md, «Стёртый
// флеш: 0xFF, но не везде».
let erase_zero = MEMORY_LAYOUT[suffix]["erase_zero"] == "true";
variable::set("erase_zero", if erase_zero { "true" } else { "false" });

// ==== 7. Вопросы после выбора чипа =========================================
// Вопросы про OTA, настройки, граф, транспорт и протокол — после выбора чипа.
//
// Чип уже известен, поэтому каждое меню предлагает только то, что для него
// возможно, а невозможного выбрать нельзя вовсе:
//   * граф, который не влезает в раздел приложения, не предлагается;
//   * интерфейс, блока которого у чипа нет, не предлагается;
//   * протоколы показываются только те, что работают поверх выбранного транспорта;
//   * OTA и настройки, которые на чип не помещаются, остаются в меню с
//     пометкой «DOES NOT FIT»: выбрав их, пользователь получает ручную
//     раскладку памяти (как при `--define swap_buffer=...`) и сам решает, что
//     менять.
// Ответ, пришедший через `--define`, — режим для скриптов, и проверяется строго:
// опечатка и невозможное для чипа значение остаются ошибкой с объяснением.
// Без терминала и без `--define` вопрос получает умолчание.
// ============================================================================
let layout = MEMORY_LAYOUT[suffix];
let chip_name = variable::get("chip");
let protocol = "none";
let iface = "none";
let wants_master = false;

// --- Внешняя флеш. Первым из вопросов о памяти: от неё зависят размеры
// `ACTIVE` и раздела настроек в меню ниже.
let chip_bus = flash_bus(if INSTANCES.contains(suffix) { INSTANCES[suffix] } else { #{} });
if !variable::is_set("ext_flash") {
    if chip_bus.len() > 0 {
        let answer = ask(
            "ext_flash: внешняя флеш W25Q на плате",
            ["no", "yes"],
            [
                "no - OTA and settings in chip flash",
                "yes - W25Q on " + chip_bus[1] + ": OTA (STATE, DFU) and settings on it",
            ],
            "no"
        );
        wants_ext = answer == "yes";
    }
} else if wants_ext && chip_bus.len() == 0 {
    throw "ext_flash: у " + chip_name + " нет выведенного блока SPI или QSPI — внешнюю флеш не к чему подключить";
}
wants_ext_ota = wants_ota && wants_ext;
wants_external = wants_config && wants_ext;

// --- OTA
if !variable::is_set("ota") {
    // Настройки, заданные через `--define`, уже известны и меняют размер `ACTIVE`;
    // заданные в меню спрашиваются ниже, и тогда их цену покажет их собственный пункт.
    let plan_ota = plan(layout, erase_zero, #{ ota: true, ext_ota: wants_ext, config: wants_config, external: wants_external, graph: false }, LIMITS);
    let fits = if wants_ext { plan_ota.ext_ota } else { plan_ota.ota };
    let text_yes = if fits {
        "yes - " + (if wants_ext { "DFU and STATE on external flash" } else { "DFU in chip flash" })
            + ", ACTIVE " + layout[plan_ota.ota_key + "active_length"]
    } else {
        "yes - DOES NOT FIT on this chip: manual memory layout"
    };
    let answer = ask(
        "ota: OTA (bootloader и разделы ACTIVE/DFU)",
        ["yes", "no"],
        [text_yes, "no - no OTA: one image over the whole flash"],
        if fits { "yes" } else { "no" }
    );
    wants_ota = answer == "yes";
    wants_ext_ota = wants_ota && wants_ext;
    if !wants_ota {
        // Не поместившаяся схема без терминала — «нет» по умолчанию, а не выбор человека.
        print((if fits { "OTA отключён по вашему выбору" } else { "OTA отключён: на " + chip_name + " схема не помещается" })
            + ": один образ на весь flash, crates-cross/boot в проект не входит");
    }
}

// --- Настройки
if !variable::is_set("config") {
    let values = ["no"];
    let texts = ["no - no settings storage"];
    if wants_ext {
        values.push("yes");
        texts.push("yes - partition on external W25Q, no chip flash used");
    } else {
        let plan_cfg = plan(layout, erase_zero, #{ ota: wants_ota, ext_ota: false, config: true, external: false, graph: false }, LIMITS);
        let kind = config_store(layout, true, false, EEPROM_MIN);
        // Флеш чипа, стирающийся в ноль, `sequential-storage` не годится (он
        // считает стёртым 0xFF), а EEPROM его обходит; без неё и без внешней
        // флеши настройкам на таком чипе места нет.
        if kind == "eeprom" {
            values.push("yes");
            texts.push("yes - internal chip EEPROM, no chip flash used");
        } else if !erase_zero {
            values.push("yes");
            if plan_cfg.config {
                let note = if wants_ota && !plan_cfg.ota {
                    " (but then OTA will not fit: manual memory layout)"
                } else {
                    ""
                };
                texts.push("yes - " + layout[plan_cfg.settings_key + "length"] + " partition in flash" + note);
            } else {
                texts.push("yes - DOES NOT FIT on this chip: manual memory layout");
            }
        } else {
            print("Настройки не предлагаются: у " + chip_name + " флеш стирается в ноль, а EEPROM нет — их место только на внешней флеши (ext_flash=yes)");
        }
    }
    let answer = if values.len() > 1 { ask("config: хранилище настроек (sequential-storage)", values, texts, "no") } else { "no" };
    wants_config = answer == "yes";
    wants_external = wants_config && wants_ext;
} else if wants_config && !wants_external && config_store(layout, true, false, EEPROM_MIN) == "flash" && erase_zero {
    throw "config: у " + chip_name + " флеш стирается в ноль, а sequential-storage считает стёртым 0xFF — хранилище молча не заработало бы; выберите ext_flash=yes или config=no";
}

// --- Граф. Помещается ли он, зависит от выбранных OTA и настроек.
let wants_now = #{ ota: wants_ota, ext_ota: wants_ext_ota, config: wants_config, external: wants_external, graph: true };
let plan_now = plan(layout, erase_zero, wants_now, LIMITS);
// Выбор, который на чип не помещается: размер раздела приложения тогда знает
// только человек, поэтому граф не отсекается (как в ручной раскладке ниже).
let manual_now = variable::is_set("swap_buffer") || (wants_ota && !plan_now.ota) || (wants_config && !plan_now.config);
if variable::is_set("graph") {
    if wants_graph && !manual_now && !plan_now.graph {
        throw "graph: у " + chip_name + " под приложение отведено " + layout[plan_now.app_length_key] + ", а граф задач (supervisor) туда не помещается; выберите graph=no";
    }
} else if manual_now || plan_now.graph {
    let answer = ask(
        "graph: граф задач supervisor (порядок старта, watchdog)",
        ["yes", "no"],
        ["yes - task graph and watchdog", "no - no graph: tasks::spawn_all, no watchdog"],
        "yes"
    );
    wants_graph = answer == "yes";
    if !wants_graph {
        print("Граф задач отключён по вашему выбору: узлы спавнит tasks::spawn_all, без сторожа");
    }
} else {
    wants_graph = false;
    print("Граф задач не предлагается: у " + chip_name + " под приложение отведено " + layout[plan_now.app_length_key]
        + ", а supervisor туда не помещается");
}

// --- Источник git-зависимостей. У github/gitlab он следует за CI; без CI
// (`ci=none`) спрашивается после графа. rust-lib нужен всегда — `supervisor`
// объявлен безусловно в `domain` и `crates-cross`, без графа тоже.
let library_source = "";
if variable::is_set("library_source") {
    library_source = variable::get("library_source");
    if library_source != "github" && library_source != "gitlab" {
        throw "library_source: ожидается github или gitlab, а не «" + library_source + "»";
    }
} else if ci == "gitlab" {
    library_source = "gitlab";
} else if ci == "github" {
    library_source = "github";
} else {
    library_source = ask(
        "library_source: source of rust-lib and hw-drivers",
        ["github", "gitlab"],
        ["github - github.com", "gitlab - example.invalid"],
        "github"
    );
}
variable::set("library_source", library_source);
// Источник rust-lib (supervisor, watchdog, sync-request) — одна переменная на
// все места: оба Cargo.toml, allow-git в deny.toml, ссылки в документации.
let rust_lib = repo_url(
    "rust_lib",
    "rust-lib (supervisor, watchdog, sync-request)",
    library_url(library_source, "rust-lib")
);
variable::set("rust_lib", rust_lib);

// --- Транспорты. Транспорт — `#{ kind, tag, block, protocol }`: вид, метка
// блока (chip-data/interfaces.rhai), блок чипа и протокол поверх него. Блок
// назначает генерация — первый свободный блок вида из списка чипа. Протокол в проекте
// пока один (`protocol`): первый выбранный, следующие транспорты — с ним или
// без протокола. Меню предлагают только виды, у которых есть блок.
let have = INTERFACES[suffix];
let instances = if INSTANCES.contains(suffix) { INSTANCES[suffix] } else { #{} };
// RAM: статическая без транспортов по итоговым OTA, настройкам и графу, и
// объём региона `RAM`. С ручной раскладкой регион пишет человек — оценки нет
// (`ram_limit` = `()`), и ничего не помечается.
let ram_plan = plan(layout, erase_zero, #{ ota: wants_ota, ext_ota: wants_ext_ota, config: wants_config, external: wants_external, graph: wants_graph }, LIMITS);
let ram_base_now = ram_base(RAM_COST, ram_plan);
// Резерв стека без служб: их выбирают позже, и прибавку `ssh` докладывает итог.
let stack_now = STACK_RESERVE + if ram_plan.ota { STACK_EXTRA.ota } else { 0 };
let ram_limit = if manual_now { () } else { size_in_bytes(layout["ram_length"]) };
// Раздел приложения по нынешним ответам; раскладку пишет человек
// (`manual_now`) или её нет — места не знаем и не отсекаем, как граф.
let app_room = if !manual_now && layout.contains(plan_now.app_length_key) { size_in_bytes(layout[plan_now.app_length_key]) } else { () };
let room_for = |item| app_room == () || app_room >= item.min_partition;
// Консоль `cli` предлагается только там, где влезает её debug-образ.
let cli_room = app_room == () || app_room >= CLI_MIN_PARTITION;
// Приписка к пункту меню, с которым транспорты `set` (`#{ kind, protocol }`) не
// помещаются; помещаются или оценки нет — пусто.
let ram_mark = |set| {
    if ram_limit == () { return ""; }
    let need = ram_estimate(RAM_COST, ram_base_now, set, []) + stack_now;
    if need > ram_limit { " - DOES NOT FIT in RAM (est. " + kib(need) + " of " + kib(ram_limit) + ")" } else { "" }
};
let links = [];
let has_cli = false;
let wanted_protocol = if variable::is_set("protocol") { variable::get("protocol") } else { "" };
if wanted_protocol != "" && !PROTOCOL_INTERFACES.contains(wanted_protocol) {
    throw "protocol: ожидается " + listed(PROTOCOL_INTERFACES.keys()) + ", а не «" + wanted_protocol + "»";
}
if WANTED_LINKS.len() > 0 {
    // `--define links=...`: блоков каждого вида должно хватить на все запрошенные.
    for kind in WANTED_COUNTS.keys() {
        let all = free_blocks(kind, INTERFACE_BLOCKS[kind], [], have, instances);
        if all.len() < WANTED_COUNTS[kind] {
            let names = [];
            for b in all { names.push(b.block); }
            throw "links: у " + chip_name + " блоков вида " + kind + " — " + all.len()
                + (if names.len() > 0 { " (" + listed(names) + ")" } else { "" })
                + ", а запрошено " + WANTED_COUNTS[kind];
        }
    }
    for wanted in WANTED_LINKS {
        let free = free_blocks(wanted.kind, INTERFACE_BLOCKS[wanted.kind], links, have, instances);
        links.push(#{ kind: wanted.kind, tag: free[0].tag, block: free[0].block, protocol: wanted.protocol });
        if wanted.protocol == "cli" {
            has_cli = true;
        } else if wanted.protocol != "none" {
            protocol = wanted.protocol;
        }
    }
    if protocol == "modbus" { wants_master = modbus_master_answer(); }
} else {
    // Транспорты по порядку: `#{ kind, name }` — вид и как его назвать в вопросе о
    // протоколе (пункт списка, например `ethernet`). Блоки им раздаются ниже, по
    // одному правилу с `--define links=...`.
    let wanted = [];
    if variable::is_set("interface") {
        // `interface` и `protocol` через `--define` — по-старому одна пара.
        let kind = variable::get("interface");
        if kind != "none" && !INTERFACE_BLOCKS.contains(kind) {
            throw "interface: ожидается none, " + listed(INTERFACE_BLOCKS.keys()) + ", а не «" + kind + "»";
        }
        if kind != "none" && free_blocks(kind, INTERFACE_BLOCKS[kind], [], have, instances).len() == 0 {
            throw "interface: у " + chip_name + " нет выведенного блока " + listed(INTERFACE_BLOCKS[kind]).to_upper() + " — интерфейс " + kind + " недоступен";
        }
        if kind != "none" { wanted.push(#{ kind: kind, name: kind }); }
    } else if wanted_protocol != "" && wanted_protocol != "none" {
        // Протокол задан `--define`, а транспорт нет: аппаратную часть молча не
        // выбирают — `--define` строгий, транспорт задаётся тоже.
        let usable = LINK_KINDS.filter(|name| PROTOCOL_INTERFACES[wanted_protocol].contains(name)
            && free_blocks(name, INTERFACE_BLOCKS[name], [], have, instances).len() > 0);
        if usable.len() == 0 {
            throw "protocol: у " + chip_name + " нет транспорта для протокола " + wanted_protocol + " (нужен " + listed(PROTOCOL_INTERFACES[wanted_protocol]) + ")";
        }
        throw "protocol: протокол " + wanted_protocol + " нужен транспорт — задайте interface (" + listed(usable) + ")";
    } else {
        // Список с отметками (`checklist()`). Пункт — вид, у которого есть блок;
        // имени блока в пункте нет: транспорт получает первый блок вида, а
        // сменить блок — дело `wiring.rs`.
        // Сеть — только с графом (см. проверку ниже): без него пункта нет.
        let items = TRANSPORT_ITEMS.filter(|item| (wants_graph || item.value != "ethernet")
            && free_blocks(item.kind, INTERFACE_BLOCKS[item.kind], [], have, instances).len() > 0);
        // Пункт, с которым отмеченные (и он сам) не помещаются в RAM, помечен,
        // но выбрать его можно — тогда в конце печатается предупреждение.
        // Протокол ещё не спрошен, поэтому пункт стоит как его худший протокол.
        let ram_note = |value, chosen| {
            let set = [];
            for item in items {
                if item.value == value || chosen.contains(item.value) {
                    set.push(#{ kind: item.kind, protocol: worst_protocol(RAM_COST, item.kind, PROTOCOL_INTERFACES) });
                }
            }
            ram_mark.call(set)
        };
        // С OTA пустой список не выбрать: образ приходит по транспорту проекта
        // (проверка ниже) — пункта `done` нет, пока ничего не отмечено.
        let marked = if wants_ota && items.len() == 0 { [] } else {
            checklist("transports: отметьте транспорты (Enter — отметить или снять"
                + (if wants_ota { "; с OTA — хотя бы один)" } else { ")" }),
                items.map(|item| item.value), items.map(|item| item.text), ram_note, wants_ota)
        };
        for item in items {
            if !marked.contains(item.value) { continue; }
            let kind = if item.value == "ethernet" {
                ask("ethernet: TCP or UDP", ETHERNET_KINDS.values, ETHERNET_KINDS.texts, ETHERNET_KINDS.values[0])
            } else { item.kind };
            let name = if item.value == kind { kind } else { item.value + " (" + kind.to_upper() + ")" };
            wanted.push(#{ kind: kind, name: name });
        }
    }

    for item in wanted {
        let kind = item.kind;
        let free = free_blocks(kind, INTERFACE_BLOCKS[kind], links, have, instances);
        // Протокол этого транспорта: пока протокол проекта не выбран — всё, что
        // работает поверх вида; когда выбран — он и `none`, а если поверх вида он
        // не работает, вопроса нет.
        let link_protocol = "none";
        if wanted_protocol != "" {
            link_protocol = wanted_protocol;
            if !PROTOCOL_INTERFACES[link_protocol].contains(kind) {
                throw "interface: протокол " + link_protocol + " работает поверх " + listed(PROTOCOL_INTERFACES[link_protocol]) + ", а не «" + kind + "»";
            }
        } else {
            let values = ["none"];
            let texts = ["none - no protocol: transport stub and its node, protocol is yours"];
            for name in ["modbus", "protobuf", "canopen"] {
                if (protocol == "none" || protocol == name) && PROTOCOL_INTERFACES[name].contains(kind) {
                    values.push(name);
                    texts.push(PROTOCOL_TEXT[name]);
                }
            }
            // Консоль — наложение: её можно выбрать рядом с уже выбранным
            // Modbus/protobuf, но только одну на проект и только там, где она
            // помещается.
            if !has_cli && cli_room && (kind == "uart" || kind == "usb") {
                values.push("cli");
                texts.push(PROTOCOL_TEXT["cli"]);
            }
            // Протокол, с которым этот транспорт к уже выбранным не помещается в
            // RAM, помечен так же, как пункт списка транспортов.
            for i in 0..values.len() {
                texts[i] += ram_mark.call(links + [#{ kind: kind, protocol: values[i] }]);
            }
            if values.len() > 1 {
                link_protocol = ask("protocol: протокол связи поверх " + item.name, values, texts, "none");
            }
        }
        links.push(#{ kind: kind, tag: free[0].tag, block: free[0].block, protocol: link_protocol });
        if link_protocol == "cli" {
            has_cli = true;
        } else if protocol == "none" && link_protocol != "none" {
            protocol = link_protocol;
            if protocol == "modbus" { wants_master = modbus_master_answer(); }
        }
    }
    if links.len() == 0 && wanted_protocol != "" && wanted_protocol != "none" {
        throw "protocol: протокол " + wanted_protocol + " нужен транспорт — задайте interface (" + listed(PROTOCOL_INTERFACES[wanted_protocol]) + ")";
    }
}
if links.filter(|link| link.protocol == "cli").len() > 1 {
    throw "links: консоль cli одна на проект";
}
if has_cli && !cli_room {
    throw "cli: консоль не помещается — под приложение отведено " + layout[plan_now.app_length_key]
        + ", а нужно не меньше " + kib(CLI_MIN_PARTITION);
}
// OTA без транспорта: образ приходит командами по транспорту проекта (узел
// OTA своего канала не имеет), и проверяет готовое устройство `cargo xtask test
// host-target` тоже через него. В меню пустой список с OTA не выбрать (см.
// `checklist` выше; без терминала отмечается первый транспорт), сюда доходит
// `--define interface=none` — `--define` не спрятать, поэтому ошибка с
// подсказкой, — и чип без единого выведенного транспорта. Протокол при этом
// может быть `none`: свой протокол поверх транспорта пишет проект.
// OTA к этому месту уже решён окончательно: не поместившийся уходит в ручную
// раскладку, а не снимается.
if wants_ota && links.len() == 0 {
    let usable = LINK_KINDS.filter(|name| (wants_graph || (name != "tcp" && name != "udp"))
        && free_blocks(name, INTERFACE_BLOCKS[name], [], have, instances).len() > 0);
    throw "ota: образ приходит по транспорту проекта, а транспорта нет — задайте --define interface=…"
        + (if usable.len() > 0 { " (" + listed(usable) + ")" } else { " (у " + chip_name + " выведенных нет)" })
        + " или links=…, либо ota=no";
}
// Сетевой транспорт — только с графом. Без графа узлы спавнил бы `tasks/`, а
// сеть — это стек, его узел и узлы служб (REST, SSH, MQTT): второй, ручной путь
// к тому же, что граф даёт декларацией, — с собственными сигналами готовности
// и порядком старта, которые держались только тестами шаблона.
if !wants_graph && links.some(|link| link.kind == "tcp" || link.kind == "udp") {
    throw "links: сетевой транспорт (tcp/udp) — только с графом задач (graph=yes): без графа сети в шаблоне нет";
}
if protocol != "modbus" && variable::is_set("modbus_master") && yes_no_define("modbus_master") {
    throw "modbus_master: master есть только у протокола modbus, а выбран " + protocol;
}

// --- Сетевые службы (`net_services`, `NET_SERVICE_ITEMS`): список с отметками,
// когда среди транспортов есть Ethernet; `--define net_services=ssh,rest` —
// строго, как `links`. Вход в консоль (SSH и `cli`) — всегда по паролю:
// вопроса нет.
let has_eth = links.some(|link| link.kind == "tcp" || link.kind == "udp");
let services = [];
let service_items = NET_SERVICE_ITEMS.filter(|item| (!item.needs_rng || rng[0] != "")
    && room_for.call(item) && !(has_cli && item.value == "ssh"));
if variable::is_set("net_services") {
    for name in variable::get("net_services").split(",") {
        name.trim();
        if name == "" { continue; }
        let known = NET_SERVICE_ITEMS.filter(|item| item.value == name);
        if known.len() == 0 {
            throw "net_services: ожидается " + listed(NET_SERVICE_ITEMS.map(|item| item.value)) + ", а не «" + name + "»";
        }
        if has_cli && name == "ssh" {
            throw "net_services: выбрана консоль cli — ssh не предлагается, консоль одна на проект";
        }
        if !has_eth {
            throw "net_services: служба " + name + " работает поверх Ethernet — добавьте транспорт tcp или udp";
        }
        if known[0].needs_rng && rng[0] == "" {
            throw "net_services: у " + chip_name + " нет RNG, а " + name + " без случайных чисел небезопасен";
        }
        if !room_for.call(known[0]) {
            throw "net_services: " + name + " не помещается — под приложение отведено " + layout[plan_now.app_length_key]
                + ", а нужно не меньше " + kib(known[0].min_partition);
        }
        if !services.contains(name) { services.push(name); }
    }
} else if has_eth {
    for item in NET_SERVICE_ITEMS {
        if has_cli && item.value == "ssh" {
            print("SSH не предлагается: выбрана консоль cli — консоль одна на проект");
        } else if item.needs_rng && rng[0] == "" {
            print(item.value.to_upper() + " не предлагается: у " + chip_name + " нет RNG, а криптографии нужны случайные числа");
        } else if !room_for.call(item) {
            print(item.value.to_upper() + " не предлагается: под приложение отведено " + layout[plan_now.app_length_key]
                + ", а нужно не меньше " + kib(item.min_partition));
        }
    }
    services = checklist("net_services: отметьте сетевые службы (Enter — отметить или снять)",
        service_items.map(|item| item.value), service_items.map(|item| item.text));
}
// Прежние ответы о способе входа: вход по ключу убран, пароль — всегда.
for name in ["ssh_auth", "ssh_key"] {
    if variable::is_set(name) {
        throw name + ": убран — вход в консоль всегда по паролю (его задаёт cargo generate, README)";
    }
}
// Консоль — SSH или `cli`, одна на проект; у неё всегда пароль.
let has_console = has_cli || services.contains("ssh");
variable::set("net_services", services.reduce(|sum, name| if sum == "" { name } else { sum + "," + name }, ""));
variable::set("has_console", if has_console { "true" } else { "false" });

// --- RAM. Оценка (`ram_estimate`, байт статической RAM) — для сводки и для
// `template-check`, который сверяет её с фактом сборки. Не помещается проект с
// транспортами: из `--define` — ошибка, из меню — предупреждение (пункт был
// помечен). Проект без транспортов не отвергается: базу не выбирают.
variable::set("ram_estimate", "");
if ram_limit != () {
    let need = ram_estimate(RAM_COST, ram_base_now, links, services);
    variable::set("ram_estimate", need.to_string());
    let stack = stack_now + if services.contains("ssh") { STACK_EXTRA.ssh } else { 0 };
    print("ram_estimate: " + need + " байт статической RAM (+ " + stack + " под стек) из " + ram_limit + " байт RAM");
    if links.len() > 0 && need + stack > ram_limit {
        let why = "не помещается в RAM " + chip_name + " (оценка " + kib(need + stack) + " из " + kib(ram_limit) + ")";
        // Стоимости транспортов замерены с графом: без него оценка завышена до
        // ~750 байт (stm32f407ve protobuf-usb-usb-no-graph), отказ — с этим запасом.
        if variable::is_set("links") { throw "links: " + variable::get("links") + " " + why; }
        if variable::is_set("interface") { throw "interface: " + variable::get("interface") + " с протоколом " + protocol + " " + why; }
        print("Внимание: выбранные транспорты " + why + " — прошивка может не собраться или упасть на переполнении стека");
    }
    if ram_limit <= SMALL_RAM {
        let left = if ram_limit > need { ram_limit - need } else { 0 };
        print("Внимание: у " + chip_name + " RAM " + kib(ram_limit) + ", стеку остаётся около " + left
            + " байт, а глубина стека шаблона замерена только на H7 (резерв " + stack + " байт) — проверьте прошивку на плате (docs/diagnostics.md, «Чего здесь нет»)");
    }
}

// Основной транспорт — первый с протоколом, а без протокола — первый. От него
// считаются прежние скаляры `interface`, `protocol`, `iface_periph`, `can_kind`,
// `usb_kind`. Исходники шаблона и сводка `post-script.rhai` на них уже не
// смотрят — идут циклом по `links` и признакам `has_*`; читает их только
// документация (README.md, AGENTS.md, docs/**), описывающая один транспорт.
// Производные флаги и удаление файлов ниже считаются по всем транспортам.
let primary = #{ kind: "none" };
for link in links {
    if link.protocol != "none" {
        primary = link;
        break;
    }
}
if primary.kind == "none" && links.len() > 0 { primary = links[0]; }
iface = primary.kind;

// ==== 8. Раскладка памяти и memory.x ========================================

// Итог ответов: по нему считается раскладка. Если выбранное на чип не
// помещается, память остаётся человеку — как при `--define swap_buffer=...`.
const WANTS_FINAL = #{ ota: wants_ota, ext_ota: wants_ext_ota, config: wants_config, external: wants_external, graph: wants_graph };
let plan_final = plan(layout, erase_zero, WANTS_FINAL, LIMITS);
if !variable::is_set("swap_buffer") && ((wants_ota && !plan_final.ota) || (wants_config && !plan_final.config)) {
    variable::set("swap_buffer", layout["swap_buffer"]);
    print("Выбранное не помещается на " + chip_name + ": раскладку памяти (memory.x и числа в [env]");
    print("  crates-cross/.cargo/config.toml) вы заполняете сами — так же, как при --define swap_buffer=...");
    // Причина — здесь и только здесь: автоматическая раскладка ниже до
    // невместившегося выбора не доходит. OTA объясняет набор цифр, по которому
    // считается вся раскладка (`ota_key`: `note`, `config_note` или `ext_note`
    // от chip-data-gen), а если цифры сошлись — порог `OTA_MIN_ACTIVE`.
    if wants_ota && !plan_final.ota {
        let ota_key = plan_final.ota_key;
        if layout[ota_key + "ota"] != "true" {
            print("  OTA: " + layout[ota_key + "note"]);
        } else {
            print("  OTA: под приложение (ACTIVE) осталось бы " + layout[ota_key + "active_length"]
                + ", куда не помещается даже пустая прошивка");
        }
        if !wants_ext_ota && plan_final.ext_fits && chip_bus.len() > 0 {
            print("  с DFU/STATE на внешней флеши OTA помещается: ACTIVE " + layout["ext_active_length"]
                + "; сгенерируйте с --define ext_flash=yes");
        }
    }
    // Флеш, стирающийся в ноль, сюда не доходит: такие настройки отсекает
    // вопрос `config` выше. Остаётся одно — chip-data-gen раздел не выделил.
    if wants_config && !plan_final.config {
        print("  настройки: под раздел во flash нужны две страницы стирания (по " + layout["page_size"]
            + " байт), а их не остаётся");
    }
}

// Где лежат настройки (`config_store`) — одним решением для всех трёх веток
// ниже (см. `config_store()` выше).
let store = config_store(MEMORY_LAYOUT[suffix], wants_config, wants_external, EEPROM_MIN);

// swap_buffer, memory.x и признак ota — вместе, одним источником: если
// пользователь уже задал swap_buffer вручную через `--define`, авточипу
// доверять нельзя (адреса в memory.x привязаны именно к вычисленному
// swap_buffer), оставляем всё как есть — ручное заполнение, как раньше.
// Тогда же остаётся и ota = "true": bootloader из проекта не исчезает,
// раскладку под него пользователь пишет сам.
// Страница `STATE` для `[env]` (crates-cross/.cargo/config.toml): пустая, пока
// её не посчитала раскладка ниже. При ручной раскладке (`swap_buffer`) её пишет
// человек, а в `[env]` пустая строка не выводится. Границы разделов и регионов
// в `[env]` не ездят: это символы `memory.x` (`app::layout`).
variable::set("state_erase_size", "");
// Переменные, которые ниже задаются только в части веток: Liquid не должен
// встречать неопределённую, даже если ветку с её чтением он не рисует.
variable::set("config_erase_size", "");
variable::set("ext_page_size", "");
variable::set("iface_periph", "");
// Есть ли регион `DMA_NC` (хвост RAM) под буферы DMA; "false" — региона нет
// (раскладка ручная, ядро не M7). Границы — символы `memory.x`.
variable::set("dma_nc", "false");
// То же для `SRAM4` целиком под буферы BDMA (H7).
variable::set("bdma_nc", "false");
// Границы регионов MPU (`cpu::dma_nc`): `cpu` линкерных символов не читает, и
// числа, которые генерация пишет в `memory.x`, он повторяет у себя. Пустые,
// пока регион не посчитан раскладкой.
variable::set("dma_nc_origin", "");
variable::set("dma_nc_length", "");
variable::set("bdma_nc_origin", "");
variable::set("bdma_nc_length", "");
variable::set("can_kind", "");
variable::set("usb_kind", "");
// Список транспортов и признаки видов; итог — после ответов, рядом с `interface`.
variable::set("links", "");
for kind in LINK_KINDS { variable::set("has_" + kind, "false"); }
variable::set("has_net", "false");
// Нужна ли `STATE` и `CONFIG` своя страница (`flash_page::ErasePage`): только
// когда сектор раздела мельче страницы цельного `Flash` — F2/F4/F7. Иначе раздел
// строится прямо над `Whole`, а равенство страниц держит `const`-assert в `cpu`.
variable::set("state_paged", "false");
variable::set("config_paged", "false");
// Строит ли bootloader хоть один раздел над `BlockingPartition` + `ErasePage`
// (`STATE` со своей страницей или `ACTIVE`/`DFU` со страницей обмена): только
// тогда ему нужны `FLASH_BYTES` и обёртки; иначе все три раздела — прямо
// над `Flash`.
variable::set("boot_partitioned", "false");
if variable::is_set("swap_buffer") {
    variable::set("ota", if wants_ota { "true" } else { "false" });
    variable::set("ota_store", if wants_ext_ota { "external" } else { "internal" });
    // Раскладку здесь пишет человек: DFU через регион банка 2 включает он сам.
    variable::set("dfu_bank", "false");
    if !wants_ota {
        file::delete("crates-cross/boot");
        // Релизу по тегу без OTA нечего выкладывать: `app.bin` делается
        // только там, где есть раздел DFU. Тело workflow и так под
        // Liquid-условием, но пустой файл в .github/workflows сбивал бы с
        // толку — GitHub показывал бы его в списке рабочих процессов.
        file::delete(".github/workflows/release.yml");
    }
    // Раздел настроек во флеше живёт по границам из memory.x, а его тут пишет
    // пользователь — посчитать за него, где начинается CONFIG, нельзя. Внешней
    // флеши и EEPROM раскладка не нужна, их слот работает и здесь.
    if wants_config && store != "flash" {
        variable::set("config", "true");
        variable::set("config_store", store);
    } else {
        variable::set("config", "false");
        variable::set("config_store", "none");
        if wants_config {
            print("Раздел настроек не выделен: memory.x вы заполняете сами (задан swap_buffer)");
            print("  добавьте регион CONFIG и символы __config_start/__config_end в memory.x вручную");
        }
    }
    // Общий объект `Flash` нужен OTA во внутреннем flash и настройкам во
    // флеше или EEPROM; внешней флеши он не нужен (см. ту же переменную ниже).
    variable::set("shared_flash", if (wants_ota && !wants_ext_ota) || (wants_config && store == "eeprom") { "true" } else { "false" });
    // Тест флеша в ручной раскладке знает только `DFU` при OTA во внутреннем
    // flash: границы `CONFIG` сюда не входят — их пишет пользователь, и
    // приложения с настройками во флеше в этом режиме нет.
    variable::set("flash_test", if wants_ota && !wants_ext_ota { "true" } else { "false" });
    // Страницу обмена знает только раскладка, а её тут пишет пользователь —
    // угадывать нельзя. Пустая строка означает «неизвестна»:
    // xtask по ней не отдаёт host-target тесту адреса разделов, и тест
    // обмена сам себя пропускает. Подставить сюда правдоподобное число было
    // бы хуже молчания: на чипе с другим сектором тест искал бы прежний
    // образ не по тому адресу и падал бы, обвиняя bootloader.
    variable::set("page_size", "");
    // `ACTIVE`/`DFU` без раскладки не оборачиваются в `ErasePage`: страница обмена
    // здесь — страница цельного `Flash` (как было до расширения страницы).
    variable::set("swap_paged", "false");
    // Страница раздела `BOOTLOADER_STATE` (`flash_page::ErasePage`; число
    // уезжает переменной среды в crates-cross/.cargo/config.toml, её читают `cpu::flash` и boot) — тоже знание раскладки. Её здесь нет, поэтому
    // пустая строка: `STATE_ERASE_SIZE` вписывает человек, без него проект не
    // соберётся — об этом печатается подсказка ниже.
    variable::set("state_erase_size", "");
    // Страницы сектора `STATE` здесь никто не знает — раздел остаётся под
    // `ErasePage` с числом, которое впишет человек.
    variable::set("state_paged", if wants_ota && !wants_ext_ota { "true" } else { "false" });
    variable::set("boot_partitioned", if wants_ota && !wants_ext_ota { "true" } else { "false" });
    if wants_ota && !wants_ext_ota {
        print("OTA с ручной раскладкой: впишите в [env] crates-cross/.cargo/config.toml числа, которые");
        print("  генерация считает сама: STATE_ERASE_SIZE (страница сектора STATE) — без него проект не соберётся");
    }
    if wants_config && store == "external" {
        print("Хранилище настроек с ручной раскладкой: впишите в memory.x __config_start и __config_end");
        print("  (смещения раздела от начала внешней флеши)");
    }
    // Страница обмена с внешними разделами — тоже знание раскладки. Сектор
    // внешней NOR (4 KiB) — нижняя граница: верна, если ACTIVE в memory.x
    // кратен max(странице чипа, 4 KiB); иначе `assert_partitions` паникует.
    variable::set("ext_page_size", "4_096");
    if wants_ota && wants_ext_ota {
        print("ext_flash=yes: страница обмена EXT_PAGE_SIZE в [env] crates-cross/.cargo/config.toml — 4 KiB;");
        print("  впишите max(сектор чипа, стирание драйвера) и сделайте ACTIVE кратным ей");
    }
    // Раздел приложения здесь задаёт человек, значит и помещается ли в него
    // граф — знает только он. Ответ проходит как есть; не влезет — скажет
    // линкер.
    variable::set("graph", if wants_graph { "true" } else { "false" });
} else {
    let m = MEMORY_LAYOUT[suffix];

    // Кэш данных ядра M7 включается только вместе с non-cacheable регионом под DMA
    // (`cpu::dma_nc`): без него буфер периферии читался бы из кэша устаревшим.
    // Регион есть у каждого M7 (F7, H7, H7R/S), кроме ядра CM4 двухъядерных H7;
    // откуда он взят — решает chip-data-gen. `SRAM4` под BDMA — только у H7.
    if variable::get("cpu") == "cortex-m7" {
        if m.contains("dma_nc_origin") {
            variable::set("dma_nc", "true");
            variable::set("dma_nc_origin", rust_number(m["dma_nc_origin"]));
            variable::set("dma_nc_length", rust_number(m["dma_nc_length"]));
        }
        if m.contains("bdma_nc_origin") {
            variable::set("bdma_nc", "true");
            variable::set("bdma_nc_origin", rust_number(m["bdma_nc_origin"]));
            variable::set("bdma_nc_length", rust_number(m["bdma_nc_length"]));
        }
    }

    // Второй банк flash за разрывом (H743 с 1 MiB и т.п.; у CM7 двухъядерного
    // H7 разрыв — первый сектор банка 2): с внутренней OTA DFU лежит в нём, и
    // прошивка пишет его через регион банка.
    let dfu_bank = m.contains("dfu_bank_origin");

    let pl = plan(m, erase_zero, WANTS_FINAL, LIMITS);
    let in_flash = pl.in_flash;
    let config = pl.config;
    let key = pl.key;
    let ext_key = pl.ext_key;
    let ota_key = pl.ota_key;
    let ext_fits = pl.ext_fits;
    let ota = pl.ota;
    let ext_ota = pl.ext_ota;
    let settings_key = pl.settings_key;
    let graph = pl.graph;

    // Сюда доходит только то, что поместилось: выбранные OTA, настройки и
    // граф здесь все получились (невместившиеся OTA и настройки ушли в ручную
    // раскладку выше вместе с причиной, граф снят ещё в меню).
    // Подсказка про внешнюю флеш: `ACTIVE` с ней заметно (в полтора раза и
    // больше) крупнее.
    if wants_ota && !wants_ext_ota && ext_fits
        && size_in_bytes(m[ext_key + "active_length"]) * 2 >= size_in_bytes(m[ota_key + "active_length"]) * 3
    {
        print("Подсказка: с DFU/STATE на внешней флеши ACTIVE был бы " + m[ext_key + "active_length"]
            + " вместо " + m[ota_key + "active_length"] + " (--define ext_flash=yes)");
    }
    if in_flash {
        print("Раздел настроек: " + m[settings_key + "length"] + " с адреса " + m[settings_key + "origin"]);
    } else if config && store == "eeprom" {
        print("Настройки — во внутренней EEPROM чипа: флеш под них не тратится");
    } else if config && store == "external" {
        print("Настройки — на внешней флеши W25Q: подставьте шину с выводами платы в crates-cross/cpu/src/external.rs");
        print("  (пока там заглушка cpu::external::Bus — проект собирается, настройки не сохраняются; docs/modules/cpu-external.md)");
    }
    variable::set("swap_buffer", m["swap_buffer"]);
    // `page_size` — страница обмена embassy-boot (`PAGE_SIZE`, `SWAP_PAGE_SIZE`
    // в `[env]`): ею bootloader переносит разделы (прежний образ уезжает в
    // `DFU[i + 1]`). С внутренней OTA это `swap_page_size` её набора цифр — она крупнее
    // физической страницы чипа там, где chip-data-gen расширил её ради
    // журнала `STATE` (`swap_paged`): прошивка тогда оборачивает ACTIVE и DFU в
    // `flash_page::ErasePage<_, SWAP_PAGE_SIZE>` (= page_size). Без OTA страницы обмена нет —
    // остаётся физическая, и `swap_paged` = "false".
    // С внешними разделами страница обмена зависит от стирания драйвера, а
    // DFU в адресном пространстве МК нет вовсе. Пусто — «размер неизвестен»;
    // `swap_paged` = "false" (у внешней OTA своя `ext_page_size`).
    let swap_page = m["page_size"];
    let swap_paged = false;
    if ota && !ext_ota {
        swap_page = m[ota_key + "swap_page_size"];
        swap_paged = m[ota_key + "swap_paged"] == "true";
    }
    variable::set("page_size", if ext_ota { "" } else { swap_page });
    variable::set("swap_paged", if swap_paged { "true" } else { "false" });
    // Сектор, в котором лежит `BOOTLOADER_STATE`: на F2/F4/F7 он мельче
    // страницы обмена, и раздел над цельным `Flash` не строился бы вовсе (см.
    // `compute_ota_at` в chip-data-gen, пятая проверка). Без OTA его нет, как и
    // файлов, которые его читают; с внешней — его страницу несёт драйвер.
    if ota && !ext_ota {
        variable::set("state_erase_size", m[ota_key + "bootloader_state_erase_size"]);
        let state_paged = plain_number(m[ota_key + "bootloader_state_erase_size"]) != plain_number(m["page_size"]);
        variable::set("state_paged", if state_paged { "true" } else { "false" });
        variable::set("boot_partitioned", if state_paged || (swap_paged && !dfu_bank) { "true" } else { "false" });
    }
    // Шаг внешних разделов и страница обмена, которую раскладка ждёт от
    // драйвера: его `ERASE_SIZE` обязан её делить (const-assert рядом с ним).
    if ext_ota {
        variable::set("ext_page_size", m[ota_key + "page_size"]);
    }
    variable::set("ota", if ota { "true" } else { "false" });
    variable::set("ota_store", if ext_ota { "external" } else { "internal" });
    // DFU в банке 2 за разрывом: прошивка пишет его через `Bank2Region`, а не через
    // цельный `Flash` (см. `dfu_bank_origin` в chip-data-gen).
    variable::set("dfu_bank", if ota && !ext_ota && dfu_bank { "true" } else { "false" });
    variable::set("config", if config { "true" } else { "false" });
    variable::set("config_store", if config { store } else { "none" });
    if in_flash {
        variable::set("config_erase_size", m[settings_key + "erase_size"]);
        variable::set("config_paged", if plain_number(m[settings_key + "erase_size"]) != plain_number(m["page_size"]) { "true" } else { "false" });
    }
    // Ручка на `Flash` чипа: её делят OTA во внутреннем flash и настройки
    // во флеше или EEPROM (EEPROM пишется через тот же контроллер). Внешней
    // флеши он не нужен — с `ext_flash=yes` приложение во внутренний flash не
    // пишет вовсе (`ACTIVE` пишет bootloader), — и без OTA создавать его
    // незачем: был бы неиспользуемый код.
    variable::set("shared_flash", if (ota && !ext_ota) || (config && store != "external") { "true" } else { "false" });
    // Тест флеша в target-тестах трогает раздел, которого нет в исполняемом
    // образе: `DFU` при OTA во внутреннем flash или `CONFIG` при настройках
    // во флеше. Внешняя флешь и EEPROM остаются без такого раздела.
    variable::set("flash_test", if (ota && !ext_ota) || (config && store == "flash") { "true" } else { "false" });
    variable::set("graph", if graph { "true" } else { "false" });

    // База flash одна на оба режима: `__bootloader_*` отсчитываются от неё, а не
    // от ORIGIN(FLASH) конкретного крейта — так их читает embassy-boot. Это
    // база цельного `Flash` embassy (`embassy_stm32::flash::FLASH_BASE`), у
    // всех STM32 — 0x08000000. Раскладка (`flash_origin`) начинается с неё у
    // всех, кроме ядра CM4 двухъядерных H7: то лежит в банке 2, откуда
    // стартует (chip-data-gen, `H7Core`), — и конец flash в `ASSERT`'ах ниже
    // (`flash_end`) тогда смещение от базы, а не длина.
    let flash_base = "0x08000000";
    let flash_end = if m["flash_origin"] == flash_base {
        m["flash_length"]
    } else {
        "(" + m["flash_origin"] + " - " + flash_base + " + " + m["flash_length"] + ")"
    };
    let config_region = [];
    if in_flash {
        config_region.push("    CONFIG            (rx)  : ORIGIN = " + m[settings_key + "origin"] + ", LENGTH = " + m[settings_key + "length"]);
    }

    // RAM одинаков в обоих крейтах и в обоих режимах. Следом — все остальные
    // регионы чипа (ITCM, DTCM, CCMRAM, BKPSRAM, EEPROM, OTP, окна внешних
    // шин...) готовыми строками из chip-data-gen: часть из них закомментирована,
    // причина указана прямо в строке.
    let ram = ["    RAM               (xrw) : ORIGIN = " + m["ram_origin"] + ", LENGTH = " + m["ram_length"]];
    if m.contains("panic_origin") {
        ram.push("    PANIC             (xrw) : ORIGIN = " + m["panic_origin"] + ", LENGTH = " + m["panic_length"]);
    }

    // Регион отдаётся только символами, без единой SECTIONS-директивы, и это
    // не стилистика. flip-link (линкер-обёртка, уводящая стек от
    // переполнения в статические данные) считает занятую часть RAM по адресам
    // секций: собственная секция с VMA в конце региона убеждает его, что
    // свободного места нет, и он оставляет _stack_start в самом начале RAM.
    // Прошивка после этого не доживает до первой строки лога — первый же push
    // уходит за нижнюю границу RAM, HardFault, LOCKUP. Проверено на
    // STM32F3Discovery: с секцией _stack_start = 0x20000000, без неё — 0x20009768.
    // Абсолютные символы ниже flip-link не смущают.
    let panic_section = [];
    if m.contains("panic_origin") {
        panic_section = [
            "",
            "/* Сюда пишет panic-persist (паникёр release-профиля) — по голым */",
            "/* адресам, без секции: секция здесь ломает flip-link, см. docs/diagnostics.md. */",
            "_panic_dump_start = ORIGIN(PANIC);",
            "_panic_dump_end   = ORIGIN(PANIC) + LENGTH(PANIC);",
        ];
    }
    // Секции под буферы DMA (`cpu::dma_nc`): статика с `#[link_section = ".dma_nc"]`
    // (`.bdma_nc` — для BDMA) ложится в non-cacheable регион и размечается в MPU.
    // Только в memory.x приложения — у bootloader'а кэшей нет. `INSERT AFTER
    // .gnu.sgstubs`, а не `.uninit`: вставка сразу за `.uninit` ломает проверку
    // стека в cortex-m-rt под flip-link (проверено сборкой).
    let dma_sections = [];
    if variable::get("dma_nc") == "true" {
        dma_sections = [
            "",
            "/* Буферы DMA при включённом кэше данных ядра: cpu::dma_nc, docs/clocks.md. */",
            "SECTIONS",
            "{",
            "    .dma_nc (NOLOAD) : ALIGN(4)",
            "    {",
            "        *(.dma_nc .dma_nc.*);",
            "    } > DMA_NC",
        ];
        if variable::get("bdma_nc") == "true" {
            dma_sections += [
                "",
                "    .bdma_nc (NOLOAD) : ALIGN(4)",
                "    {",
                "        *(.bdma_nc .bdma_nc.*);",
                "    } > SRAM4",
            ];
        }
        dma_sections += ["} INSERT AFTER .gnu.sgstubs;"];
    }
    if m.contains("extra_regions") {
        ram += m["extra_regions"];
    }
    if variable::get("dma_nc") == "true" {
        ram.push("    /* DMA_NC - cpu::dma_nc держит его non-cacheable в MPU, из него берутся буферы DMA. */");
    }

    // Символы раскладки, которые читает `app::layout` (значение символа — его
    // адрес), и `ASSERT`'ы над ними: нарушение роняет линковку, а не плату.
    // Величину, которой линкер не знает (страницу раздела `CONFIG`), генерация
    // знает сама и вписывает литералом — тем же, что `CONFIG_ERASE_SIZE` в
    // `app`. В memory.x bootloader'а попадают только символы внешней
    // флеши: прочие куски платы (`CONFIG`, `DMA_NC`) он не собирает.
    let layout_symbols = [];
    if in_flash {
        let erase = plain_number(m[settings_key + "erase_size"]).to_string();
        layout_symbols += [
            "",
            "/* Раздел настроек (app::layout): смещения от базы flash — так их ждёт */",
            "/* embassy_stm32::flash::Flash. Границы кратны странице раздела (CONFIG_ERASE_SIZE */",
            "/* в app), иначе Partition::new паникует на старте. */",
            "__config_start = ORIGIN(CONFIG) - " + flash_base + ";",
            "__config_end   = ORIGIN(CONFIG) + LENGTH(CONFIG) - " + flash_base + ";",
            "ASSERT(__config_start % " + erase + " == 0 && __config_end % " + erase + " == 0,",
            "    \"CONFIG не на границах своей страницы (" + erase + " байт): Partition::new паникует\");",
        ];
    }
    // Внешняя флеш: раздел настроек (смещения от её начала — за `DFU` или с
    // начала, если OTA на ней нет) и конец последнего раздела — `MAX` по концам,
    // с ним `app` и `boot` сверяют объём микросхемы.
    let ext_layout = [];
    if config && store == "external" {
        let offset = if ext_ota { m[ota_key + "config_offset"] } else { "0x00000000" };
        let length = if ext_ota { m[ota_key + "config_length"] } else { EXT_CONFIG_LENGTH.to_string() };
        ext_layout += [
            "",
            "/* Раздел настроек на внешней флеши (app::layout): смещения от её начала. */",
            "__config_start = " + offset + ";",
            "__config_end   = " + offset + " + " + length + ";",
        ];
    }
    if ext_ota || (config && store == "external") {
        let ends = if !ext_ota {
            "__config_end"
        } else if config && store == "external" {
            "MAX(MAX(__bootloader_state_end, __bootloader_dfu_end), __config_end)"
        } else {
            "MAX(__bootloader_state_end, __bootloader_dfu_end)"
        };
        ext_layout += [
            "",
            "/* Конец последнего раздела на внешней флеши: микросхема меньше не годится. */",
            "__ext_flash_end = " + ends + ";",
        ];
    }
    // Регионы под буферы DMA (`cpu::dma_nc` размечает их в MPU Armv7-M).
    let dma_symbols = [];
    if variable::get("dma_nc") == "true" {
        let regions = [["DMA_NC", "__dma_nc"]];
        if variable::get("bdma_nc") == "true" {
            regions.push(["SRAM4", "__bdma_nc"]);
        }
        dma_symbols += [
            "",
            "/* Регионы под буферы DMA (app::layout, cpu::dma_nc — MPU): размер — степень */",
            "/* двойки не меньше 32 байт, адрес кратен размеру. */",
        ];
        for r in regions {
            let name = r[0];
            dma_symbols += [
                r[1] + "_start = ORIGIN(" + name + ");",
                r[1] + "_end   = ORIGIN(" + name + ") + LENGTH(" + name + ");",
                "ASSERT(LENGTH(" + name + ") >= 32 && (LENGTH(" + name + ") & (LENGTH(" + name + ") - 1)) == 0",
                "    && ORIGIN(" + name + ") % LENGTH(" + name + ") == 0,",
                "    \"" + name + " не годится для MPU: размер — степень двойки от 32 байт, адрес кратен размеру\");",
            ];
        }
    }
    let app_symbols = layout_symbols + ext_layout + dma_symbols;

    if ext_ota {
        // Внутри — только ACTIVE; `STATE`, `DFU` и настройки, если они есть, —
        // на внешней флеши. Их символы — смещения от начала
        // ВНЕШНЕЙ флеши: embassy-boot читает их как смещения в том `NorFlash`,
        // над которым строит раздел, а там стоит драйвер микросхемы. Регионов
        // в `MEMORY` у них нет: в адресном пространстве МК внешней флеши нет.
        let base = flash_base;
        let ext_symbols = [
            "",
            "/* STATE и DFU — на внешней флеши (драйвер в cpu и boot). Смещения от её */",
            "/* начала; шаг " + m[ota_key + "align"] + " байт, страница обмена — " + m[ota_key + "page_size"] + ": */",
            "/* стирание драйвера обязано её делить. */",
            "__bootloader_state_start = " + m[ota_key + "state_offset"] + ";",
            "__bootloader_state_end   = " + m[ota_key + "state_offset"] + " + " + m[ota_key + "state_length"] + ";",
            "__bootloader_dfu_start   = " + m[ota_key + "dfu_offset"] + ";",
            "__bootloader_dfu_end     = " + m[ota_key + "dfu_offset"] + " + " + m[ota_key + "dfu_length"] + ";",
        ];
        // Границы разделов — `ASSERT`'ом, чтобы правка раскладки руками падала
        // линковкой, а не `Partition::new` на плате. `ACTIVE` стоит над цельным
        // `Flash` (смещение кратно странице чипа), а длина — целым числом страниц
        // обмена; внешние разделы кратны той же странице (стирание драйвера её
        // делит). Объёма микросхемы генерация не знает — его сверяет на старте
        // `__ext_flash_end`, здесь проверять не с чем.
        let chip_page = m["page_size"];
        let ext_page = plain_number(m[ota_key + "page_size"]).to_string();
        ext_symbols += [
            "",
            "/* Границы разделов OTA: Partition::new паникует на смещении или размере не по странице. */",
            "ASSERT(__bootloader_active_start % " + chip_page + " == 0",
            "    && (__bootloader_active_end - __bootloader_active_start) % " + ext_page + " == 0",
            "    && __bootloader_active_end <= " + flash_end + ",",
            "    \"ACTIVE: начало не на странице чипа (" + chip_page + "), размер не кратен странице обмена (" + ext_page + ") или конец за flash (" + flash_end + ")\");",
            "ASSERT(__bootloader_state_start % " + ext_page + " == 0 && __bootloader_state_end % " + ext_page + " == 0,",
            "    \"STATE на внешней флеши не на границах страницы обмена (" + ext_page + " байт)\");",
            "ASSERT(__bootloader_dfu_start % " + ext_page + " == 0 && __bootloader_dfu_end % " + ext_page + " == 0,",
            "    \"DFU на внешней флеши не на границах страницы обмена (" + ext_page + " байт)\");",
        ];
        let app = [
            "/* Сгенерировано chip-select.rhai: приложение линкуется в ACTIVE, */",
            "/* с базы flash стартует bootloader (crates-cross/boot). */",
            "",
            "MEMORY {",
            "    FLASH             (rx)  : ORIGIN = " + m[ota_key + "active_origin"] + ", LENGTH = " + m[ota_key + "active_length"],
        ];
        app += config_region;
        app += ram;
        app.push("}");
        app.push("");
        app.push("/* ACTIVE — это и есть FLASH данного крейта. */");
        app.push("__bootloader_active_start = ORIGIN(FLASH) - " + base + ";");
        app.push("__bootloader_active_end   = ORIGIN(FLASH) + LENGTH(FLASH) - " + base + ";");
        app += ext_symbols;
        app += app_symbols;
        app += panic_section;
        app += dma_sections;
        file::write("crates-cross/app/memory.x", app);
        file::write("crates-cross/target-tests/memory.x", app);

        let boot = [
            "/* Сгенерировано chip-select.rhai: зона bootloader, до ACTIVE. */",
            "",
            "MEMORY {",
            "    FLASH             (rx)  : ORIGIN = " + m["flash_origin"] + ", LENGTH = " + m[ota_key + "bootloader_length"],
            "    ACTIVE            (rx)  : ORIGIN = " + m[ota_key + "active_origin"] + ", LENGTH = " + m[ota_key + "active_length"],
        ];
        boot += ram;
        boot.push("}");
        boot.push("");
        boot.push("__bootloader_active_start = ORIGIN(ACTIVE) - " + base + ";");
        boot.push("__bootloader_active_end   = ORIGIN(ACTIVE) + LENGTH(ACTIVE) - " + base + ";");
        boot += ext_symbols;
        boot += ext_layout;
        // Символов `_panic_dump_*` у bootloader'а нет: его паникёр ничего не
        // пишет (`crates-cross/boot/src/main.rs`). Регион `PANIC` в `ram` остаётся —
        // вырезанный из RAM bootloader'а, он не даёт его стеку затереть дамп
        // приложения до того, как его прочтёт следующий старт `app`.
        file::write("crates-cross/boot/memory.x", boot);
    } else if ota {
        // Смещения __bootloader_* отсчитываются от БАЗЫ FLASH, а не от
        // ORIGIN(FLASH) конкретного крейта: их читает embassy-boot, работающий
        // с флешем целиком. У app ORIGIN(FLASH) — это ACTIVE, у boot — база,
        // поэтому в обоих файлах стоит литерал базы.
        let base = flash_base;
        // DFU в банке 2 за разрывом пишется через регион банка (`Bank2Region`), у которого
        // нулевое смещение — начало банка, а не база flash: цельный `Flash` туда не
        // дотягивается (его `FLASH_SIZE` — сумма банков, меньше смещения банка 2).
        let dfu_base = if dfu_bank { m["dfu_bank_origin"] } else { base };
        // Границы разделов — `ASSERT`'ом, чтобы правка раскладки руками падала
        // линковкой, а не `Partition::new` на плате (кратность при генерации
        // проверяет `assert_embassy_boot_invariants` в chip-data-gen, но правку
        // после неё — никто). Страницы — те же числа, что у прошивки:
        // `ACTIVE`/`DFU` стоят над страницей обмена (`SWAP_PAGE_SIZE` или
        // страница цельного `Flash`, она же `PAGE_SIZE` embassy-boot),
        // `BOOTLOADER_STATE` — над страницей своего сектора (`STATE_ERASE_SIZE`;
        // на F2/F4/F7 мельче страницы обмена). Конец `DFU` во втором банке не
        // сверяется: смещения там от начала банка, а его размера раскладка не
        // несёт.
        let swap = m[ota_key + "swap_page_size"];
        let state_erase = plain_number(m[ota_key + "bootloader_state_erase_size"]).to_string();
        let in_flash_ends = "__bootloader_active_end <= " + flash_end + " && __bootloader_state_end <= " + flash_end;
        if !dfu_bank {
            in_flash_ends += " && __bootloader_dfu_end <= " + flash_end;
        }
        let ota_asserts = [
            "",
            "/* Границы разделов OTA: Partition::new паникует на смещении или размере не по странице. */",
            "ASSERT(__bootloader_active_start % " + swap + " == 0 && __bootloader_active_end % " + swap + " == 0,",
            "    \"ACTIVE не на границах страницы обмена (" + swap + " байт)\");",
            "ASSERT(__bootloader_dfu_start % " + swap + " == 0 && __bootloader_dfu_end % " + swap + " == 0,",
            "    \"DFU не на границах страницы обмена (" + swap + " байт)\");",
            "ASSERT(__bootloader_state_start % " + state_erase + " == 0 && __bootloader_state_end % " + state_erase + " == 0,",
            "    \"BOOTLOADER_STATE не на границах своего сектора (" + state_erase + " байт)\");",
            "ASSERT(" + in_flash_ends + ",",
            "    \"раздел OTA выходит за flash (" + flash_end + ")\");",
        ];

        // app линкуется В ACTIVE. Раньше оба крейта получали одинаковый
        // memory.x с FLASH от базы — и прошивка (сначала boot, потом app)
        // затирала bootloader образом приложения.
        let app = [
            "/* Сгенерировано chip-select.rhai: приложение линкуется в ACTIVE, */",
            "/* с базы flash стартует bootloader (crates-cross/boot). */",
            "",
            "MEMORY {",
            "    FLASH             (rx)  : ORIGIN = " + m[ota_key + "active_origin"] + ", LENGTH = " + m[ota_key + "active_length"],
            "    BOOTLOADER_STATE  (rx)  : ORIGIN = " + m[ota_key + "bootloader_state_origin"] + ", LENGTH = " + m[ota_key + "bootloader_state_length"],
            "    DFU               (rx)  : ORIGIN = " + m[ota_key + "dfu_origin"] + ", LENGTH = " + m[ota_key + "dfu_length"],
        ];
        app += config_region;
        app += ram;
        app.push("}");
        app.push("");
        app.push("__bootloader_state_start = ORIGIN(BOOTLOADER_STATE) - " + base + ";");
        app.push("__bootloader_state_end   = ORIGIN(BOOTLOADER_STATE) + LENGTH(BOOTLOADER_STATE) - " + base + ";");
        app.push("");
        app.push("/* ACTIVE — это и есть FLASH данного крейта. */");
        app.push("__bootloader_active_start = ORIGIN(FLASH) - " + base + ";");
        app.push("__bootloader_active_end   = ORIGIN(FLASH) + LENGTH(FLASH) - " + base + ";");
        app.push("");
        app.push("__bootloader_dfu_start = ORIGIN(DFU) - " + dfu_base + ";");
        app.push("__bootloader_dfu_end   = ORIGIN(DFU) + LENGTH(DFU) - " + dfu_base + ";");
        app += ota_asserts;
        app += app_symbols;
        app += panic_section;
        app += dma_sections;
        file::write("crates-cross/app/memory.x", app);
        // Тесты на устройстве (crates-cross/target-tests) линкуются туда же, куда
        // приложение: probe-rs заливает тестовый образ на место app, и после
        // сброса в него прыгает тот же bootloader. Своей раскладки у них нет —
        // с базы flash тестовый образ затирал бы bootloader.
        file::write("crates-cross/target-tests/memory.x", app);

        // FLASH у boot — только его собственная зона, а не весь чип: тогда
        // разросшийся bootloader ловит линкер, а не молчаливое наложение на
        // ACTIVE.
        // Раздел настроек bootloader'у не нужен и в его memory.x не попадает:
        // он в него не пишет, а FLASH у него — только собственная зона.
        let boot = [
            "/* Сгенерировано chip-select.rhai: зона bootloader, до BOOTLOADER_STATE. */",
            "",
            "MEMORY {",
            "    FLASH             (rx)  : ORIGIN = " + m["flash_origin"] + ", LENGTH = " + m[ota_key + "bootloader_length"],
            "    BOOTLOADER_STATE  (rx)  : ORIGIN = " + m[ota_key + "bootloader_state_origin"] + ", LENGTH = " + m[ota_key + "bootloader_state_length"],
            "    ACTIVE            (rx)  : ORIGIN = " + m[ota_key + "active_origin"] + ", LENGTH = " + m[ota_key + "active_length"],
            "    DFU               (rx)  : ORIGIN = " + m[ota_key + "dfu_origin"] + ", LENGTH = " + m[ota_key + "dfu_length"],
        ];
        boot += ram;
        boot.push("}");
        boot.push("");
        boot.push("__bootloader_state_start = ORIGIN(BOOTLOADER_STATE) - " + base + ";");
        boot.push("__bootloader_state_end   = ORIGIN(BOOTLOADER_STATE) + LENGTH(BOOTLOADER_STATE) - " + base + ";");
        boot.push("");
        boot.push("__bootloader_active_start = ORIGIN(ACTIVE) - " + base + ";");
        boot.push("__bootloader_active_end   = ORIGIN(ACTIVE) + LENGTH(ACTIVE) - " + base + ";");
        boot.push("");
        boot.push("__bootloader_dfu_start = ORIGIN(DFU) - " + dfu_base + ";");
        boot.push("__bootloader_dfu_end   = ORIGIN(DFU) + LENGTH(DFU) - " + dfu_base + ";");
        boot += ota_asserts;
        // Символов `_panic_dump_*` у bootloader'а нет: его паникёр ничего не
        // пишет (`crates-cross/boot/src/main.rs`). Регион `PANIC` в `ram` остаётся —
        // вырезанный из RAM bootloader'а, он не даёт его стеку затереть дамп
        // приложения до того, как его прочтёт следующий старт `app`.
        file::write("crates-cross/boot/memory.x", boot);
    } else {
        // OTA нет: от неё отказались при генерации (сообщение уже напечатано
        // выше). Невместившаяся OTA сюда не доходит — она уходит в ручную
        // раскладку вместе с причиной. Проект собирается одним образом на
        // весь flash, crates-cross/boot в него не попадает вовсе.
        // Каталог убирается здесь, а не через [conditional] в
        // cargo-generate.toml: условия там вычисляются по значениям
        // [placeholders], а переменных, выставленных хуком, не видят
        // (проверено эмпирически — с `[conditional.'ota != "true"']` каталог
        // оставался на месте, а то же условие по `ci` работало). Удаление
        // идёт по временной копии шаблона, до рендера — как и file::write.
        file::delete("crates-cross/boot");
        // Вместе с bootloader'ом уходит и работа с разделом DFU: без OTA
        // раздела нет, а символы `__bootloader_dfu_*`, на которые опирается
        // embassy-boot, некому определить.
        // И релиз по тегу: выкладывать нечего, `app.bin` собирается только
        // там, где есть куда его доставлять (см. ту же причину выше).
        file::delete(".github/workflows/release.yml");

        // FLASH берётся по тому же ключу: с разделом настроек приложению
        // достаётся не весь чип, а flash минус две последние страницы.
        let single = [
            "/* Сгенерировано chip-select.rhai: один образ на весь flash. */",
            "",
            "MEMORY {",
            "    FLASH             (rx)  : ORIGIN = " + m["flash_origin"] + ", LENGTH = " + m[key + "flash_length"],
        ];
        single += config_region;
        single += ram;
        single.push("}");
        single += app_symbols;
        single += panic_section;
        single += dma_sections;
        // Boot удалён строкой выше, писать в него нечего; target-tests получают
        // ту же раскладку, что и app (см. ветку с OTA выше).
        file::write("crates-cross/app/memory.x", single);
        file::write("crates-cross/target-tests/memory.x", single);
    }
}

// ==== 9. Производные флаги Liquid и удаление файлов =========================

// Модуля графа в проекте без графа нет вовсе: всё его содержимое закрыто
// `{% if graph == "true" %}`, и остался бы файл с одной строкой
// `#![doc = include_str!(..)]` — модуль без кода, только ради документации.
// Граф возвращают перегенерацией проекта (см. сообщение выше, где он
// отключается по размеру раздела). Условие в `crates-cross/app/src/lib.rs` (`mod graph;`)
// закрыто тем же `{% if %}`, поэтому удаление файла ничего не ломает.
if variable::get("graph") != "true" {
    file::delete("crates-cross/app/src/graph.rs");
    // Сторож запускает блок `watchdog:` графа; без графа его некому взводить, а
    // `Board` поля сторожа не имеет.
    file::delete("crates-cross/cpu/src/wdg.rs");
    file::delete("docs/modules/cpu-wdg.md");
    // Узел `HEARTBEAT` спавнит только граф, и сторожа без графа нет.
    file::delete("crates-host/domain/src/heartbeat.rs");
    file::delete("docs/watchdog.md");
    // Документация `graph.rs`; общее для крейта `app` — в `docs/modules/app.md`.
    file::delete("docs/modules/app-graph.md");
} else {
    // С графом узлы спавнит он (`fragments:`), модули задач без графа не нужны.
    file::delete("crates-cross/app/src/tasks.rs");
    file::delete("crates-cross/app/src/tasks");
}

// Протокол и транспорт выбраны и проверены выше (вопросы после выбора чипа), а
// здесь остаётся подставить блок основного транспорта для групп `wiring.rs`. Граф
// протоколу не нужен: без него узел спавнит `tasks::spawn_all` в `app` (как узел OTA).
if iface != "none" {
    variable::set("iface_periph", primary.block);
    if iface == "can" {
        variable::set("can_kind", primary.tag);
    }
    if iface == "usb" {
        variable::set("usb_kind", primary.tag);
    }
}
// `flash_page::ErasePage` и всё, что о нём сказано, нужны проекту только когда
// хоть один раздел его использует: `STATE`/`CONFIG` с секторами мельче страницы
// чипа или `ACTIVE`/`DFU` со страницей обмена. Иначе типа в проекте нет вовсе.
variable::set("erase_page", if variable::get("state_paged") == "true" || variable::get("config_paged") == "true" || variable::get("swap_paged") == "true" { "true" } else { "false" });
// Драйвер внешней флеши (`cpu::external`, шина — заглушка `cpu::external::StubBus`) нужен, пока
// на внешней флеши лежит хоть что-то: разделы OTA или настройки.
variable::set("external_flash", if (variable::get("ota") == "true" && variable::get("ota_store") == "external") || variable::get("config_store") == "external" { "true" } else { "false" });
if wants_ext && variable::get("external_flash") != "true" {
    print("Внешняя флеш: хранить на ней нечего (ни OTA, ни настроек) — драйвер W25Q в проект не входит");
}
// Источник hw-drivers (драйвер `w25q`) — тот же `library_source`, что у
// rust-lib; переменная задаётся только с внешней флешью: без неё ссылаются
// на неё только блоки под `external_flash`.
if variable::get("external_flash") == "true" {
    variable::set("hw_drivers", repo_url(
        "hw_drivers",
        "hw-drivers (w25q)",
        library_url(library_source, "hw-drivers")
    ));
}
// Шина внешней флеши — `flash_bus`: QSPI, где он выведен, иначе SPI; что шина
// у чипа есть, проверено при ответе `ext_flash`.
let bus = if variable::get("external_flash") == "true" { flash_bus(instances) } else { ["", ""] };
variable::set("ext_flash_bus", bus[0]);
variable::set("ext_flash_block", bus[1]);
// Крейт `flash-page` (crates-host): `ErasePage` — при своей странице у раздела,
// `erase_size` — при OTA на внешней флеши (проверка раскладки в `cpu::external`).
variable::set("flash_page", if variable::get("erase_page") == "true" || (variable::get("ota") == "true" && variable::get("ota_store") == "external") { "true" } else { "false" });
variable::set("protocol", if protocol != "none" { protocol } else if has_cli { "cli" } else { "none" });
variable::set("interface", iface);
// Все транспорты — по ним идут файлы шаблона: список и признаки видов.
variable::set("links", links_text(links));
let has = #{ uart: false, can: false, tcp: false, udp: false, usb: false };
for link in links { has[link.kind] = true; }
for kind in has.keys() {
    variable::set("has_" + kind, if has[kind] { "true" } else { "false" });
}
variable::set("has_net", if has.tcp || has.udp { "true" } else { "false" });
variable::set("has_cli", if has_cli { "true" } else { "false" });
// Итог по кэшам: тег `scb_d` — кэш данных ядра M7 — только там, где есть регион
// `DMA_NC`. Файлы модулей, которых в проекте нет, уходят тут же.
if variable::get("dma_nc") == "true" {
    cache += " scb_d";
} else {
    file::delete("crates-cross/cpu/src/dma_nc.rs");
}
variable::set("cache", cache);
if cache == "" {
    file::delete("crates-cross/cpu/src/cache.rs");
}

// Протоколы и их транспорты — по всем транспортам, а не по основному: «Modbus по
// UART и по TCP» требует и RTU, и MBAP. Поток байтов (UART, USB CDC, TCP), а не
// датаграмма: ему нужны `embedded-io-async`, `crc` и, под protobuf, COBS. UDP
// границу кадра получает от самой датаграммы, CAN — это вообще не поток.
let on = #{ modbus: false, protobuf: false, canopen: false };
let modbus_rtu = false;
let modbus_tcp = false;
let modbus_udp = false;
let cobs_used = false;
let sockets = 0;
for link in links {
    if link.protocol == "none" || link.protocol == "cli" { continue; }
    on[link.protocol] = true;
    if link.protocol == "modbus" {
        if link.kind == "uart" || link.kind == "usb" { modbus_rtu = true; }
        if link.kind == "tcp" { modbus_tcp = true; }
        if link.kind == "udp" { modbus_udp = true; }
    }
    if link.protocol == "protobuf" && (link.kind == "uart" || link.kind == "usb" || link.kind == "tcp") {
        cobs_used = true;
    }
    if link.kind == "tcp" || link.kind == "udp" { sockets += 1; }
}
for name in on.keys() {
    variable::set("has_" + name, if on[name] { "true" } else { "false" });
}
let modbus_mbap = modbus_tcp || modbus_udp;
variable::set("modbus_rtu", if modbus_rtu { "true" } else { "false" });
variable::set("modbus_tcp", if modbus_tcp { "true" } else { "false" });
variable::set("modbus_udp", if modbus_udp { "true" } else { "false" });
variable::set("modbus_mbap", if modbus_mbap { "true" } else { "false" });
// Modbus поверх потока (RTU или TCP): чтение `embedded-io-async` и фейк потока
// в тестах адаптера; UDP-датаграммам они не нужны.
variable::set("modbus_stream", if modbus_rtu || modbus_tcp { "true" } else { "false" });
variable::set("cobs_used", if cobs_used { "true" } else { "false" });
// protobuf по последовательному порту (UART, USB CDC): клиенту `host-target-tests`
// нужен `serialport` (MPL-2.0, исключение в `deny.toml`) — только тогда.
let protobuf_serial = links.some(|link| link.protocol == "protobuf" && (link.kind == "uart" || link.kind == "usb"));
variable::set("protobuf_serial", if protobuf_serial { "true" } else { "false" });
// Сокеты протоколов на стеке `embassy-net` (порт, буферы — `SOCKET_BUFFER` в
// `app/src/graph.rs`): по одному на сетевой транспорт с протоколом. Транспорт
// без протокола сокета не открывает.
variable::set("protocol_sockets", sockets.to_string());
// Слоты сокетов в стеке: по одному на каждый сетевой транспорт, с протоколом и
// без — на `tcp` без протокола сокет открывает приложение, и без слота под него
// `embassy-net` паникует.
let net_sockets = 0;
for link in links {
    if link.kind == "tcp" || link.kind == "udp" { net_sockets += 1; }
}
variable::set("net_sockets", net_sockets.to_string());
// Соединений REST разом — копий пула узлов `HTTP` (`HTTP_CONNECTIONS` в `[env]`,
// литерал пула в `app/src/graph.rs`): решение приложения, а не узла.
let http_connections = if services.contains("rest") { 2 } else { 0 };
variable::set("http_connections", http_connections.to_string());

// Кадровый канал (`ports::FrameLink`, `LinkError`) нужен протоколам — Modbus
// slave (узел `domain::modbus`) и protobuf (узел `domain::protobuf`, канал
// `FrameDuplex` поверх `FrameLink`), — шине CAN (ошибка `CanBus`) и
// UDP-каналу (`adapters_logic::net::UdpLink` реализует `FrameLink`) — с протоколом и без него.
variable::set("link_port", if on.protobuf || on.modbus || has.can || has.udp { "true" } else { "false" });
// Хранилище настроек (`domain::settings`) нужно, пока есть что в него класть:
// раздел, EEPROM или внешняя флеш (`config`) — либо узлу CANopen, который без
// раздела получает `None` (`Option<Settings<NoFlash>>`). Иначе модуля нет.
variable::set("settings_port", if variable::get("config") == "true" || on.canopen { "true" } else { "false" });
variable::set("stream_io", if has.uart || has.usb || has.tcp { "true" } else { "false" });
// Заглушки периферии живут в модулях своих транспортов (`cpu::com`,
// `cpu::can`, `cpu::usb`, `cpu::eth`, `cpu::external`), интерфейсы над ними — в bsp.
// CRC кадра: RTU (Modbus по UART и USB) и COBS (protobuf по потоку).
variable::set("crc_used", if modbus_rtu || cobs_used { "true" } else { "false" });
// Property-тесты кадрирования есть у Modbus (RTU, TCP, UDP) и у COBS.
variable::set("framing_tests", if on.modbus || cobs_used { "true" } else { "false" });
// Асинхронные трейты в `ports` (каналы, шина CAN, транспорт master'а, карта
// регистров): без них `#![expect(async_fn_in_trait)]` не срабатывает, и сборка
// падает. У OTA в `ports` асинхронных трейтов нет (`Reboot` синхронный).
variable::set("ports_async", if on.modbus || on.protobuf || on.canopen || has.can || has.udp { "true" } else { "false" });
// Канал протокола над рычагом платы (кадрирование, буферы, сокет —
// `adapters-logic`): его строит `app` прямо в привязке графа или в задаче
// протокола. Без Modbus и protobuf транспорту нечего оборачивать (CANopen берёт
// шину CAN как есть).
variable::set("protocol_link", if on.modbus || on.protobuf { "true" } else { "false" });
// Виды транспортов с каналом протокола через запятую — для документации
// (`docs/modules/bsp-*.md`).
let link_kinds = [];
for link in links {
    if (link.protocol == "modbus" || link.protocol == "protobuf") && !link_kinds.contains(link.kind) {
        link_kinds.push(link.kind);
    }
}
let link_kinds_text = "";
for kind in link_kinds {
    link_kinds_text += if link_kinds_text == "" { kind } else { "," + kind };
}
variable::set("link_kinds", link_kinds_text);
// Группы `wiring.rs` нужны, пока есть что в них класть: сторож графа, блоки
// транспортов или шина внешней флеши. Иначе в файле остаётся пустая группа.
// Флеш группы не требует: контроллер забирает сам `cpu::init`.
variable::set("has_resources", if links.len() > 0 || variable::get("graph") == "true" || variable::get("external_flash") == "true" { "true" } else { "false" });
// Master Modbus: ответ на вопрос выше (только при protocol=modbus).
let master = on.modbus && wants_master;
variable::set("modbus_master", if master { "true" } else { "false" });
// Файл master'а — только там, где он выбран; `pub mod master;`, порт и
// клиентские impl'ы вырезает Liquid в комментариях. Без modbus каталог
// `domain/src/modbus` удаляется ниже целиком, здесь его не трогаем.
if on.modbus && !master {
    file::delete("crates-host/domain/src/modbus/master.rs");
}
// Модуль заглушки UART в cpu — только с транспортом uart: без него
// `cpu::com` не объявлен, и файл остался бы мусором с Liquid внутри.
if !has.uart {
    file::delete("crates-cross/cpu/src/com.rs");
    file::delete("docs/modules/cpu-com.md");
}
// То же для CAN: модуль шины и его документация — только с транспортом can.
if !has.can {
    file::delete("crates-cross/cpu/src/can.rs");
    file::delete("docs/modules/cpu-can.md");
}
// Стек протокола целиком — порт, адаптер, узел и крейт (`proto` — схема
// protobuf с генерацией в `build.rs`, `canopen` — словарь объектов) — только в
// проекте, где он выбран: «modbus поверх uart» не тянет ни protobuf, ни CAN,
// а проект без протокола — ничего из них. Ссылки на удалённое (`mod`,
// `pub use`, зависимости, фичи) вырезает Liquid в комментариях.
if !on.modbus {
    file::delete("crates-host/ports/src/modbus.rs");
    file::delete("crates-host/ports/src/modbus");
    file::delete("crates-host/adapters-logic/src/modbus.rs");
    file::delete("crates-host/adapters-logic/src/modbus");
    file::delete("crates-host/domain/src/modbus.rs");
    file::delete("crates-host/domain/src/modbus");
    file::delete("crates-cross/app/src/registers.rs");
}
// Файлы протокола Modbus — только под выбранные транспорты: `rtu.rs` нужен
// RTU, `mbap.rs` — TCP и UDP; `client.rs` собирает каналы при любом из них.
// Сокеты сети — под выбранные интерфейсы. Остальные файлы адаптеров были бы
// кодом, до которого не дотянуться; `mod`, `pub use` и тесты вырезает Liquid
// в комментариях.
if on.modbus {
    if !modbus_rtu {
        file::delete("crates-host/adapters-logic/src/modbus/rtu.rs");
    }
    if !modbus_mbap {
        file::delete("crates-host/adapters-logic/src/modbus/mbap.rs");
    }
}
// Сервер транспортов TCP и UDP-канал — подмодули внутри `net.rs`
// (`adapters-logic`): невыбранный генерация вырезает Liquid-веткой, файлов
// под них нет. Клиент MQTT живёт с узлом (`domain/src/mqtt/connection.rs`)
// и уходит вместе с ним. Кодек кадрирования (COBS + CRC) — в `ports::cobs`,
// транспорт его под ним не трогает.
if !cobs_used {
    file::delete("crates-host/adapters-logic/src/cobs.rs");
    file::delete("crates-host/ports/src/cobs.rs");
}
// Реализации портов, которых несколько (`adapters-logic`): каналы протоколов
// и транспорты над сокетами. Нет ни одной — нет и крейта; член workspace и
// зависимость на него вырезает Liquid.
let adapters_logic = on.modbus || cobs_used || has.tcp || has.udp;
variable::set("adapters_logic", if adapters_logic { "true" } else { "false" });
if !adapters_logic {
    file::delete("crates-host/adapters-logic");
}
if !on.protobuf {
    file::delete("crates-host/domain/src/protobuf.rs");
    file::delete("crates-host/domain/src/protobuf");
    file::delete("crates-host/proto");
}
if !has.can {
    file::delete("crates-host/ports/src/can.rs");
}
if !on.canopen {
    file::delete("crates-host/domain/src/canopen.rs");
    file::delete("crates-host/domain/src/canopen");
    file::delete("crates-host/canopen");
}
if variable::get("link_port") != "true" {
    file::delete("crates-host/ports/src/link.rs");
}
// Тестовый образ `test-ota` — бинарник для сценариев OTA `cargo xtask test
// host-target`, а они есть только у protobuf: без них образ никто не грузит, и
// второй бинарник лишь удлинял бы сборку. Оставленный файл в `src/bin/` cargo сам
// нашёл бы вторым бинарником, поэтому удаляется каталог.
let test_image = variable::get("ota") == "true" && on.protobuf;
variable::set("test_image", if test_image { "true" } else { "false" });
if !test_image {
    file::delete("crates-cross/app/src/bin");
}
// OTA — порты, адаптер и узел `domain::ota` — только в проекте с OTA: без неё это
// код, до которого не дотянуться от `main` и графа. `mod`, `pub use` и зависимости
// вырезает Liquid.
if variable::get("ota") != "true" {
    file::delete("crates-host/ports/src/ota.rs");
    file::delete("crates-host/ports/src/ota");
    file::delete("crates-host/domain/src/ota.rs");
    file::delete("crates-host/domain/src/ota");
    // Подпись образа в `xtask` и описание OTA.
    file::delete("crates-host/xtask/src/signing.rs");
    file::delete("docs/ota.md");
}
if variable::get("settings_port") != "true" {
    file::delete("crates-host/domain/src/settings.rs");
}
// Крейт `flash-page` (`ErasePage`, `erase_size`) — только когда он кому-то
// нужен (`flash_page` выше).
if variable::get("flash_page") != "true" {
    file::delete("crates-host/flash-page");
}
// Модули задач без графа (`app/src/tasks/`) — по узлу, только выбранные.
if variable::get("graph") != "true" {
    if variable::get("ota") != "true" {
        file::delete("crates-cross/app/src/tasks/ota.rs");
    }
    if !has.usb {
        file::delete("crates-cross/app/src/tasks/usb.rs");
    }
    if !on.modbus {
        file::delete("crates-cross/app/src/tasks/modbus.rs");
    }
    if !on.protobuf {
        file::delete("crates-cross/app/src/tasks/protobuf.rs");
    }
    if !on.canopen {
        file::delete("crates-cross/app/src/tasks/canopen.rs");
    }
    if !has_cli {
        file::delete("crates-cross/app/src/tasks/cli.rs");
    }
    // Ни одного модуля — каталог не нужен: `tasks.rs` спавнит только `CPU_LOAD`.
    if variable::get("ota") != "true" && !has.usb && !on.modbus && !on.protobuf && !on.canopen && !has_cli {
        file::delete("crates-cross/app/src/tasks");
    }
}
// Заглушки периферии живут в модулях своих транспортов (`cpu::com`,
// `cpu::can`, `cpu::usb`, `cpu::eth`, `cpu::external`), интерфейсы над ними — в bsp —
// отдельного модуля нет.
// Флеш в памяти (`flash::fake::MemFlash`) — тестам разделов OTA и хранилища
// настроек (`domain::settings` есть и у CANopen без раздела — `settings_port`).
let mem_flash = variable::get("ota") == "true" || variable::get("settings_port") == "true";
if !mem_flash {
    file::delete("crates-host/adapters-hw/src/flash.rs");
}
// USB — устройство `embassy-usb` (интерфейс платы) и драйвер чипа, узел USB и
// поток CDC — только с транспортом usb.
if !has.usb {
    file::delete("crates-cross/bsp/src/usb.rs");
    file::delete("crates-cross/cpu/src/usb.rs");
    file::delete("docs/modules/bsp-usb.md");
    file::delete("crates-host/adapters-hw/src/usb.rs");
    file::delete("crates-host/domain/src/usb.rs");
}
// Сеть — стек `embassy-net` (интерфейс платы) и драйвер Ethernet чипа, узел NET
// и их сокеты — только с tcp/udp.
if !has.tcp && !has.udp {
    file::delete("crates-cross/bsp/src/ethernet.rs");
    file::delete("crates-cross/cpu/src/eth.rs");
    file::delete("docs/modules/bsp-ethernet.md");
    file::delete("crates-host/adapters-hw/src/net.rs");
    // Крейта `adapters-logic` без сети может не быть вовсе (удалён выше).
    if adapters_logic {
        file::delete("crates-host/adapters-logic/src/net.rs");
    }
    file::delete("crates-host/domain/src/net.rs");
}
// RNG — только с tcp/udp и только если он есть у чипа (`rng_irq` не пуст).
if rng[0] == "" || (!has.tcp && !has.udp) {
    file::delete("crates-cross/cpu/src/rng.rs");
    file::delete("docs/modules/cpu-rng.md");
}
// Узлы сетевых служб — только выбранных. Сведения об устройстве
// (`domain::device`) читают PROTOBUF, HTTP, SSH и MQTT.
if !services.contains("rest") {
    file::delete("crates-host/domain/src/http.rs");
    file::delete("crates-host/domain/src/http");
}
if !services.contains("ssh") {
    file::delete("crates-host/domain/src/ssh.rs");
    file::delete("crates-host/domain/src/ssh");
}
// Консоль живёт для SSH или `cli`: нет ни того, ни другого — нет и модуля.
// Пароль консоли (`console/password.rs`) уезжает вместе с каталогом.
if !has_console {
    file::delete("crates-host/domain/src/console.rs");
    file::delete("crates-host/domain/src/console");
}
// MQTT — узел (с клиентом брокера `mqtt/connection.rs`), разбор `mqtt.toml` в
// build-скрипте `app` и описание.
if !services.contains("mqtt") {
    file::delete("crates-host/domain/src/mqtt.rs");
    file::delete("crates-host/domain/src/mqtt");
    file::delete("crates-cross/app/build");
    file::delete("docs/modules/app-mqtt.md");
}
if !on.protobuf && services.len() == 0 && !has_cli {
    file::delete("crates-host/domain/src/device.rs");
}
// Ключ хоста SSH (`ssh_host_key`): `config` — плата создаёт его при первом
// старте и хранит в разделе настроек; `file` — `ssh-host-key.bin` из корня
// проекта (его создаёт `cargo xtask`), вшитый в прошивку. Раздел настроек
// целиком забирает узел CANopen, поэтому с ним ключ — тоже файлом; на внешней
// флеши (`config_store` `external`) до драйвера проекта стоит заглушка, и
// ключ менялся бы при каждом старте — тоже файлом.
variable::set("ssh_host_key", if !services.contains("ssh") { "" }
    else if variable::get("config") == "true" && variable::get("config_store") != "external" && !on.canopen { "config" }
    else { "file" });
// `app::net` (секреты, брокер MQTT) живёт, пока в нём есть хоть один
// подмодуль: `rest`, `mqtt` или `ssh` с ключом из файла. SSH с ключом из
// настроек подмодуля не даёт — без других служб файл из одних комментариев.
variable::set("has_app_net", if !services.contains("rest") && !services.contains("mqtt")
    && variable::get("ssh_host_key") != "file" { "false" } else { "true" });
if variable::get("has_app_net") != "true" {
    file::delete("crates-cross/app/src/net.rs");
}
// Ключ из файла узел берёт статикой `app`, модуль хранимого ключа ему не нужен.
if variable::get("ssh_host_key") == "file" {
    file::delete("crates-host/domain/src/ssh/host_key.rs");
}
// Файлы служб в корне проекта (`xtask::secrets`): токен REST, пароль консоли,
// ключ хоста SSH, настройки брокера MQTT — только если хоть один из них нужен.
if !services.contains("rest") && !services.contains("mqtt")
    && variable::get("ssh_host_key") != "file" {
    file::delete("crates-host/xtask/src/secrets.rs");
}
// Номера клиентов OTA у служб — следом за транспортами с протоколом: одно
// число на граф и задачи без графа, а не счёт в каждом файле. У REST — по
// клиенту на копию пула (`rest_ota_client` и следующие, `http_connections`
// штук), SSH — за ними, MQTT — за SSH.
let protocol_clients = links.filter(|link| link.protocol != "none").len();
variable::set("rest_ota_client", protocol_clients.to_string());
variable::set("ssh_ota_client", (protocol_clients + http_connections).to_string());
variable::set("mqtt_ota_client", (protocol_clients + http_connections
    + (if services.contains("ssh") { 1 } else { 0 })).to_string());
// Сколько из них ждут исхода в вызове на входе `CMD` (`sync_request::RpcService`):
// все, кроме CANopen — тот шлёт на `ASK`. Места ожидания входа считает из этого
// числа `domain::ota::cmd_parked` (`app/src/graph.rs`, `app/src/tasks/ota.rs`).
variable::set("ota_cmd_clients", (protocol_clients
    - links.filter(|link| link.protocol == "canopen").len()
    + http_connections
    + (if services.contains("ssh") { 1 } else { 0 })
    + (if services.contains("mqtt") { 1 } else { 0 })).to_string());

// Обёртка EEPROM — только когда настройки лежат в ней; без неё файл с
// тестами и `pub mod eeprom;` (закрыт тем же условием в lib.rs) — мусор.
if variable::get("config_store") != "eeprom" {
    file::delete("crates-host/adapters-hw/src/eeprom.rs");
}
// Модуль EEPROM чипа — по тому же условию: доступ к EEPROM под общим замком
// флеша есть только в этой ветке (`pub mod eeprom;` в lib.rs).
if variable::get("config_store") != "eeprom" {
    file::delete("crates-cross/cpu/src/eeprom.rs");
    file::delete("docs/modules/cpu-eeprom.md");
}
// Обёртки над железом без чипа (`adapters-hw`): USB, сеть, EEPROM и фейки —
// флеш в памяти тестам OTA и настроек. Нет ни одной — нет и крейта; член
// workspace и зависимости на него вырезает Liquid. Последним: файлы крейта
// выше удаляются по одному.
let adapters_hw = has.usb || has.tcp || has.udp || mem_flash;
variable::set("adapters_hw", if adapters_hw { "true" } else { "false" });
if !adapters_hw {
    file::delete("crates-host/adapters-hw");
}

// Драйвер внешней флеши в cpu — только когда на ней что-то лежит: разделы
// OTA или настройки. Без него `cpu::external` не объявлен, и файл остался бы
// мусором с Liquid внутри; рецепт подключения — вместе с ним.
if variable::get("external_flash") != "true" {
    file::delete("crates-cross/cpu/src/external.rs");
    file::delete("docs/modules/cpu-external.md");
}

// Подмодули bootloader'а под ответы — по той же причине: `mod` в
// `crates-cross/boot/src/main.rs` закрыт тем же `{% if %}`, а файл с Liquid
// остался бы мусором. Без OTA каталога `boot` нет вовсе.
if variable::get("ota") == "true" {
    if variable::get("ota_store") != "external" {
        file::delete("crates-cross/boot/src/external.rs");
    }
}
