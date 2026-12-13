# Architecture

`t3-termux` bridges the T3 Code Android app (`com.t3tools.t3code`) and a local Linux sandbox hosted inside Termux on the same device.

## Why proot-distro instead of native Termux glibc

Official T3 Code Linux releases (`t3-<version>-linux-arm64.tar.gz`) are dynamically linked against glibc (`GLIBC_2.28`) and ship native Node addons (`node-pty`, `koffi`, `onnxruntime-node`, `t3-resource-monitor`). Termux uses Android's Bionic libc and has no `/bin/sh`, `/usr/bin/env`, or `/lib/ld-linux-aarch64.so.1`.

Running `t3` directly in Termux with `glibc-repo` requires patching ELF interpreters (`patchelf`), clearing Termux's Bionic `LD_PRELOAD` (`libtermux-exec.so`), and working around shebang translation for every child script and coding agent.

Running `t3` inside a `proot-distro` Debian sandbox avoids those conflicts:

- Official `t3` ARM64 binaries and `t3 update` run unmodified.
- Coding agents (`claude`, `codex`, `pi`, `opencode`) and project toolchains (`npm`, `python3`, `git` hooks) see standard FHS paths (`/bin/sh`, `/usr/bin/env`, `/tmp`, `/etc/ssl/certs`).
- Agents run inside an isolated rootfs by default instead of directly in Android's Termux prefix. Shared storage (`/mnt/sdcard`) and Termux home (`/mnt/termux-home`) are opt-in bind mounts.
- `proot-distro login --isolated` prevents Termux host variables (`PREFIX`, `LD_LIBRARY_PATH`, `TMPDIR`, `LD_PRELOAD`) from leaking into the Linux environment.

The tradeoff is `ptrace` syscall overhead from `proot` and ~300 MB of rootfs storage. To prevent libuv crashes under Android's seccomp filter and `proot`, `t3-termux` exports `UV_USE_IO_URING=0` inside every sandbox invocation.

## Non-root sandbox user

`proot-distro` defaults to fake `uid 0` (root). T3 Code and tools such as `claude` and Chromium warn against or reject running as root. `t3-termux setup` creates a non-root user (`t3` by default, without passwordless `sudo`) and runs `t3`, agents, and interactive shells as that user. Use `proot-distro login <distro>` from Termux when root package administration is needed.

## Loopback networking and Android pairing

`proot` does not isolate the network namespace, and Android apps on the same phone share the loopback interface (`127.0.0.1`).

- `t3 serve` binds `127.0.0.1:3773` by default. No port is exposed on Wi-Fi or cellular interfaces unless `T3_TERMUX_LAN=true` or `--lan` is set.
- T3 Code Android permits cleartext HTTP in its Android `network_security_config.xml` and exposes the **Add Environment** screen at `t3code://connections/new?mode=direct` (`t3code://pair` is desktop-only, and Play Store mobile builds intentionally ignore `pairingUrl` query parameters in deep links for security).
- `t3-termux pair` runs `t3 auth pairing create --base-url http://127.0.0.1:<port> --json` inside the sandbox, copies `pairUrl` to the Android clipboard (via `termux-clipboard-set` or OSC 52), and launches `t3code://connections/new?mode=direct` via `am start` (falling back to `termux-open-url`). Pasting `pairUrl` into the **Address** field fills both Address and Code in one step.
- `t3 serve` also serves T3 Code's built-in PWA web UI directly at `http://127.0.0.1:<port>/`. Because `http://127.0.0.1` is a W3C secure context in Android browsers, `crypto.subtle`, WebSockets, and session cookies all work without TLS. `t3-termux web` (and `t3-termux pair --browser`) opens `http://127.0.0.1:<port>/pair#token=...` directly in the default Android browser so it pairs and signs in automatically without manual paste.

## WebApp hosting and headless browser debugging

T3 Code's built-in server browser uses Google Chrome for Testing's `linux-arm64` `chrome-headless-shell`, driven by bundled `playwright-core`, and streams tabs to the T3 Code Android app. Running that browser inside Termux `proot` requires four pieces that `t3-termux` wires together:

1. **Shared libraries and fonts.** `t3-termux setup` (and `t3-termux browser setup`) installs Chromium's Debian runtime libraries (selecting `t64` or legacy package names via `apt-cache policy`) plus `fontconfig` and `fonts-liberation`. Without fonts, Chromium starts and renders blank text.
2. **Writable `/dev/shm`.** Modern `proot-distro` (`containers/<name>/rootfs`) mounts its own `containers/<name>/shm` at `/dev/shm` automatically. On legacy `proot-distro` (`installed-rootfs/<name>`), `t3-termux` binds `$T3_TERMUX_STATE_DIR/shm` to `/dev/shm` so Chromium renderer processes do not crash.
3. **Browser sandbox flag.** User namespaces and Chromium's SUID sandbox are unavailable inside `proot`. `t3-termux` exports `T3CODE_SERVER_BROWSER_SANDBOX=0` in the server environment.
4. **Agent browser access and port discovery.** `t3-termux` sets `"enableAgentBrowserAccess": true` in `$T3CODE_HOME/userdata/settings.json` and installs `lsof` and `iproute2` so T3 Code discovers WebApp dev servers even when Android SELinux restricts `/proc/net/tcp`.

Any WebApp listening on `127.0.0.1:<port>` inside the sandbox is reachable both by T3's headless browser (for `preview_*` debugging and testing) and by native Android browsers via `t3-termux open <port>`.

## Security boundary

`proot` isolates filesystem paths and environment variables, not Linux kernel UIDs. Processes inside the Debian rootfs run under Android's Termux app UID, and `T3CODE_SERVER_BROWSER_SANDBOX=0` disables Chromium's internal sandbox so it can launch under `proot`.

- Treat the Termux sandbox as an isolated development workspace, not a hardened security boundary against untrusted code.
- Because Android apps in the same profile share `127.0.0.1`, a hostile app on the device could squat port `3773` while `t3-termux` is stopped. `t3-termux pair` warns when `/.well-known/t3/environment` answers without a tracked server PID, and `t3-termux stop` checks `/proc/<pid>/stat` start time before signaling to avoid PID-reuse accidents.
- Keep `T3_TERMUX_BIND_STORAGE=false` and `T3_TERMUX_BIND_TERMUX_HOME=false` unless you want agents to access `/mnt/sdcard` or Termux `$HOME`.
- Keep `T3_TERMUX_HOST=127.0.0.1` and `T3_TERMUX_LAN=false` unless you want devices on your local network to reach the pairing endpoint over cleartext HTTP.

## Lifecycle and idempotency

Termux has no `systemd`. `t3-termux` manages the background server with atomic PID and metadata writes (`server.pid`, `server.meta`), process-group termination on `stop`, wake-lock ownership tracking (`wakelock.owned`), and stale-PID reconciliation when Android kills the process. Users who want supervisor restarts can install the optional `termux-services` (`runit`) unit via `t3-termux service install` and the `Termux:Boot` hook via `t3-termux boot install`.
