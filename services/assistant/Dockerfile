# Build from the REPOSITORY ROOT, because the service depends on libs/platform (a file: dependency):
#   docker build -f services/assistant/Dockerfile -t careconnect/assistant .
# The folders keep the same relative layout as in the repo (/app/libs/platform, /app/services/assistant), so the
# "file:../../libs/platform" link in package-lock.json resolves unchanged. This service does not use the event bus.
FROM node:24-alpine AS build
WORKDIR /app/libs/platform
COPY libs/platform/package*.json ./
RUN npm ci
COPY libs/platform/tsconfig.json ./
COPY libs/platform/src ./src
RUN npm run build

WORKDIR /app/services/assistant
COPY services/assistant/package*.json ./
RUN npm ci
COPY services/assistant/tsconfig.json ./
COPY services/assistant/src ./src
RUN npm run build

FROM node:24-alpine
ENV NODE_ENV=production
WORKDIR /app/libs/platform
COPY libs/platform/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/libs/platform/dist ./dist

WORKDIR /app/services/assistant
COPY services/assistant/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/services/assistant/dist ./dist

USER node
EXPOSE 3004
# /readyz asks the database, so an instance that cannot serve is taken out of rotation (/healthz only says "alive").
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=5 \
  CMD wget -qO- http://127.0.0.1:3004/readyz >/dev/null || exit 1
CMD ["node", "dist/main.js"]
