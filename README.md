# dsh-dotfiles

My [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) setup, versioned: the two profile
compositions I run, the local plugin that keeps a turn from ending with work still open, the environment
contract, and an installer that reproduces all of it on another machine.

```text
.
├── install.sh / uninstall.sh     # write into $DSH_HOME, back up what it replaces
├── env.example                   # key names only; the real .env is never committed
├── profiles/
│   ├── desktop/                  # the long-running app profile
│   │   ├── cordis.patch.yml
│   │   ├── package.json          # bundle list + third-party plugins
│   │   ├── cordis.yml            # entry list (always [])
│   │   └── optional/web-search-omni.patch.yml
│   └── headless/                 # one-shot CLI profile
│       ├── cordis.patch.yml
│       ├── package.json
│       └── cordis.yml
├── plugins/
│   ├── manifest.txt              # local plugins: repo name + git url
│   └── .gitignore                # cloned checkouts are machine state
├── skills/                       # directories copied into $DSH_HOME/skills
└── docs/
```

## Install

```sh
git clone https://github.com/FlaBBB/dsh-dotfiles ~/dev/dsh-dotfiles
~/dev/dsh-dotfiles/install.sh --dry-run    # every action, nothing written
~/dev/dsh-dotfiles/install.sh              # write it
$EDITOR ~/.dsh/.env                        # fill in the keys from env.example
```

Then restart dsh. `--profile desktop|headless` limits the run to one profile; `--with-deps` also runs
`dsh plugin --profile <p> install` so pnpm resolves the bundle list.

What the installer does:

1. Writes `profiles/<name>/cordis.patch.yml` — the core patch plus every optional fragment whose
   `# requires:` package is present in the profile's module root.
2. Writes `profiles/<name>/package.json`, rewriting the machine-specific `link:` roots
   (`--dev-dir`, and `DSH_RESOURCES` for the app-shipped tauri plugins) and **dropping** any link whose target
   does not exist on this machine, with a line per dropped package.
3. Creates `cordis.yml` only when it is missing — that file is your entry list, not mine.
4. Resolves every `plugins/manifest.txt` entry — `$DEV_DIR/<repo>` first (a side-by-side dev checkout), then
   `plugins/<repo>`, else a shallow clone into `plugins/<repo>` — symlinks it into the profile's module root
   under its **package** name, and declares it in the profile's `package.json` as
   `"<package>": "link:<checkout>"`. The declaration is load-bearing: the desktop application's patch-entry
   preflight refuses an inserted row whose package is not a declared dependency, and fails the whole boot with
   `PATCH_LAYER_ENTRY_UNRESOLVED` (`"declared": false`). The verify step below checks both resolution and
   declaration, which is the same rule the application enforces.
5. Copies `skills/*/` into `$DSH_HOME/skills/`, skipping names that already exist.
6. Seeds `$DSH_HOME/.env` from `env.example` only when there is no `.env`, mode `600`.
7. Validates the written patch as YAML and reports any inserted plugin that does not resolve.

Every replaced file is backed up first as `<name>.bak-<timestamp>`. The repository is the source of truth:
re-running the installer overwrites what it manages, and `uninstall.sh` restores the newest backup.

Paths are overridable: `DSH_HOME`, `DEV_DIR`, `DSH_RESOURCES`.

## Profiles

| Profile | Bundles | Patch |
|---|---|---|
| `desktop` | `dsh-base`, `dsh-web-app`, the tauri/taiwind rows, my plugin set | Mistral route (`deepseek-v4-1-flash-1017`, 1M context, 20-image cap, budget fallback), agent default model, the `dsh-taiwind` duplicate-row fix, `genui` and `dsh-tauri-remote` disabled, `turn-guard` |
| `headless` | `dsh-base`, `dsh-headless` | The same model route (a stock headless profile has no provider and fails with "no provider/model"), `turn-guard` |

### Optional overlays

`profiles/<profile>/optional/*.patch.yml` is appended only when the package named on its `# requires:` line
resolves in the module root; otherwise the file is skipped with a comment left in the patch, so the profile
still boots.

`web-search-omni` is the one that matters: without it `web_search` falls back to the shipped DeepSeek
providers, which answer `HTTP 401` when `DEEPSEEK_API_KEY` is absent. Get it from
[FlaBBB/dsh-web-search-omni](https://github.com/FlaBBB/dsh-web-search-omni) and the overlay turns itself on.

## Plugins

The one local plugin I run is [`dsh-turn-guard`](https://github.com/FlaBBB/dsh-turn-guard), a separate
repository that this one installs and references. A turn in `dsh-agent-loop` ends the moment a step produces
no tool call, and the only veto point, the `agent/turn-stopping` gate, ships with no listener — so "the model
stopped" and "the work is done" are the same event. The plugin closes that gap the way oh-my-pi does:

- **A delivery contract** in the system prompt (the stock prompt is one line of identity plus tool docs):
  read before you edit, keep the plan true, verification is part of the task, done means end to end.
- **A turn gate**: an ending turn with open `todo_write` rows gets one reminder naming them, then the loop
  re-reads its inbox and runs another step. One reminder per distinct plan state, capped, and silent when the
  assistant's last line is addressed to you.
- **Steering that joins the plan**: a message that arrives while the agent runs is appended to the existing
  plan as a pending row, so the gate holds the turn open for both tasks instead of letting the new one replace
  the old.
- **An opt-in step budget**, off by default.

```yaml
- insert:
    - id: turn-guard
      name: dsh-turn-guard
      config:
        remindersMax: 3
```

Its module name stays `dsh-turn-guard` so the loader row, the symlink and the injected message source kind
(`turn-guard`) keep working. Tests live in that repository (`node --test test/*.test.js`); this one only
installs and configures it.

## Not in this repository

| Not tracked | Why |
|---|---|
| `~/.dsh/.env` | Secrets. `env.example` carries the names. |
| `sessions/`, `attachments/`, `storages/`, `cache/`, `backups/`, `rewind-snapshots/` | Machine state, unbounded. |
| `skills/impeccable` | 2.3 MB of a third-party skill with its own licence. |
| `dsh-web-search-omni`, `dsh-lucy-theme` | Separate repositories, linked through `package.json` / the installer. |
| App bundles (`dsh-tauri-*`, `dsh-taiwind`) | Shipped inside the desktop application; the manifest links to them. |

## Uninstall

```sh
~/dev/dsh-dotfiles/uninstall.sh --dry-run
~/dev/dsh-dotfiles/uninstall.sh
```

Restores the newest backup of each managed file, removes the plugin links, and never touches `.env` or
installed skills. A profile with no backup is left alone.

## License

MIT — see [LICENSE](LICENSE).
