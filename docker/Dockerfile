# claudebox in a single container.
# Everything the host install does, minus systemd (supervisord instead) and
# minus Tailscale (front the container yourself, or run Tailscale on the host).
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    DISPLAY=:99 \
    CLAUDEBOX_USER=claude \
    HOME=/home/claude

ARG TTYD_VER=1.7.7
ARG NOVNC_VER=v1.7.0

RUN apt-get update && apt-get install -y --no-install-recommends \
      curl ca-certificates gnupg git tmux jq less procps python3 ripgrep sudo openssl \
      xvfb x11vnc websockify openbox tint2 pcmanfm feh scrot wmctrl xdotool \
      x11-xserver-utils fonts-liberation papirus-icon-theme \
      gnome-keyring libsecret-1-0 libsecret-tools dbus-x11 \
      supervisor nginx xz-utils \
    && rm -rf /var/lib/apt/lists/*

# Node, from the official tarball rather than an apt repo. The NodeSource
# script can fail to register its repo yet still exit 0, which silently leaves
# you with distro Node and no npm.
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
      arm64) NA=arm64 ;; amd64) NA=x64 ;; *) echo unsupported >&2; exit 1 ;; \
    esac; \
    F="$(curl -fsSL https://nodejs.org/dist/latest-v22.x/ \
         | grep -o "node-v22\.[0-9.]*-linux-${NA}\.tar\.xz" | head -1)"; \
    test -n "$F"; \
    curl -fsSL "https://nodejs.org/dist/latest-v22.x/${F}" -o /tmp/node.tar.xz; \
    tar xJf /tmp/node.tar.xz -C /usr/local --strip-components=1; \
    rm -f /tmp/node.tar.xz; \
    node --version; npm --version

# ttyd
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
      arm64) A=aarch64 ;; amd64) A=x86_64 ;; *) echo unsupported >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /usr/local/bin/ttyd \
      "https://github.com/tsl0922/ttyd/releases/download/${TTYD_VER}/ttyd.${A}"; \
    chmod +x /usr/local/bin/ttyd

# noVNC, under a version-stamped path so browser caches can't mix versions.
RUN curl -fsSL -o /tmp/novnc.tar.gz \
      "https://github.com/novnc/noVNC/archive/refs/tags/${NOVNC_VER}.tar.gz" \
    && tar xzf /tmp/novnc.tar.gz -C /tmp \
    && mv "/tmp/noVNC-${NOVNC_VER#v}" /opt/novnc \
    && rm -f /tmp/novnc.tar.gz \
    && mkdir -p /opt/novnc-web \
    && ln -sfn /opt/novnc /opt/novnc-web/v170

# File Browser
RUN set -eux; \
    V="$(curl -fsSL https://api.github.com/repos/filebrowser/filebrowser/releases/latest | grep -m1 '"tag_name"' | cut -d'"' -f4)"; \
    curl -fsSL -o /tmp/fb.tar.gz "https://github.com/filebrowser/filebrowser/releases/download/${V}/linux-$(dpkg --print-architecture)-filebrowser.tar.gz"; \
    tar xzf /tmp/fb.tar.gz -C /tmp filebrowser; \
    install -m 0755 /tmp/filebrowser /usr/local/bin/filebrowser; \
    rm -f /tmp/fb.tar.gz /tmp/filebrowser

# Claude Desktop (official apt repo; x86_64/arm64 only)
RUN curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc \
      https://downloads.claude.ai/claude-desktop/key.asc \
    && echo "deb [signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
      > /etc/apt/sources.list.d/claude-desktop.list \
    && apt-get update \
    && (apt-get install -y claude-desktop || echo "claude-desktop unavailable; continuing") \
    && rm -rf /var/lib/apt/lists/*

# Unprivileged user with passwordless sudo. Claude Code refuses to disable
# permission prompts while running as root, so it must not be root.
RUN useradd -m -s /bin/bash claude \
    && echo "claude ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/claude \
    && chmod 0440 /etc/sudoers.d/claude \
    && mkdir -p /srv/claudebox/uploads /opt/claudebox \
    && chown -R claude:claude /srv/claudebox /opt/claudebox

# Playwright Chromium + Claude Code, both as the claude user.
# apt-get update first: playwright install-deps shells out to apt, and earlier
# layers cleared the package lists.
RUN apt-get update \
    && npm install -g playwright@latest \
    && playwright install-deps chromium \
    && rm -rf /var/lib/apt/lists/*
USER claude
RUN playwright install chromium \
    && curl -fsSL https://claude.ai/install.sh | bash
USER root
RUN set -eux; \
    C="$(find /home/claude/.cache/ms-playwright -maxdepth 3 -path '*chrome-linux64/chrome' | head -1)"; \
    ln -sf "$C" /usr/local/bin/chromium; \
    ln -sf "$C" /usr/local/bin/google-chrome

COPY hub/hub.js              /opt/claudebox/hub.js
COPY web/paste.html          /opt/claudebox/paste.html
COPY web/wallpaper.html      /opt/claudebox/wallpaper.html
COPY web/dashboard.html      /opt/novnc-web/index.html
COPY web/clipboard-sync.js   /opt/novnc/app/clipboard-sync.js
COPY bin/browser             /usr/local/bin/browser
COPY bin/claude-app          /usr/local/bin/claude-app
COPY config/tmux.conf        /home/claude/.tmux.conf
COPY config/desktop-items-0.conf /home/claude/.config/pcmanfm/default/desktop-items-0.conf
COPY config/gtk-settings.ini /home/claude/.config/gtk-3.0/settings.ini
COPY desktop/               /home/claude/Desktop/
COPY docker/supervisord.conf /etc/supervisor/conf.d/claudebox.conf
COPY docker/nginx.conf       /etc/nginx/sites-available/default
COPY docker/entrypoint.sh    /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/browser /usr/local/bin/claude-app \
      /home/claude/Desktop/*.desktop \
    && chown -R claude:claude /home/claude /opt/claudebox \
    && python3 - <<'PY'
import io
p = "/opt/novnc/vnc.html"
s = io.open(p, encoding="utf-8").read()
a = 'import UI from "./app/ui.js";'
if "clipboard-sync.js" not in s and a in s:
    io.open(p, "w", encoding="utf-8").write(s.replace(a, a
        + '\n        import { installClipboardSync } from "./app/clipboard-sync.js";'
        + "\n        installClipboardSync(UI);", 1))
PY

# Single port: nginx fronts the dashboard, terminal, desktop, files and API.
EXPOSE 80
VOLUME ["/srv/claudebox", "/home/claude/.claude"]
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
