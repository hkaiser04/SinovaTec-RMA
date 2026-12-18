FROM node:22-alpine
WORKDIR /app
COPY package.json server.js ws.js ./
# Persistente Geräte-IDs (nur Hashes der Geheimnisse) liegen im Volume /data
RUN mkdir /data && chown node:node /data
USER node
ENV PORT=8080
ENV DEVICE_DB=/data/devices.json
VOLUME /data
EXPOSE 8080
CMD ["node", "server.js"]
