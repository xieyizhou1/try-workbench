FROM node:22-bookworm-slim AS build
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1 NEXT_PUBLIC_API_URL="" NEXT_PUBLIC_MEDIA_MCP_DEFAULT=1 NEXT_PUBLIC_WAN_ONLY=1 OPENTRYON_API_UPSTREAM=http://api:8100
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
RUN npm run build && npm prune --omit=dev

FROM node:22-bookworm-slim
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 OPENTRYON_API_UPSTREAM=http://api:8100
COPY --from=build --chown=node:node /app /app
USER node
EXPOSE 3100
CMD ["npm", "run", "start", "--", "--hostname", "0.0.0.0", "--port", "3100"]
