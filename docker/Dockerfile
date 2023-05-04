FROM node:18-alpine AS deps
WORKDIR /app
COPY package*.json ./
# Install only production deps in build stage — devDependencies are not included in final image
RUN npm ci --only=production && npm cache clean --force

FROM node:18-alpine AS final
WORKDIR /app

# Non-root user — prevents container breakout from running as root
RUN addgroup -S appgroup && adduser -S appuser -G appgroup

COPY --from=deps --chown=appuser:appgroup /app/node_modules ./node_modules
COPY --chown=appuser:appgroup app ./app
COPY --chown=appuser:appgroup package.json ./

# Build args injected by CI for version tracking
ARG APP_VERSION=local
ARG BUILD_SHA=unknown
ENV APP_VERSION=${APP_VERSION} \
    BUILD_SHA=${BUILD_SHA} \
    NODE_ENV=production

USER appuser
EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD wget -qO- http://localhost:3000/health || exit 1

CMD ["node", "app/index.js"]
