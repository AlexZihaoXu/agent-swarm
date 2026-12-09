# Combined dashboard image: the gateway (control plane + reverse proxy, :8080)
# and the Next.js dashboard server run together in one container. The gateway
# serves the UI by proxying to the Next server on localhost:3000, so the whole
# control plane is a single container — agents are the only other containers.
#
#   docker build -t agent-swarm/dashboard:dev .
FROM node:22-slim AS build
RUN corepack enable
WORKDIR /repo
COPY pnpm-workspace.yaml package.json pnpm-lock.yaml tsconfig.base.json ./
COPY apps/gateway/package.json ./apps/gateway/package.json
COPY apps/dashboard/package.json ./apps/dashboard/package.json
RUN pnpm install --frozen-lockfile --ignore-scripts \
  --filter @agent-swarm/gateway --filter @agent-swarm/dashboard
COPY apps/gateway ./apps/gateway
COPY apps/dashboard ./apps/dashboard
# NEXT_PUBLIC_GATEWAY_URL is intentionally unset → the dashboard calls the
# gateway same-origin (relative URLs), which is correct when served via :8080.
RUN pnpm --filter @agent-swarm/gateway build \
  && pnpm --filter @agent-swarm/dashboard build

FROM node:22-slim AS runtime
WORKDIR /app
ENV NODE_ENV=production
# 7z, for packaging/restoring agent disks. The upgrade picks up Debian security
# fixes the base image has not been rebuilt with yet.
RUN apt-get update \
  && apt-get upgrade -y \
  && apt-get install -y --no-install-recommends p7zip-full \
  && rm -rf /var/lib/apt/lists/*
# Where the gateway finds the agent build context and persists runtime settings.
ENV AGENT_CONTEXT_DIR=/app/agent-context
ENV SETTINGS_FILE=/data/settings.json

# Agent build context, so the gateway can build the agent image on demand.
COPY images/agent ./agent-context

# gateway/ — compiled gateway + its runtime deps (flat node_modules).
COPY apps/gateway/package.json ./gateway/package.json
# npm itself is then removed: nothing at runtime uses it, and its bundled
# dependencies (tar, cross-spawn, sigstore, ...) were most of this image's
# vulnerability findings.
RUN cd gateway && npm install --omit=dev --no-audit --no-fund \
  && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
     /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack ~/.npm
COPY --from=build /repo/apps/gateway/dist ./gateway/dist

# dashboard/ — Next.js standalone bundle (self-contained server + node_modules).
# Traced from the repo root, so the entry is apps/dashboard/server.js.
COPY --from=build /repo/apps/dashboard/.next/standalone ./dashboard/
COPY --from=build /repo/apps/dashboard/.next/static ./dashboard/apps/dashboard/.next/static
# public/ (PWA manifest, service worker, icon) — Next standalone doesn't bundle it.
COPY --from=build /repo/apps/dashboard/public ./dashboard/apps/dashboard/public

COPY start.mjs ./start.mjs
EXPOSE 8080
CMD ["node", "start.mjs"]
