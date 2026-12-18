# Build from the REPOSITORY ROOT, because the service depends on libs/eventbus and libs/platform (file: dependencies):
#   docker build -f services/prescriptions/Dockerfile -t careconnect/prescriptions .
# The folders keep the same relative layout as in the repo (/app/libs/*, /app/services/prescriptions), so the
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

WORKDIR /app/services/prescriptions
COPY services/prescriptions/package*.json ./
RUN npm ci
COPY services/prescriptions/tsconfig.json ./
COPY services/prescriptions/src ./src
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

WORKDIR /app/services/prescriptions
COPY services/prescriptions/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/services/prescriptions/dist ./dist

USER node
EXPOSE 3007
# /readyz asks the database, so an instance that cannot serve is taken out of rotation (/healthz only says "alive").
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=5 \
  CMD wget -qO- http://127.0.0.1:3007/readyz >/dev/null || exit 1
CMD ["node", "dist/main.js"]
