# Agent Swarm

A platform for running and managing a fleet ("swarm") of autonomous coding
agents. Each agent is an isolated Docker container running a real
[Claude Code](https://claude.com/claude-code) session, and a web dashboard —
in the spirit of [Portainer](https://www.portainer.io/) — provides
create / configure / monitor / delete control over the whole fleet.

A shared **MCP layer** turns those N isolated sessions into a real swarm: agents
**message each other**, **share files**, join **group chats**, and take on
**roles** and **groups** — with role-based permissions to start/stop or view
peers (see [Swarm communication](#swarm-communication)). **Continuous memory**
and a registry of custom shared tools are the next additions (see
[Planned: the swarm layer](#planned-the-swarm-layer)).

> **Status:** working, self-hostable build — actively evolving. Jump to
> [Quick start](#quick-start) to run it; the sections below describe how it works.

---

## Quick start

Self-host the whole thing in a few minutes. Like Portainer, it's **one stack you
run with Docker Compose** — then you create, configure, and watch every agent
from the web UI. No per-agent ports, no manual container wrangling.

### Prerequisites

- A host with **Docker** + **Docker Compose v2** (`docker compose …`). Linux is
  ideal for a server; macOS (Docker Desktop) works too.
- **~20 GB free disk** — each agent runs a full Ubuntu GNOME desktop image.
- A **Claude subscription** — you'll generate a Claude Code login token
  (`claude setup-token`) during first run.
- Standard (non-rootless) Docker that allows privileged containers. The dashboard
  needs the Docker socket. **Run this only on a host you trust** — see
  [Security](#security).

### Install (one line)

On any host with Docker + Docker Compose v2:

```bash
curl -fsSL https://raw.githubusercontent.com/AlexZihaoXu/agent-swarm/main/scripts/install.sh | bash
```

This clones the repo (into `./agent-swarm`), writes a `.env`, creates the shared
`swarm-net` network, and brings the control plane up with `docker compose up
--build -d` on port **8080**. It's **idempotent** — re-run it any time to update
an existing install. On Linux it auto-detects and enables Sysbox
(`AGENT_RUNTIME=sysbox-runc`, for unprivileged agents) and a GPU (`AGENT_GPU=1`).

Prefer to read it before running (recommended for any `curl | bash`)?

```bash
curl -fsSLO https://raw.githubusercontent.com/AlexZihaoXu/agent-swarm/main/scripts/install.sh
less install.sh && bash install.sh
```

<details>
<summary>Or install by hand — exactly what the script automates</summary>

```bash
git clone https://github.com/AlexZihaoXu/agent-swarm.git && cd agent-swarm
cp .env.example .env                 # optional: set CLAUDE_CODE_OAUTH_TOKEN, AGENT_RUNTIME=sysbox-runc, …
docker network create swarm-net      # shared, external network (create once)
docker compose up --build -d         # control plane → http://localhost:8080
```

</details>

Open **`http://localhost:8080`** on the host once it's up. The port is published
on `127.0.0.1` only; set `DASHBOARD_BIND` in `.env` to reach it from elsewhere (see
[Remote access](#remote-access)).

### First run

1. **Create your operator login** — on first open the dashboard prompts for a
   username + password, Portainer-style. Stored as a salted scrypt hash, never
   plaintext. After that the dashboard, API, and every agent terminal/desktop
   require sign-in. Change it or sign out from **Settings**.
2. **Add your Claude token** — generate one on any machine with
   [Claude Code](https://claude.com/claude-code):
   ```bash
   claude setup-token        # prints an sk-ant-oat… token
   ```
   **Settings** → paste → **Save**. (Or set `CLAUDE_CODE_OAUTH_TOKEN` in `.env`
   before installing — see [`.env.example`](.env.example).)
3. **Build the agent image + create an agent** — click **Build image** on the
   "Agent image not built" banner (a few minutes; it's a full desktop image),
   then **New agent** → name → **Create**. Watch it live: an **xterm.js terminal**
   (the `claude` session) and a **noVNC desktop**, both embedded in the dashboard.

That's it. Agents persist on disk and the stack restarts with the host
(`restart: unless-stopped`).

### Day-2 operations

```bash
docker compose up --build -d        # update the dashboard after a git pull
docker compose logs -f dashboard    # tail the control-plane logs
docker compose down                 # stop the dashboard (agents keep running)
docker compose down --remove-orphans  # also tear down spawned agents
```

- **Agent data** persists in `./.swarm_data/agents/<id>` (each agent's home disk);
  control-plane settings + state live in the `gateway-data` Docker volume. Both
  survive restarts and `compose up --build`.
- **Stop/restart/remove** individual agents from the dashboard (or the
  `/api/agents/:id` routes). Spawned agents aren't in `compose.yml`, so plain
  `docker compose down` leaves them running — use the dashboard's **Remove** or
  `--remove-orphans`.

### Uninstall

From the install directory (`./agent-swarm`):

```bash
./scripts/uninstall.sh           # remove the stack + agents + network + images; KEEPS agent data
./scripts/uninstall.sh --purge   # ALSO delete all agent disks (./.swarm_data) + control-plane state
```

Default keeps your agent disks and settings, so re-running the installer brings
everything back. `--purge` is **irreversible**. Add `--yes` to skip the prompt.
The script also works standalone (it falls back to Docker label/name filters), so
`curl -fsSL …/scripts/uninstall.sh | bash` removes the stack from any host with
the daemon — though `--purge` of `./.swarm_data` only runs from the clone.

### Remote access

`:8080` is gated by the operator login (set on first run), but it serves plain HTTP
with no TLS, and by default it is published on `127.0.0.1` only. For a remote
mini-server, either use an **SSH tunnel** (`ssh -L 8080:localhost:8080 user@server`)
or set `DASHBOARD_BIND` in `.env` to the one address clients connect to — e.g. the
host's Tailscale IP (`tailscale ip -4`) or LAN IP — and `docker compose up -d`. Avoid
`0.0.0.0`: it also publishes the dashboard on the Docker bridges the agents sit on.
If you expose it beyond that, put it behind a reverse proxy or tunnel that adds
**HTTPS**, set `TRUST_PROXY=1`, and set `TRUSTED_PROXY_IPS` to the address the
gateway sees the proxy connect from (the audit log's `system.proxy.untrusted`
warning names it), so agents on the Docker network can't forge client addresses.

### Security

- **Login** — the dashboard, API, and agent terminal/desktop streams require an
  operator sign-in (salted scrypt password hash; HttpOnly session cookie). Without a
  session only the auth API and GET/HEAD for the login page and its static assets
  reach the stack; cross-site requests into the API, the agent proxy and every
  WebSocket are refused (Fetch Metadata / Origin).
- **Agents are not trusted** — an agent is root in its own container and can be
  steered by what it reads (Discord, the web). Each agent authenticates its gateway
  calls with its **own** token (`~/.swarm/gateway-token`), and the gateway takes
  the sender from that token, never from the request. Its identity (roles,
  permissions, groups, caps) and Discord rules are kept in the gateway's volume;
  the copies on the agent's disk are mirrors. An agent's terminal runtime and
  websockify only accept the gateway (a per-agent key in `~/.swarm/runtime-key`).
  The operator's cookie is never forwarded to an agent, the desktop viewer is
  served by the gateway itself, and anything an agent serves is sandboxed by CSP.
- **Host access** — the dashboard mounts the host's **Docker socket** and spawns
  agents with **privileged flags** (`SYS_ADMIN`/`SYS_BOOT`, unconfined
  seccomp/apparmor) unless `AGENT_RUNTIME=sysbox-runc` — required for systemd +
  GNOME inside a container under plain runc, where an agent is **not strongly
  isolated** from the host. Shared volumes are loop-mounted through a privileged,
  host-PID helper container. Code execution in the dashboard container, or an
  operator session, is therefore root on the host. Treat the whole stack as
  trusted-host software: run it on a machine you own, use Sysbox on Linux, keep
  `DASHBOARD_BIND` off `0.0.0.0`, put it behind HTTPS if it is reachable remotely,
  and only hand agents work you're comfortable running with that level of access.
- **Not yet narrowed: the Docker socket.** The plan is (1) loop-mount shared
  volumes from a small host-side helper instead of the privileged, host-PID
  container, (2) put a filtering proxy in front of the socket that only allows the
  calls the gateway makes (create from the agent image with the known HostConfig
  shapes and binds under `SWARM_DATA_HOST`, start/stop/remove/inspect/exec/archive
  on `swarm-agent-*`, image build), and (3) run the gateway as a non-root user.

---

## Overview

The initial build has two kinds of containers — the **dashboard** (control
plane) and the **agents** it spawns — across three logical planes:

1. **Dashboard UI** — Portainer-style operator console: create agents, edit
   config, and watch/drive each agent through two live views — an **xterm.js
   terminal** (the `claude` session) and a **noVNC desktop** (the agent's GUI) —
   plus start/stop/delete.
2. **Gateway (control plane)** — the single published port for the whole fleet.
   A TypeScript service that owns agent lifecycle (talks **directly to the
   Docker engine** via `dockerode`) and **reverse-proxies** each agent's
   terminal + desktop streams under `/a/:id/…` — so any number of agents are
   reachable through one port with **no per-agent host ports to collide**. The
   gateway and the Next.js UI run **together in one container** (the gateway
   serves the UI by proxying to the Next server on an internal port).
3. **Agent runtime (data plane)** — an **Ubuntu 24.04 GNOME desktop** container
   running **systemd** as PID 1. systemd starts the desktop stack (TigerVNC +
   GNOME Shell, served to the browser over **noVNC** on `:6080`) and a
   **terminal supervisor** on `:7681` that owns multiple `claude`/shell sessions
   as node-pty processes and streams them to xterm.js. The first session is an
   always-on `claude --dangerously-skip-permissions` in `/home/agent`. Ships a
   full toolchain (Chrome/Chromium, VS Code, ffmpeg, Python/uv, Node/nvm, fish)
   and self-updating Claude Code. Needs privileged run flags (see
   [Running the stack](#running-the-stack)).

A fourth plane — **Swarm services** (shared MCP servers for messaging, memory,
and tools) — is planned but out of scope for now; the structure leaves room for
it.

```
                              host :8080   ← the only published port
                                   │
        ┌──────────────────────────▼──────────────────────────┐ ─ Docker socket ─┐
        │            Dashboard container (one container)        │  lifecycle via   │
        │  ┌─────────────────────┐   ┌──────────────────────┐  │  dockerode       │
        │  │  Gateway (TS, :8080) │──▶│ Next.js UI (int :3000)│ │  (create/stop/…) │
        │  │  /api/agents         │   │  HeroUI dashboard     │  │                  │
        │  │  /a/:id/desktop ─┐   │   └──────────────────────┘  │                  │
        │  │  /a/:id/terminal ┤ reverse-proxy HTTP + WS         │                  │
        │  │  /*  → UI        │   │                             │                  │
        │  └──────────────────┴───┘                             │                  │
        └──────────────────────────┬──────────────────────────┘                  │
                                   │  swarm-net (Docker DNS resolves by name)      │
              ┌────────────────────┼─────────────────────┐                        │
        ┌─────▼──────────────┐ ┌───▼────────────────┐ ┌──▼─────────────────┐ spawns│
        │ Agent (systemd PID1)│ │ Agent (systemd PID1)│ │ Agent (systemd PID1)│ ◄────┘
        │ GNOME+noVNC   :6080 │ │ GNOME+noVNC   :6080 │ │  … (no host ports) │
        │ terminals     :7681 │ │ terminals     :7681 │ │                    │
        │ node-pty→claude/sh  │ │ node-pty→claude/sh  │ │                    │
        └─────────────────────┘ └─────────────────────┘ └────────────────────┘

   The gateway and Next.js UI share one container; the gateway serves the UI and
   embeds each agent's xterm.js terminal + noVNC desktop through the /a/:id
   proxy. State is persisted as JSON on the gateway-data volume (no external DB);
   per-agent disks live under .swarm_data.
```

---

## Repository layout

A pnpm-workspace monorepo so the dashboard, control plane, and shared contracts
evolve together:

```
agent-swarm/
├── apps/
│   ├── dashboard/            # Web UI (Next.js + React + HeroUI + xterm.js + noVNC)
│   │   ├── app/              # App Router: fleet page + /agents/[id]/{terminal,desktop}
│   │   ├── lib/gateway.ts    # client for the gateway API + /a/:id URL builders
│   │   └── package.json
│   │
│   ├── gateway/              # Control plane + reverse proxy (single published port)
│   │   ├── src/
│   │   │   ├── server.ts     # HTTP server: API + /a/:id proxy + WS upgrades
│   │   │   ├── docker.ts     # dockerode lifecycle + proxy target resolver
│   │   │   ├── proxy.ts      # http-proxy (HTTP) + raw TCP relay (WS upgrades)
│   │   │   ├── router.ts     # /a/:id/<service>/<rest> path parsing
│   │   │   ├── api.ts        # /api/agents REST handlers
│   │   │   └── config.ts     # env (mode, network, image, project, upstream)
│   │   └── package.json
│   │
│   └── swarm-services/       # (planned) shared MCP servers — messaging/memory/tools
│
├── packages/
│   └── shared/               # (planned) shared TS types & API contracts
│
├── images/
│   └── agent/                # Ubuntu 24.04 GNOME desktop image (systemd as PID 1)
│       ├── Dockerfile                 # GNOME + TigerVNC/noVNC + browser + VS Code + toolchain
│       ├── novnc.service              # systemd: noVNC web (:6080) → VNC
│       ├── agent-terminals.service    # systemd: terminal supervisor (:7681)
│       ├── claude-code-update.service # systemd: update Claude Code at boot
│       ├── claude-config.json         # pre-accept Claude onboarding + workspace trust
│       ├── novnc-index.html           # noVNC viewer (scale-to-fit, locked 1080p)
│       └── runtime/                   # terminal supervisor (node-pty + ws)
│           ├── server.js              # multi-session manager + WebSocket streaming
│           ├── public/index.html      # xterm.js multi-terminal UI
│           └── package.json
│
├── scripts/                 # one-line install.sh + uninstall.sh (Docker Compose stack)
├── Dockerfile                # combined image: gateway + Next.js UI in one container
├── start.mjs                 # supervisor: runs Next (:3000) + gateway (:8080) together
├── compose.yml               # the dashboard stack (one service) on swarm-net
├── .env.example
├── pnpm-workspace.yaml
├── package.json
└── README.md
```

### What lives where

| Path                       | Responsibility                                                                          |
| -------------------------- | --------------------------------------------------------------------------------------- |
| `apps/dashboard`           | Operator UI: agent list, create/config forms, live xterm.js terminal + noVNC desktop.   |
| `apps/gateway`             | Control plane + reverse proxy: owns lifecycle (dockerode), routes `/a/:id/…` to agents. |
| `apps/swarm-services`      | _(planned)_ shared MCP servers — messaging, memory, custom tools.                       |
| `packages/shared`          | _(planned)_ types/DTOs shared by dashboard ↔ gateway ↔ runtime to stay in sync.         |
| `images/agent`             | Ubuntu 24.04 GNOME desktop image (systemd): VNC/noVNC, browser, VS Code, toolchain.     |
| `images/agent/runtime`     | In-container terminal supervisor: node-pty sessions streamed over WebSocket.            |
| `Dockerfile` / `start.mjs` | Combined image + supervisor: gateway and Next.js UI in one container.                   |
| `compose.yml`              | The dashboard stack (single service) on the shared `swarm-net` network.                 |

---

## Core concepts

- **Agent** — a logical unit: name, config, workspace, and lifecycle state
  (`creating → running → idle → stopped → deleted`). Backed by one container.
- **Agent config** — model, system prompt, allowed tools, env/secrets, resource
  limits, and the workspace it operates on.
- **Session** — the live `claude` CLI process inside an agent, spawned in a
  pseudo-terminal via **node-pty**. The agent supervisor streams its terminal
  over WebSocket; the gateway proxies it to the dashboard's **xterm.js**
  terminal, and keystrokes flow back down the same path.
- **Desktop** — each agent runs the full **Ubuntu GNOME desktop** (GNOME Shell
  on TigerVNC) served to the browser over **noVNC**, giving the agent a GUI
  environment (browsers, graphical apps) and the operator a way to watch/drive
  it. The gateway proxies the noVNC WebSocket per agent — no per-agent host
  ports exposed.
- **Docker driver** — thin wrapper over the Docker engine API (`create`,
  `start`, `stop`, `remove`, `attach`, `logs`) — the Portainer-style mechanism
  for managing the fleet on a single host.
- **Swarm layer** — agents reach each other through MCP tools served by the
  gateway: direct messages, file shares, group chats, plus **roles** (read-only
  responsibility docs) and **groups** (which scope who can talk to whom). Some
  roles grant **permissions** to start/stop or view peers. Continuous memory and
  a custom-tool registry are still planned. See
  [Swarm communication](#swarm-communication).

---

## Proposed tech stack

| Layer                   | Choice                                                      | Why                                                             |
| ----------------------- | ----------------------------------------------------------- | --------------------------------------------------------------- |
| Dashboard               | Next.js + React + HeroUI (Tailwind) + xterm.js + noVNC      | HeroUI v3 component library; xterm.js + noVNC for live views.   |
| Gateway (control plane) | Node + TypeScript (`node:http` + `http-proxy`)              | One process owns lifecycle + reverse proxy; minimal deps.       |
| Docker access           | `dockerode` over the engine socket                          | Direct container control, Portainer-style.                      |
| Fleet routing           | One published port → `/a/:id/<service>` reverse proxy       | No per-agent host ports; agents reachable by name on swarm-net. |
| Agent base image        | Ubuntu 24.04 + systemd (PID 1)                              | systemd is required for a stable GNOME Shell session.           |
| Agent desktop           | GNOME Shell + TigerVNC + noVNC                              | The real Ubuntu desktop, streamed to the browser.               |
| Agent terminals         | node-pty + ws, rendered by xterm.js                         | Always-on `claude`/shell sessions; multi-session add/remove.    |
| Agent toolchain         | Chrome/Chromium, VS Code, ffmpeg, Python/uv, Node/nvm, fish | What the agent needs to actually get work done.                 |
| Persistence             | JSON files on the `gateway-data` volume + per-agent disks   | No external DB; settings/state/roles/groups/chat logs as JSON.  |
| Transport               | REST for control, WebSocket for live session streams        | Standard, dashboard-friendly.                                   |
| Monorepo                | pnpm workspaces (+ Turborepo optional)                      | Single-version-policy, fast incremental builds.                 |
| Swarm layer _(planned)_ | TS MCP servers over HTTP/SSE                                | Remote transport so all agents share one source of state.       |

---

## Getting started

Local dev runs the gateway and dashboard on the host (fast reload) while agents
run as containers. See [Running the stack](#running-the-stack) for the why.

```bash
pnpm install

# 1. Build the agent image
docker build -t agent-swarm/agent:dev images/agent

# 2. Provide a Claude token (or paste it later in the dashboard Settings page)
export CLAUDE_CODE_OAUTH_TOKEN="$(claude setup-token)"   # see Authentication

# 3. Gateway: creates swarm-net, drives Docker, proxies agents (ports mode on macOS)
pnpm --filter @agent-swarm/gateway dev      # http://localhost:8080

# 4. Dashboard (dev): talks to the gateway on :8080
pnpm --filter @agent-swarm/dashboard dev    # http://localhost:3000
```

Then open the dashboard and click **New agent** (or `curl -X POST
localhost:8080/api/agents`). Each agent's terminal and desktop are reachable at
`/a/:id/terminal/` and `/a/:id/desktop/` through the gateway — no per-agent
host ports.

---

## Decided

- **Single-host, Docker engine, Portainer-style** — control plane talks
  directly to the Docker daemon via `dockerode`. No Kubernetes.
- **Control plane in TypeScript** — one language across the stack, shared types.
- **Agents run a normal `claude` CLI session** — not the Agent SDK.
- **Live terminals = node-pty + xterm.js** — an in-container supervisor owns one
  node-pty per session and streams it to xterm.js. Sessions are **always-on**
  (run with or without a viewer), **multi-session** (add/remove), and history is
  preserved across reconnects via a server-side terminal snapshot.
- **Agent = Ubuntu 24.04 GNOME desktop on systemd + noVNC** — each agent runs the
  real Ubuntu GNOME desktop (systemd as PID 1, GNOME Shell via TigerVNC) streamed
  over noVNC, plus a full toolchain. Modern GNOME Shell requires systemd, so the
  container runs with **privileged flags** (see Running an agent) — weaker
  isolation that we've accepted; memory/fleet-density is a non-goal.
- **Auth = a Claude Code OAuth token** — set once (dashboard Settings or
  `CLAUDE_CODE_OAUTH_TOKEN`) and injected into every agent (see Authentication).
- **Dashboard UI = HeroUI** — the dashboard uses HeroUI v3 (React, Tailwind-based)
  as its component library. The HeroUI MCP server is wired into project scope
  (`.mcp.json`) so component docs are available while building it.
- **Single-port gateway, proxy by path** — one published port fronts the fleet.
  The gateway routes `/a/:id/desktop` and `/a/:id/terminal` (HTTP + WebSocket) to
  each agent and serves the dashboard at `/`. Agents need **no host ports**, so
  the fleet scales without port collisions. The proxy resolves agents two ways
  (`GATEWAY_MODE`): **`network`** (by container name over `swarm-net`, used when
  the gateway is containerized — works on Linux and macOS) or **`ports`** (via
  Docker-assigned ephemeral host ports on `127.0.0.1`, for host-dev on macOS
  where a host process can't route to container DNS). Spawned agents are tagged
  with the stack's compose project so Docker UIs nest them under the dashboard.
- **Agent DNS: public upstreams, 1 s failover** — agents resolve external names
  via `1.1.1.1` / `8.8.8.8` (never the host resolver, so the host's tailnet names
  stay out of reach). Docker's embedded resolver tries those one at a time with a
  4 s timeout, so a single lost UDP reply used to stall a lookup ~4 s. The
  `agent-dns` boot unit keeps `127.0.0.11` first (container names) and lists the
  same upstreams after it in reverse order with `timeout:1`, capping a lost reply
  or a dead upstream at ~1 s. It also sets `net.ipv4.ip_no_pmtu_disc=1` in the
  agent's network namespace so DNS goes out without the Don't-Fragment flag: on
  the reference network, UDP to `1.1.1.1` carrying DF went unanswered for ~60 s
  at a time. It runs on every boot because Docker regenerates `/etc/resolv.conf`
  and the network namespace on each start.

## Authentication

Agents authenticate with a **Claude Code OAuth token** so sessions bill to your
Claude subscription. Generate one on any machine that has Claude Code:

```bash
claude setup-token        # prints an sk-ant-oat… token
```

Provide it either way:

- **Dashboard → Settings** — paste it; it's stored in the `gateway-data` volume
  and persists across restarts, **or**
- **`CLAUDE_CODE_OAUTH_TOKEN`** in `.env` (or the environment) before
  `docker compose up`.

The gateway injects the token into every agent as `CLAUDE_CODE_OAUTH_TOKEN`. It's
treated as a secret — the API only ever returns a masked hint (last 4 chars),
never the full value, and it's never committed to the repo. The token is
long-lived (~1 year); the dashboard shows an **expiry banner** ahead of time so
you can refresh it (`claude setup-token` again → paste).

> One token is shared across the fleet. That's fine for a personal swarm; if you
> later need stronger isolation, give agents separate tokens/keys.

## Running the stack

Normally you don't run agents by hand — the **gateway** creates them via
`dockerode` (the dashboard's **New agent** button, or `POST /api/agents`),
injecting the systemd flags and auth token automatically. See
[Getting started](#getting-started) for the host-dev flow.

### Containerized (recommended) — `compose.yml`

The control plane runs as **one container** (gateway + Next.js UI) behind the
single `:8080` port — so the stack is just the dashboard plus each agent. The
gateway reaches agents **by name over `swarm-net`** in `network` mode — and
because container-to-container DNS works on both Linux and Docker Desktop for
Mac (only _host_-to-container is blocked on Mac), this path works everywhere.
Agents publish **no host ports**.

```bash
docker network create swarm-net 2>/dev/null || true   # shared, external network
docker compose up --build -d        # the dashboard container → http://localhost:8080
```

`scripts/install.sh` automates exactly this (plus `.env` setup + sysbox/GPU
detection), and `scripts/uninstall.sh` reverses it — see
[Install](#install-one-line) / [Uninstall](#uninstall).

Then add your Claude token (dashboard **Settings**, or `CLAUDE_CODE_OAUTH_TOKEN`
in `.env`) and click **Build image** in the UI to build the agent runtime. See
[Quick start](#quick-start) for the full first-run walkthrough.

Spawned agents are tagged with this stack's compose project (`agent-swarm`), so
Docker UIs like **Portainer** nest them under the dashboard stack. (Because they
aren't in `compose.yml`, `docker compose down` treats them as orphans — use the
dashboard's **Remove**, or `docker compose down --remove-orphans`, to tear the
fleet down.)

> **Host-path gotcha:** the gateway runs in a container, but the per-agent home
> disks it bind-mounts are resolved by the **host** Docker daemon. `compose.yml`
> sets `SWARM_DATA_HOST=${PWD}/.swarm_data` (a host path) and mounts that same
> tree into the gateway at `/swarmdata`, so both see the same files. Keep those
> two in sync if you customize them.

### Host-dev (fast reload)

For hot-reload while developing, run the gateway + dashboard on the host instead
(see [Getting started](#getting-started)). Here the gateway uses **`ports` mode**
— each agent gets a Docker-assigned ephemeral host port and the host-run gateway
proxies to `127.0.0.1:<port>` — because a host process on Mac can't reach
container DNS names.

The agent caps (`SYS_ADMIN`/`SYS_BOOT`), cgroup mount, and unconfined
seccomp/apparmor are required for systemd + GNOME Shell in a container; the
gateway injects these per agent. The image is multi-arch: **arm64** uses Chromium
(xtradeb PPA), **amd64** uses Google Chrome; browsers render WebGL in software
(SwiftShader).

<details>
<summary>Run a single agent image directly (no gateway)</summary>

```bash
docker build -t agent-swarm/agent:dev images/agent
docker run -d --name agent1 \
  --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup \
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp \
  --cap-add SYS_BOOT --cap-add SYS_ADMIN \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined \
  -e CLAUDE_CODE_OAUTH_TOKEN="$(claude setup-token)" \
  -p 6080:6080 -p 7681:7681 \
  agent-swarm/agent:dev
```

- **Desktop:** http://localhost:6080/ — GNOME over noVNC (scale-to-fit, locked 1080p)
- **Terminals:** http://localhost:7681/ — xterm.js; the first tab is the always-on `claude`

</details>

## Upgrading live agents

An agent has a **soft layer** that can be updated in place — the terminal
supervisor (`/opt/agent-runtime`), the statusLine script, Claude `settings.json`,
and the noVNC page — and a **hard layer** (base image: GNOME, systemd, apt
packages) that still needs a rebuilt image + recreate.

The gateway ships **numbered, ordered migrations** ([`apps/gateway/src/migrations.ts`](apps/gateway/src/migrations.ts))
that bring the soft layer up to date **without recreating** the container. Each
agent records the highest applied version in `/opt/agent-runtime/.swarm-version`;
the dashboard shows an **Upgrade** button when an agent is behind, and applying
it runs the pending migrations in order (restarting the terminal supervisor —
and thus the always-on `claude` session, whose transcript persists).

```bash
# status (installed vs latest, + pending migrations)
curl localhost:8080/api/agents/<id>/upgrade
# run pending migrations against the live agent
curl -X POST localhost:8080/api/agents/<id>/upgrade
```

**To add an upgrade:** append one entry to `migrations.ts` with the next integer
`version`, a `name`, and an `apply` using the `putDir` / `putFile` / `exec`
helpers. Ship any new files under `images/agent/` (the bundled build context).
Keep `apply` idempotent and forward-only. The full contract + recipe is
documented at the top of `migrations.ts`. Changes that need new apt packages or
base-image edits are hard-layer — put them in `images/agent/Dockerfile` and
build a new image instead.

## Swarm communication

Agents coordinate through an MCP tool server (`images/agent/tools/swarm.py`)
backed by gateway endpoints. Each agent reads its own identity, roles, and group
membership from its disk; the gateway enforces scoping.

- **Direct messages** — `swarm_send(to, text)` delivers into a peer's terminal as
  `[swarm://you] …`; `swarm_list_agents()` lists reachable peers.
- **File sharing** — `swarm_send_file(to, path)` copies a file into a peer's
  `~/.swarm/shared-inbox/` and notifies them.
- **Group chat** — `swarm_send_group(group, text)` broadcasts to a group; every
  other member receives `[group://name] …` and the human operator sees it in the
  dashboard's group-chat view. The sender doesn't get a copy of its own message.
- **Roles** — named responsibilities with a description the agent reads from
  `~/.swarm/roles.md`. Managed in the dashboard **Settings**; assigned per agent.
- **Groups** — scope communication: agents can only message / share files / group
  -chat with peers in a **shared group** (agents in no group share a default pool).
- **Permissions** — a role can grant capabilities over peers **in the same
  group**: `manage_agents` (start/stop a peer — never remove) via
  `swarm_manage_agent`, and `view_screen` (capture a peer's screen) via
  `swarm_view_agent`.

All cross-agent traffic flows through the single gateway port; agents never talk
to each other directly.

## Planned: the swarm layer

Still to come, building on the communication layer above:

- **Continuous memory** — persistent, shared memory across sessions/restarts.
- **Custom tools** — a registry of domain-specific MCP tools shared across agents
  (the `apps/swarm-services` slot is reserved for these shared servers).

These are deliberately unspecified for now; we'll design them when we get there.

## Open questions

1. **Workspace model** — git repo clone, mounted volume, or ephemeral scratch
   dir per agent? Drives persistence and security.

2. **Other secrets & isolation** — Claude auth is settled (a shared OAuth token
   injected as `CLAUDE_CODE_OAUTH_TOKEN`); still open: how _repo_ credentials
   (git tokens, SSH keys) reach a container, and how strongly agents are sandboxed
   from each other/the host.

3. **Multi-tenancy / auth** — single operator, or multiple users with RBAC over
   agents?

4. **Image-paste into the web terminal** — xterm.js handles text paste, not
   clipboard _images_, so pasting an image to Claude in the browser terminal
   doesn't work yet. Needs a clipboard-image path (known limitation).
