# handy-scripts: rules for coding agents

A collection of standalone operations scripts. Each script lives in its own folder with a README; the root `README.md` lists every script with a one-line gist, its current version and a link.

## Repository layout

```
<script-name>/
├── <script-name>.sh   # the script
└── README.md          # purpose, usage, behaviour, exit codes, changelog
```

When adding a script, also add a row to the **Scripts** table in the root `README.md`.

## Script versioning

Every script carries its own version, independent of other scripts.

### What every script must have

1. A `SCRIPT_VERSION` variable near the top, right after the header comment, in semver form `MAJOR.MINOR.PATCH`:

   ```bash
   # Script version (semver). Change it only with the repo owner's approval;
   # see .claude/CLAUDE.md -> "Script versioning".
   SCRIPT_VERSION="1.0.0"
   ```

   This variable is the single source of truth. Do not repeat the number anywhere else in the script.
2. A `--version` option that prints `<script-name>.sh <version>` and exits 0.
3. The version in the `--help` output (`Version: $SCRIPT_VERSION`; the heredoc must be unquoted so it expands).
4. The version as the first line of a normal run's output (`<script-name>.sh v<version>`), so pasted logs show which version produced them.
5. The same version in the **Version** column of the root `README.md` and as the newest entry of the **Changelog** section in the script's own `README.md`.

A new script starts at `1.0.0`. Say so when you create it.

### Version changes need the owner's approval

Agents must never change `SCRIPT_VERSION`, the README Version column or the changelog version on their own.

When you change a script's behaviour, finish the change, then recommend a version bump and wait for the owner's answer:

- State the current version, the proposed version and the bump level with a one-line reason.
- Ask the owner to confirm, for example: "Bump nvm-node-upgrade from 1.0.0 to 1.1.0 (minor: new --skip-pm2 option)? Yes / different version / no bump."
- Only after an explicit yes, update all three places in the same change: `SCRIPT_VERSION`, the root README Version column, and a new changelog entry.
- If the owner gives a different version, use that one. If they decline, leave the version as it is.
- Several changes in one session can share one bump: recommend it once, after the last change.

Bump levels:

| Level | When |
|-------|------|
| MAJOR | Breaking: a removed or renamed option, a changed default, a different exit code meaning, or behaviour existing users must adapt to |
| MINOR | New option, new step or new supported case, backward compatible |
| PATCH | Bug fix, safer handling or wording change with no new behaviour |

Docs-only or comment-only changes need no bump. Say so instead of recommending one.

## Script conventions

- bash, working on macOS and Linux (bash 3.2+) unless the script's README says otherwise. Run `bash -n` and `shellcheck` after every change.
- Clear messages. Exit code `0` for informational outcomes (skipped, nothing to do), non-zero for errors.
- Scripts that change a machine should offer a read-only mode such as `--check`.
- Never run destructive or service-affecting steps without first checking that they are needed, and never leave a service down on failure.
