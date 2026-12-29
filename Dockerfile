FROM debian:bookworm-slim AS builder
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git python3-cryptography && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL --retry 3 https://github.com/jdx/mise/releases/download/v2026.12.21/mise-v2026.12.21-linux-x64 -o /usr/local/bin/mise \
    && echo '43f7f3f2176f0cbf5ff69345604c86d55d6dacf062a73c5a4805b952afe406c0  /usr/local/bin/mise' | sha256sum -c - \
    && chmod +x /usr/local/bin/mise
WORKDIR /src
ENV XDG_CACHE_HOME=/cache
COPY mise.toml ./
RUN mise trust && mise install
COPY main.roc ./
COPY patches/ patches/
RUN mise run setup && mkdir licenses && cd /cache/roc/packages && cp --parents */*LICENSE* /src/licenses/
COPY *.roc ./
COPY webhook/ webhook/
COPY tests/ tests/
RUN mise run check

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates python3-cryptography && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=builder /src/build/relay ./
COPY --from=builder /src/licenses/ ./licenses/
COPY LICENSE ./licenses/UPL
COPY webhook/callback.py webhook/
COPY deploy/start ./start
EXPOSE 8080
CMD ["./start"]
