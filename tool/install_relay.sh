#!/bin/sh
# Conest relay installer.
#
#   curl -fsSL https://github.com/glitch-228/conest/releases/latest/download/install-relay.sh | sh
#   wget -qO- https://github.com/glitch-228/conest/releases/latest/download/install-relay.sh | sh
#
# Asks before each step (answers come from the terminal even when the
# script itself is piped in). `--yes` takes every default; see --help.
#
# What it can do, each step optional:
#   - download the relay (and its supervisor) for this machine, checking the
#     signed release manifest and every file's SHA-256;
#   - create a system account and folders for it;
#   - open its port in ufw or firewalld;
#   - install it as a systemd service: the supervisor (signed automatic
#     updates in a maintenance hour, rollback when a new version fails its
#     health check) or the relay alone;
#   - start it, check it answers, and print what to add in Conest.
# Run it again to upgrade, or with --uninstall to remove it.

set -eu

REPO="glitch-228/conest"
# Filled in when the release is published; --release-key overrides it.
RELEASE_PUBLIC_KEY="@RELEASE_PUBLIC_KEY@"

CHANNEL="stable"
PORT="7667"
BIND_HOST="0.0.0.0"
SERVICE_USER="conest-relay"
DATA_DIR="/var/lib/conest-relay"
BUNDLE_DIR="/opt/conest-relay"
MAINTENANCE_HOUR="3"
# Hidden address (M38-A): TLS on 443 with a WebSocket on a secret path and a
# decoy web site, when a domain and a certificate are given.
DOMAIN=""
TLS_CERT=""
TLS_KEY=""
NO_HIDDEN=0
# Borrowed handshake (M38 S1): 443 plays a real site's TLS handshake instead
# of serving a web site of its own (one or the other on 443).
BORROW=""
BORROW_ADDRESS=""
# Who reaches the plain port (7667): public (today's behaviour), or loopback
# once 443 works (M38 S2).
PLAIN="public"
BLOBS=""
WS_PATH=""
ASSUME_YES=0
MODE="install"
TAG=""
WORK=""

say() { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Conest relay installer

  --yes                 take every default without asking
  --channel stable|nightly
  --port N              (default 7667)
  --bind HOST           address to listen on (default 0.0.0.0)
  --user NAME           service account (default conest-relay)
  --data-dir PATH       (default /var/lib/conest-relay)
  --bundle-dir PATH     (default /opt/conest-relay)
  --maintenance-hour H  hour (UTC, 0-23) updates may restart it (default 3)
  --domain NAME         the server's domain: also serve on 443 as an ordinary
                        web site that hides the relay (needs a certificate)
  --cert PEM --key PEM  the certificate and key for that domain (default:
                        Let's Encrypt's /etc/letsencrypt/live/NAME)
  --no-hidden           keep 7667 only
  --borrow SITE         play the TLS handshake of a real site (SITE or
                        SITE:PORT, say www.bing.com) on 443 instead: a
                        censor or a prober sees that site; Conest clients
                        prove themselves right after it. Not together with
                        --domain. Pick a large TLS 1.3 site, in your hosting
                        provider's network if there is one.
  --borrow-address IP   the IPv4 or IPv6 address clients are told for it, so
                        they never look up this server's name (default: this
                        server's public address)
  --plain public|loopback  who may reach the plain port 7667 (default
                        public). loopback closes it to the world once 443 or
                        --borrow works: apps from before the hidden
                        addresses (stable v0.4.2 and older) then cannot use
                        this relay
  --blobs               let the relay hold encrypted file blocks (uses disk;
                        off by default)
  --tag TAG             a specific release instead of the newest
  --release-key BASE64  the release signing key (if this copy has none)
  --uninstall           stop and remove the service (keeps the data)
  --help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
  --yes | -y) ASSUME_YES=1 ;;
  --channel) CHANNEL="${2:?}"; shift ;;
  --port) PORT="${2:?}"; shift ;;
  --bind) BIND_HOST="${2:?}"; shift ;;
  --user) SERVICE_USER="${2:?}"; shift ;;
  --data-dir) DATA_DIR="${2:?}"; shift ;;
  --bundle-dir) BUNDLE_DIR="${2:?}"; shift ;;
  --maintenance-hour) MAINTENANCE_HOUR="${2:?}"; shift ;;
  --tag) TAG="${2:?}"; shift ;;
  --release-key) RELEASE_PUBLIC_KEY="${2:?}"; shift ;;
  --domain) DOMAIN="${2:?}"; shift ;;
  --cert) TLS_CERT="${2:?}"; shift ;;
  --key) TLS_KEY="${2:?}"; shift ;;
  --no-hidden) NO_HIDDEN=1 ;;
  --borrow) BORROW="${2:?}"; shift ;;
  --borrow-address) BORROW_ADDRESS="${2:?}"; shift ;;
  --plain) PLAIN="${2:?}"; shift ;;
  --blobs) BLOBS=1 ;;
  --uninstall) MODE="uninstall" ;;
  --help | -h)
    usage
    exit 0
    ;;
  *) die "unknown option $1 (see --help)" ;;
  esac
  shift
done

# Answers come from the terminal: stdin is this script when piped.
TTY=""
if [ "$ASSUME_YES" -eq 0 ]; then
  if (exec </dev/tty) 2>/dev/null; then
    TTY=/dev/tty
  else
    die "no terminal to ask on: run with --yes (and options) instead"
  fi
fi

# ask "question" default(y|n) -> 0 for yes
ask() {
  if [ "$ASSUME_YES" -eq 1 ]; then
    [ "$2" = y ]
    return
  fi
  if [ "$2" = y ]; then hint="Y/n"; else hint="y/N"; fi
  while :; do
    printf '%s [%s] ' "$1" "$hint" >&2
    read -r answer <"$TTY" || answer=""
    case "${answer:-$2}" in
    y | Y | yes | YES) return 0 ;;
    n | N | no | NO) return 1 ;;
    esac
  done
}

# ask_value "question" default -> prints the answer
ask_value() {
  if [ "$ASSUME_YES" -eq 1 ]; then
    printf '%s' "$2"
    return
  fi
  printf '%s [%s] ' "$1" "$2" >&2
  read -r answer <"$TTY" || answer=""
  printf '%s' "${answer:-$2}"
}

need() { command -v "$1" >/dev/null 2>&1; }

fetch() { # url file
  if need curl; then
    curl -fsSL --proto '=https' --tlsv1.2 -o "$2" "$1"
  elif need wget; then
    wget -q --https-only -O "$2" "$1"
  else
    die "curl or wget is needed"
  fi
}

as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif need sudo; then
    sudo "$@"
  else
    die "this step needs root (run as root, or install sudo)"
  fi
}

cleanup() { [ -n "$WORK" ] && rm -rf "$WORK"; }
trap cleanup EXIT INT TERM

# A value that is safe to write into a root-run script or a config file:
# plain path characters only.
safe_value() {
  case "$1" in
  '' | *[!A-Za-z0-9._/@:+-]*) return 1 ;;
  esac
}

# shq VALUE -> VALUE quoted for sh
shq() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

valid_port() {
  case "$1" in
  '' | *[!0-9]*) return 1 ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# --- Uninstall ---------------------------------------------------------------
if [ "$MODE" = uninstall ]; then
  step "Removing the Conest relay service"
  if need systemctl && [ -f /etc/systemd/system/conest-relay.service ]; then
    as_root systemctl disable --now conest-relay.service || true
    as_root rm -f /etc/systemd/system/conest-relay.service
    as_root systemctl daemon-reload
    say "Service removed."
  else
    say "No conest-relay service found."
  fi
  if ask "Also delete the program files in $BUNDLE_DIR?" n; then
    as_root rm -rf "$BUNDLE_DIR"
  fi
  if ask "Also delete the relay's identity and stored messages in $DATA_DIR? (Contacts will see a different relay.)" n; then
    as_root rm -rf "$DATA_DIR"
  fi
  exit 0
fi

# --- This machine -------------------------------------------------------------
step "Checking this machine"
[ "$(uname -s)" = Linux ] || die "this installer is for Linux servers"
case "$(uname -m)" in
x86_64 | amd64) ARCH="x64" ;;
aarch64 | arm64) ARCH="arm64" ;;
*) die "no relay build for $(uname -m) yet" ;;
esac
need sha256sum || die "sha256sum is needed"
need base64 || die "base64 is needed"
INIT="none"
if need systemctl && [ -d /run/systemd/system ]; then INIT="systemd"; fi
say "Linux $ARCH, service manager: $INIT"

case "$RELEASE_PUBLIC_KEY" in
@*@ | "")
  die "this copy has no release key: download install-relay.sh from a Conest release, or pass --release-key"
  ;;
esac

if [ "$ASSUME_YES" -eq 0 ]; then
  CHANNEL=$(ask_value "Release channel (stable or nightly)" "$CHANNEL")
fi
case "$CHANNEL" in
stable | nightly) ;;
*) die "channel must be stable or nightly" ;;
esac

# --- Download and verify ------------------------------------------------------
step "Downloading the relay ($CHANNEL)"
WORK=$(mktemp -d)
if [ -n "$TAG" ]; then
  BASE="https://github.com/$REPO/releases/download/$TAG"
elif [ "$CHANNEL" = stable ]; then
  BASE="https://github.com/$REPO/releases/latest/download"
else
  fetch "https://api.github.com/repos/$REPO/releases?per_page=20" "$WORK/releases.json"
  # The newest pre-release that carries a manifest.
  BASE=$(tr ',' '\n' <"$WORK/releases.json" |
    sed -n 's#.*"browser_download_url": *"\(https://github.com/'"$REPO"'/releases/download/[^"]*-nightly[^"]*\)/RELEASE-MANIFEST.json".*#\1#p' |
    head -n 1)
  [ -n "$BASE" ] || die "no nightly release found"
fi
fetch "$BASE/RELEASE-MANIFEST.json" "$WORK/RELEASE-MANIFEST.json"
fetch "$BASE/RELEASE-MANIFEST.ed25519.sig" "$WORK/RELEASE-MANIFEST.ed25519.sig"

# The manifest's Ed25519 signature: openssl 3 when present; otherwise the
# supervisor checks it (below) before anything runs.
SIGNATURE_CHECKED=0
if need openssl && openssl version 2>/dev/null | grep -q '^OpenSSL 3'; then
  # A raw Ed25519 key wrapped as SubjectPublicKeyInfo (fixed 12-byte prefix).
  {
    printf '\060\052\060\005\006\003\053\145\160\003\041\000'
    printf '%s' "$RELEASE_PUBLIC_KEY" | base64 -d
  } >"$WORK/key.der"
  base64 -d <"$WORK/RELEASE-MANIFEST.ed25519.sig" >"$WORK/manifest.sig"
  if openssl pkeyutl -verify -pubin -inkey "$WORK/key.der" -keyform DER \
    -rawin -in "$WORK/RELEASE-MANIFEST.json" -sigfile "$WORK/manifest.sig" >/dev/null 2>&1; then
    SIGNATURE_CHECKED=1
    say "Release manifest signature: valid."
  else
    die "the release manifest's signature does not match the Conest release key"
  fi
fi

TAG_NAME=$(sed -n 's/.*"tagName": *"\([^"]*\)".*/\1/p' "$WORK/RELEASE-MANIFEST.json" | head -n 1)
[ -n "$TAG_NAME" ] || die "the release manifest has no tag"
say "Release: $TAG_NAME"

# asset_hash NAME -> its sha256 in the manifest
asset_hash() {
  # One asset per line (the manifest is pretty-printed).
  tr -d '\n\r' <"$WORK/RELEASE-MANIFEST.json" | tr '{' '\n' |
    grep "\"name\": *\"$1\"" |
    sed -n 's/.*"sha256": *"\([0-9a-f]\{64\}\)".*/\1/p' |
    head -n 1
}

download_asset() { # name target
  expected=$(asset_hash "$1")
  [ -n "$expected" ] || die "$1 is not in this release (no $ARCH build?)"
  fetch "$BASE/$1" "$WORK/$1"
  actual=$(sha256sum "$WORK/$1" | cut -d' ' -f1)
  [ "$actual" = "$expected" ] || die "$1 does not match the release manifest"
  cp "$WORK/$1" "$2"
  chmod 0755 "$2"
}

RELAY_ASSET="conest_relay-linux-$ARCH-$TAG_NAME"
SUPERVISOR_ASSET="conest_relay_supervisor-linux-$ARCH-$TAG_NAME"
download_asset "$RELAY_ASSET" "$WORK/conest_relay"
download_asset "$SUPERVISOR_ASSET" "$WORK/conest_relay_supervisor"
if [ "$SIGNATURE_CHECKED" -eq 0 ]; then
  # Without openssl 3 the hashes above are only as good as the manifest:
  # the supervisor verifies its signature with the embedded key.
  "$WORK/conest_relay_supervisor" verify-manifest \
    --manifest "$WORK/RELEASE-MANIFEST.json" \
    --signature "$WORK/RELEASE-MANIFEST.ed25519.sig" \
    --release-public-key "$RELEASE_PUBLIC_KEY" ||
    die "the release manifest's signature does not match the Conest release key"
  say "Release manifest signature: valid."
fi
say "Downloaded and checked."

# --- Settings -----------------------------------------------------------------
step "Settings"
if [ "$ASSUME_YES" -eq 0 ]; then
  PORT=$(ask_value "Port to listen on (TCP and UDP)" "$PORT")
  BIND_HOST=$(ask_value "Address to listen on (0.0.0.0 = all)" "$BIND_HOST")
fi
valid_port "$PORT" || die "not a port: $PORT"
case "$PLAIN" in
public | loopback) ;;
*) die "--plain takes public or loopback, not $PLAIN" ;;
esac

# --- Hidden address on 443 ------------------------------------------------------
# On when a domain with a certificate is at hand: the relay then also answers
# on 443 as an ordinary web site, and Conest reaches it through a WebSocket
# on a secret path (blocking it means blocking a web site).
HIDDEN=0
if [ "$NO_HIDDEN" -eq 0 ]; then
  if [ -z "$DOMAIN" ] && [ "$ASSUME_YES" -eq 0 ] && [ -z "$BORROW" ]; then
    DOMAIN=$(ask_value "Domain name of this server, to also serve on 443 hidden as a web site (empty = skip)" "")
  fi
  if [ -n "$DOMAIN" ]; then
    case "$DOMAIN" in
    *[!A-Za-z0-9.-]* | .* | *..*) die "not a domain name: $DOMAIN" ;;
    esac
    safe_value "$DOMAIN" || die "not a usable domain name: $DOMAIN"
    LE_DIR="/etc/letsencrypt/live/$DOMAIN"
    if [ -z "$TLS_CERT" ] && as_root test -r "$LE_DIR/fullchain.pem"; then
      TLS_CERT="$LE_DIR/fullchain.pem"
      TLS_KEY="$LE_DIR/privkey.pem"
    fi
    if [ -n "$TLS_CERT" ] || [ -n "$TLS_KEY" ]; then
      if ! safe_value "$TLS_CERT" || ! safe_value "$TLS_KEY"; then
        die "the certificate and key paths may only use letters, digits and . _ / @ : + -"
      fi
    fi
    safe_value "$DATA_DIR" || die "the data directory may only use letters, digits and . _ / @ : + -"
    if [ -n "$TLS_CERT" ] && [ -n "$TLS_KEY" ] &&
      as_root test -r "$TLS_CERT" && as_root test -r "$TLS_KEY"; then
      HIDDEN=1
    else
      say "No certificate for $DOMAIN yet, so 443 is skipped. To get one:"
      say "  certbot certonly --standalone -d $DOMAIN      (or use acme.sh / your web server's ACME client)"
      say "then run this installer again with --domain $DOMAIN"
      say "(or --cert FULLCHAIN.pem --key PRIVKEY.pem)."
    fi
  fi
fi

# --- Borrowed handshake on 443 ----------------------------------------------------
# 443 plays the TLS handshake of a real site: the relay forwards every
# connection to it, and only a client that knows the relay's key is let in
# (a prober sees the site). Its address is an IP literal, so no lookup of
# this server's own name comes before the disguised handshake.
BORROWED=0
BORROW_SITE=""
BORROW_HOST=""
if [ -n "$BORROW" ]; then
  [ "$HIDDEN" -eq 0 ] || die "443 is either a hidden web site (--domain) or a borrowed handshake (--borrow), not both"
  case "$BORROW" in
  *[!A-Za-z0-9.:-]* | "" | .* | *..*) die "not a site name: $BORROW" ;;
  esac
  case "$BORROW" in
  *:*) BORROW_SITE="$BORROW" ;;
  *) BORROW_SITE="$BORROW:443" ;;
  esac
  BORROW_HOST="${BORROW_SITE%:*}"
  case "$BORROW_HOST" in
  *.*) ;;
  *) die "the borrowed site needs a dotted name, like www.example.com: $BORROW_HOST" ;;
  esac
  if [ -z "$BORROW_ADDRESS" ] && need curl; then
    BORROW_ADDRESS=$(curl -fsS https://api.ipify.org 2>/dev/null || true)
  fi
  [ -n "$BORROW_ADDRESS" ] || BORROW_ADDRESS=$(ask_value "This server's public IP address (IPv4 or IPv6), told to Conest clients" "")
  case "$BORROW_ADDRESS" in
  "" | *[!0-9A-Fa-f:.]*) die "the address for --borrow must be an IPv4 or IPv6 literal, not a name: $BORROW_ADDRESS" ;;
  esac
  safe_value "$DATA_DIR" || die "the data directory may only use letters, digits and . _ / @ : + -"
  BORROWED=1
fi
PORT443=0
if [ "$HIDDEN" -eq 1 ] || [ "$BORROWED" -eq 1 ]; then PORT443=1; fi
if [ "$PLAIN" = loopback ] && [ "$PORT443" -eq 0 ]; then
  die "--plain loopback needs 443 first (--domain with a certificate, or --borrow)"
fi

# --- File blobs -----------------------------------------------------------------
# Off by default: they use disk. With --yes only --blobs turns them on.
if [ -z "$BLOBS" ]; then
  BLOBS=0
  if ask "Let this relay hold encrypted file blocks for a day, so files reach contacts who are offline? (Uses disk, up to 1 GiB.)" n; then
    BLOBS=1
  fi
fi

# --- Account and folders --------------------------------------------------------
USE_ACCOUNT=0
if ask "Run it as its own system account ($SERVICE_USER) instead of root?" y; then
  USE_ACCOUNT=1
  if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    if need useradd; then
      as_root useradd --system --home-dir "$DATA_DIR" --no-create-home \
        --shell /usr/sbin/nologin "$SERVICE_USER"
    elif need adduser; then
      as_root adduser -S -D -H -h "$DATA_DIR" -s /sbin/nologin "$SERVICE_USER"
    else
      die "cannot create a system account (no useradd or adduser)"
    fi
  fi
fi
as_root mkdir -p "$DATA_DIR" "$BUNDLE_DIR"
as_root install -m 0755 "$WORK/conest_relay" "$BUNDLE_DIR/conest_relay"
as_root install -m 0755 "$WORK/conest_relay_supervisor" "$BUNDLE_DIR/conest_relay_supervisor"
if [ "$USE_ACCOUNT" -eq 1 ]; then
  as_root chown -R "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR" "$BUNDLE_DIR"
  as_root chmod 0700 "$DATA_DIR"
fi
say "Installed in $BUNDLE_DIR; data in $DATA_DIR."

if [ "$BLOBS" -eq 1 ]; then
  CONF="$DATA_DIR/relay.conf"
  if ! as_root test -f "$CONF" || ! as_root grep -q '^blob-max-bytes' "$CONF"; then
    as_root tee -a "$CONF" >/dev/null <<CONF
blob-max-bytes = 4194304
CONF
  fi
  say "File blobs on (settings in $CONF)."
fi

if [ "$HIDDEN" -eq 1 ]; then
  # The relay reads its certificate at start: keep a copy it may read (the
  # original is root's), refreshed when the certificate renews.
  CERT_OWNER=root
  [ "$USE_ACCOUNT" -eq 1 ] && CERT_OWNER="$SERVICE_USER"
  as_root mkdir -p "$DATA_DIR/tls"
  as_root install -m 0600 -o "$CERT_OWNER" "$TLS_CERT" "$DATA_DIR/tls/fullchain.pem"
  as_root install -m 0600 -o "$CERT_OWNER" "$TLS_KEY" "$DATA_DIR/tls/privkey.pem"
  if [ -d /etc/letsencrypt/renewal-hooks/deploy ] && [ "$TLS_CERT" = "$LE_DIR/fullchain.pem" ]; then
    as_root tee /etc/letsencrypt/renewal-hooks/deploy/conest-relay.sh >/dev/null <<HOOK
#!/bin/sh
# Refresh the Conest relay's copy of the certificate and restart it.
install -m 0600 -o $(shq "$CERT_OWNER") $(shq "$TLS_CERT") $(shq "$DATA_DIR/tls/fullchain.pem")
install -m 0600 -o $(shq "$CERT_OWNER") $(shq "$TLS_KEY") $(shq "$DATA_DIR/tls/privkey.pem")
systemctl restart conest-relay.service
HOOK
    as_root chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/conest-relay.sh
  fi
  # relay.conf is the relay's settings file; keep what is there.
  CONF="$DATA_DIR/relay.conf"
  if ! as_root test -f "$CONF" || ! as_root grep -q '^tls-bind' "$CONF"; then
    WS_PATH=$(head -c 24 /dev/urandom | base64 | tr '+/' 'ab' | tr -d '=\n' | head -c 24)
    as_root tee -a "$CONF" >/dev/null <<CONF
tls-bind = 0.0.0.0:443
tls-cert = $DATA_DIR/tls/fullchain.pem
tls-key = $DATA_DIR/tls/privkey.pem
ws-path = $WS_PATH
public-host = $DOMAIN
CONF
  else
    WS_PATH=$(as_root sed -n 's/^ws-path *= *//p' "$CONF" | head -n 1)
  fi
  as_root chown "$CERT_OWNER:$CERT_OWNER" "$CONF" 2>/dev/null || as_root chown "$CERT_OWNER" "$CONF"
  say "Hidden address on 443 set up for $DOMAIN (settings in $CONF)."
fi

if [ "$BORROWED" -eq 1 ]; then
  CERT_OWNER=root
  [ "$USE_ACCOUNT" -eq 1 ] && CERT_OWNER="$SERVICE_USER"
  CONF="$DATA_DIR/relay.conf"
  if ! as_root test -f "$CONF" || ! as_root grep -q '^borrow-bind' "$CONF"; then
    as_root tee -a "$CONF" >/dev/null <<CONF
borrow-bind = 0.0.0.0:443
borrow-site = $BORROW_SITE
borrow-address = $BORROW_ADDRESS
CONF
  fi
  as_root chown "$CERT_OWNER:$CERT_OWNER" "$CONF" 2>/dev/null || as_root chown "$CERT_OWNER" "$CONF"
  say "Borrowed handshake on 443 set up: it plays $BORROW_SITE (settings in $CONF)."
fi

# --- Firewall -----------------------------------------------------------------
# Decide from the listener mode that was actually enabled, not the requested
# mode: a failed 443 check keeps the safe public fallback available.
EFFECTIVE_PLAIN=public
configure_firewall() {
  if need ufw && as_root ufw status 2>/dev/null | grep -q 'Status: active'; then
    if ask "Open port $PORT (TCP and UDP) in ufw?" y; then
      if [ "$EFFECTIVE_PLAIN" = public ]; then
        as_root ufw allow "$PORT/tcp"
        as_root ufw allow "$PORT/udp"
      fi
      if [ "$PORT443" -eq 1 ]; then as_root ufw allow 443/tcp; fi
    fi
  elif need firewall-cmd && as_root firewall-cmd --state >/dev/null 2>&1; then
    if ask "Open port $PORT (TCP and UDP) in firewalld?" y; then
      if [ "$EFFECTIVE_PLAIN" = public ]; then
        as_root firewall-cmd --permanent --add-port="$PORT/tcp"
        as_root firewall-cmd --permanent --add-port="$PORT/udp"
      fi
      if [ "$PORT443" -eq 1 ]; then as_root firewall-cmd --permanent --add-port=443/tcp; fi
      as_root firewall-cmd --reload
    fi
  else
    say "No ufw or firewalld running: make sure port $PORT (TCP and UDP) is reachable, including in your provider's firewall."
    if [ "$PORT443" -eq 1 ]; then say "Also 443 (TCP), for the hidden address."; fi
  fi
}

# --- Service --------------------------------------------------------------------
if [ "$INIT" != systemd ]; then
  configure_firewall
  say "No systemd here: start it yourself with"
  say "  $BUNDLE_DIR/conest_relay $BIND_HOST:$PORT --identity-seed-path $DATA_DIR/relay-identity.seed --database-path $DATA_DIR/relay.sqlite3"
  exit 0
fi

step "Service"
USER_OPTION=""
[ "$USE_ACCOUNT" -eq 1 ] && USER_OPTION="--service-user $SERVICE_USER"
if ask "Install the supervisor (signed automatic updates, with rollback)? Otherwise the relay runs on its own." y; then
  if [ "$ASSUME_YES" -eq 0 ]; then
    MAINTENANCE_HOUR=$(ask_value "Hour (UTC, 0-23) updates may restart it" "$MAINTENANCE_HOUR")
  fi
  # shellcheck disable=SC2086
  as_root "$BUNDLE_DIR/conest_relay_supervisor" install \
    --data-dir "$DATA_DIR" --bundle-dir "$BUNDLE_DIR" \
    --bind "$BIND_HOST:$PORT" --channel "$CHANNEL" \
    --manifest-url "github:$REPO" \
    --release-public-key "$RELEASE_PUBLIC_KEY" \
    --maintenance-hour "$MAINTENANCE_HOUR" $USER_OPTION
else
  RELAY_ID_FILE="$DATA_DIR/relay-id"
  if ! as_root test -s "$RELAY_ID_FILE"; then
    printf 'relay-%s' "$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')" |
      as_root tee "$RELAY_ID_FILE" >/dev/null
  fi
  RELAY_ID=$(as_root cat "$RELAY_ID_FILE")
  UNIT_USER=""
  [ "$USE_ACCOUNT" -eq 1 ] && UNIT_USER="User=$SERVICE_USER
Group=$SERVICE_USER
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$DATA_DIR"
  # The right to bind 443 only when the relay serves TLS there.
  [ "$PORT443" -eq 1 ] && UNIT_USER="$UNIT_USER
AmbientCapabilities=CAP_NET_BIND_SERVICE"
  as_root tee /etc/systemd/system/conest-relay.service >/dev/null <<EOF
[Unit]
Description=Conest Relay
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=$BUNDLE_DIR/conest_relay $BIND_HOST:$PORT --relay-id $RELAY_ID --identity-seed-path $DATA_DIR/relay-identity.seed --database-path $DATA_DIR/relay.sqlite3
Restart=always
RestartSec=3
$UNIT_USER

[Install]
WantedBy=multi-user.target
EOF
  as_root systemctl daemon-reload
  as_root systemctl enable --now conest-relay.service
fi

# --- Check ------------------------------------------------------------------------
step "Checking it answers"
HEALTH=""
i=0
while [ $i -lt 20 ]; do
  if need curl; then
    HEALTH=$(curl -fsS "http://127.0.0.1:$PORT/health" 2>/dev/null || true)
  else
    HEALTH=$(wget -qO- "http://127.0.0.1:$PORT/health" 2>/dev/null || true)
  fi
  [ -n "$HEALTH" ] && break
  i=$((i + 1))
  sleep 1
done
[ -n "$HEALTH" ] || die "the relay does not answer on port $PORT (see: journalctl -u conest-relay)"
KEY=$(printf '%s' "$HEALTH" | sed -n 's/.*"identity_public_key": *"\([^"]*\)".*/\1/p')
ID=$(printf '%s' "$HEALTH" | sed -n 's/.*"relay_id": *"\([^"]*\)".*/\1/p')
VERSION=$(printf '%s' "$HEALTH" | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p')

# --- The plain port, closed to the world (M38 S2) ---------------------------------
# Only after 443 is seen to answer here: a relay whose only way in is broken
# is of no use. The relay keeps the port on loopback (this check, a local web
# server); everything else reaches it through 443.
PLAIN_NONE=0
if [ "$PLAIN" = loopback ]; then
  TESTED=1
  if [ "$BORROWED" -eq 1 ]; then
    if need openssl; then
      printf '' | openssl s_client -connect 127.0.0.1:443 -servername "$BORROW_HOST" 2>/dev/null |
        grep -q 'BEGIN CERTIFICATE' || TESTED=0
    else
      TESTED=2
    fi
  else
    if need curl; then
      curl -ksS -o /dev/null --max-time 10 --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/" 2>/dev/null || TESTED=0
    else
      TESTED=2
    fi
  fi
  if [ "$TESTED" -eq 1 ]; then
    CONF="$DATA_DIR/relay.conf"
    if ! as_root grep -q '^plain' "$CONF"; then
      printf 'plain = loopback\n' | as_root tee -a "$CONF" >/dev/null
    fi
    as_root systemctl restart conest-relay.service
    sleep 2
    PLAIN_NONE=1
    EFFECTIVE_PLAIN=loopback
    say "The plain port $PORT is now open to this server only; 443 answers."
  elif [ "$TESTED" -eq 2 ]; then
    say "Cannot check 443 here (no openssl or curl): the plain port stays public. Add 'plain = loopback' to $DATA_DIR/relay.conf yourself once 443 works, and restart."
  else
    say "443 did not answer on this server: the plain port stays public. Fix 443 (see: journalctl -u conest-relay), then run this installer again with --plain loopback."
  fi
fi

configure_firewall

DEFAULT_ADDRESS="$BORROW_ADDRESS"
if [ -z "$DEFAULT_ADDRESS" ]; then
  DEFAULT_ADDRESS=$( (need curl && curl -fsS https://api.ipify.org 2>/dev/null) || hostname -f 2>/dev/null || hostname)
fi
ADDRESS=$(ask_value "This server's public address or domain (as Conest should reach it)" "$DEFAULT_ADDRESS")
LINK="conest-relay://$ADDRESS:$PORT?id=$ID&key=$(printf '%s' "$KEY" | sed 's/+/%2B/g; s#/#%2F#g; s/=/%3D/g')"

step "Done"
say "Conest relay $VERSION is running."
say "  Address:      $ADDRESS:$PORT"
say "  Relay id:     $ID"
say "  Identity key: $KEY"
say ""
if [ "$HIDDEN" -eq 1 ]; then
  if [ -n "$WS_PATH" ]; then
    HIDDEN_URL="wss://$DOMAIN/$WS_PATH"
    LINK="$LINK&wss=$(printf '%s' "$HIDDEN_URL" | sed 's#:#%3A#g; s#/#%2F#g')"
    say "  Hidden:       $HIDDEN_URL"
    say "                (secret: on 443 the relay looks like an ordinary web site;"
    say "                 share this only with people who should use the relay)"
  else
    say "  Hidden:       on 443; the relay made its own secret path (see its log:"
    say "                journalctl -u conest-relay | grep 'WebSocket path')"
  fi
fi
if [ "$BORROWED" -eq 1 ]; then
  case "$BORROW_ADDRESS" in
  *:*) BORROW_URL="borrowed://[$BORROW_ADDRESS]:443/$BORROW_HOST" ;;
  *) BORROW_URL="borrowed://$BORROW_ADDRESS:443/$BORROW_HOST" ;;
  esac
  LINK="$LINK&borrowed=$(printf '%s' "$BORROW_URL" | sed 's#:#%3A#g; s#/#%2F#g; s#\[#%5B#g; s#\]#%5D#g')"
  say "  Borrowed:     $BORROW_URL"
  say "                (on 443 the relay plays $BORROW_HOST; it works for people"
  say "                 who have the relay's key from this link)"
fi
[ "$PLAIN_NONE" -eq 1 ] && LINK="$LINK&plain=none"
say "In Conest: Settings > Relays > Add from link, and paste:"
say "  $LINK"
if need qrencode; then
  qrencode -t ANSIUTF8 "$LINK"
else
  say "(Install qrencode to show it as a QR code.)"
fi
say ""
say "Logs: journalctl -u conest-relay -f"
say "Remove: run this installer again with --uninstall"
