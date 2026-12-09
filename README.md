# SteamCMD Dedicated Server Docker

One image for running Steam dedicated game servers, with a Wine variant for the
ones that have no Linux build.

- Install and update any Steam server by app id
- Updates on start, with retries, and keeps running if Steam is unreachable
- Runs the server unprivileged, with `PUID`/`PGID` to match your host
- Graceful shutdown, so servers get to save
- Wine + headless X for Windows-only servers
- Hook directory for mod installs and config patching

## Layout

The repository is the deployment tree. Only the image source is tracked;
game data and your own compose file are not.

```
.
├── compose.yml.example     start here; copy to compose.yml
├── .env.example            copy to .env for ${...} substitution
├── _build/                 the Docker build context
│   ├── Dockerfile          targets: base, wine
│   ├── entrypoint.sh
│   ├── start-wine.sh
│   └── custom-init.d/      your hook scripts
├── _env/                   per-service env files
└── _gamefiles/             game installs, saves, SteamCMD cache (ignored)
```

## Quick start

```bash
cp compose.yml.example compose.yml
cp .env.example .env          # then edit it
docker compose up -d necesse
docker compose logs -f necesse
```

`compose.yml.example` documents every option inline and has four working
services to copy from. The rest of this file is the reference.

## Images and build targets

Two variants, available both as published images and as local build targets —
pick whichever fits a given service:

| Variant | Published tag | Build target | Use for |
|---|---|---|---|
| base | `ghcr.io/alistair1231/steamcmd-server:latest` | `base` | Linux-native servers. Nearly everything. |
| wine | `ghcr.io/alistair1231/steamcmd-server:wine` | `wine` | Windows-only servers. Adds Wine, Xvfb and fonts. |

`:latest` **is** the base/native image — not "whatever was pushed most
recently." CI publishes both tags from the same `_build/Dockerfile` on every
push to `main` (see `.github/workflows/ci.yml`).

```yaml
# Pull the published image — no local build, no checkout needed.
image: ghcr.io/alistair1231/steamcmd-server:latest   # or :wine

# Or build it yourself from this repo's _build/ directory.
build:
  context: ./_build
  target: base      # or: wine
```

`compose.yml.example` shows both forms side by side.

Check before choosing the wine variant, because directory names lie —
Killing Floor 2 ships a native Linux binary in a folder called `Win64`:

```bash
file /path/to/server/binary
# ELF 64-bit LSB executable  -> the base image/target
# PE32+ executable           -> the wine image/target
```

A Windows binary run on the base image fails immediately, with a clear error
(wine isn't installed there). A Linux binary run under Wine is worse: it
starts and exits with no error, which looks like a crash loop.

The wine image defaults to Wine mode on its own — you don't need to pass
`--wine` there. Pass `--no-wine` on it to run a native binary instead (the
wine image is a superset of the base image, so this works, it's just rarely
what you want). On the base image, `--wine` always fails, since wine isn't
installed there at all.

## Arguments

Passed via `command:`.

| Argument | Meaning |
|---|---|
| `--app-id ID` | Steam application id. Required. |
| `--binary PATH` | Server executable, absolute or relative to the install dir. Required. |
| `--wine` | Run the binary under Wine. Default on the wine image; fails on the base image. |
| `--no-wine` | Run natively. Default on the base image; use on the wine image to override its default. |
| `--root` | Run the server as root instead of dropping privileges. |
| `--install-dir DIR` | Install location, default `/data`. |
| `--beta BRANCH` | Select a SteamCMD beta branch. |
| `--` | Everything after this goes to the server untouched. |

> **`command:` must be a YAML list if any argument contains `&`.**
> Compose shell-splits a string command, so
> `map?a=1&b=2` silently becomes `map?a=1` and the rest of your settings are
> discarded without a warning. This is easy to miss, because the server starts
> fine and just ignores half its configuration.

```yaml
command:
  - --app-id
  - "232130"
  - --binary
  - /data/Binaries/Win64/KFGameSteamServer.bin.x86_64
  - --
  - "map?port=7707&queryport=20560&AdminPassword=${ADMIN_PASSWORD}"
```

## Environment variables

| Variable | Meaning |
|---|---|
| `PUID`, `PGID` | Run the server as this uid/gid. Default 1000. |
| `VALIDATE=1` | Force SteamCMD to verify an existing install. |
| `SKIP_UPDATE=1` | Start without contacting Steam at all. |
| `STEAMCMD_TIMEOUT` | Seconds before a wedged SteamCMD run is aborted. Unset by default, because a first install is legitimately slow. |
| `WINE_SHUTDOWN_TIMEOUT` | Seconds to wait for Wine to exit on shutdown. Default 30. |
| `DEBUG=1` | Shell tracing. **Prints the server argument list, so it will put passwords in `docker logs`.** Off by default. |

## Updating

The install dir is checked on every start:

- no server binary — full install with validation
- binary present — update without validation, which is much faster
- `VALIDATE=1` — update with validation anyway
- `SKIP_UPDATE=1` — no Steam contact at all

If Steam cannot be reached, the update is retried three times. After that an
existing install starts anyway, slightly stale, rather than leaving the server
offline because Steam was down. With no install to fall back on, the container
exits with an explanation.

## Hooks

Anything in `/custom-init.d/*.sh` runs in filename order after the update and
before the server starts. Hooks run as root, and ownership is normalised
afterwards, so a file a hook creates ends up owned by the server user. A hook
that exits non-zero warns and is skipped rather than taking the server down.

```yaml
volumes:
  - ./_build/custom-init.d:/custom-init.d:ro
```

## Secrets

Two mechanisms, easily confused:

- **`env_file:`** puts variables inside the container. Use it when the server
  reads its own settings from the environment.
- **`.env`** at the project root is what Compose substitutes into `${...}` in
  `compose.yml`. Use it when the value has to appear on the server's command
  line. `env_file` will not work for that; the variable is still unset when
  Compose parses the file.

`.env` and `_env/*.env` are gitignored.

## Server console

`stdin_open: true` and `tty: true` give you the server's own console:

```bash
docker attach necesse      # detach again with Ctrl-P Ctrl-Q
```

Detaching with Ctrl-C would signal the server instead, stopping it.

## Shutdown

Set `stop_grace_period` on every service. Docker's default is 10 seconds, then
SIGKILL, which is not enough for a game mid-save.

```yaml
stop_grace_period: 2m
```

`STOPSIGNAL SIGINT` is delivered straight to the server process, which is why
the entrypoint `exec`s it. For Wine, SIGINT does not reliably reach the game
through the Wine loader, so the Wine path traps it and shuts the prefix down
with `wineserver -k` instead. Add `init: true` to Wine services so the orphans
Wine leaves behind get reaped.

## Privileges

The container starts as root, because SteamCMD's cache is mounted under
`/root` and the install dir needs its ownership fixed. Only the server process
drops privileges, via `gosu`. `--root` keeps the server as root for the few
that need it.

## Volumes

```yaml
volumes:
  - ./_gamefiles/steamcache:/root/.local/share/Steam   # SteamCMD cache, shareable
  - ./_gamefiles/<game>:/data                          # install + saves
  - ./_build/custom-init.d:/custom-init.d:ro           # hooks, optional
```

The cache is mounted under `/root` on purpose: SteamCMD runs as root. Point
several services at the same cache to avoid re-downloading shared depots.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `no server binary at ... after the update` | Wrong `--binary` path, or a `--beta` branch that does not exist. Check the SteamCMD output above it. |
| Server starts and exits immediately, no error | A Linux binary being run under Wine. Check with `file`; on the wine image, pass `--no-wine`, or switch the service to the base image/target. |
| Half the server settings ignored | A string `command:` truncated at an `&`. Use list form. |
| `display :0 did not accept connections` | Xvfb failed to start. The log line above should say why. |
| Container hangs with SteamCMD `Retrying...` | No route to Steam. Reachability is checked first, so this should report instead; if it persists, set `STEAMCMD_TIMEOUT`. |
| Permission errors on the volumes | Set `PUID`/`PGID` to the owner of the host directories. |

## License

GPL-3.0 -- see [`LICENSE`](LICENSE).
