#!/usr/bin/env bash
# Build the app for Nano S+, boot it in Speculos seeded with the canonical
# all-zero phrase, and run the host interop driver against it.
set -euo pipefail

cd "$(dirname "$0")/.."
WS_DIR="$(dirname "$PWD")"   # parent mount so ../heartwood-esp32/common resolves
# The builder is pinned. Its C SDK must match the locked Rust SDK crates
# (ledger_device_sdk 1.36.0): builder 5.4.x stopped linking this app
# (undefined symbol `_ram`), and 5.8.x forces nightly-2026-09-15 over
# rust-toolchain.toml. 5.3.17 was `latest` at the last passing run. Move the
# pin and the SDK crates together.
BUILDER="ghcr.io/ledgerhq/ledger-app-builder/ledger-app-builder:5.3.17@sha256:036d9fd1a264a068ea20f2d0edc962ecdbf1bf5861ef75215924abd77f93bf29"
SPECULOS="ghcr.io/ledgerhq/speculos:latest"
SEED="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
ELF="target/nanosplus/release/heartwood-ledger"

## Crate cache for the build container (its CARGO_HOME is /opt/.cargo).
## Defaults to the host registry so local runs download nothing, but the
## container runs as root — on CI, point HEARTWOOD_LEDGER_REGISTRY_CACHE at a
## scratch dir instead, or root-owned files poison the runner's own registry.
CONTAINER_CACHE="${HEARTWOOD_LEDGER_REGISTRY_CACHE:-$HOME/.cargo/registry}"
mkdir -p "$CONTAINER_CACHE"
CACHE="-v $CONTAINER_CACHE:/opt/.cargo/registry"

echo "== build =="
docker run --rm -v "$WS_DIR":/ws -w /ws/heartwood-ledger $CACHE "$BUILDER" \
  cargo ledger build nanosplus

echo "== speculos up =="
docker rm -f heartwood-speculos >/dev/null 2>&1 || true
docker run --rm -d --name heartwood-speculos \
  -v "$WS_DIR":/ws -p 9999:9999 -p 5001:5000 "$SPECULOS" \
  --model nanosp --display headless --apdu-port 9999 \
  --seed "$SEED" "/ws/heartwood-ledger/$ELF"
trap 'docker rm -f heartwood-speculos >/dev/null 2>&1 || true' EXIT

# Wait for the APDU port to accept connections (bash /dev/tcp — no netcat
# dependency, works on macOS bash 3.2 and CI runners alike).
for _ in $(seq 1 30); do
  if (exec 3<>/dev/tcp/127.0.0.1/9999) 2>/dev/null; then exec 3>&- 3<&-; break; fi
  sleep 1
done

echo "== host driver =="
# 5001 on the host: macOS AirPlay squats 5000.
(cd host && SPECULOS_API=127.0.0.1:5001 cargo run --release)
