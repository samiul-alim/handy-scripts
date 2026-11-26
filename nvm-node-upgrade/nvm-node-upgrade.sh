#!/usr/bin/env bash
#
# nvm-node-upgrade.sh
#
# Upgrade the installed Node.js to the latest release of the SAME major
# version, using nvm. Never crosses a major version (22.x -> 22.latest only).
#
# Behaviour:
#   - Node.js not found                  -> message, skip (exit 0)
#   - Node.js found but not nvm-managed  -> message, exit (exit 0)
#   - Already on latest of its major     -> no Node.js change, Yarn step runs
#   - Newer release available            -> install via nvm, Yarn step runs
#   - Network / nvm / install failure    -> error message (exit 1)
#
# Yarn step (on the resulting Node.js version):
#   - `yarn --version` works             -> nothing to do
#   - Node.js < 25                       -> corepack enable (corepack is bundled)
#   - Node.js >= 25                      -> npm install -g corepack
#                                           corepack enable
#                                           corepack install -g yarn@stable
#   - Verified again with `yarn --version`; failure -> exit 1
#
# Usage:
#   ./nvm-node-upgrade.sh            # upgrade Node.js + ensure Yarn
#   ./nvm-node-upgrade.sh --check    # only report, change nothing
#   ./nvm-node-upgrade.sh --help
#
# Works on macOS and Linux (bash 3.2+).

# NOTE: no `set -e` / `set -u` on purpose: nvm.sh is not safe under them.

CHECK_ONLY=0

log()  { printf '%s\n' "$*"; }
err()  { printf 'ERROR: %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: nvm-node-upgrade.sh [--check] [--help]

  --check   Show whether an upgrade is available and whether Yarn is active;
            do not install anything.
  --help    Show this help.

Upgrades Node.js to the latest release within the same major version, using nvm,
then makes sure Yarn is active through corepack.
EOF
}

for arg in "$@"; do
  case "$arg" in
    --check)   CHECK_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *)         err "Unknown option: $arg"; usage; exit 1 ;;
  esac
done

# Locate the nvm directory. Sets NVM_DIR; returns 1 if nvm is not installed.
find_nvm_dir() {
  local candidate
  for candidate in \
    "${NVM_DIR:-}" \
    "$HOME/.nvm" \
    "${XDG_CONFIG_HOME:-$HOME/.config}/nvm"; do
    if [ -n "$candidate" ] && [ -s "$candidate/nvm.sh" ]; then
      NVM_DIR="${candidate%/}"
      export NVM_DIR
      return 0
    fi
  done
  return 1
}

# Load nvm into this shell without activating any version.
load_nvm() {
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh" --no-use >/dev/null 2>&1
  command -v nvm >/dev/null 2>&1
}

# Succeeds if $1 (path to a node binary) lives inside the nvm directory.
is_nvm_path() {
  case "$1" in
    "$NVM_DIR"/versions/node/*/bin/node) return 0 ;;  # current nvm layout
    "$NVM_DIR"/v[0-9]*/bin/node)         return 0 ;;  # legacy nvm layout
    *)                                   return 1 ;;
  esac
}

# Succeeds if version $1 is strictly greater than $2 (both like v22.11.0).
version_gt() {
  local a="${1#v}" b="${2#v}" i x y
  local IFS=.
  # shellcheck disable=SC2206
  local av=($a) bv=($b)
  for i in 0 1 2; do
    x="${av[$i]:-0}"
    y="${bv[$i]:-0}"
    if [ "$x" -gt "$y" ]; then return 0; fi
    if [ "$x" -lt "$y" ]; then return 1; fi
  done
  return 1
}

# Print the active Yarn version, or nothing if Yarn is not usable.
# Runs from $HOME so a project's "packageManager" pin cannot interfere, and
# disables corepack's interactive download prompt so the script never blocks.
yarn_version() {
  (
    cd "$HOME" 2>/dev/null || cd /
    COREPACK_ENABLE_DOWNLOAD_PROMPT=0 yarn --version 2>/dev/null | head -n 1
  ) | grep -E '^[0-9]+\.[0-9]+' || true
}

# Switch this script's shell to Node.js version $1 (does not affect caller).
use_node() {
  nvm use --silent "$1" >/dev/null 2>&1 || return 1
  hash -r
}

# Report Yarn status for Node.js version $1 without changing anything.
report_yarn() {
  local ver="$1" major y
  major="${ver#v}"; major="${major%%.*}"
  if ! use_node "$ver"; then
    err "Could not switch to Node.js $ver to check Yarn."
    return 1
  fi
  y="$(yarn_version)"
  if [ -n "$y" ]; then
    log "Yarn $y is active on Node.js $ver."
  elif [ "$major" -ge 25 ]; then
    log "Yarn is not active on Node.js $ver. Would run: npm install -g corepack; corepack enable; corepack install -g yarn@stable"
  else
    log "Yarn is not active on Node.js $ver. Would run: corepack enable"
  fi
}

# Make sure Yarn is active for Node.js version $1. Returns 1 on failure.
ensure_yarn() {
  local ver="$1" major y
  major="${ver#v}"; major="${major%%.*}"

  log ""
  log "Checking Yarn on Node.js $ver..."
  if ! use_node "$ver"; then
    err "Could not switch to Node.js $ver to set up Yarn."
    return 1
  fi

  y="$(yarn_version)"
  if [ -n "$y" ]; then
    log "Yarn $y is already active. Nothing to do."
    return 0
  fi
  log "Yarn is not active. Setting it up through corepack..."

  if [ "$major" -ge 25 ]; then
    # Node.js 25+ no longer bundles corepack.
    if ! command -v corepack >/dev/null 2>&1; then
      log "Node.js $major does not bundle corepack. Running: npm install -g corepack"
      if ! npm install -g corepack; then
        err "npm install -g corepack failed."
        return 1
      fi
      hash -r
    fi
  elif ! command -v corepack >/dev/null 2>&1; then
    # Bundled since Node.js 14.19 / 16.9; very old versions lack it.
    log "corepack is not bundled with Node.js $ver. Running: npm install -g corepack"
    if ! npm install -g corepack; then
      err "npm install -g corepack failed."
      return 1
    fi
    hash -r
  fi

  log "Running: corepack enable"
  if ! corepack enable; then
    err "corepack enable failed."
    return 1
  fi
  hash -r

  if [ "$major" -ge 25 ]; then
    log "Running: corepack install -g yarn@stable"
    if ! COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack install -g yarn@stable; then
      err "corepack install -g yarn@stable failed."
      return 1
    fi
    hash -r
  fi

  y="$(yarn_version)"
  if [ -z "$y" ]; then
    err "Yarn is still not active after setup (yarn --version failed)."
    return 1
  fi
  log "Yarn $y is active."
  return 0
}

# ---------------------------------------------------------------------------
# 1. Detect Node.js
# ---------------------------------------------------------------------------
NODE_BIN="$(command -v node 2>/dev/null)"
CURRENT=""

if [ -n "$NODE_BIN" ]; then
  CURRENT="$(node -v 2>/dev/null)"
  if ! printf '%s' "$CURRENT" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
    err "Found node at $NODE_BIN but could not read its version (got: '${CURRENT:-nothing}')."
    exit 1
  fi
  log "Node.js $CURRENT found at $NODE_BIN"

  # -------------------------------------------------------------------------
  # 2. Must be nvm-managed
  # -------------------------------------------------------------------------
  if ! find_nvm_dir; then
    log "nvm is not installed on this machine, so Node.js $CURRENT was not installed with nvm."
    log "Skipping: this script only upgrades nvm-managed Node.js."
    exit 0
  fi
  if ! is_nvm_path "$NODE_BIN"; then
    log "Active node ($NODE_BIN) is not inside the nvm directory ($NVM_DIR)."
    log "Skipping: this script only upgrades nvm-managed Node.js."
    exit 0
  fi
  if ! load_nvm; then
    err "Could not load nvm from $NVM_DIR/nvm.sh."
    exit 1
  fi
else
  # node is not on PATH (e.g. non-interactive shell). nvm may still hold one.
  if find_nvm_dir && load_nvm; then
    DEFAULT_V="$(nvm version default 2>/dev/null)"
    if printf '%s' "$DEFAULT_V" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
      CURRENT="$DEFAULT_V"
      log "node is not on PATH, using nvm default version: $CURRENT"
    fi
  fi
  if [ -z "$CURRENT" ]; then
    log "Node.js not found on this machine. Skipping."
    exit 0
  fi
fi

# ---------------------------------------------------------------------------
# 3. Find the newest release in the same major
# ---------------------------------------------------------------------------
MAJOR="${CURRENT#v}"
MAJOR="${MAJOR%%.*}"

log "Checking latest Node.js v${MAJOR}.x release..."
LATEST="$(nvm version-remote "$MAJOR" 2>/dev/null)"

if ! printf '%s' "$LATEST" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
  err "Could not determine latest v${MAJOR}.x release (got: '${LATEST:-nothing}')."
  err "Check network access to nodejs.org, or whether v${MAJOR} is a valid release line."
  exit 1
fi

NEEDS_UPGRADE=0
if version_gt "$LATEST" "$CURRENT"; then
  NEEDS_UPGRADE=1
  log "Upgrade available: $CURRENT -> $LATEST"
else
  log "Already on the latest v${MAJOR}.x release ($CURRENT). No Node.js upgrade needed."
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  report_yarn "$CURRENT"
  log "--check given: no changes made."
  exit 0
fi

# ---------------------------------------------------------------------------
# 4. Upgrade (same major only)
# ---------------------------------------------------------------------------
TARGET="$CURRENT"

if [ "$NEEDS_UPGRADE" -eq 1 ]; then
  log "Installing $LATEST via nvm (global npm packages are carried over from $CURRENT)..."
  if ! nvm install "$LATEST" --reinstall-packages-from="$CURRENT"; then
    err "nvm install $LATEST failed. Existing $CURRENT is untouched."
    exit 1
  fi

  if [ "$(nvm version "$LATEST" 2>/dev/null)" != "$LATEST" ]; then
    err "Install finished but $LATEST is not listed by nvm."
    exit 1
  fi

  # If the default alias pointed at the old version, move it to the new one so
  # new shells pick up the upgrade.
  if [ "$(nvm version default 2>/dev/null)" = "$CURRENT" ]; then
    nvm alias default "$LATEST" >/dev/null
    log "nvm default alias updated: $CURRENT -> $LATEST"
  fi
  TARGET="$LATEST"
fi

# ---------------------------------------------------------------------------
# 5. Make sure Yarn is active on the resulting version
# ---------------------------------------------------------------------------
if ! ensure_yarn "$TARGET"; then
  if [ "$NEEDS_UPGRADE" -eq 1 ]; then
    err "Node.js was upgraded to $TARGET, but Yarn setup failed."
  fi
  exit 1
fi

log ""
if [ "$NEEDS_UPGRADE" -eq 1 ]; then
  log "Done. Node.js upgraded: $CURRENT -> $LATEST, Yarn active."
  log "Next steps:"
  log "  - Open a new shell (or run: nvm use $LATEST) to use the new version."
  log "  - Restart running Node apps (pm2, systemd, docker, etc.) so they load $LATEST."
  log "  - Optional cleanup of the old version: nvm uninstall $CURRENT"
else
  log "Done. Node.js $CURRENT is current and Yarn is active."
fi
exit 0
