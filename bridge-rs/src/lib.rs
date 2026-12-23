//! CardGamer signaling bridge.
//!
//! Forwards the WebRTC handshake (offer / answer / ICE candidates) between a room's host and its players and,
//! when configured, hands out short-lived TURN credentials. It carries NO game data: once two peers are
//! connected they talk directly (or through the TURN server). It keeps rooms in memory only and executes nothing
//! it receives; every message is parsed strictly and rebuilt before it is forwarded.
//!
//! Protocol (JSON text frames), matching `autoload/RTCManager.gd`:
//! ```text
//!   host   -> {type:"create_room"}                      <- {type:"room_created", room, ice_servers?}
//!   player -> {type:"join_room", room}                  <- {type:"room_joined", client_id, ice_servers?}
//!                                                          host gets {type:"peer_join", client_id, ice_servers?}
//!   host   -> {type:"signal", target:<id>, payload}     player gets {type:"signal", from:"host", payload}
//!   player -> {type:"signal", target:1, payload}        host gets   {type:"signal", from:<id>, payload}
//!   payload = {type:"offer"|"answer", sdp, candidates:[{media,index,name}]}
//!   host gets {type:"peer_left", client_id};  anybody may get {type:"error", message}
//! ```
#![forbid(unsafe_code)]

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use futures_util::{SinkExt, StreamExt};
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha1::Sha1;
use tokio::io::AsyncWriteExt;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, oneshot};
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tokio_tungstenite::tungstenite::http::StatusCode;
use tokio_tungstenite::tungstenite::protocol::frame::coding::CloseCode;
use tokio_tungstenite::tungstenite::protocol::{CloseFrame, WebSocketConfig};
use tokio_tungstenite::tungstenite::Message;

/// TURN credentials in the form coturn's `use-auth-secret` (the "REST API") expects.
#[derive(Clone, Debug)]
pub struct Turn {
    /// `turn:host:3478`, `turns:host:5349`, `stun:host:3478` ... (at least one)
    pub urls: Vec<String>,
    pub secret: String,
    pub ttl_secs: u64,
}

#[derive(Clone, Debug)]
pub struct Config {
    pub allowed_origins: Vec<String>,
    pub trust_proxy: bool,
    pub max_message_bytes: usize,
    pub max_sdp_chars: usize,
    pub max_candidates: usize,
    pub max_rooms: usize,
    pub max_clients_per_room: usize,
    pub room_max_age: Duration,
    pub hello_timeout: Duration,
    pub handshake_timeout: Duration,
    pub heartbeat: Duration,
    pub max_conns_per_ip: usize,
    pub creates_per_minute_per_ip: usize,
    pub joins_per_minute_per_ip: usize,
    pub msg_burst: f64,
    pub msg_per_sec: f64,
    pub turn: Option<Turn>,
    /// one line per connect / room / join / relayed signal / refusal (never message contents)
    pub log: bool,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            allowed_origins: Vec::new(),
            trust_proxy: false,
            max_message_bytes: 32 * 1024,
            max_sdp_chars: 20_000,
            max_candidates: 40,
            max_rooms: 500,
            max_clients_per_room: 8,
            room_max_age: Duration::from_secs(12 * 3600),
            hello_timeout: Duration::from_secs(10),
            handshake_timeout: Duration::from_secs(10),
            heartbeat: Duration::from_secs(20),
            max_conns_per_ip: 10,
            creates_per_minute_per_ip: 6,
            joins_per_minute_per_ip: 30,
            msg_burst: 40.0,
            msg_per_sec: 10.0,
            turn: None,
            log: false,
        }
    }
}

// ----------------------------------------------------------------------------------------------- validation

/// What a client may send, after strict parsing. Nothing else is ever acted upon.
#[derive(Debug, PartialEq)]
pub enum ClientMsg {
    CreateRoom,
    JoinRoom { room: String },
    Signal { target: Option<u64>, payload: Payload },
}

#[derive(Debug, PartialEq, Clone)]
pub struct Payload {
    pub kind: &'static str, // "offer" | "answer"
    pub sdp: String,
    pub candidates: Vec<Candidate>,
}

#[derive(Debug, PartialEq, Clone)]
pub struct Candidate {
    pub media: String,
    pub index: u8,
    pub name: String,
}

/// A JSON number that is a whole number, whether it was written `1` or `1.0` (some clients write every number as a float).
fn whole(v: &Value) -> Option<u64> {
    v.as_u64().or_else(|| v.as_f64().filter(|f| f.fract() == 0.0 && *f >= 0.0 && *f < 1e15).map(|f| f as u64))
}

/// Parse one text frame. The error string is what the client is told.
pub fn parse_client_message(text: &str, cfg: &Config) -> Result<ClientMsg, &'static str> {
    let v: Value = serde_json::from_str(text).map_err(|_| "bad json")?;
    let obj = v.as_object().ok_or("bad message")?;
    let kind = obj.get("type").and_then(Value::as_str).ok_or("bad message")?;
    match kind {
        "create_room" => Ok(ClientMsg::CreateRoom),
        "join_room" => {
            let room = match obj.get("room") {
                Some(Value::String(s)) => s.trim().to_uppercase().chars().take(16).collect(),
                _ => String::new(),
            };
            Ok(ClientMsg::JoinRoom { room })
        }
        "signal" => {
            let payload = clean_payload(obj.get("payload").ok_or("bad signal")?, cfg).ok_or("bad signal")?;
            // a target that is not a whole number is kept as None: the caller says "bad target"
            let target = obj.get("target").and_then(whole);
            Ok(ClientMsg::Signal { target, payload })
        }
        _ => Err("unknown message"),
    }
}

/// Rebuild a handshake payload from validated fields only; `None` when anything is off.
pub fn clean_payload(p: &Value, cfg: &Config) -> Option<Payload> {
    let o = p.as_object()?;
    let kind = match o.get("type")?.as_str()? {
        "offer" => "offer",
        "answer" => "answer",
        _ => return None,
    };
    let sdp = o.get("sdp")?.as_str()?;
    if sdp.is_empty() || sdp.chars().count() > cfg.max_sdp_chars {
        return None;
    }
    let mut candidates = Vec::new();
    match o.get("candidates") {
        None | Some(Value::Null) => {}
        Some(Value::Array(list)) => {
            if list.len() > cfg.max_candidates {
                return None;
            }
            for c in list {
                let c = c.as_object()?;
                let name = c.get("name")?.as_str()?;
                let media = c.get("media")?.as_str()?;
                let index = whole(c.get("index")?)?;
                if name.chars().count() > 400 || media.chars().count() > 64 || index > 64 {
                    return None;
                }
                candidates.push(Candidate { media: media.to_owned(), index: index as u8, name: name.to_owned() });
            }
        }
        Some(_) => return None,
    }
    Some(Payload { kind, sdp: sdp.to_owned(), candidates })
}

/// For the log only: why a signal frame was refused, in numbers (never its contents).
pub fn describe_signal(text: &str) -> String {
    let v: Value = match serde_json::from_str(text) {
        Ok(v) => v,
        Err(_) => return "not json".into(),
    };
    let p = &v["payload"];
    format!(
        "frame {} bytes, payload type {:?}, sdp {} chars, candidates {}",
        text.len(),
        p["type"].as_str().unwrap_or("?"),
        p["sdp"].as_str().map(|s| s.chars().count()).unwrap_or(0),
        p["candidates"].as_array().map(|a| a.len().to_string()).unwrap_or_else(|| "none".into())
    )
}

fn payload_json(p: &Payload) -> Value {
    let c: Vec<Value> = p.candidates.iter().map(|c| json!({"media": c.media, "index": c.index, "name": c.name})).collect();
    json!({"type": p.kind, "sdp": p.sdp, "candidates": c})
}

const ALPHABET: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no 0/O/1/I; 32 symbols, so a masked random byte is unbiased
const CODE_LEN: usize = 6;

fn new_code() -> String {
    let mut b = [0u8; CODE_LEN];
    getrandom::fill(&mut b).expect("the operating system's random source failed");
    b.iter().map(|x| ALPHABET[(x & 31) as usize] as char).collect()
}

/// `ice_servers` for the clients, with a credential that expires: username `<expiry unix time>:<label>`,
/// password base64(HMAC-SHA1(secret, username)). None when no TURN/STUN is configured.
pub fn ice_servers(turn: &Option<Turn>, now_unix: u64) -> Option<Value> {
    let t = turn.as_ref()?;
    let mut label = [0u8; 8];
    getrandom::fill(&mut label).ok()?;
    let username = format!("{}:{}", now_unix + t.ttl_secs, label.iter().map(|b| format!("{b:02x}")).collect::<String>());
    let mut mac = Hmac::<Sha1>::new_from_slice(t.secret.as_bytes()).ok()?;
    mac.update(username.as_bytes());
    let credential = base64::engine::general_purpose::STANDARD.encode(mac.finalize().into_bytes());
    let (stun, relay): (Vec<&String>, Vec<&String>) = t.urls.iter().partition(|u| u.starts_with("stun:") || u.starts_with("stuns:"));
    let mut list = Vec::new();
    if !stun.is_empty() {
        list.push(json!({"urls": stun}));
    }
    if !relay.is_empty() {
        list.push(json!({"urls": relay, "username": username, "credential": credential}));
    }
    Some(Value::Array(list))
}

fn note(cfg: &Config, line: std::fmt::Arguments) {
    if cfg.log {
        eprintln!("{} {}", unix_now(), line);
    }
}

fn unix_now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

// ----------------------------------------------------------------------------------------------- state

enum Out {
    Text(String),
    Close(u16, String),
}

struct Room {
    host: u64,
    clients: BTreeMap<u32, u64>,
    next_id: u32,
    created: Instant,
}

#[derive(Default)]
struct IpState {
    conns: usize,
    creates: VecDeque<Instant>,
    joins: VecDeque<Instant>,
}

fn window_hit(w: &mut VecDeque<Instant>, now: Instant, limit: usize) -> bool {
    while let Some(front) = w.front() {
        if now.duration_since(*front) > Duration::from_secs(60) {
            w.pop_front();
        } else {
            break;
        }
    }
    if w.len() >= limit {
        return false;
    }
    w.push_back(now);
    true
}

#[derive(Default)]
struct State {
    next_conn: u64,
    rooms: HashMap<String, Room>,
    ips: HashMap<IpAddr, IpState>,
    conns: HashMap<u64, mpsc::Sender<Out>>,
}

struct Shared {
    cfg: Config,
    state: Mutex<State>,
}

impl Shared {
    // A panic inside one connection must not make the state unusable for everybody else.
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }
}

impl State {
    /// Queue a message for a connection. A connection that cannot keep up (full queue) is dropped.
    fn send(&mut self, to: u64, out: Out) {
        let full = match self.conns.get(&to) {
            Some(tx) => tx.try_send(out).is_err(),
            None => false,
        };
        if full {
            self.conns.remove(&to); // closes its channel: its task ends and the socket closes
        }
    }
    fn text(&mut self, to: u64, v: Value) {
        self.send(to, Out::Text(v.to_string()));
    }
    fn error(&mut self, to: u64, message: &str) {
        self.text(to, json!({"type": "error", "message": message}));
    }
    fn close_room(&mut self, code: &str, why: &str) {
        if let Some(room) = self.rooms.remove(code) {
            for (_, c) in room.clients {
                self.error(c, why);
                self.send(c, Out::Close(1001, why.to_owned()));
            }
            self.send(room.host, Out::Close(1001, why.to_owned()));
        }
    }
}

#[derive(Clone, PartialEq)]
enum Role {
    None,
    Host(String),
    Client(String, u32),
}

/// What to do with the connection after a message was handled.
enum Verdict {
    Continue,
    Close(u16, &'static str),
}

fn handle(shared: &Shared, conn: u64, ip: IpAddr, role: &mut Role, msg: ClientMsg) -> Verdict {
    let cfg = &shared.cfg;
    let now = Instant::now();
    let mut st = shared.lock();
    let ice = ice_servers(&cfg.turn, unix_now());
    match msg {
        ClientMsg::CreateRoom => {
            if *role != Role::None {
                st.error(conn, "already in a room");
                return Verdict::Continue;
            }
            let ok = st.ips.entry(ip).or_default().creates_hit(now, cfg.creates_per_minute_per_ip);
            if !ok {
                st.error(conn, "too many rooms from your address, wait a minute");
                return Verdict::Close(1008, "rate limit");
            }
            if st.rooms.len() >= cfg.max_rooms {
                st.error(conn, "the server is full");
                return Verdict::Close(1008, "full");
            }
            let mut code = new_code();
            while st.rooms.contains_key(&code) {
                code = new_code();
            }
            st.rooms.insert(code.clone(), Room { host: conn, clients: BTreeMap::new(), next_id: 2, created: now });
            note(cfg, format_args!("conn {conn} {ip}: room {code} created"));
            *role = Role::Host(code.clone());
            let mut reply = json!({"type": "room_created", "room": code});
            if let Some(i) = ice {
                reply["ice_servers"] = i;
            }
            st.text(conn, reply);
        }
        ClientMsg::JoinRoom { room } => {
            if *role != Role::None {
                st.error(conn, "already in a room");
                return Verdict::Continue;
            }
            let ok = st.ips.entry(ip).or_default().joins_hit(now, cfg.joins_per_minute_per_ip);
            if !ok {
                st.error(conn, "too many attempts, wait a minute");
                return Verdict::Close(1008, "rate limit");
            }
            let (host, id) = match st.rooms.get_mut(&room) {
                None => {
                    note(cfg, format_args!("conn {conn} {ip}: join refused, no room {room:?}"));
                    st.error(conn, "no such room");
                    return Verdict::Close(1008, "no such room");
                }
                Some(r) if r.clients.len() >= cfg.max_clients_per_room => {
                    st.error(conn, "the room is full");
                    return Verdict::Close(1008, "full");
                }
                Some(r) => {
                    let id = r.next_id;
                    r.next_id += 1;
                    r.clients.insert(id, conn);
                    (r.host, id)
                }
            };
            note(cfg, format_args!("conn {conn} {ip}: joined room {room} as player {id}"));
            *role = Role::Client(room, id);
            let mut joined = json!({"type": "room_joined", "client_id": id});
            let mut peer = json!({"type": "peer_join", "client_id": id});
            if let Some(i) = ice {
                joined["ice_servers"] = i.clone();
                peer["ice_servers"] = i; // the host's own credentials may have expired by now
            }
            st.text(conn, joined);
            st.text(host, peer);
        }
        ClientMsg::Signal { target, payload } => {
            let code = match role {
                Role::None => {
                    st.error(conn, "join or create a room first");
                    return Verdict::Continue;
                }
                Role::Host(c) | Role::Client(c, _) => c.clone(),
            };
            // who it is from is decided here, never taken from the message
            let dest = match (&*role, st.rooms.get(&code)) {
                (_, None) => return Verdict::Continue,
                (Role::Client(..), Some(r)) => {
                    if target != Some(1) {
                        None
                    } else {
                        Some((r.host, json!({"type": "signal", "from": role_id(role), "payload": payload_json(&payload)})))
                    }
                }
                (Role::Host(_), Some(r)) => target
                    .and_then(|t| u32::try_from(t).ok())
                    .and_then(|t| r.clients.get(&t))
                    .map(|c| (*c, json!({"type": "signal", "from": "host", "payload": payload_json(&payload)}))),
                (Role::None, _) => None,
            };
            match dest {
                Some((to, v)) => {
                    note(cfg, format_args!("conn {conn}: relayed {} ({} candidates) in room {code}, {} -> {}", payload.kind, payload.candidates.len(), role_id(role), if matches!(role, Role::Client(..)) { "host".to_string() } else { target.map(|t| t.to_string()).unwrap_or_default() }));
                    st.text(to, v)
                }
                None => st.error(conn, if matches!(role, Role::Client(..)) { "bad target" } else { "no such player" }),
            }
        }
    }
    Verdict::Continue
}

fn role_id(r: &Role) -> u32 {
    match r {
        Role::Client(_, id) => *id,
        _ => 0,
    }
}

impl IpState {
    fn creates_hit(&mut self, now: Instant, limit: usize) -> bool {
        window_hit(&mut self.creates, now, limit)
    }
    fn joins_hit(&mut self, now: Instant, limit: usize) -> bool {
        window_hit(&mut self.joins, now, limit)
    }
}

fn leave(shared: &Shared, conn: u64, ip: IpAddr, role: &Role) {
    note(&shared.cfg, format_args!("conn {conn} {ip}: closed ({})", match role { Role::None => "no room".to_string(), Role::Host(c) => format!("host of {c}"), Role::Client(c, id) => format!("player {id} of {c}") }));
    let mut st = shared.lock();
    st.conns.remove(&conn);
    if let Some(s) = st.ips.get_mut(&ip) {
        s.conns = s.conns.saturating_sub(1);
    }
    match role {
        Role::Host(code) => st.close_room(code, "The host closed the room"),
        Role::Client(code, id) => {
            let host = match st.rooms.get_mut(code) {
                Some(r) if r.clients.get(id) == Some(&conn) => {
                    r.clients.remove(id);
                    Some(r.host)
                }
                _ => None,
            };
            if let Some(h) = host {
                st.text(h, json!({"type": "peer_left", "client_id": id}));
            }
        }
        Role::None => {}
    }
}

// ----------------------------------------------------------------------------------------------- connections

fn client_ip(req: &Request, peer: SocketAddr, trust_proxy: bool) -> IpAddr {
    if trust_proxy {
        if let Some(last) = req.headers().get("x-forwarded-for").and_then(|v| v.to_str().ok()).and_then(|v| v.split(',').next_back()) {
            if let Ok(ip) = last.trim().parse::<IpAddr>() {
                return ip;
            }
        }
    }
    peer.ip()
}

fn reject(status: StatusCode) -> ErrorResponse {
    let mut r = ErrorResponse::new(Some(String::new()));
    *r.status_mut() = status;
    r
}

async fn serve_connection(shared: Arc<Shared>, stream: TcpStream, peer: SocketAddr) {
    let cfg = shared.cfg.clone();

    // plain HTTP health check (monitoring); everything else must be a WebSocket upgrade
    let mut head = [0u8; 16];
    if let Ok(Ok(n)) = tokio::time::timeout(cfg.handshake_timeout, stream.peek(&mut head)).await {
        if head[..n].starts_with(b"GET /health ") {
            let mut s = stream;
            let mut sink = [0u8; 2048];
            let _ = tokio::time::timeout(Duration::from_secs(2), tokio::io::AsyncReadExt::read(&mut s, &mut sink)).await; // read the request so closing does not reset the connection
            let _ = s.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 3\r\nConnection: close\r\n\r\nok\n").await;
            let _ = s.shutdown().await;
            return;
        }
    } else {
        return;
    }

    let ip_cell: Arc<Mutex<Option<IpAddr>>> = Arc::new(Mutex::new(None));
    let cb_cell = ip_cell.clone();
    let cb_shared = shared.clone();
    let callback = move |req: &Request, resp: Response| -> Result<Response, ErrorResponse> {
        let origin_ok = cb_shared.cfg.allowed_origins.is_empty()
            || req.headers().get("origin").and_then(|v| v.to_str().ok()).map(|o| cb_shared.cfg.allowed_origins.iter().any(|a| a == o)).unwrap_or(false);
        if !origin_ok {
            note(&cb_shared.cfg, format_args!("{peer}: refused, origin {:?} not allowed", req.headers().get("origin")));
            return Err(reject(StatusCode::FORBIDDEN));
        }
        let ip = client_ip(req, peer, cb_shared.cfg.trust_proxy);
        let mut st = cb_shared.lock();
        let entry = st.ips.entry(ip).or_default();
        if entry.conns >= cb_shared.cfg.max_conns_per_ip {
            note(&cb_shared.cfg, format_args!("{ip}: refused, too many connections"));
            return Err(reject(StatusCode::TOO_MANY_REQUESTS));
        }
        entry.conns += 1;
        *cb_cell.lock().unwrap_or_else(|e| e.into_inner()) = Some(ip);
        Ok(resp)
    };
    let ws_cfg = WebSocketConfig::default().max_message_size(Some(cfg.max_message_bytes)).max_frame_size(Some(cfg.max_message_bytes));
    let ws = match tokio::time::timeout(cfg.handshake_timeout, tokio_tungstenite::accept_hdr_async_with_config(stream, callback, Some(ws_cfg))).await {
        Ok(Ok(ws)) => ws,
        _ => {
            // the callback may have counted this connection before the handshake failed
            if let Some(ip) = *ip_cell.lock().unwrap_or_else(|e| e.into_inner()) {
                let mut st = shared.lock();
                if let Some(s) = st.ips.get_mut(&ip) {
                    s.conns = s.conns.saturating_sub(1);
                }
            }
            return;
        }
    };
    let ip = match *ip_cell.lock().unwrap_or_else(|e| e.into_inner()) {
        Some(ip) => ip,
        None => return,
    };
    note(&cfg, format_args!("{ip}: websocket connected"));

    let (tx, mut rx) = mpsc::channel::<Out>(64);
    let conn = {
        let mut st = shared.lock();
        st.next_conn += 1;
        let id = st.next_conn;
        st.conns.insert(id, tx);
        id
    };
    let (mut sink, mut stream) = ws.split();
    let mut role = Role::None;
    let mut tokens = cfg.msg_burst;
    let mut last = Instant::now();
    let mut alive = true;
    let hello = tokio::time::sleep(cfg.hello_timeout);
    tokio::pin!(hello);
    let mut beat = tokio::time::interval(cfg.heartbeat);
    beat.tick().await;

    loop {
        tokio::select! {
            incoming = stream.next() => {
                let msg = match incoming { Some(Ok(m)) => m, _ => break };
                alive = true;
                match msg {
                    Message::Text(t) => {
                        let now = Instant::now();
                        tokens = (tokens + now.duration_since(last).as_secs_f64() * cfg.msg_per_sec).min(cfg.msg_burst);
                        last = now;
                        if tokens < 1.0 { close(&mut sink, 1008, "too many messages").await; break; }
                        tokens -= 1.0;
                        match parse_client_message(t.as_str(), &cfg) {
                            Err(why) => {
                                note(&cfg, format_args!("conn {conn} {ip}: refused a message ({why}): {}", describe_signal(t.as_str())));
                                let fatal = why != "bad signal"; // a bad payload is the sender's mistake; anything else is not a client of ours
                                let _ = sink.send(Message::text(json!({"type": "error", "message": why}).to_string())).await;
                                if fatal { close(&mut sink, 1008, why).await; break; }
                            }
                            Ok(m) => {
                                if let Verdict::Close(code, why) = handle(&shared, conn, ip, &mut role, m) {
                                    // let the error message that was just queued go out first
                                    while let Ok(o) = rx.try_recv() { if let Out::Text(t) = o { let _ = sink.send(Message::text(t)).await; } }
                                    close(&mut sink, code, why).await;
                                    break;
                                }
                            }
                        }
                    }
                    Message::Binary(_) => { close(&mut sink, 1003, "text only").await; break; }
                    Message::Close(_) => break,
                    _ => {}
                }
            }
            out = rx.recv() => {
                match out {
                    Some(Out::Text(t)) => { if sink.send(Message::text(t)).await.is_err() { break; } }
                    Some(Out::Close(code, why)) => { close(&mut sink, code, &why).await; break; }
                    None => break,
                }
            }
            _ = &mut hello, if role == Role::None => { close(&mut sink, 1008, "hello timeout").await; break; }
            _ = beat.tick() => {
                if !alive { break; }
                alive = false;
                if sink.send(Message::Ping(Vec::new().into())).await.is_err() { break; }
            }
        }
    }
    leave(&shared, conn, ip, &role);
}

async fn close<S>(sink: &mut S, code: u16, why: &str)
where
    S: futures_util::Sink<Message> + Unpin,
{
    let reason: String = why.chars().take(100).collect();
    let _ = sink.send(Message::Close(Some(CloseFrame { code: CloseCode::from(code), reason: reason.into() }))).await;
}

// ----------------------------------------------------------------------------------------------- server

pub struct Bridge {
    pub addr: SocketAddr,
    shutdown: Option<oneshot::Sender<()>>,
    task: tokio::task::JoinHandle<()>,
    shared: Arc<Shared>,
}

impl Bridge {
    pub async fn start(cfg: Config, bind: SocketAddr) -> std::io::Result<Bridge> {
        let listener = TcpListener::bind(bind).await?;
        let addr = listener.local_addr()?;
        let shared = Arc::new(Shared { cfg, state: Mutex::new(State::default()) });
        let (tx, mut rx) = oneshot::channel::<()>();
        let sh = shared.clone();
        let task = tokio::spawn(async move {
            let mut sweep = tokio::time::interval(sh.cfg.heartbeat);
            loop {
                tokio::select! {
                    _ = &mut rx => break,
                    _ = sweep.tick() => {
                        let now = Instant::now();
                        let mut st = sh.lock();
                        let old: Vec<String> = st.rooms.iter().filter(|(_, r)| now.duration_since(r.created) > sh.cfg.room_max_age).map(|(c, _)| c.clone()).collect();
                        for c in old { st.close_room(&c, "The room expired"); }
                        st.ips.retain(|_, s| s.conns > 0 || !s.creates.is_empty() || !s.joins.is_empty());
                        for s in st.ips.values_mut() {
                            window_hit(&mut s.creates, now, usize::MAX);
                            window_hit(&mut s.joins, now, usize::MAX);
                            s.creates.pop_back();
                            s.joins.pop_back();
                        }
                    }
                    accepted = listener.accept() => {
                        if let Ok((stream, peer)) = accepted {
                            let sh = sh.clone();
                            tokio::spawn(serve_connection(sh, stream, peer));
                        }
                    }
                }
            }
            // closing: every connection is told to go
            let mut st = sh.lock();
            let ids: Vec<u64> = st.conns.keys().copied().collect();
            for id in ids { st.send(id, Out::Close(1001, "server stopping".into())); }
        });
        Ok(Bridge { addr, shutdown: Some(tx), task, shared })
    }

    pub fn room_count(&self) -> usize {
        self.shared.lock().rooms.len()
    }

    pub async fn stop(mut self) {
        if let Some(tx) = self.shutdown.take() {
            let _ = tx.send(());
        }
        let _ = self.task.await;
    }

    /// Resolves when the server task ends (it only ends after `stop`).
    pub async fn wait(&mut self) {
        let _ = (&mut self.task).await;
    }
}
