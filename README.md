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
│   ├── custom-init.d/      your hook scripts
│   └── enshrouded/         example per-game hook (env -> JSON config)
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

`compose.yml.example` documents every option inline and has five working
services to copy from. The rest of this file is the reference.

## Images and build targets

Two variants, as published images or local build targets:

| Variant | Published tag | Build target | Use for |
|---|---|---|---|
| base | `ghcr.io/alistair1231/steamcmd-server:latest` | `base` | Linux-native servers. Nearly everything. |
| wine | `ghcr.io/alistair1231/steamcmd-server:wine` | `wine` | Windows-only servers. Adds Wine, Xvfb and fonts. |

`:latest` is the base/native image, not "most recent build." CI publishes
both tags on every push to `main`.

```yaml
# Pull the published image.
image: ghcr.io/alistair1231/steamcmd-server:latest   # or :wine

# Or build it yourself.
build:
  context: ./_build
  target: base      # or: wine
```

`compose.yml.example` shows both forms side by side.

Check with `file` before choosing wine — directory names lie. KF2 ships a
native Linux binary inside a folder called `Win64`:

```bash
file /path/to/server/binary
# ELF 64-bit LSB executable  -> base
# PE32+ executable           -> wine
```

Windows binary on base: fails immediately with a clear error. Linux binary
under wine: starts and exits with no error, which looks like a crash loop.

`--wine` is the wine image's default; pass `--no-wine` there to run a
native binary instead. On base, `--wine` always fails.

In wine mode SteamCMD also fetches the Windows depots; without it, a
Windows-only app installs "successfully" with no executable.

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
> Compose shell-splits a string command, so `map?a=1&b=2` silently becomes
> `map?a=1` — the rest is dropped with no warning, and the server still starts.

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
| `STEAMCMD_TIMEOUT` | Seconds before a wedged SteamCMD run is aborted. Unset by default (first installs are slow). |
| `WINE_SHUTDOWN_TIMEOUT` | Seconds to wait for Wine to exit on shutdown. Default 30. |
| `DEBUG=1` | Shell tracing. **Prints the server argument list, so it will put passwords in `docker logs`.** Off by default. |

## Updating

The install dir is checked on every start:

- no server binary — full install with validation
- binary present — update without validation, which is much faster
- `VALIDATE=1` — update with validation anyway
- `SKIP_UPDATE=1` — no Steam contact at all

If Steam is unreachable, retries three times, then starts the existing install
anyway rather than staying offline. With no install to fall back on, exits
with an explanation.

## Hooks

`/custom-init.d/*.sh` runs in filename order, after the update and before the
server starts. Runs as root; ownership is normalised afterwards. A failing
hook warns and is skipped, not fatal.

```yaml
volumes:
  - ./_build/custom-init.d:/custom-init.d:ro
```

Mount a per-game directory instead when a hook only applies to one server.
`_build/enshrouded/10-config.sh` is a reusable pattern for servers that are
configured only through a JSON file: every `CFG_*` variable is written into
the file, with the variable name as the JSON path (`__` separates levels,
numbers index arrays). Only existing keys are set, each keeps its type, and
empty values are skipped. If the file does not exist yet, the hook runs the
server briefly to generate it, bounded by `GENERATE_TIMEOUT` (default 180s).

```yaml
environment:
  - CFG_slotCount=16                                     # .slotCount
  - CFG_userGroups__0__password=${ADMIN_PASSWORD}        # .userGroups[0].password
```

## Secrets

Two mechanisms, easily confused:

- **`env_file:`** puts variables inside the container. Use it when the server
  reads its own settings from the environment.
- **`.env`** at the project root feeds `${...}` substitution in `compose.yml`.
  Use it when a value must appear on the server's command line — `env_file`
  can't do that; the variable is still unset when Compose parses the file.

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

`STOPSIGNAL SIGINT` reaches the server directly, because the entrypoint
`exec`s it. Wine doesn't forward SIGINT reliably, so that path traps it and
runs `wineserver -k` instead. Add `init: true` on Wine services to reap its
orphans.

## Privileges

Starts as root (SteamCMD's cache is under `/root`, and ownership needs
fixing). Only the server process drops privileges, via `gosu`. `--root` keeps
it root for the few that need that.

## Volumes

```yaml
volumes:
  - ./_gamefiles/steamcache:/root/.local/share/Steam   # SteamCMD cache, shareable
  - ./_gamefiles/<game>:/data                          # install + saves
  - ./_build/custom-init.d:/custom-init.d:ro           # hooks, optional
```

Mounted under `/root` because SteamCMD runs as root. Share one cache across
services to skip re-downloading shared depots.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `no server binary at ... after the update` | Wrong `--binary` path, or a `--beta` branch that does not exist. Check the SteamCMD output above it. |
| `Success! App ... fully installed` but no `.exe` | A Windows-only app installed natively (base image or `--no-wine`), so SteamCMD fetched the (empty) Linux depots. |
| Server starts and exits immediately, no error | A Linux binary being run under Wine. Check with `file`; on the wine image, pass `--no-wine`, or switch the service to the base image/target. |
| Half the server settings ignored | A string `command:` truncated at an `&`. Use list form. |
| `display :0 did not accept connections` | Xvfb failed to start. The log line above should say why. |
| Container hangs with SteamCMD `Retrying...` | No route to Steam. Reachability is checked first, so this should report instead; if it persists, set `STEAMCMD_TIMEOUT`. |
| Permission errors on the volumes | Set `PUID`/`PGID` to the owner of the host directories. |

## License

GPL-3.0 -- see [`LICENSE`](LICENSE).
