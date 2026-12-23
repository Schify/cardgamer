#![forbid(unsafe_code)]
#![allow(clippy::field_reassign_with_default)]
//! Configuration comes from environment variables only (see README.md).

use std::net::SocketAddr;
use std::time::Duration;

use cardgamer_bridge::{Bridge, Config, Turn};

fn env(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|s| !s.trim().is_empty())
}

/// on/off settings: only the first word counts, so `LOG=1   a comment` still means on
fn flag(name: &str) -> bool {
    matches!(env(name).as_deref().and_then(|v| v.split_whitespace().next()), Some("1" | "true" | "yes" | "on"))
}

fn num<T: std::str::FromStr>(name: &str, default: T) -> T {
    match env(name) {
        None => default,
        Some(v) => v.trim().parse().unwrap_or_else(|_| {
            eprintln!("{name}: cannot read {v:?} as a number");
            std::process::exit(2)
        }),
    }
}

fn load() -> (Config, SocketAddr) {
    let mut cfg = Config::default();
    cfg.allowed_origins = env("ALLOWED_ORIGINS").map(|s| s.split(',').map(|o| o.trim().to_owned()).filter(|o| !o.is_empty()).collect()).unwrap_or_default();
    cfg.trust_proxy = flag("TRUST_PROXY");
    cfg.log = flag("LOG");
    cfg.max_rooms = num("MAX_ROOMS", cfg.max_rooms);
    cfg.max_conns_per_ip = num("MAX_CONNS_PER_IP", cfg.max_conns_per_ip);
    cfg.room_max_age = Duration::from_secs(num::<u64>("ROOM_MAX_AGE_HOURS", 12) * 3600);
    if let Some(urls) = env("TURN_URLS") {
        let urls: Vec<String> = urls.split(',').map(|u| u.trim().to_owned()).filter(|u| !u.is_empty()).collect();
        for u in &urls {
            if !["stun:", "stuns:", "turn:", "turns:"].iter().any(|p| u.starts_with(p)) {
                eprintln!("TURN_URLS: {u:?} must start with stun:, turn: or turns:");
                std::process::exit(2);
            }
        }
        let secret = env("TURN_SECRET").unwrap_or_else(|| {
            eprintln!("TURN_URLS is set but TURN_SECRET is not");
            std::process::exit(2)
        });
        if secret.len() < 16 {
            eprintln!("TURN_SECRET must be at least 16 characters (use: openssl rand -hex 32)");
            std::process::exit(2);
        }
        cfg.turn = Some(Turn { urls, secret, ttl_secs: num("TURN_TTL_SECONDS", 6 * 3600) });
    }
    let host = env("HOST").unwrap_or_else(|| "127.0.0.1".into());
    let port: u16 = num("PORT", 8080);
    let bind = format!("{}:{}", if host.contains(':') { format!("[{host}]") } else { host }, port)
        .parse()
        .unwrap_or_else(|_| {
            eprintln!("HOST/PORT do not form an address");
            std::process::exit(2)
        });
    (cfg, bind)
}

#[tokio::main]
async fn main() {
    let (cfg, bind) = load();
    let turn = cfg.turn.is_some();
    let mut bridge = match Bridge::start(cfg, bind).await {
        Ok(b) => b,
        Err(e) => {
            eprintln!("cannot listen on {bind}: {e}");
            std::process::exit(1);
        }
    };
    eprintln!("cardgamer-bridge listening on {} (turn credentials: {})", bridge.addr, if turn { "on" } else { "off" });
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).expect("signal handler");
    tokio::select! {
        _ = tokio::signal::ctrl_c() => {}
        _ = term.recv() => {}
        _ = bridge.wait() => {}
    }
    eprintln!("stopping");
    bridge.stop().await;
}
