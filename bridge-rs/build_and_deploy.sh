#!/usr/bin/env bash
set -euo pipefail

TARGET="arm-unknown-linux-musleabihf"
BIN="target/${TARGET}/release/cardgamer-bridge"
PI_HOST="pihole_erd"
PI_PATH="/home/pi/cardgamer/bridge"

# 1. Build
echo "==> Building..."
CARGO_TARGET_ARM_UNKNOWN_LINUX_MUSLEABIHF_RUSTFLAGS="-C target-cpu=arm1176jzf-s" \
  cargo +nightly zigbuild -Z build-std=std,panic_abort --release \
  --target "${TARGET}"               | tee /tmp/build.log
# could be            --verbose 2>&1

# 2. Scan for Thumb-2 / NEON / VFPv3 instructions
echo "==> Scanning binary for unsupported instructions..."
BAD=$(objdump -d "$BIN" 2>/dev/null \
  | grep -cE 'vldr.*d(1[6-9]|2[0-9]|3[01])|vstr.*d(1[6-9]|2[0-9]|3[01])|fma|movw|movt' || true)
if [[ "$BAD" -gt 0 ]]; then
  echo "==> FAILED: found $BAD potentially bad instruction(s)"
  objdump -d "$BIN" 2>/dev/null | grep -E 'movw|movt' | head -5
  exit 1
fi
echo "==> No Thumb-2/NEON/VFPv3 instructions found"

# 3. Test with QEMU (ARM1176)
echo "==> Testing with QEMU (arm1176)..."
RC=0
timeout 5 qemu-arm -cpu arm1176 "$BIN" 2>/dev/null || RC=$?
if [[ $RC -eq 124 || $RC -eq 0 ]]; then
  echo "==> QEMU test passed"
else
  echo "==> QEMU test FAILED (exit code $RC)"
  exit 1
fi

# 4. Deploy
echo "==> Deploying..."
scp "$BIN" deploy/cardgamer-bridge.service deploy/cardgamer-bridge.env \
    deploy/Caddyfile deploy/turnserver.conf "${PI_HOST}:${PI_PATH}/"

# 5. Install & restart on the Pi
echo "==> Installing on Pi..."
ssh "${PI_HOST}" bash -s <<'REMOTE'
cd ~/cardgamer
sudo install -m 755 ./bridge/cardgamer-bridge /usr/local/bin/cardgamer-bridge
sudo install -m 644 ./bridge/cardgamer-bridge.service /etc/systemd/system/cardgamer-bridge.service
sudo systemctl daemon-reload
sudo systemctl enable --now cardgamer-bridge
sleep 1
curl -sf localhost:47213/health && echo "==> Healthy" || echo "==> Unhealthy"
REMOTE

ssh "${PI_HOST}" bash -s <<'REMOTE'
if [ -f "/etc/cardgamer-bridge.env" ]; then
  echo "/etc/cardgamer-bridge.env already exists, skipping install for it"
else
  echo "Installing new /etc/cardgamer-bridge.env, might need adjustments"
  sudo install -m 600 -o root -g root ./bridge/cardgamer-bridge.env /etc/cardgamer-bridge.env
fi
REMOTE

echo "==> Done."
