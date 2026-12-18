# Build from the REPOSITORY ROOT, because the service depends on libs/eventbus (a file: dependency):
#   docker build -f services/billing/Dockerfile -t careconnect/billing .
# The two folders keep the same relative layout as in the repo (/app/libs/eventbus, /app/services/billing), so the
# "file:../../libs/eventbus" link in package-lock.json resolves unchanged.
FROM node:24-alpine AS build
WORKDIR /app/libs/eventbus
COPY libs/eventbus/package*.json ./
RUN npm ci
COPY libs/eventbus/tsconfig.json ./
COPY libs/eventbus/src ./src
RUN npm run build

WORKDIR /app/services/billing
COPY services/billing/package*.json ./
RUN npm ci
COPY services/billing/tsconfig.json ./
COPY services/billing/src ./src
RUN npm run build

FROM node:24-alpine
ENV NODE_ENV=production
WORKDIR /app/libs/eventbus
COPY libs/eventbus/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/libs/eventbus/dist ./dist

WORKDIR /app/services/billing
COPY services/billing/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/services/billing/dist ./dist

USER node
EXPOSE 3003
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=5 \
  CMD wget -qO- http://127.0.0.1:3003/healthz >/dev/null || exit 1
CMD ["node", "dist/main.js"]
