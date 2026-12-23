#![allow(clippy::field_reassign_with_default)]
use std::net::SocketAddr;
use std::time::Duration;

use base64::Engine as _;
use cardgamer_bridge::*;
use futures_util::{SinkExt, StreamExt};
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha1::Sha1;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::Message;

type Ws = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

async fn start(cfg: Config) -> Bridge {
    Bridge::start(cfg, "127.0.0.1:0".parse().unwrap()).await.unwrap()
}
async fn connect(addr: SocketAddr) -> Ws {
    tokio_tungstenite::connect_async(format!("ws://{addr}/")).await.unwrap().0
}
async fn send(ws: &mut Ws, v: Value) {
    ws.send(Message::text(v.to_string())).await.unwrap();
}
/// next JSON text message, or Err(close code / None) when the socket closed
async fn recv(ws: &mut Ws) -> Result<Value, Option<u16>> {
    loop {
        match tokio::time::timeout(Duration::from_secs(5), ws.next()).await.expect("timed out") {
            Some(Ok(Message::Text(t))) => return Ok(serde_json::from_str(t.as_str()).unwrap()),
            Some(Ok(Message::Close(f))) => return Err(f.map(|f| u16::from(f.code))),
            Some(Ok(_)) => continue,
            Some(Err(_)) | None => return Err(None),
        }
    }
}
fn payload(kind: &str) -> Value {
    json!({"type": kind, "sdp": "v=0\r\n", "candidates": [{"media": "0", "index": 0, "name": "candidate:1 1 UDP 1 1.2.3.4 5 typ host"}]})
}
async fn room(addr: SocketAddr) -> (Ws, String) {
    let mut h = connect(addr).await;
    send(&mut h, json!({"type": "create_room"})).await;
    let r = recv(&mut h).await.unwrap();
    assert_eq!(r["type"], "room_created");
    let code = r["room"].as_str().unwrap().to_owned();
    (h, code)
}
async fn join(addr: SocketAddr, code: &str) -> (Ws, u64) {
    let mut c = connect(addr).await;
    send(&mut c, json!({"type": "join_room", "room": code})).await;
    let r = recv(&mut c).await.unwrap();
    assert_eq!(r["type"], "room_joined");
    (c, r["client_id"].as_u64().unwrap())
}

#[tokio::test]
async fn relays_both_directions_and_sets_sender() {
    let b = start(Config::default()).await;
    let (mut h, code) = room(b.addr).await;
    assert_eq!(code.len(), 6);
    let (mut c, id) = join(b.addr, &code.to_lowercase()).await; // codes are case-insensitive
    assert_eq!(id, 2);
    assert_eq!(recv(&mut h).await.unwrap(), json!({"type": "peer_join", "client_id": 2}));
    send(&mut c, json!({"type": "signal", "target": 1, "from": "forged", "payload": payload("offer")})).await;
    let m = recv(&mut h).await.unwrap();
    assert_eq!(m["from"], 2);
    assert_eq!(m["payload"], payload("offer"));
    send(&mut h, json!({"type": "signal", "target": 2, "payload": payload("answer")})).await;
    let m = recv(&mut c).await.unwrap();
    assert_eq!(m["from"], "host");
    assert_eq!(m["payload"]["type"], "answer");
    b.stop().await;
}

#[tokio::test]
async fn payload_is_validated_and_rebuilt() {
    let b = start(Config::default()).await;
    let (mut h, code) = room(b.addr).await;
    let (mut c, _) = join(b.addr, &code).await;
    recv(&mut h).await.unwrap();
    let mut p = payload("offer");
    p["evil"] = json!("<script>");
    p["candidates"][0]["extra"] = json!(1);
    send(&mut c, json!({"type": "signal", "target": 1, "payload": p})).await;
    let m = recv(&mut h).await.unwrap();
    assert!(m["payload"].get("evil").is_none());
    assert!(m["payload"]["candidates"][0].get("extra").is_none());
    let bad = [
        json!({"type": "nope", "sdp": "x"}),
        json!({"type": "offer", "sdp": ""}),
        json!({"type": "offer", "sdp": 5}),
        json!({"type": "offer", "sdp": "x".repeat(20_001)}),
        json!({"type": "offer", "sdp": "x", "candidates": "y"}),
        json!({"type": "offer", "sdp": "x", "candidates": (0..41).map(|_| json!({"media":"0","index":0,"name":"n"})).collect::<Vec<_>>()}),
        json!({"type": "offer", "sdp": "x", "candidates": [{"media":"0","index":65,"name":"n"}]}),
        json!({"type": "offer", "sdp": "x", "candidates": [{"media":"0","index":1.5,"name":"n"}]}),
        json!({"type": "offer", "sdp": "x", "candidates": [{"media":"0","index":0,"name":"n".repeat(401)}]}),
    ];
    for p in bad {
        send(&mut c, json!({"type": "signal", "target": 1, "payload": p.clone()})).await;
        assert_eq!(recv(&mut c).await.unwrap()["type"], "error", "{p}");
    }
    // the connection survived the bad payloads
    send(&mut c, json!({"type": "signal", "target": 1, "payload": payload("answer")})).await;
    assert_eq!(recv(&mut h).await.unwrap()["payload"]["type"], "answer");
    b.stop().await;
}

#[tokio::test]
async fn targets_are_checked() {
    let b = start(Config::default()).await;
    let (mut h, code) = room(b.addr).await;
    let (mut c, _) = join(b.addr, &code).await;
    recv(&mut h).await.unwrap();
    for t in [json!(3), json!(2.5), json!("2"), json!(-1), Value::Null] {
        send(&mut h, json!({"type": "signal", "target": t, "payload": payload("offer")})).await;
        assert_eq!(recv(&mut h).await.unwrap()["type"], "error");
    }
    send(&mut c, json!({"type": "signal", "target": 7, "payload": payload("offer")})).await; // players can only talk to the host
    assert_eq!(recv(&mut c).await.unwrap()["message"], "bad target");
    b.stop().await;
}

#[tokio::test]
async fn garbage_binary_and_oversize_are_dropped() {
    let b = start(Config::default()).await;
    let mut a = connect(b.addr).await;
    a.send(Message::text("not json")).await.unwrap();
    assert_eq!(recv(&mut a).await.unwrap()["type"], "error");
    assert!(recv(&mut a).await.is_err());
    let mut a = connect(b.addr).await;
    a.send(Message::binary(vec![1, 2, 3])).await.unwrap();
    assert!(recv(&mut a).await.is_err());
    let mut a = connect(b.addr).await;
    let _ = a.send(Message::text("x".repeat(40_000))).await;
    assert!(recv(&mut a).await.is_err());
    let mut a = connect(b.addr).await;
    send(&mut a, json!({"type": "signal", "target": 1, "payload": payload("offer")})).await;
    assert_eq!(recv(&mut a).await.unwrap()["message"], "join or create a room first");
    b.stop().await;
}

#[tokio::test]
async fn hello_timeout() {
    let mut cfg = Config::default();
    cfg.hello_timeout = Duration::from_millis(300);
    let b = start(cfg).await;
    let mut a = connect(b.addr).await;
    assert_eq!(recv(&mut a).await.unwrap_err(), Some(1008));
    b.stop().await;
}

#[tokio::test]
async fn message_rate_limit() {
    let b = start(Config::default()).await;
    let mut a = connect(b.addr).await;
    for _ in 0..60 {
        if a.send(Message::text(json!({"type": "join_room", "room": "ZZZZZZ"}).to_string())).await.is_err() {
            break;
        }
    }
    let mut closed = false;
    for _ in 0..70 {
        if recv(&mut a).await.is_err() {
            closed = true;
            break;
        }
    }
    assert!(closed);
    b.stop().await;
}

#[tokio::test]
async fn join_guessing_and_room_creation_are_limited() {
    let mut cfg = Config::default();
    cfg.joins_per_minute_per_ip = 3;
    cfg.creates_per_minute_per_ip = 2;
    let b = start(cfg).await;
    let mut last = Value::Null;
    for _ in 0..5 {
        let mut c = connect(b.addr).await;
        send(&mut c, json!({"type": "join_room", "room": "ZZZZZZ"})).await;
        last = recv(&mut c).await.unwrap();
    }
    assert_eq!(last["message"], "too many attempts, wait a minute");
    let (_h1, _) = room(b.addr).await;
    let (_h2, _) = room(b.addr).await;
    let mut h3 = connect(b.addr).await;
    send(&mut h3, json!({"type": "create_room"})).await;
    assert!(recv(&mut h3).await.unwrap()["message"].as_str().unwrap().starts_with("too many rooms"));
    b.stop().await;
}

#[tokio::test]
async fn connection_cap_per_ip_and_room_caps() {
    let mut cfg = Config::default();
    cfg.max_conns_per_ip = 3;
    let b = start(cfg).await;
    let _k: Vec<Ws> = vec![connect(b.addr).await, connect(b.addr).await, connect(b.addr).await];
    assert!(tokio_tungstenite::connect_async(format!("ws://{}/", b.addr)).await.is_err());
    b.stop().await;

    let mut cfg = Config::default();
    cfg.max_clients_per_room = 2;
    cfg.max_rooms = 1;
    let b = start(cfg).await;
    let (mut h, code) = room(b.addr).await;
    let (_c1, _) = join(b.addr, &code).await;
    let (_c2, _) = join(b.addr, &code).await;
    let mut c3 = connect(b.addr).await;
    send(&mut c3, json!({"type": "join_room", "room": code})).await;
    assert_eq!(recv(&mut c3).await.unwrap()["message"], "the room is full");
    let mut h2 = connect(b.addr).await;
    send(&mut h2, json!({"type": "create_room"})).await;
    assert_eq!(recv(&mut h2).await.unwrap()["message"], "the server is full");
    let _ = recv(&mut h).await;
    b.stop().await;
}

#[tokio::test]
async fn origin_list() {
    let mut cfg = Config::default();
    cfg.allowed_origins = vec!["https://play.example".into()];
    let b = start(cfg).await;
    let mut req = format!("ws://{}/", b.addr).into_client_request().unwrap();
    req.headers_mut().insert("origin", "https://evil.example".parse().unwrap());
    assert!(tokio_tungstenite::connect_async(req).await.is_err());
    let req = format!("ws://{}/", b.addr).into_client_request().unwrap(); // no Origin header at all
    assert!(tokio_tungstenite::connect_async(req).await.is_err());
    let mut req = format!("ws://{}/", b.addr).into_client_request().unwrap();
    req.headers_mut().insert("origin", "https://play.example".parse().unwrap());
    assert!(tokio_tungstenite::connect_async(req).await.is_ok());
    b.stop().await;
}

#[tokio::test]
async fn trusted_proxy_uses_last_forwarded_address() {
    let mut cfg = Config::default();
    cfg.trust_proxy = true;
    cfg.max_conns_per_ip = 1;
    let b = start(cfg).await;
    let mk = |ip: &str| {
        let mut r = format!("ws://{}/", b.addr).into_client_request().unwrap();
        r.headers_mut().insert("x-forwarded-for", format!("6.6.6.6, {ip}").parse().unwrap()); // the first entry is client-controlled
        r
    };
    let _a = tokio_tungstenite::connect_async(mk("10.0.0.1")).await.unwrap();
    assert!(tokio_tungstenite::connect_async(mk("10.0.0.1")).await.is_err());
    assert!(tokio_tungstenite::connect_async(mk("10.0.0.2")).await.is_ok());
    b.stop().await;
}

#[tokio::test]
async fn leaving() {
    let b = start(Config::default()).await;
    let (mut h, code) = room(b.addr).await;
    let (mut c, id) = join(b.addr, &code).await;
    recv(&mut h).await.unwrap();
    c.close(None).await.unwrap();
    assert_eq!(recv(&mut h).await.unwrap(), json!({"type": "peer_left", "client_id": id}));
    let (mut c2, _) = join(b.addr, &code).await;
    recv(&mut h).await.unwrap();
    drop(h); // host disappears: the room and its players go
    assert_eq!(recv(&mut c2).await.unwrap()["type"], "error");
    assert!(recv(&mut c2).await.is_err());
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(b.room_count(), 0);
    b.stop().await;
}

#[tokio::test]
async fn room_codes_are_unique_and_from_the_alphabet() {
    let mut cfg = Config::default();
    cfg.creates_per_minute_per_ip = 1000;
    cfg.max_conns_per_ip = 1000;
    cfg.max_rooms = 1000;
    let b = start(cfg).await;
    let mut seen = std::collections::HashSet::new();
    let mut keep = Vec::new();
    for _ in 0..60 {
        let (h, code) = room(b.addr).await;
        assert!(code.chars().all(|c| "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains(c)));
        assert!(seen.insert(code));
        keep.push(h);
    }
    b.stop().await;
}

#[tokio::test]
async fn health_and_plain_http() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let b = start(Config::default()).await;
    let mut s = tokio::net::TcpStream::connect(b.addr).await.unwrap();
    s.write_all(b"GET /health HTTP/1.1\r\nHost: x\r\n\r\n").await.unwrap();
    let mut out = String::new();
    s.read_to_string(&mut out).await.unwrap();
    assert!(out.starts_with("HTTP/1.1 200") && out.ends_with("ok\n"));
    let mut s = tokio::net::TcpStream::connect(b.addr).await.unwrap();
    s.write_all(b"GET / HTTP/1.1\r\nHost: x\r\n\r\n").await.unwrap();
    let mut out = String::new();
    let _ = s.read_to_string(&mut out).await;
    assert!(!out.starts_with("HTTP/1.1 101") && !out.starts_with("HTTP/1.1 200"));
    b.stop().await;
}

#[test]
fn turn_credentials_follow_the_coturn_rest_scheme() {
    assert!(ice_servers(&None, 1000).is_none());
    let t = Turn { urls: vec!["stun:h:3478".into(), "turn:h:3478".into(), "turns:h:5349".into()], secret: "0123456789abcdef".into(), ttl_secs: 600 };
    let v = ice_servers(&Some(t.clone()), 1000).unwrap();
    let list = v.as_array().unwrap();
    assert_eq!(list[0], json!({"urls": ["stun:h:3478"]}));
    let user = list[1]["username"].as_str().unwrap();
    assert!(user.starts_with("1600:"));
    let mut mac = Hmac::<Sha1>::new_from_slice(b"0123456789abcdef").unwrap();
    mac.update(user.as_bytes());
    let want = base64::engine::general_purpose::STANDARD.encode(mac.finalize().into_bytes());
    assert_eq!(list[1]["credential"], want);
    assert_eq!(list[1]["urls"], json!(["turn:h:3478", "turns:h:5349"]));
    // two calls never share a username
    assert_ne!(ice_servers(&Some(t.clone()), 1000).unwrap()[1]["username"], v[1]["username"]);
}

#[tokio::test]
async fn turn_servers_are_handed_out() {
    let mut cfg = Config::default();
    cfg.turn = Some(Turn { urls: vec!["turn:h:3478".into()], secret: "0123456789abcdef".into(), ttl_secs: 600 });
    let b = start(cfg).await;
    let mut h = connect(b.addr).await;
    send(&mut h, json!({"type": "create_room"})).await;
    let r = recv(&mut h).await.unwrap();
    assert!(r["ice_servers"][0]["credential"].is_string());
    let code = r["room"].as_str().unwrap();
    let mut c = connect(b.addr).await;
    send(&mut c, json!({"type": "join_room", "room": code})).await;
    assert!(recv(&mut c).await.unwrap()["ice_servers"][0]["username"].is_string());
    assert!(recv(&mut h).await.unwrap()["ice_servers"][0]["username"].is_string());
    b.stop().await;
}

#[test]
fn parser_never_panics_on_odd_input() {
    let cfg = Config::default();
    for s in ["", "null", "[]", "{}", "{\"type\":5}", "{\"type\":\"signal\"}", "{\"type\":\"signal\",\"payload\":null}", "{\"type\":\"join_room\",\"room\":[]}", "\u{0}", "{\"type\":\"signal\",\"target\":1e400,\"payload\":{}}"] {
        let _ = parse_client_message(s, &cfg);
    }
}

#[test]
fn whole_numbers_written_as_floats_are_accepted() {
    let cfg = Config::default();
    let m = r#"{"type":"signal","target":1.0,"payload":{"type":"offer","sdp":"x","candidates":[{"media":"0","index":0.0,"name":"n"}]}}"#;
    match parse_client_message(m, &cfg).unwrap() {
        ClientMsg::Signal { target, payload } => {
            assert_eq!(target, Some(1));
            assert_eq!(payload.candidates[0].index, 0);
        }
        _ => panic!(),
    }
    let frac = r#"{"type":"signal","target":1.5,"payload":{"type":"offer","sdp":"x"}}"#;
    assert!(matches!(parse_client_message(frac, &cfg).unwrap(), ClientMsg::Signal { target: None, .. }));
    assert!(describe_signal(m).contains("candidates 1"));
}
