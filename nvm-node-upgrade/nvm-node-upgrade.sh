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
# pm2 step (only when a pm2 daemon is running for this user):
#   - pm2 already on the resulting Node.js, or no app online -> nothing to do
#   - otherwise moves the daemon to the new Node.js and brings back ONLY the
#     apps that were online; apps that were stopped stay stopped.
#   - if a pm2 systemd startup service is active, it is stopped, regenerated
#     for the new Node.js path and started again (needs sudo), so systemd
#     cannot kill the new daemon (the `pm2 update` pitfall).
#
# Usage:
#   ./nvm-node-upgrade.sh             # upgrade Node.js, ensure Yarn, move pm2
#   ./nvm-node-upgrade.sh --check     # only report, change nothing
#   ./nvm-node-upgrade.sh --skip-pm2  # do not touch pm2
#   ./nvm-node-upgrade.sh --version   # print the script version
#   ./nvm-node-upgrade.sh --help
#
#   source ./nvm-node-upgrade.sh      # same, and THIS shell switches to the
#                                     # new Node.js when done (bash or zsh)
#
# Works on macOS and Linux (bash 3.2+).

# Script version (semver). Change it only with the repo owner's approval;
# see .claude/CLAUDE.md -> "Script versioning".
SCRIPT_VERSION="1.0.0"

# ---------------------------------------------------------------------------
# Sourced mode: a script run as ./script cannot change its caller's shell.
# When sourced, run the real work in a bash child process, then switch the
# caller's shell to the resulting Node.js version with nvm.
# ---------------------------------------------------------------------------
__nnu_sourced=0
if [ -n "${ZSH_VERSION:-}" ]; then
  case "${ZSH_EVAL_CONTEXT:-}" in *:file*) __nnu_sourced=1 ;; esac
elif [ -n "${BASH_VERSION:-}" ] && [ "${BASH_SOURCE[0]}" != "$0" ]; then
  __nnu_sourced=1
fi
if [ "$__nnu_sourced" -eq 1 ]; then
  if [ -n "${ZSH_VERSION:-}" ]; then
    eval '__nnu_self="${(%):-%x}"'
  else
    __nnu_self="${BASH_SOURCE[0]}"
  fi
  __nnu_result="$(mktemp 2>/dev/null || echo "${TMPDIR:-/tmp}/nnu.$$")"
  NNU_RESULT_FILE="$__nnu_result" bash "$__nnu_self" "$@"
  __nnu_rc=$?
  __nnu_target="$(cat "$__nnu_result" 2>/dev/null)"
  rm -f "$__nnu_result"
  if [ -n "$__nnu_target" ]; then
    if ! command -v nvm >/dev/null 2>&1 && [ -s "${NVM_DIR:-$HOME/.nvm}/nvm.sh" ]; then
      # shellcheck disable=SC1091
      . "${NVM_DIR:-$HOME/.nvm}/nvm.sh"
    fi
    if nvm use --silent "$__nnu_target" >/dev/null 2>&1; then
      echo "This shell now uses Node.js $(node -v)."
    else
      echo "Could not switch this shell. Run: nvm use $__nnu_target" >&2
    fi
  fi
  unset __nnu_sourced __nnu_self __nnu_result __nnu_target SCRIPT_VERSION
  eval "unset __nnu_rc; return $__nnu_rc"
fi
unset __nnu_sourced

# NOTE: no `set -e` / `set -u` on purpose: nvm.sh is not safe under them.

CHECK_ONLY=0
SKIP_PM2=0

log()  { printf '%s\n' "$*"; }
err()  { printf 'ERROR: %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

usage() {
  cat <<EOF
Usage: nvm-node-upgrade.sh [--check] [--skip-pm2] [--version] [--help]

  --check     Show whether an upgrade is available, whether Yarn is active and
              what would happen to pm2; do not change anything.
  --skip-pm2  Do not touch pm2, even if its daemon runs on an older Node.js.
  --version   Print the script version.
  --help      Show this help.

Version: $SCRIPT_VERSION

Upgrades Node.js to the latest release within the same major version, using nvm,
makes sure Yarn is active through corepack, then moves a running pm2 daemon to
the new Node.js, restarting only the apps that were online.
EOF
}

for arg in "$@"; do
  case "$arg" in
    --check)    CHECK_ONLY=1 ;;
    --skip-pm2) SKIP_PM2=1 ;;
    --version)  echo "nvm-node-upgrade.sh $SCRIPT_VERSION"; exit 0 ;;
    -h|--help)  usage; exit 0 ;;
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
# pm2 helpers
# ---------------------------------------------------------------------------
PM2_HOME="${PM2_HOME:-$HOME/.pm2}"
PM2_USER="$(id -un 2>/dev/null)"
PM2_UNIT="pm2-${PM2_USER}"
PM2_UNIT_FILE="/etc/systemd/system/${PM2_UNIT}.service"

# Succeeds if a pm2 daemon is running for this PM2_HOME. Does not start one
# (any pm2 CLI command would start a daemon as a side effect).
pm2_daemon_running() {
  local pid
  [ -f "$PM2_HOME/pm2.pid" ] || return 1
  pid="$(cat "$PM2_HOME/pm2.pid" 2>/dev/null)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

# Print the Node.js version (vX.Y.Z) the pm2 daemon process runs on, or
# nothing if it cannot be found. Reads the daemon's own executable (Linux:
# /proc/<pid>/exe, macOS: lsof), so it works whatever interpreter the apps
# use (pm2 shows "version N/A" for bash/python apps).
pm2_daemon_node_version() {
  local pid exe="" v=""
  pid="$(cat "$PM2_HOME/pm2.pid" 2>/dev/null)"
  [ -n "$pid" ] || return 0
  if [ -e "/proc/$pid/exe" ]; then
    exe="$(readlink "/proc/$pid/exe" 2>/dev/null)"
  else
    local lsof_bin
    lsof_bin="$(command -v lsof 2>/dev/null)"
    [ -z "$lsof_bin" ] && [ -x /usr/sbin/lsof ] && lsof_bin=/usr/sbin/lsof
    [ -n "$lsof_bin" ] &&
      exe="$("$lsof_bin" -a -p "$pid" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1)"
  fi
  exe="${exe% (deleted)}"
  case "$exe" in
    */versions/node/v*/bin/node) v="${exe%/bin/node}"; v="${v##*/}" ;;
    ?*) [ -x "$exe" ] && v="$("$exe" -v 2>/dev/null)" ;;
  esac
  printf '%s\n' "$v" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true
}

# Daemon Node.js version: from the daemon process, else from any app that
# reports it (node-interpreter apps only). $1 = pm2_list output.
pm2_node_version_of() {
  local v
  v="$(pm2_daemon_node_version)"
  if [ -z "$v" ]; then
    v="$(printf '%s\n' "$1" | awk -F'\t' '$3 != "" { print $3; exit }')"
    [ -n "$v" ] && v="v${v#v}"
  fi
  printf '%s' "$v"
}

# Print the pm2 process list as tab-separated lines:
#   pm_id <TAB> status <TAB> node_version <TAB> name
# $1 = node bin dir whose pm2 CLI and node to use.
pm2_list() {
  PATH="$1:$PATH" pm2 jlist 2>/dev/null | PATH="$1:$PATH" node -e '
      let s = "";
      process.stdin.on("data", d => (s += d)).on("end", () => {
        const line = s.split("\n").find(l => l.trim().startsWith("["));
        if (!line) process.exit(2);
        for (const p of JSON.parse(line)) {
          const e = p.pm2_env || {};
          console.log([p.pm_id, e.status, e.node_version || "", p.name].join("\t"));
        }
      });'
}

# Succeeds if the pm2 systemd startup service exists and is running.
pm2_unit_active() {
  [ -f "$PM2_UNIT_FILE" ] && command -v systemctl >/dev/null 2>&1 &&
    systemctl is-active --quiet "$PM2_UNIT"
}

# Run a command as root: directly when already root, else through sudo.
as_root() {
  if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# Succeeds if as_root can run without failing (may prompt for a password
# when a terminal is attached).
can_sudo() {
  [ "$(id -u)" -eq 0 ] && return 0
  command -v sudo >/dev/null 2>&1 || return 1
  sudo -n true 2>/dev/null && return 0
  [ -t 0 ] && sudo -v
}

# Regenerate the pm2 systemd unit so it points at Node.js bin dir $1.
pm2_regen_unit() {
  as_root env PATH="$1:$PATH" "$1/pm2" startup systemd -u "$PM2_USER" --hp "$HOME" >/dev/null &&
    as_root systemctl daemon-reload
}

# Decide what to do with pm2 for Node.js version $1. Sets PM2_* globals and
# returns 0 when the daemon must be moved, 1 when there is nothing to do.
PM2_LIST="" PM2_ONLINE="" PM2_DAEMON_V="" PM2_OLD_BIN="" PM2_FAILED=0
pm2_plan() {
  local target="$1" bin="$2" tmajor dmajor dv
  tmajor="${target#v}"; tmajor="${tmajor%%.*}"

  if ! pm2_daemon_running; then
    log "No pm2 daemon is running. Nothing to do."
    return 1
  fi
  if [ ! -x "$bin/pm2" ]; then
    warn "A pm2 daemon is running, but pm2 is not installed for Node.js in $bin."
    warn "Install it (npm install -g pm2) and run this script again. pm2 was not touched."
    PM2_FAILED=1
    return 1
  fi

  PM2_LIST="$(pm2_list "$bin")"
  if [ -z "$PM2_LIST" ]; then
    warn "Could not read the pm2 process list. pm2 was not touched."
    PM2_FAILED=1
    return 1
  fi
  PM2_ONLINE="$(printf '%s\n' "$PM2_LIST" | awk -F'\t' '$2 == "online"')"
  if [ -z "$PM2_ONLINE" ]; then
    log "No pm2 app is online. Nothing to do."
    return 1
  fi

  dv="$(pm2_node_version_of "$PM2_LIST")"
  if [ -z "$dv" ]; then
    warn "Could not tell which Node.js the pm2 daemon (pid $(cat "$PM2_HOME/pm2.pid" 2>/dev/null)) runs on. pm2 was not touched."
    PM2_FAILED=1
    return 1
  fi
  PM2_DAEMON_V="$dv"
  dmajor="${dv#v}"; dmajor="${dmajor%%.*}"

  if [ "$PM2_DAEMON_V" = "$target" ]; then
    log "pm2 already runs on Node.js $target. Nothing to do."
    return 1
  fi
  if [ "$dmajor" != "$tmajor" ] || ! version_gt "$target" "$PM2_DAEMON_V"; then
    log "pm2 runs on Node.js $PM2_DAEMON_V (not an older v${tmajor}.x). Leaving it alone."
    return 1
  fi

  PM2_OLD_BIN="$NVM_DIR/versions/node/$PM2_DAEMON_V/bin"
  [ -x "$PM2_OLD_BIN/pm2" ] || PM2_OLD_BIN="$bin"
  return 0
}

# Print the online apps as "  - name (id N)".
pm2_print_online() {
  printf '%s\n' "$PM2_ONLINE" | awk -F'\t' '{ printf "  - %s (id %s)\n", $4, $1 }'
}

# Report what the pm2 step would do for Node.js version $1 (no changes).
report_pm2() {
  local target="$1" bin
  log ""
  log "Checking pm2..."
  bin="$(dirname "$(command -v node)")"
  pm2_plan "$target" "$bin" || return 0
  log "pm2 runs on Node.js $PM2_DAEMON_V. Would move it to $target and restart only these online apps:"
  pm2_print_online
  if pm2_unit_active; then
    log "The pm2 systemd service ($PM2_UNIT) is active: it would be stopped, regenerated and started (needs sudo)."
  elif [ -f "$PM2_UNIT_FILE" ]; then
    log "The pm2 systemd service file would be regenerated for $target (needs sudo)."
  fi
}

# Names of the apps that were online before the move, one per line.
pm2_online_names() {
  printf '%s\n' "$PM2_ONLINE" | cut -f4
}

# Wait up to $2 seconds until every app that was online is online again.
# Prints the names still not online (empty = all back). $1 = node bin dir.
pm2_wait_online() {
  local bin="$1" limit="$2" i=0 list left
  while :; do
    list="$(pm2_list "$bin")"
    left="$(pm2_online_names | while IFS= read -r name; do
      [ -n "$name" ] || continue
      printf '%s\n' "$list" | awk -F'\t' -v n="$name" \
        '$4 == n && $2 == "online" { f = 1 } END { exit !f }' || printf '%s\n' "$name"
    done)"
    if [ -z "$left" ] || [ "$i" -ge "$limit" ]; then
      printf '%s' "$left"
      return 0
    fi
    sleep 2; i=$((i + 2))
  done
}

# Move a running pm2 daemon to Node.js version $1, restoring only the apps
# that were online. Returns 1 on failure.
migrate_pm2() {
  local target="$1" bin tmajor ts dump final newlist newv missing extra unit_was_active=0 i
  tmajor="${target#v}"; tmajor="${tmajor%%.*}"

  log ""
  log "Checking pm2..."
  if ! use_node "$target"; then
    err "Could not switch to Node.js $target for pm2."
    return 1
  fi
  bin="$(dirname "$(command -v node)")"
  pm2_plan "$target" "$bin" || return "$PM2_FAILED"

  log "pm2 runs on Node.js $PM2_DAEMON_V. Moving it to $target."
  log "Apps online now (only these will be running afterwards):"
  pm2_print_online

  if pm2_unit_active; then
    unit_was_active=1
    if ! can_sudo; then
      err "The pm2 systemd service ($PM2_UNIT) is active and must be restarted with sudo, but sudo is not available."
      err "pm2 was not touched. Run as a sudo-capable user or follow the manual steps in the README."
      return 1
    fi
  fi

  # 1. Snapshot: back up the old dump, then save the live list (all apps,
  #    with their current status) using the pm2 CLI that matches the daemon.
  ts="$(date +%Y%m%d%H%M%S)"
  dump="$PM2_HOME/dump.pm2"
  final="$PM2_HOME/dump.pm2.node-upgrade.$ts"
  if [ -f "$dump" ]; then
    cp "$dump" "$dump.before-node-upgrade.$ts"
    log "Backed up $dump to $dump.before-node-upgrade.$ts"
  fi
  if ! PATH="$PM2_OLD_BIN:$PATH" pm2 save --force >/dev/null 2>&1; then
    err "pm2 save failed. pm2 was not touched."
    return 1
  fi

  # 2. Point every same-major nvm path in the dump at the new version, so apps
  #    started through scripts (bash, npm, ...) also find the new node on PATH.
  if ! sed -E "s#/versions/node/v${tmajor}\.[0-9]+\.[0-9]+/#/versions/node/${target}/#g" \
      "$dump" > "$final"; then
    err "Could not prepare the pm2 dump. pm2 was not touched."
    rm -f "$final"
    return 1
  fi

  # 3. Resurrect copy: apps that were not online get autostart=false, so pm2
  #    registers them as stopped instead of starting them. Matched by name:
  #    pm2 save drops pm_id from dump.pm2.
  if ! node -e '
      const fs = require("fs");
      const [src, dst, names] = process.argv.slice(1);
      const want = {};
      for (const n of names.split("\n").filter(Boolean)) want[n] = (want[n] || 0) + 1;
      const apps = JSON.parse(fs.readFileSync(src, "utf8"));
      for (const a of apps) {
        if (want[a.name] > 0) { want[a.name]--; delete a.autostart; }
        else a.autostart = false;
      }
      fs.writeFileSync(dst, JSON.stringify(apps));' "$final" "$dump" "$(pm2_online_names)"; then
    err "Could not prepare the pm2 dump. pm2 was not touched."
    rm -f "$final"
    return 1
  fi

  # 4. Stop the old daemon and start a new one on the new Node.js.
  log "Restarting pm2 on Node.js $target (apps are briefly down)..."
  if [ "$unit_was_active" -eq 1 ]; then
    # Stop through systemd; killing the daemon behind systemd's back makes it
    # run ExecStop (pm2 kill) later, which would kill the new daemon too.
    if ! as_root systemctl stop "$PM2_UNIT"; then
      err "systemctl stop $PM2_UNIT failed. pm2 was not touched."
      cp "$final" "$dump"; rm -f "$final"
      return 1
    fi
    pm2_daemon_running && PATH="$PM2_OLD_BIN:$PATH" pm2 kill >/dev/null 2>&1
    if ! pm2_regen_unit "$bin" || ! as_root systemctl start "$PM2_UNIT"; then
      err "Could not start the regenerated $PM2_UNIT service. Starting pm2 directly instead."
      PATH="$bin:$PATH" pm2 resurrect >/dev/null 2>&1
    fi
  else
    PATH="$PM2_OLD_BIN:$PATH" pm2 kill >/dev/null 2>&1
    if ! PATH="$bin:$PATH" pm2 resurrect >/dev/null 2>&1; then
      err "pm2 resurrect failed."
    fi
  fi

  # Wait for the new daemon.
  i=0
  while [ "$i" -lt 20 ] && ! pm2_daemon_running; do sleep 1; i=$((i + 1)); done

  # 5. Keep the real dump (original autostart flags, new paths) for reboots.
  cp "$final" "$dump" && rm -f "$final"

  # 6. Wait for the apps that were online to come back.
  missing="$(pm2_wait_online "$bin" 20)"

  # 7. Retry once: restart any app that was online but is not online now.
  if [ -n "$missing" ]; then
    printf '%s\n' "$missing" | while IFS= read -r name; do
      [ -n "$name" ] || continue
      log "$name is not online yet. Restarting it..."
      PATH="$bin:$PATH" pm2 restart "$name" >/dev/null 2>&1 ||
        warn "pm2 restart $name failed."
    done
    missing="$(pm2_wait_online "$bin" 20)"
  fi

  # 8. Stop anything online that was not online before.
  newlist="$(pm2_list "$bin")"
  extra="$(printf '%s\n' "$newlist" | awk -F'\t' -v keep="$(pm2_online_names | tr '\n' '\001')" '
    BEGIN { n = split(keep, k, "\001"); for (j = 1; j <= n; j++) if (k[j] != "") want[k[j]] = 1 }
    $2 == "online" && !($4 in want) { print $1 "\t" $4 }')"
  if [ -n "$extra" ]; then
    printf '%s\n' "$extra" | while IFS="$(printf '\t')" read -r xid xname; do
      log "Stopping $xname (id $xid): it was not running before the upgrade."
      PATH="$bin:$PATH" pm2 stop "$xid" >/dev/null 2>&1
    done
  fi

  newv="$(pm2_node_version_of "$newlist")"
  if [ "$newv" != "$target" ]; then
    err "The new pm2 daemon runs on Node.js ${newv:-unknown}, expected $target."
    missing="${missing:+$missing
}(pm2 daemon not on $target)"
  fi

  if [ -f "$PM2_UNIT_FILE" ] && [ "$unit_was_active" -eq 0 ] && ! grep -q "$bin" "$PM2_UNIT_FILE" 2>/dev/null; then
    if can_sudo && pm2_regen_unit "$bin"; then
      log "pm2 systemd service file regenerated for Node.js $target (used at next boot)."
    else
      warn "The pm2 systemd service file still points at an older Node.js. Regenerate it with:"
      warn "  pm2 unstartup systemd && pm2 startup systemd   (run the sudo command each prints)"
    fi
  fi

  if [ -n "$missing" ]; then
    err "These pm2 apps are not online on Node.js $target after the move:"
    printf '%s\n' "$missing" | sed 's/^/  - /' >&2
    err "Check them with: pm2 ls; pm2 logs <name> --lines 50"
    [ -f "$dump.before-node-upgrade.$ts" ] && err "The dump from before the upgrade is at $dump.before-node-upgrade.$ts"
    return 1
  fi
  log "pm2 now runs on Node.js $target. Online apps restored; stopped apps left stopped."
  return 0
}

# ---------------------------------------------------------------------------
# 1. Detect Node.js
# ---------------------------------------------------------------------------
log "nvm-node-upgrade.sh v$SCRIPT_VERSION"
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
  if [ "$SKIP_PM2" -eq 0 ]; then
    if [ "$NEEDS_UPGRADE" -eq 1 ]; then report_pm2 "$LATEST"; else report_pm2 "$CURRENT"; fi
  fi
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

# Tell a sourcing shell which version to switch to (see "Sourced mode").
[ -n "${NNU_RESULT_FILE:-}" ] && printf '%s\n' "$TARGET" > "$NNU_RESULT_FILE"

# ---------------------------------------------------------------------------
# 5. Make sure Yarn is active on the resulting version
# ---------------------------------------------------------------------------
if ! ensure_yarn "$TARGET"; then
  if [ "$NEEDS_UPGRADE" -eq 1 ]; then
    err "Node.js was upgraded to $TARGET, but Yarn setup failed."
  fi
  exit 1
fi

# ---------------------------------------------------------------------------
# 6. Move a running pm2 daemon (and only its online apps) to the new Node.js
# ---------------------------------------------------------------------------
PM2_OK=1
if [ "$SKIP_PM2" -eq 1 ]; then
  log ""
  log "--skip-pm2 given: pm2 not checked."
elif ! migrate_pm2 "$TARGET"; then
  PM2_OK=0
fi

log ""
if [ "$NEEDS_UPGRADE" -eq 1 ]; then
  log "Done. Node.js upgraded: $CURRENT -> $LATEST, Yarn active."
  log "Next steps:"
  if [ -z "${NNU_RESULT_FILE:-}" ]; then
    log "  - This shell still uses $CURRENT. Run: nvm use $LATEST"
    log "    (or next time run: source ./nvm-node-upgrade.sh, which switches it for you)."
  fi
  log "  - Restart Node apps not run by pm2 (systemd, docker, etc.) so they load $LATEST."
  log "  - Do NOT run 'pm2 update' if this script moved pm2 already."
  log "  - Optional cleanup of the old version, once nothing uses it: nvm uninstall $CURRENT"
else
  log "Done. Node.js $CURRENT is current and Yarn is active."
fi

if [ "$PM2_OK" -eq 0 ]; then
  err "Node.js and Yarn are done, but the pm2 step needs attention (see above)."
  exit 1
fi
exit 0
