FROM caddy:2.11.9-alpine AS tls
FROM node:22-bookworm-slim
COPY --from=tls /usr/bin/caddy /usr/local/bin/caddy
COPY --from=tls /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
WORKDIR /app/self-hosted
COPY self-hosted/package.json self-hosted/package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund && ./node_modules/.bin/workerd --version \
    && rm -rf /root/.npm && mkdir -p /var/lib/airsim && chown node:node /var/lib/airsim
COPY src/ /app/src/
COPY self-hosted/*.mjs ./
COPY self-hosted/pair /usr/local/bin/pair
RUN chmod 0555 /usr/local/bin/pair
USER node
ENV XDG_DATA_HOME=/var/lib/airsim XDG_CONFIG_HOME=/tmp
ENTRYPOINT ["node","/app/self-hosted/container.mjs"]
CMD ["serve"]
