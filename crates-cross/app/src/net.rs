//! Сетевые службы приложения: то, что `domain` получает входом узла, а знает
//! только этот проект, — по модулю на службу. Стек, на котором службы открывают
//! сокеты, собирает плата (`bsp::ethernet`), и сокеты под них считает она же
//! (`bsp::ethernet::SOCKETS`).
{%- if net_services contains "mqtt" %}
//! Клиент MQTT (`domain::mqtt`, узел `MQTT`): брокер и префикс тем — из
//! `mqtt.toml`, который разбирает `build.rs`; сокет — на стеке платы.
//! Темы — `<prefix>/<uid>/…`: `status`, `info`, `telemetry` от платы, `cmd/#`
//! к ней; подписка — `RetainHandling::Never`, сохранённая команда игнорируется.
//! Поле телеметрии заводят в `domain::mqtt::write_telemetry` и в контексте
//! узла; команду — темой-константой, вариантом `Command` и веткой разбора в
//! `domain::mqtt`, плюс строка ACL на брокере. Темы и ACL — `docs/development.md`.

/// Клиент MQTT (`domain::mqtt`, узел `MQTT`): брокер и префикс тем из
/// `mqtt.toml`, размер буферов сокета клиента.
pub mod mqtt {
    /// Брокер MQTT (`domain::mqtt`) из `mqtt.toml` в корне проекта: файл разбирает
    /// и проверяет `build.rs`, сюда он приходит переменными окружения компиляции.
    pub const BROKER: domain::mqtt::Broker = domain::mqtt::Broker {
        addr: [
            octet(env!("MQTT_HOST_0")),
            octet(env!("MQTT_HOST_1")),
            octet(env!("MQTT_HOST_2")),
            octet(env!("MQTT_HOST_3")),
        ],
        port: port(env!("MQTT_PORT")),
        user: env!("MQTT_USER"),
        password: env!("MQTT_PASSWORD"),
    };

    /// Префикс тем MQTT (`<prefix>/<uid>/…`) из `mqtt.toml`.
    pub const PREFIX: &str = env!("MQTT_PREFIX");

    // Предел префикса `build.rs` держит своим числом: `domain` он не видит.
    const _: () = assert!(
        PREFIX.len() <= domain::mqtt::PREFIX_MAX,
        "prefix в mqtt.toml длиннее domain::mqtt::PREFIX_MAX — поправьте предел в build/mqtt.rs"
    );
    // Так же — предел входа: `CONNECT` с ним держит место в `domain::mqtt::TX_BUFFER`.
    const _: () = assert!(
        BROKER.user.len() + BROKER.password.len() <= domain::mqtt::AUTH_MAX,
        "user и password в mqtt.toml длиннее domain::mqtt::AUTH_MAX — поправьте предел в build/mqtt.rs"
    );

    /// Буферы приёма и передачи сокета MQTT, байт: пакеты `minimq` ограничены
    /// его буферами (`domain::mqtt::RX_BUFFER`, `TX_BUFFER`), сокету хватает окна.
    pub const TCP_BUFFER: usize = 1024;

    /// Октет адреса брокера из строки `build.rs`.
    const fn octet(text: &str) -> u8 {
        let Ok(octet) = u8::from_str_radix(text, 10) else {
            panic!("MQTT_HOST_* — октеты от build.rs");
        };
        octet
    }

    /// Порт брокера из строки `build.rs`.
    const fn port(text: &str) -> u16 {
        let Ok(port) = u16::from_str_radix(text, 10) else {
            panic!("MQTT_PORT — число от build.rs");
        };
        port
    }
}
{%- endif %}
{%- if net_services contains "rest" %}

/// REST API (`domain::http`, пул узлов `HTTP`): токен доступа и число соединений.
pub mod rest {
    /// Соединений REST API разом — копий пула узлов `HTTP`: переменная среды
    /// `HTTP_CONNECTIONS` из `[env]` `crates-cross/.cargo/config.toml`. Решает
    /// приложение, а не узел: копия узла — одно соединение.
    pub const CONNECTIONS: usize = match usize::from_str_radix(env!("HTTP_CONNECTIONS"), 10) {
        Ok(connections) => connections,
        Err(_) => panic!("HTTP_CONNECTIONS в [env] crates-cross/.cargo/config.toml — не число"),
    };

    /// Токен `Authorization: Bearer` REST API (`domain::http`): файл в корне
    /// проекта, который создаёт `cargo xtask` (README, «REST API»).
    pub const TOKEN: &str = include_str!("../../../rest-token.txt").trim_ascii();

    // Пустой файл — не «токена нет», а поломка: `domain::http` такой токен не
    // пустит никого, и лучше узнать это при сборке, чем по `401` на плате.
    const _: () = assert!(
        !TOKEN.is_empty(),
        "rest-token.txt пуст: удалите файл, и `cargo xtask build` создаст новый токен"
    );
}
{%- endif %}
{%- if net_services contains "ssh" and ssh_host_key == "file" %}

/// Консоль SSH (`domain::ssh`, узел `SSH`): ключ хоста. Пароль входа —
/// `domain::console::PASSWORD`.
pub mod ssh {
    /// Зерно ключа хоста SSH (ed25519): `ssh-host-key.bin` в корне проекта, который
    /// создаёт `cargo xtask` (README, «Консоль SSH»).{% if has_canopen == "true" %} Плата не хранит его сама: раздел
    /// настроек забирает узел CANopen.{% elsif config == "true" and config_store == "external" %} Плата не хранит его
    /// сама: на внешней флеши до драйвера проекта стоит заглушка, и ключ менялся бы
    /// при каждом старте.{% endif %}
    pub static HOST_KEY: [u8; 32] = *include_bytes!("../../../ssh-host-key.bin");
}
{%- endif %}
