# Build only in CI. Both stages use the same pinned, multi-architecture image.
FROM node:24-bookworm-slim@sha256:873f586f3794f52281bd039bf02c048a0be08fde619338f9941bad1eb6b34530 AS build
RUN apt-get update && apt-get install -y --no-install-recommends nasm \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /opt/dos-world
COPY dos-world/package.json dos-world/package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts
COPY dos-world/ .
RUN nasm -f bin guest/lanedemo.asm -o guest/LANEDEMO.COM \
    && sha256sum guest/lanedemo.asm guest/LANEDEMO.COM environment/dosbox.conf \
       node_modules/emulators/dist/emulators.js node_modules/emulators/dist/wdosbox.js \
       node_modules/emulators/dist/wdosbox.wasm > BUILD_SHA256SUMS

FROM node:24-bookworm-slim@sha256:873f586f3794f52281bd039bf02c048a0be08fde619338f9941bad1eb6b34530
WORKDIR /opt/dos-world
COPY --from=build /opt/dos-world ./
USER 65534:65534
CMD ["node", "/opt/dos-world/server.mjs"]
