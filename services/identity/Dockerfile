# Build from the REPOSITORY ROOT (same as the other services, so docker-compose uses one build context):
#   docker build -f services/identity/Dockerfile -t careconnect/identity .
# Identity does not use the event bus, so only its own folder is copied.
FROM node:24-alpine AS build
WORKDIR /app/services/identity
COPY services/identity/package*.json ./
RUN npm ci
COPY services/identity/tsconfig.json ./
COPY services/identity/src ./src
RUN npm run build

FROM node:24-alpine
ENV NODE_ENV=production
WORKDIR /app/services/identity
COPY services/identity/package*.json ./
RUN npm ci --omit=dev
COPY --from=build /app/services/identity/dist ./dist

USER node
EXPOSE 3002
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=5 \
  CMD wget -qO- http://127.0.0.1:3002/healthz >/dev/null || exit 1
CMD ["node", "dist/main.js"]
