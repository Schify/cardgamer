#![no_main]
use libfuzzer_sys::fuzz_target;

// Whatever bytes arrive, the parser must not panic and must never accept a payload beyond the limits.
fuzz_target!(|data: &[u8]| {
    let cfg = cardgamer_bridge::Config::default();
    if let Ok(text) = std::str::from_utf8(data) {
        if let Ok(cardgamer_bridge::ClientMsg::Signal { payload, .. }) = cardgamer_bridge::parse_client_message(text, &cfg) {
            assert!(payload.sdp.chars().count() <= cfg.max_sdp_chars);
            assert!(payload.candidates.len() <= cfg.max_candidates);
        }
    }
});
