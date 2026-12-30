#!/usr/bin/env bash
# Read ip.yaml, SSH to the client, install Rust, then install oha with HTTP/3.
# Local machine is the server; remote machine is the client.
# Usage: ./scripts/setup.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG="$ROOT/ip.yaml"

die() {
  printf 'setup: %s\n' "$*" >&2
  exit 1
}

[[ -f "$CONFIG" ]] || die "missing $CONFIG"

read_config() {
  python3 - "$CONFIG" "$1" <<'PY'
import sys, yaml
cfg = yaml.safe_load(open(sys.argv[1])) or {}
val = cfg.get(sys.argv[2])
if val is None or str(val).strip() == "":
    sys.exit(1)
print(val)
PY
}

SERVER_IP="$(read_config server_ip)" || die "ip.yaml missing server_ip"
SERVER_PORT="$(read_config server_port)" || die "ip.yaml missing server_port"
CLIENT_IP="$(read_config client_ip)" || die "ip.yaml missing client_ip"
CLIENT_PORT="$(read_config client_port)" || die "ip.yaml missing client_port"

[[ "$SERVER_PORT" =~ ^[0-9]+$ ]] || die "invalid server_port: $SERVER_PORT"
[[ "$CLIENT_PORT" =~ ^[0-9]+$ ]] || die "invalid client_port: $CLIENT_PORT"

local_ips="$(hostname -I 2>/dev/null || true)"
if [[ " $local_ips " != *" $SERVER_IP "* ]]; then
  die "this host is not the server ($SERVER_IP); local addresses: ${local_ips:-none}"
fi

echo "setup: server ${SERVER_IP}:${SERVER_PORT}"
echo "setup: client ${CLIENT_IP}:${CLIENT_PORT}"

REMOTE_B64=$(base64 << 'REMOTE' | tr -d '\n'
#!/bin/bash
set -euo pipefail

if [[ -f /etc/debian_version ]] && command -v apt-get >/dev/null 2>&1; then
	sudo env DEBIAN_FRONTEND=noninteractive apt-get update
	sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		build-essential \
		ca-certificates \
		cmake \
		curl \
		libssl-dev \
		pkg-config
elif command -v dnf >/dev/null 2>&1; then
	sudo dnf install -y \
		ca-certificates \
		cmake \
		curl \
		gcc \
		gcc-c++ \
		make \
		openssl-devel \
		perl \
		pkgconf-pkg-config
else
	echo "setup: client must be Debian/Ubuntu (apt-get) or TencentOS/RHEL (dnf)" >&2
	exit 1
fi

RUSTUP_HOME=/usr/local/rustup
CARGO_HOME=/usr/local/cargo

if [[ ! -x $CARGO_HOME/bin/rustup ]]; then
	curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | \
		sudo env RUSTUP_HOME="$RUSTUP_HOME" CARGO_HOME="$CARGO_HOME" \
		sh -s -- -y --default-toolchain stable --profile minimal --no-modify-path
fi

if [[ ! -x $CARGO_HOME/bin/oha ]]; then
	sudo env RUSTUP_HOME="$RUSTUP_HOME" CARGO_HOME="$CARGO_HOME" PATH="$CARGO_HOME/bin:$PATH" \
		"$CARGO_HOME/bin/cargo" install oha --features http3
fi

sudo tee /etc/profile.d/bourne-rust.sh >/dev/null << 'EOF'
export RUSTUP_HOME=/usr/local/rustup
export CARGO_HOME=/usr/local/cargo
case ":$PATH:" in
	*":/usr/local/cargo/bin:"*) ;;
	*) export PATH="/usr/local/cargo/bin:${PATH}" ;;
esac
EOF
sudo chmod 644 /etc/profile.d/bourne-rust.sh

for tool in rustup cargo rustc rustdoc oha; do
	if [[ ! -x $CARGO_HOME/bin/$tool ]]; then
		continue
	fi
	sudo tee "/usr/local/bin/$tool" >/dev/null << EOF
#!/bin/sh
export RUSTUP_HOME=/usr/local/rustup
export CARGO_HOME=/usr/local/cargo
export PATH="/usr/local/cargo/bin:\$PATH"
exec "$CARGO_HOME/bin/$tool" "\$@"
EOF
	sudo chmod 755 "/usr/local/bin/$tool"
done

sudo chmod -R a+rX "$RUSTUP_HOME" "$CARGO_HOME"
sudo mkdir -p "$CARGO_HOME/registry" "$CARGO_HOME/git"
sudo chmod -R a+rwX "$CARGO_HOME/registry" "$CARGO_HOME/git"

export RUSTUP_HOME CARGO_HOME
export PATH="$CARGO_HOME/bin:$PATH"

echo "setup: client $(hostname) ready"
echo "  rustc: $(rustc --version)"
echo "  cargo: $(cargo --version)"
echo "  oha:   $(oha --version)"
REMOTE
)

SSH_OPTS=(-p "$CLIENT_PORT" -o StrictHostKeyChecking=accept-new -o BatchMode=yes)
if [[ -t 0 ]]; then
  SSH_OPTS+=(-t)
fi

echo "setup: installing rust and oha on client"
ssh "${SSH_OPTS[@]}" "$CLIENT_IP" \
  "f=\$(mktemp) && printf '%s\n' '$REMOTE_B64' | base64 -d > \"\$f\" && { bash \"\$f\"; rc=\$?; rm -f \"\$f\"; exit \$rc; }"
echo "setup: done"
