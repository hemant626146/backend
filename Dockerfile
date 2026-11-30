FROM node:22-alpine

ENV NODE_ENV=production
WORKDIR /app

# Install dependencies first (separate layer → cached when only code changes)
COPY package*.json ./
RUN npm install --omit=dev && npm cache clean --force

COPY --chown=node:node . .

# Never run as root inside the container
USER node
EXPOSE 5000

# Docker marks the container healthy/unhealthy; Jenkins waits for "healthy"
HEALTHCHECK --interval=5s --timeout=3s --start-period=5s --retries=5 \
  CMD ["wget", "-qO", "/dev/null", "http://127.0.0.1:5000/api/health"]

CMD ["node", "server.js"]
