<img src="assets/icon.svg" width="64" height="64" alt="">

# t3-termux

Run T3 Code inside a Termux Linux sandbox so the T3 Code Android app or an Android browser can connect over `127.0.0.1`, run coding agents, host local WebApps, and debug them with T3's headless Chromium browser.

## Architecture overview

```text
Android (T3 Code app or Chrome/Firefox)
  |  HTTP / WebSocket on shared loopback 127.0.0.1:3773
  v
Termux host (t3-termux CLI, am start, termux-wake-lock, runit/Termux:Boot)
  |  proot-distro login debian --isolated --user t3
  v
Debian arm64 sandbox (non-root user t3, /bin/sh, glibc >= 2.28)
  +-- t3 serve (unmodified official linux-arm64 release)
  +-- coding agents (claude, codex, pi, opencode, etc.)
  +-- WebApp dev servers (node, npm, python3, lsof, ss)
  +-- chrome-headless-shell (linux-arm64, T3CODE_SERVER_BROWSER_SANDBOX=0)
```

Official T3 Code Linux binaries link against glibc (`GLIBC_2.28`) and ship native Node addons (`node-pty`, `koffi`, `onnxruntime-node`, `t3-resource-monitor`). Running them inside a `proot-distro` Debian container avoids `patchelf` and Bionic `LD_PRELOAD` (`libtermux-exec.so`) conflicts and gives coding agents standard Linux paths (`/bin/sh`, `/usr/bin/env`, `/etc/ssl/certs`). See [docs/architecture.md](docs/architecture.md) for full design rationale.

## Requirements

- An arm64 or x86_64 Android phone.
- [Termux](https://termux.dev/) from F-Droid or GitHub Releases (do not use the outdated Google Play build).
- [T3 Code for Android](https://play.google.com/store/apps/details?id=com.t3tools.t3code), or an Android browser (Chrome, Firefox, Brave).
- Optional: `termux-api` (`pkg install termux-api` plus the Termux:API app) for reliable Android clipboard copy.
- At least 1 GB of free storage for the Debian rootfs, `t3`, Node.js, and `chrome-headless-shell`.

## Install and pair

1. Install `t3-termux` in Termux from a git clone or directly with `curl`.

```sh
git clone https://github.com/ivanfoong/t3-termux.git
cd t3-termux
./install.sh
```

Or install without cloning (optionally pin a commit/tag with `T3_TERMUX_REF` and digest with `T3_TERMUX_SHA256`):

```sh
curl -fsSL https://raw.githubusercontent.com/ivanfoong/t3-termux/main/install.sh | bash
```

2. Create the Debian Linux sandbox, install WebApp runtimes, install Chromium shared libraries and fonts, install `t3`, and turn on agent browser access.

```sh
t3-termux setup
```

3. Install and authenticate at least one coding agent inside the sandbox.

```sh
t3-termux shell
npm install -g @anthropic-ai/claude-code
claude auth login
exit
```

4. Start the sandbox server and connect from either the T3 Code Android app or an Android browser.

**Option A: T3 Code Android app**

```sh
t3-termux start
t3-termux pair
```

`t3-termux pair` mints a one-time pairing token for `http://127.0.0.1:3773`, copies the Pairing URL to the Android clipboard (via `termux-clipboard-set` or OSC 52), and opens **Add environment** (`t3code://connections/new?mode=direct`) in T3 Code Android. Play Store builds intentionally block deep-link autofill for security, so paste the Pairing URL into the **Address** field (pasting into **Address** splits it into both **Address** and **Code**; pasting into **Code** does not) and tap the checkmark.

**Option B: Android browser (Chrome, Firefox, Brave)**

```sh
t3-termux web
```

`t3-termux web` starts the server if needed, mints a one-time pairing link (`http://127.0.0.1:3773/pair#token=...`), and opens T3 Code's built-in web app in your default Android browser so it signs in automatically with zero copy-paste. Because `http://127.0.0.1` is a W3C secure context in browsers, WebSockets, `crypto.subtle`, and session cookies work without TLS. You can use **Add to Home screen** in Android Chrome to install it as a standalone PWA, or run `t3-termux web --no-pair` later to reopen `http://127.0.0.1:3773/`.

## Run WebApps and test in the browser

`t3-termux setup` configures the sandbox for WebApp development and browser testing by default:

- Installs `nodejs`, `npm`, `python3`, `lsof`, and `iproute2` (`ss`) so agents can run dev servers (Vite, Next.js, Flask, FastAPI) and T3 Code can discover listening ports even if Android SELinux restricts `/proc/net/tcp`.
- Installs headless Chromium shared libraries (selecting Debian `t64` or legacy library names dynamically via `apt-cache policy`) plus `fontconfig` and `fonts-liberation` so `linux-arm64` `chrome-headless-shell` renders text instead of blank glyphs.
- Exports `UV_USE_IO_URING=0` (prevents libuv crashes under Android seccomp and `proot`), `T3CODE_SERVER_BROWSER_SANDBOX=0`, and `T3CODE_PORT_DISCOVERY=1`.
- Uses modern `proot-distro`'s built-in `containers/<name>/shm` bind for `/dev/shm` (and binds `$T3_TERMUX_STATE_DIR/shm:/dev/shm` on legacy `installed-rootfs` installs) so Chromium renderer processes have writable shared memory.
- Sets `"enableAgentBrowserAccess": true` in `$T3CODE_HOME/userdata/settings.json` (preserving any explicit `false` override) so agents can use T3's `preview_*` tools to open tabs, inspect accessibility trees, read console and network errors, click, type, evaluate JavaScript, and take screenshots.

Verify WebApp serving and browser readiness at any time:

```sh
t3-termux browser status
t3-termux browser test
```

Inspect active dev server ports or open a running WebApp in your phone's browser:

```sh
t3-termux ports
t3-termux open 5173
```

Because Android shares `127.0.0.1` across apps in the same user profile, any WebApp bound to `127.0.0.1:<port>` inside the sandbox is reachable from T3 Code's browser panel and from Android Chrome or Firefox at `http://127.0.0.1:<port>`.

## Commands

| Command | Action |
| --- | --- |
| `t3-termux setup [options]` | Install the `proot-distro` sandbox, WebApp tools, browser dependencies, and `t3`. Options: `--distro`, `--user`, `--port`, `--name`, `--force-t3`, `--no-browser`, `--no-webapp-tools`, `--bind-storage`, `--bind-termux-home`. |
| `t3-termux start [options]` | Start `t3 serve` on `127.0.0.1:3773` (default) and wait for `/.well-known/t3/environment`. Options: `--foreground`, `--lan`, `--no-lan`, `--host`, `--port`. |
| `t3-termux stop` | Stop the running sandbox server process group and release the Termux wake lock. |
| `t3-termux restart [options]` | Stop and start the sandbox server. |
| `t3-termux status [--json]` | Report sandbox install state, PID, health endpoint, and environment id. |
| `t3-termux logs [-f] [-n <lines>]` | Print or follow server logs. |
| `t3-termux pair [options]` | Mint a one-time pairing token and open T3 Code Android. Options: `--browser`, `--host`, `--ttl`, `--label`, `--variant production\|preview\|development`, `--no-clipboard`, `--no-open`, `--json`. |
| `t3-termux web [options]` | Start the server if stopped and open T3 Code's Web UI signed in inside Android's browser. Options: `--no-start`, `--no-pair`, `--no-clipboard`, `--no-open`, `--host`, `--ttl`, `--label`, `--json`. |
| `t3-termux connect [args...]` | Run `t3 connect` inside the sandbox for remote T3 Connect access. |
| `t3-termux browser setup\|status\|test [--allow-remote] [port\|url]` | Configure, inspect, or smoke-test headless browser and WebApp support (`test` restricts to loopback unless `--allow-remote` is passed). |
| `t3-termux ports` | List listening TCP ports inside the sandbox. |
| `t3-termux open <port\|url>` | Open a sandbox WebApp URL in Android's browser. |
| `t3-termux shell` | Open an interactive bash shell inside the Linux sandbox as the non-root sandbox user. |
| `t3-termux exec <cmd...>` | Run one command inside the Linux sandbox as the sandbox user. |
| `t3-termux t3 <args...>` | Pass arguments directly to `t3` inside the sandbox. |
| `t3-termux service install\|uninstall\|status` | Manage a `termux-services` (`runit`) background service. |
| `t3-termux boot install\|uninstall\|status` | Manage a `Termux:Boot` startup hook. |
| `t3-termux doctor` | Check Android, Termux, sandbox, WebApp, browser, and coding agent health. |
| `t3-termux update` | Update `t3` inside the sandbox and restart the server if it was running. |
| `t3-termux uninstall [--purge]` | Stop the server and remove hooks. Pass `--purge` to delete the rootfs, state, and config. |

Global flags accepted before the command: `--config <path>`, `-h`/`--help`, `-v`/`--version`.

## Filesystem layout

Paths on the Termux host:

| Path | Purpose |
| --- | --- |
| `$PREFIX/bin/t3-termux` (or `~/.local/bin/t3-termux`) | Installed launcher script created by `install.sh`. |
| `~/.local/share/t3-termux/` | Installed `bin/t3-termux` and `lib/*.sh` modules. |
| `~/.config/t3-termux/config.env` | Persistent `KEY=VALUE` configuration (`0600`). |
| `~/.local/state/t3-termux/server.pid` | Active background server PID (written atomically). |
| `~/.local/state/t3-termux/server.meta` | Active host, port, distro, user, and start timestamp. |
| `~/.local/state/t3-termux/server.log` | Server stdout and stderr (rotates at 5 MiB; never stores pairing tokens). |
| `~/.local/state/t3-termux/wakelock.owned` | Marker written only when `t3-termux` acquired `termux-wake-lock`. |
| `$PREFIX/var/lib/proot-distro/containers/<distro>/rootfs` | Modern `proot-distro` container rootfs (`installed-rootfs/<distro>` on legacy versions). |
| `$PREFIX/var/service/t3-termux/` | Optional `termux-services` (`runit`) service directory. |
| `~/.termux/boot/t3-termux` | Optional `Termux:Boot` script. |

Paths inside the Linux sandbox:

| Path | Purpose |
| --- | --- |
| `/home/<user>/workspace` | Default working directory passed to `t3 serve`. |
| `/home/<user>/.local/bin/t3` | Official `t3` CLI launcher. |
| `/home/<user>/.t3/userdata/settings.json` | T3 Code server settings (`environmentName`, `enableAgentBrowserAccess`). |
| `/home/<user>/.t3/tools/chrome-headless-shell/` | Headless Chromium downloaded on first browser tab open. |

## Keep the server alive on Android

Android kills background processes unless you adjust two system settings:

1. Disable battery optimization for **Termux** in Android Settings.
2. On Android 12 or newer (SDK 31+), disable the Phantom Process Killer so Android does not terminate Termux when coding agents spawn more than 32 child processes. Turn on **Developer options > Disable child process restrictions**, or run this ADB command from a computer:

```sh
adb shell settings put global settings_enable_monitor_phantom_procs false
```

For supervised restarts, install `termux-services` (`pkg install termux-services`), restart Termux, and run `t3-termux service install`. Do not run `t3-termux start` manually while the `runit` service is active on the same port. For automatic startup on phone reboot, install the `Termux:Boot` app and run `t3-termux boot install`.

## Security boundary

`proot` isolates filesystem paths and environment variables, not Linux kernel UIDs. Processes inside the Debian container execute under Termux's Android UID, and `T3CODE_SERVER_BROWSER_SANDBOX=0` disables Chromium's internal sandbox so it can start under `proot`.

- Treat the container as an isolated development workspace, not a hardened sandbox against hostile code.
- The non-root sandbox user (`t3`) does not receive passwordless `sudo`. Run `proot-distro login debian` directly from Termux if you need root access for system packages.
- Android apps in the same user profile share `127.0.0.1`. While `t3-termux` is stopped, another hostile app on the same device could bind port `3773`; `t3-termux pair` warns if the port answers without a tracked `t3-termux` PID.
- Pass `--no-clipboard` to `pair` or `web` if you do not want the one-time pairing URL copied to Android's clipboard. `t3-termux web` passes the one-time pairing URL through Android's `VIEW` intent to launch your browser.
- Keep `T3_TERMUX_HOST=127.0.0.1` and `T3_TERMUX_LAN=false` unless you want devices on your Wi-Fi or tailnet to reach the pairing port over cleartext HTTP.
- Keep `T3_TERMUX_BIND_STORAGE=false` and `T3_TERMUX_BIND_TERMUX_HOME=false` unless you want agents to read or write `/mnt/sdcard` or Termux `$HOME`.
- `config.env` is parsed line-by-line against an explicit key whitelist without `source` or `eval`. `T3_TERMUX_INSTALL_URL` must be an `https://` URL.

## Configuration

`t3-termux` reads `$HOME/.config/t3-termux/config.env` (`KEY=VALUE`, no shell expansion). Environment variables override file values, and CLI flags override both.

| Key | Default | Description |
| --- | --- | --- |
| `T3_TERMUX_STATE_DIR` | `$HOME/.local/state/t3-termux` | Directory for PID, metadata, logs, and wake-lock marker. |
| `T3_TERMUX_DISTRO` | `debian` | `proot-distro` container name. |
| `T3_TERMUX_USER` | `t3` | Non-root user created inside the sandbox. |
| `T3_TERMUX_WORKSPACE` | `/home/<user>/workspace` | Default working directory inside the sandbox. |
| `T3_TERMUX_HOST` | `127.0.0.1` | Server bind address. Keep `127.0.0.1` for on-device access only. |
| `T3_TERMUX_PORT` | `3773` | Server port. |
| `T3_TERMUX_LAN` | `false` | Pass `--lan` to `t3 serve` for local network access. |
| `T3_TERMUX_ENV_NAME` | `Termux Sandbox` | Environment label shown in T3 Code clients. |
| `T3_TERMUX_T3_CHANNEL` | `stable` | T3 Code release train (`stable`, `nightly`, or `preview`). |
| `T3_TERMUX_T3_VERSION` | empty | Pin a specific T3 Code version. |
| `T3_TERMUX_INSTALL_URL` | `https://t3.codes/install.sh` | Installer URL used during `setup`. |
| `T3_TERMUX_APP_VARIANT` | `production` | Android app target (`production`, `preview`, or `development`). |
| `T3_TERMUX_WAKE_LOCK` | `true` | Acquire `termux-wake-lock` while the server runs. |
| `T3_TERMUX_BROWSER_ENABLED` | `true` | Install Chromium deps, configure `/dev/shm`, and enable agent browser access. |
| `T3_TERMUX_WEBAPP_TOOLS` | `true` | Install `nodejs`, `npm`, `python3`, `lsof`, and `iproute2`. |
| `T3_TERMUX_BIND_STORAGE` | `false` | Mount `$HOME/storage/shared` at `/mnt/sdcard` inside the sandbox. |
| `T3_TERMUX_BIND_TERMUX_HOME` | `false` | Mount Termux `$HOME` at `/mnt/termux-home` inside the sandbox. |
| `T3_TERMUX_EXTRA_BINDS` | empty | Comma-separated `host_path:guest_path` absolute bind mounts. |

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `proot warning: can't sanitize binding "/proc/self/fd/1"` | Harmless `proot` stderr notice when stdout is captured in a pipe. | Ignore it. Commands continue normally. |
| `t3-termux pair` opens a blank **Add environment** screen | Play Store builds ignore `pairingUrl` deep-link parameters for security. | Paste the printed `Pairing URL` into the **Address** field (fills both **Address** and **Code**), or use `t3-termux web`. |
| `t3-termux browser test` prints `Browser render: SKIP` | `t3` downloads `chrome-headless-shell` (~130 MB) lazily on the first browser tab. | Open one Browser tab in T3 Code on **Termux Sandbox**, then re-run `t3-termux browser status` and `t3-termux browser test`. |
| Agents or dev servers exit suddenly in the background | Android 12+ Phantom Process Killer caps child processes at 32, or battery optimization froze Termux. | Disable battery optimization for Termux and disable child process restrictions (see above). |
| Need to pair another device on the same Wi-Fi or Tailnet | Default bind is `127.0.0.1` only. | Run `t3-termux restart --lan` and `t3-termux pair --host <phone-lan-ip>`, or run `t3-termux connect` for T3 Connect. |
| Agents need access to Android `/sdcard` files | Storage bind mount is off by default. | Run `termux-setup-storage`, then `t3-termux setup --bind-storage` and `t3-termux restart`. |

## Development and testing

Repository layout:

- `bin/t3-termux`: CLI dispatcher and global flags.
- `lib/common.sh`: Config parser, validators, atomic writes, URL encoding, and JSON helpers.
- `lib/sandbox.sh`: `proot-distro` container detection, bind mounts, bootstrap, and `t3` installation.
- `lib/lifecycle.sh`: Daemon start/stop/restart, wake lock, `runit`, and `Termux:Boot`.
- `lib/pair.sh`: `pair`, `web`, `connect`, clipboard copy, and Android intent launch.
- `lib/browser.sh`: `browser setup|status|test`, `ports`, and `open`.
- `lib/doctor.sh`: Host and sandbox diagnostics.
- `tests/`: Unit tests, fake-`proot-distro` behavioral tests, and `tests/test_real_t3_e2e.sh` (runs against a real local `t3` binary when `t3` is on `PATH`).

Run syntax checks (`bash -n`), optional `shellcheck`, and the full test suite:

```sh
bash scripts/check.sh
```
