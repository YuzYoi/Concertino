FROM node:24-bookworm-slim
WORKDIR /srv/relay
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --omit=dev --omit=optional --no-audit --no-fund
COPY relay.cjs relay.test.cjs ./
USER node
RUN node --test --test-timeout=5000 relay.test.cjs
CMD ["node", "relay.cjs"]
