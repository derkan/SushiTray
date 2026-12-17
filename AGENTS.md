# SushiTray — Agent Guide

macOS menu bar app that runs and controls a local `sushi serve` process.

---

## Engineering norms

- Prefer the simplest implementation that meets current requirements.
- Keep modules focused: AppKit chrome, process lifecycle, discovery, config, SwiftUI settings.
- Do not add speculative abstractions.

---

## Tech stack

| Item | Choice |
|------|--------|
| Language | Swift 5.9+ |
| UI | AppKit status item + NSMenu; SwiftUI Settings window |
| Minimum OS | macOS 13 |
| Build | SPM + Makefile → `SushiTray.app` |
| Config | UserDefaults (`serveCommand`, `cachedModels`); serving options live in Sushi web settings (`/settings`, `~/.sushi/model-settings.json`) |
| Server binary | `sushi` on PATH or absolute path in command |

---

## Menu

1. Live status card — models with web-settings badges (`MTP · KV8 · 256k · Loop T2` from `~/.sushi/model-settings.json`), click-to-copy `/v1` API URL, decode (trend vs 5-min average) / last prefill (trend vs previous) / GPU MHz, gradient 5-minute decode graph with peak, request strip (succeeded/failed+rejected, active/waiting, prefix-cache token hit %, average TTFT), GPU clock (`gpu_clock_mhz / gpu_clock_max_mhz`) / RAM / CONTEXT bars, then Start Server / Stop Server in one row. While running with nothing loaded, Start becomes Load Last Model (`lastLoadedModel` default)
2. Models ▸ — API → cache → `--model`/`--model-dir` disk. A model's `meta.pack_update` shows an `Update x.y` card badge and Models ▸ item that call `POST /v1/downloads {repo}` (the web Update; Sushi returns 409 for a loaded pack, so unload first and reload when the job is done); progress polls `GET /v1/downloads?background=1`; one system notification per new revision and on completion
3. Dashboard / Chat browser links
4. Server Log (`⌘L`) — separate live log window
5. Settings… (`⌘,`) — app preferences only; a Server Settings button opens the web `/settings` page (no command editor, profiles, or docs link)
6. About SushiTray
7. Quit (`⌘Q`)

---

## Server lifecycle

- The serve command is internal (default `sushi serve`); legacy saved commands are reduced once to `--model`, `--model-dir`, `--host`, `--port`, `--api-key`, `--api-key-env`, `--log-file`. Without `--port`, use `server.port` from `~/.sushi/model-settings.json`, else 12345.
- Tokenize serve command (shell-style `#` comments are dropped, like bash); resolve binary; inject `--log-file` (default `~/.sushi/logs/sushi.log`) if missing. Never pass `--parent-pid` (Sushi 1.10+ rejects it).
- Spawn via `Process` argv (not shell).
- Stop: SIGTERM then SIGKILL after ~3s.
- Requires Sushi 1.5.0+: poll authenticated `/metrics.json?since=…` for readiness, live decode deltas, cached-token-adjusted prefill, GPU clock and server memory.
- While loading, center the static `SUSHITRAY` label on the second matrix row.
- Model state comes from fresh `/v1/models` responses for the launched model: centered amber animated `LOADING`, green `READY` before rates exist, red `ERROR` (no `S:` prefix); preserve active and last prefill display. Poll every second while loading. Use two fixed 12-character Menlo Regular 8.5 pt rows, with cell widths measured from the font and a dim dot grid for status/rate/progress so the tray does not resize between states.
- Prefill progress uses `prefill_tokens_live / prefill_tokens_expected` for the uncached prompt tail; known targets light the shared LED matrix cells; unknown targets show shimmering `P: prefill..` text matching model loading, respecting Reduce Motion.
- CTX tray bar uses `context_tokens / context_length` for exactly one active prefill/decode session; ignore cached sessions. Keep its slot reserved and dimmed when unavailable to avoid resizing.
- The menu card and MEM bar use the server’s `memory_mb` footprint against physical RAM, matching Dashboard.
- Publish metrics only when values change; keep graph history non-published and update the dropdown only while visible. Cache LED grid geometry and avoid rewriting unchanged model cache/menu data.
- Logs are for diagnostics only; no legacy log metric fallback. Server links use `/` and `/chat`.
- Manage only the child process launched by SushiTray; do not adopt or signal sushibar-owned servers.

---

## Layout

```
SushiTray/
├── Makefile
├── Package.swift
├── assets/icon.png
└── SushiTray/
    ├── AppEntry.swift
    ├── AppDelegate.swift
    ├── Config/
    ├── Server/
    ├── Views/
    └── Utilities/
```
