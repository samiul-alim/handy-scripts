# handy-scripts

A growing collection of small, practical scripts for day-to-day server and developer operations. Each script lives in its own folder with the script and a README that explains what it does, how to run it and what to expect.

## Scripts

| Script | Version | Gist |
|--------|---------|------|
| [nvm-node-upgrade](nvm-node-upgrade/README.md) | 1.0.0 | Upgrades Node.js to the latest release of the same major version (22.x to latest 22.x) using nvm. Skips when Node.js is missing, not nvm-managed, or already current. Then ensures Yarn is active through corepack and moves a running pm2 daemon to the new Node.js, restarting only the apps that were online. Runs on macOS and Linux. |

## Repository layout

```
handy-scripts/
├── README.md                 # this file: gist and links for every script
└── <script-name>/
    ├── <script-name>.sh      # the script
    └── README.md             # usage, behaviour, exit codes, notes
```

## Adding a new script

1. Create a folder named after the script, for example `my-script/`.
2. Put the script and a `README.md` inside it. Cover purpose, usage, behaviour and exit codes.
3. Add a row to the **Scripts** table above with its version, a one-line gist and a link to the folder's `README.md`.
4. Give the script a `SCRIPT_VERSION` starting at `1.0.0` and a `--version` option. See [.claude/CLAUDE.md](.claude/CLAUDE.md) for the versioning rules.

## Conventions

- Every script has its own semver version (`SCRIPT_VERSION`), shown by `--version`, in `--help` and as the first line of each run. Version bumps are decided by the repo owner; coding agents only recommend them.
- Scripts print clear messages and use exit code `0` for informational outcomes (skipped, nothing to do) and non-zero for errors.
- Scripts that change a machine should offer a read-only mode such as `--check` where it makes sense.
- Scripts target both macOS and Linux unless the folder's README says otherwise.
