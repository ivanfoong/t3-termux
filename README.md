<img src="assets/icon.svg" width="64" height="64" alt="">

# t3-termux

Run T3 Code inside a Termux Linux sandbox so the T3 Code Android app can connect to your phone over `127.0.0.1`, run coding agents, host local WebApps, and debug them with T3's headless Chromium browser.

## Requirements

- An arm64 or x86_64 Android phone.
- [Termux](https://termux.dev/) from F-Droid or GitHub Releases (do not use the outdated Google Play build).
- [T3 Code for Android](https://play.google.com/store/apps/details?id=com.t3tools.t3code).
- At least 1 GB of free storage for the Debian rootfs, `t3`, Node.js, and Chromium headless shell.

## Install and pair

1. Clone this repository in Termux and install the `t3-termux` command.

```sh
git clone https://github.com/ivanfoong/t3-termux.git
cd t3-termux
./install.sh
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

4. Start the sandbox server and connect from the T3 Code Android app or an Android browser.

**Option A: T3 Code Android app**

```sh
t3-termux start
t3-termux pair
```

`t3-termux pair` mints a one-time pairing token for `http://127.0.0.1:3773`, copies the Pairing URL to the Android clipboard (via `termux-clipboard-set` or OSC 52), and opens **Add environment** (`t3code://connections/new?mode=direct`) in T3 Code Android. Store builds intentionally block deep-link autofill for security, so paste the Pairing URL into the **Address** field (T3 Code Android splits it into **Address** and **Code** automatically) and tap the checkmark.

**Option B: Android browser (Chrome, Firefox, Brave)**

```sh
t3-termux web
```

`t3-termux web` starts the server if needed, mints a one-time pairing link (`http://127.0.0.1:3773/pair#token=...`), and opens T3 Code's built-in web app in your default Android browser so it signs in automatically with zero copy-paste. You can also use **Add to Home screen** in Android Chrome to install it as a full-screen web app. Pass `t3-termux web --no-pair` later once your browser session cookie is saved.

## Run WebApps and test in the browser

`t3-termux setup` configures the sandbox for WebApp development and browser testing by default:

- Installs `nodejs`, `npm`, `python3`, `lsof`, and `iproute2` so agents can start dev servers (Vite, Next.js, Flask, FastAPI) and T3 Code can discover their ports.
- Installs headless Chromium shared libraries and Liberation fonts so T3 Code's `linux-arm64` `chrome-headless-shell` renders pages with readable text.
- Mounts a writable `/dev/shm` directory and exports `T3CODE_SERVER_BROWSER_SANDBOX=0` so Chromium runs inside `proot`.
- Sets `"enableAgentBrowserAccess": true` in `$T3CODE_HOME/userdata/settings.json` so agents can open tabs, inspect accessibility trees, read console and network errors, click, type, evaluate JavaScript, and capture screenshots.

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

Because Android shares `127.0.0.1` across apps, any WebApp bound to `127.0.0.1:<port>` inside the sandbox is reachable from T3 Code's built-in browser panel and from Android Chrome or Firefox at `http://127.0.0.1:<port>`.

## Commands

| Command | Action |
| --- | --- |
| `t3-termux setup` | Install the `proot-distro` Debian sandbox, WebApp tools, browser dependencies, and `t3`. |
| `t3-termux start [--foreground] [--lan] [--port <p>]` | Start `t3 serve` on `127.0.0.1:3773` (default) and wait for `/.well-known/t3/environment`. |
| `t3-termux stop` | Stop the running sandbox server and release the Termux wake lock. |
| `t3-termux restart` | Stop and start the sandbox server. |
| `t3-termux status [--json]` | Report sandbox install state, PID, health endpoint, and environment id. |
| `t3-termux logs [-f] [-n <lines>]` | Print or follow server logs. |
| `t3-termux pair [--browser] [--variant production\|preview\|development] [--no-open] [--json]` | Mint a one-time pairing token and open T3 Code Android (or the Android browser with `--browser`). |
| `t3-termux web [--no-start] [--no-pair] [--no-open] [--json]` | Start the server if stopped and open T3 Code's built-in Web UI signed in inside your Android browser. |
| `t3-termux connect [args...]` | Run `t3 connect` inside the sandbox if you also want remote T3 Connect access. |
| `t3-termux browser setup\|status\|test [port\|url]` | Configure, inspect, or smoke-test headless browser and WebApp support. |
| `t3-termux ports` | List listening TCP ports inside the sandbox. |
| `t3-termux open <port\|url>` | Open a sandbox WebApp URL in Android's browser. |
| `t3-termux shell` | Open an interactive shell inside the Linux sandbox as the non-root sandbox user. |
| `t3-termux exec <cmd...>` | Run one command inside the Linux sandbox. |
| `t3-termux t3 <args...>` | Pass arguments straight to `t3` inside the sandbox. |
| `t3-termux service install\|uninstall\|status` | Manage a `termux-services` (`runit`) service. |
| `t3-termux boot install\|uninstall\|status` | Manage a `Termux:Boot` startup hook. |
| `t3-termux doctor` | Check Android, Termux, sandbox, WebApp, browser, and coding agent health. |
| `t3-termux update` | Update `t3` inside the sandbox and restart the server if it was running. |
| `t3-termux uninstall [--purge]` | Stop the server and remove hooks. Pass `--purge` to delete the rootfs and state. |

## Keep the server alive on Android

Android aggressively kills background processes unless you configure two settings:

1. Disable battery optimization for **Termux** in Android Settings.
2. On Android 12 or newer (SDK 31+), disable the Phantom Process Killer so Android does not terminate Termux when coding agents spawn more than 32 child processes. Turn on **Developer options > Disable child process restrictions**, or run this ADB command from a computer:

```sh
adb shell settings put global settings_enable_monitor_phantom_procs false
```

For supervised restarts, install `termux-services` (`pkg install termux-services`), restart Termux, and run `t3-termux service install`. For automatic startup on phone reboot, install the `Termux:Boot` app and run `t3-termux boot install`.

## Configuration

`t3-termux` reads `$HOME/.config/t3-termux/config.env` (`KEY=VALUE`, parsed without shell execution). Environment variables override file values, and CLI flags override both.

| Key | Default | Description |
| --- | --- | --- |
| `T3_TERMUX_DISTRO` | `debian` | `proot-distro` distribution name. |
| `T3_TERMUX_USER` | `t3` | Non-root user created inside the sandbox. |
| `T3_TERMUX_HOST` | `127.0.0.1` | Server bind address. Keep `127.0.0.1` for on-device access only. |
| `T3_TERMUX_PORT` | `3773` | Server port. |
| `T3_TERMUX_LAN` | `false` | Pass `--lan` to `t3 serve` for local network access. |
| `T3_TERMUX_ENV_NAME` | `Termux Sandbox` | Environment label shown in T3 Code Android. |
| `T3_TERMUX_T3_CHANNEL` | `stable` | T3 Code release train (`stable`, `nightly`, or `preview`). |
| `T3_TERMUX_T3_VERSION` | empty | Pin a specific T3 Code version. |
| `T3_TERMUX_APP_VARIANT` | `production` | Android app target (`production`, `preview`, or `development`). |
| `T3_TERMUX_WAKE_LOCK` | `true` | Acquire `termux-wake-lock` while the server runs. |
| `T3_TERMUX_BROWSER_ENABLED` | `true` | Install Chromium deps, bind `/dev/shm`, and enable agent browser access. |
| `T3_TERMUX_WEBAPP_TOOLS` | `true` | Install `nodejs`, `npm`, `python3`, `lsof`, and `iproute2`. |
| `T3_TERMUX_BIND_STORAGE` | `false` | Mount `$HOME/storage/shared` at `/mnt/sdcard` inside the sandbox. |
| `T3_TERMUX_BIND_TERMUX_HOME` | `false` | Mount Termux `$HOME` at `/mnt/termux-home` inside the sandbox. |
| `T3_TERMUX_EXTRA_BINDS` | empty | Comma-separated `host_path:guest_path` absolute bind mounts. |

## Development and verification

Run syntax checks and the test suite (including an end-to-end test against a local `t3` binary when installed):

```sh
bash scripts/check.sh
```

See [docs/architecture.md](docs/architecture.md) for the design choices and Android constraints.
