# Build from the REPOSITORY ROOT, because the service depends on libs/eventbus and libs/platform (file: dependencies):
#   docker build -f services/scheduling/Dockerfile -t careconnect/scheduling .
# The folders keep the same relative layout as in the repo (/app/libs/*, /app/services/scheduling), so the
# "file:../../libs/..." links in package-lock.json resolve unchanged.
FROM node:24-alpine AS build
WORKDIR /app/libs/eventbus
COPY libs/eventbus/package*.json ./
RUN npm ci
COPY libs/eventbus/tsconfig.json ./
COPY libs/eventbus/src ./src
RUN npm run build

WORKDIR /app/libs/platform
COPY libs/platform/package*.json ./
RUN npm ci
COPY libs/platform/tsconfig.json ./
COPY libs/platform/src ./src
RUN npm run build

WORKDIR /app/services/scheduling
COPY services/scheduling/package*.json ./
RUN npm ci
COPY services/scheduling/tsconfig.json ./
COPY services/scheduling/src ./src
RUN npm run build

FROM node:24-alpine
ENV NODE_ENV=production
WORKDIR /app/libs/eventbus
COPY libs/eventbus/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/libs/eventbus/dist ./dist

WORKDIR /app/libs/platform
COPY libs/platform/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/libs/platform/dist ./dist

WORKDIR /app/services/scheduling
COPY services/scheduling/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/services/scheduling/dist ./dist

USER node
EXPOSE 3001
# /readyz asks the database, so an instance that cannot serve is taken out of rotation (/healthz only says "alive").
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=5 \
  CMD wget -qO- http://127.0.0.1:3001/readyz >/dev/null || exit 1
CMD ["node", "dist/main.js"]
