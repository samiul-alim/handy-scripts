# nvm-node-upgrade

**Version:** 1.0.0 (check yours with `./nvm-node-upgrade.sh --version`)

Upgrades Node.js to the latest release **within the same major version**, using [nvm](https://github.com/nvm-sh/nvm). It never moves from one major version to another.

| Installed | Upgrades to |
|-----------|-------------|
| 22.11.0   | latest 22.x.y |
| 24.1.0    | latest 24.x.y |

After that it makes sure **Yarn** is active on the resulting Node.js version, through corepack. If a **pm2** daemon is running on the older Node.js, it moves pm2 to the new version and brings back only the apps that were online.

Use it on VMs where Node.js security patches must be applied often.

## Usage

```bash
chmod +x nvm-node-upgrade.sh
./nvm-node-upgrade.sh             # upgrade Node.js, ensure Yarn, move pm2
./nvm-node-upgrade.sh --check     # report Node.js, Yarn and pm2 status, change nothing
./nvm-node-upgrade.sh --skip-pm2  # same as default, but never touch pm2
./nvm-node-upgrade.sh --version   # print the script version
./nvm-node-upgrade.sh --help
```

### Switch the current shell to the new version

A script started as `./nvm-node-upgrade.sh` runs in its own process, so it cannot change the Node.js version of the terminal you started it from. To have your current shell switch automatically, **source** it instead (bash or zsh):

```bash
source ./nvm-node-upgrade.sh
```

All the options above work the same way (`source ./nvm-node-upgrade.sh --skip-pm2`). The upgrade still runs in a separate bash process, so nothing else leaks into your shell. When it finishes, the script runs `nvm use <new-version>` in your shell and prints `This shell now uses Node.js vX.Y.Z.`

If you ran it as `./nvm-node-upgrade.sh`, switch by hand with `nvm use <new-version>`. New terminals already use the new version when the nvm `default` alias was moved (step 6 below).

Works on macOS and Linux (bash 3.2 or newer). Requires `curl` or `wget` (nvm needs one of them) and access to nodejs.org.

## What it does

1. **Looks for Node.js.** If `node` is not found, it prints a message and exits. If `node` is not on `PATH` but nvm has a default version, that version is used.
2. **Checks that nvm manages it.** If nvm is not installed, or the active `node` binary is outside the nvm directory (for example a package-manager or system install), it prints a message and exits. Nothing is changed.
3. **Finds the latest release of the same major** (`nvm version-remote <major>`).
4. **Compares versions.** If the installed version is already the latest, it prints a message and skips the Node.js upgrade. The Yarn step still runs.
5. **Upgrades** with `nvm install <latest> --reinstall-packages-from=<current>`, so global npm packages carry over.
6. **Moves the nvm `default` alias** to the new version if it pointed at the old one, so new shells use the upgraded version.
7. **Ensures Yarn** on the resulting version (the new one after an upgrade, otherwise the current one). See below.
8. **Moves pm2** to the resulting version when its daemon runs on an older release of the same major. See below.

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

## pm2

Run the script as the user that owns the pm2 apps (the user in `pm2 ls`), not with `sudo`.

Upgrading Node.js does not touch running processes. A pm2 daemon keeps running on the old Node.js until it is restarted. The script restarts it for you, and only when needed.

**Nothing happens when:**

- no pm2 daemon is running for this user,
- no pm2 app is online,
- pm2 already runs on the resulting Node.js version, or
- pm2 runs on a different major version (left alone on purpose).

**Otherwise it:**

1. Records which apps are **online**. Only these are running at the end.
2. Backs up `~/.pm2/dump.pm2` to `dump.pm2.before-node-upgrade.<timestamp>`, then runs `pm2 save --force` with the pm2 that matches the old daemon.
3. Rewrites old same-major nvm paths in the saved list (for example `.../versions/node/v24.19.0/bin`) to the new version. Apps started through a script (`bash`, `npm`, ...) then find the new `node` on their `PATH`, not the old one.
4. Restarts pm2 on the new Node.js:
   - **With an active pm2 systemd service** (`pm2-<user>`, created by `pm2 startup`): `sudo systemctl stop pm2-<user>`, regenerates the service for the new Node.js path (`pm2 startup systemd -u <user> --hp <home>`), then `sudo systemctl start pm2-<user>`. Needs sudo. Without sudo, the script stops before touching anything.
   - **Without one:** `pm2 kill` on the old daemon, then `pm2 resurrect` on the new one.
5. Apps that were **not online** are registered as stopped (`autostart: false` while restoring), so they are never started. Apps are matched by name, because `pm2 save` does not keep pm2 ids in `dump.pm2`.
6. Puts the real saved list back for reboots, then waits up to 20 seconds for every app that was online to be online again.
7. Any of those apps still not online gets one `pm2 restart <name>`, followed by another 20-second wait.
8. As a safety net, any app that is online but was not online before is stopped again.
9. Checks the daemon now runs on the new Node.js. If an app or the daemon is still not right, the script names it and exits with code 1.

If a pm2 systemd service file exists but is not active, the script regenerates it (sudo) so the next boot uses the new Node.js, or prints the commands if sudo is not available.

Apps are briefly down while pm2 restarts.

> **Do not run `pm2 update` after this script.** With a pm2 systemd service, `pm2 update` stops the daemon behind systemd's back. systemd then runs its stop command (`pm2 kill`), which kills the new daemon and every app. The script avoids this by going through `systemctl`.

**Known side effect:** an app that was stopped during the move keeps `autostart: false` in pm2's memory. If you later start it and run `pm2 save`, it will not come back after a reboot. To clear the flag, run `pm2 delete <app>` and start it again from its script or ecosystem file.

### Manual steps (no sudo for the systemd service)

```bash
pm2 save
```

```bash
pm2 unstartup systemd
```

Run the `sudo ...` command it prints. This stops the service and its apps.

```bash
pm2 startup systemd
```

Run the `sudo ...` command it prints. This starts pm2 on the new Node.js and restores the saved apps. Then stop any app that should not run, and run `pm2 save`.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | Upgraded or already latest (Yarn active), Node.js not found, or not nvm-managed (informational) |
| 1 | Error: unknown option, no network, nvm failed to load, Node.js install failed, Yarn setup failed, or the pm2 step failed or could not run |

## After an upgrade

- If you did not `source` the script, run `nvm use <new-version>` in open shells (new shells pick it up when the `default` alias moved).
- pm2 apps are moved by the script. Restart other long-running Node apps (systemd services, Docker, and so on) yourself. A running process keeps using the old binary until it restarts.
- The old version stays installed. Remove it with `nvm uninstall <old-version>` once nothing uses it.

## Notes

- The script does not use `set -e` or `set -u`, because `nvm.sh` is not safe under them.
- nvm location is detected from `$NVM_DIR`, then `~/.nvm`, then `$XDG_CONFIG_HOME/nvm` (default `~/.config/nvm`).
- Upgrading the nvm tool itself is out of scope. This script only upgrades Node.js.

## Changelog

### 1.0.0

First versioned release:

- Upgrades Node.js within the same major version with nvm and moves the nvm `default` alias.
- Ensures Yarn through corepack (Node.js 25+ installs corepack first).
- Moves a running pm2 daemon to the new Node.js and restores only the apps that were online, including through the pm2 systemd service.
- `--check`, `--skip-pm2`, `--version`, and `source` mode to switch the current shell.
