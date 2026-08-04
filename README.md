# claudebox

Claude Code, a Linux desktop, and a file manager — all in a browser tab, over your Tailscale network.

Built for the case where the device you want to work from can't run Claude Code itself: a tablet, a locked-down laptop, a borrowed machine. Everything runs on a server you control; the device only needs a browser. Authentication lives on the server, so the client never signs in to anything.

![claudebox desktop](docs/screenshot.png)

## What you get

A single page with four tabs:

| Tab | What it is |
|---|---|
| **Terminal** | Full tmux session over [ttyd](https://github.com/tsl0922/ttyd) — real TUI, colours, tabs, splits. Type `claude` to start. |
| **Desktop** | A real X desktop over [noVNC](https://novnc.com) with Chromium and the Claude Desktop Linux app running in it. |
| **Files** | [File Browser](https://filebrowser.org) for uploading and downloading. |
| **Paste image** | `Cmd+V` an image and get a server path to hand to Claude. |

Plus accounts with display names and icons, and live presence showing who is on which tab.

## Requirements

- A **dedicated** Ubuntu 22.04+ or Debian 12+ host (x86_64 or arm64). This installs system packages, adds a user with passwordless sudo, and takes over the desktop session — don't run it on a machine doing other work.
- A [Tailscale](https://tailscale.com) account. Nothing here listens on a public interface.
- **~6 GB of disk** and 2 GB of RAM. Playwright's Chromium is ~660 MB and Claude Desktop ~520 MB before the X stack and Node.

## Install

```bash
git clone https://github.com/kikoncuo/claudebox.git
cd claudebox
sudo ./install.sh
```

Then join your tailnet and publish the interfaces — both steps need you, because Tailscale login is interactive:

```bash
tailscale up --hostname=claudebox
```

Enable HTTPS certificates for your tailnet at [login.tailscale.com/admin/dns](https://login.tailscale.com/admin/dns), then:

```bash
tailscale serve --bg --https=8443  http://127.0.0.1:7681
tailscale serve --bg --https=10000 http://127.0.0.1:6080
tailscale serve --bg --https=10000 --set-path=/files http://127.0.0.1:8080
tailscale serve --bg --https=10000 --set-path=/api   http://127.0.0.1:8090
tailscale serve --bg --https=10000 --set-path=/paste http://127.0.0.1:8090
```

Open `https://<your-host>.ts.net:10000/` and create an account.

**Sign in to Claude Code once.** In the Terminal tab, run `claude` and complete the OAuth prompt. The login is stored on the server under `/home/claude/.claude`, which is why the browser device never authenticates. Claude Desktop, on the Desktop tab, has its own separate sign-in.

## Ports

Everything binds loopback. Tailscale is what makes any of it reachable.

| Port | Service |
|---|---|
| 7681 | ttyd (terminal) |
| 6080 | websockify / noVNC + the dashboard |
| 5900 | x11vnc (behind websockify) |
| 8080 | File Browser |
| 8090 | hub — accounts, presence, uploads |
| 9222 | Chromium CDP, for driving the browser from Claude |

## Docker

> **Status: unverified.** The image is still being fixed and has not yet built and booted end to end. The host installer above is the tested path — it is assembled from a running deployment. Use Docker only if you're willing to debug it.

Everything in one container, on one port, with nginx doing the path routing that `tailscale serve` does in the host install.

```bash
docker compose -f docker/compose.yml up -d --build
```

Then front `127.0.0.1:8080` with Tailscale on the host, or change the port binding in `compose.yml`.

Differences from the host install: supervisord replaces systemd, Tailscale is not included, and the terminal is served at `/terminal/` on the same origin instead of on `:8443`. The container needs `shm_size: 2gb` — Chromium and Electron both crash on Docker's 64 MB default.

## Security model

**Tailscale is the security boundary.** Everything binds `127.0.0.1`; the only way in is your tailnet.

The accounts are for identity, not access control — they exist so people can tell each other apart and see who's where. Anyone who can reach the host can reach the terminal, and **that terminal has passwordless sudo**, because Claude Code refuses to disable permission prompts while running as root. Do not expose these ports to the internet as-is. If you need that, put a real authenticating proxy in front and reconsider `--dangerously-skip-permissions` in `/etc/claudebox.env`.

The keyring password is stored on disk at `/opt/claudebox/keyring-pass`, because nothing can type a passphrase at boot. It satisfies libsecret so Claude Desktop can save your sign-in; it is not a secret from anyone who already has root.

## Terminal keys

| Key | Action |
|---|---|
| `Ctrl-b c` | New tab |
| `Ctrl-b ,` | Rename tab |
| `Ctrl-b n` / `p` | Next / previous tab |
| `Ctrl-b "` / `%` | Split horizontal / vertical |
| `Ctrl-b m` | Toggle mouse — off lets the browser select text |

Mouse capture is **off** by default and `CLAUDE_CODE_DISABLE_MOUSE=1` is set, because otherwise Claude Code grabs drag events and text selection stops working in the browser.

## Commands on the box

```
browser       # open or re-open Chromium on the desktop
claude-app    # open or re-open Claude Desktop
```

Closing a window doesn't kill these apps — Electron and Chrome keep running with no window — so these launchers ask the live instance for a window first and only restart the service if that fails. There are matching desktop icons.

## Layout

```
install.sh          Host installer (systemd)
systemd/            Unit files
bin/                browser, claude-app, ttyd launcher
config/             tmux, pcmanfm, GTK
desktop/            Desktop shortcuts
web/                Dashboard, paste page, wallpaper, noVNC clipboard sync
hub/hub.js          Accounts, presence (SSE) and uploads — no dependencies
docker/             Dockerfile, compose, nginx, supervisord
```

`hub.js` is plain Node with no npm dependencies: scrypt password hashing, HMAC-signed session cookies, and Server-Sent Events for presence.

## Known limits

- **Claude Desktop's Code panel needs hardware virtualisation.** It runs the agent's file and diff views inside a micro-VM via `cowork-linux-helper`. Without `/dev/kvm` the app logs `yukonSilver not supported` and `rootfs.img missing`, and the panel shows "Couldn't read this file" *even though edits are landing correctly on disk*. Most cloud VMs — Hetzner Cloud included — don't expose nested virtualisation, so this needs bare metal. **Claude Code in the Terminal tab is unaffected** and reads and writes the filesystem directly.
- **No image clipboard over VNC.** The RFB protocol's clipboard is text-only and predates binary data. Text syncs both ways; images go through the Paste tab.
- **Clipboard needs focus and permission.** Browsers only allow clipboard reads from a focused document, and Chrome prompts once per origin.
- **Claude Desktop on Linux is beta** — no Computer Use and no voice dictation yet.
- **noVNC caching.** Assets are served under a version-stamped path (`/v170/`) so a browser can't pair new HTML with stale JavaScript. The dashboard HTML itself can still cache; hard-reload after an upgrade.

## Updating

```bash
cd claudebox && git pull
sudo ./install.sh          # idempotent: skips existing users, secrets and accounts
```

Claude Code and Claude Desktop update themselves — Desktop through `apt upgrade`, since it comes from Anthropic's repo.

## Uninstalling

```bash
sudo systemctl disable --now claudebox claudebox-hub filebrowser chromium \
  claude-desktop desktop-icons tint2 x11vnc novnc openbox xvfb keyring
sudo rm -f /etc/systemd/system/{claudebox,claudebox-hub,filebrowser,chromium,claude-desktop,desktop-icons,tint2,x11vnc,novnc,openbox,xvfb,keyring}.service
sudo systemctl daemon-reload
sudo tailscale serve reset
sudo rm -rf /opt/claudebox /opt/novnc /opt/novnc-web /etc/claudebox.env
sudo rm -f /etc/sudoers.d/claude
sudo userdel -r claude          # deletes the Claude sign-in and File Browser database
```

`/srv/claudebox` — your work and uploads — is left alone. Remove it yourself if you mean to.

## Licence

MIT
