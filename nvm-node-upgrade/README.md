# nvm-node-upgrade

Upgrades Node.js to the latest release **within the same major version**, using [nvm](https://github.com/nvm-sh/nvm). It never moves from one major version to another.

| Installed | Upgrades to |
|-----------|-------------|
| 22.11.0   | latest 22.x.y |
| 24.1.0    | latest 24.x.y |

After that it makes sure **Yarn** is active on the resulting Node.js version, through corepack.

Use it on VMs where Node.js security patches must be applied often.

## Usage

```bash
chmod +x nvm-node-upgrade.sh
./nvm-node-upgrade.sh           # upgrade Node.js, then ensure Yarn
./nvm-node-upgrade.sh --check   # report Node.js and Yarn status, install nothing
./nvm-node-upgrade.sh --help
```

Works on macOS and Linux (bash 3.2 or newer). Requires `curl` or `wget` (nvm needs one of them) and access to nodejs.org.

## What it does

1. **Looks for Node.js.** If `node` is not found, it prints a message and exits. If `node` is not on `PATH` but nvm has a default version, that version is used.
2. **Checks that nvm manages it.** If nvm is not installed, or the active `node` binary is outside the nvm directory (for example a package-manager or system install), it prints a message and exits. Nothing is changed.
3. **Finds the latest release of the same major** (`nvm version-remote <major>`).
4. **Compares versions.** If the installed version is already the latest, it prints a message and skips the Node.js upgrade. The Yarn step still runs.
5. **Upgrades** with `nvm install <latest> --reinstall-packages-from=<current>`, so global npm packages carry over.
6. **Moves the nvm `default` alias** to the new version if it pointed at the old one, so new shells use the upgraded version.
7. **Ensures Yarn** on the resulting version (the new one after an upgrade, otherwise the current one). See below.

## Yarn setup

The script first runs `yarn --version`. If it prints a version, Yarn is already active and nothing changes. Otherwise it sets Yarn up based on the Node.js major version:

| Node.js | Commands run |
|---------|--------------|
| below 25 | `corepack enable` (corepack ships with Node.js) |
| 25 and later | `npm install -g corepack` (skipped if corepack is already installed), `corepack enable`, `corepack install -g yarn@stable` |

Then it runs `yarn --version` again. If Yarn is still not active, the script exits with code 1.

Details:

- On Node.js below 25, `corepack enable` alone uses corepack's default Yarn (classic 1.x) outside a project. Inside a project, the `packageManager` field in `package.json` decides the version.
- On Node.js 25 and later, `yarn@stable` installs the current stable Yarn (Berry, 4.x or later) as the global default.
- If a very old Node.js has no bundled corepack, the script installs it with `npm install -g corepack` first.
- `yarn --version` runs from `$HOME`, so a project's `packageManager` pin in the current folder does not affect the check. Corepack's download prompt is turned off (`COREPACK_ENABLE_DOWNLOAD_PROMPT=0`) so the script never waits for input.
- Corepack shims are tied to one Node.js install. After an upgrade, the new version gets its own `corepack enable`.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | Upgraded or already latest (Yarn active), Node.js not found, or not nvm-managed (informational) |
| 1 | Error: unknown option, no network, nvm failed to load, Node.js install failed, or Yarn setup failed |

## After an upgrade

- Open a new shell, or run `nvm use <new-version>`.
- Restart long-running Node apps (pm2, systemd, Docker, and so on). A running process keeps using the old binary until it restarts.
- The old version stays installed. Remove it with `nvm uninstall <old-version>` when you no longer need it.

## Notes

- The script does not use `set -e` or `set -u`, because `nvm.sh` is not safe under them.
- nvm location is detected from `$NVM_DIR`, then `~/.nvm`, then `$XDG_CONFIG_HOME/nvm` (default `~/.config/nvm`).
- Upgrading the nvm tool itself is out of scope. This script only upgrades Node.js.
