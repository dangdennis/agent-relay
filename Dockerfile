FROM debian:bookworm-slim AS builder
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl python3 && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL --retry 3 https://github.com/jdx/mise/releases/download/v2026.12.21/mise-v2026.12.21-linux-x64 -o /usr/local/bin/mise \
    && echo '43f7f3f2176f0cbf5ff69345604c86d55d6dacf062a73c5a4805b952afe406c0  /usr/local/bin/mise' | sha256sum -c - \
    && chmod +x /usr/local/bin/mise
WORKDIR /src
ENV XDG_CACHE_HOME=/cache
COPY mise.toml ./
RUN mise trust && mise install
COPY main.roc ./
RUN mise run setup && mkdir licenses && cd /cache/roc/packages && cp --parents */*LICENSE* /src/licenses/
COPY *.roc ./
COPY assets/ assets/
COPY tests/ tests/
RUN mise run check

FROM debian:bookworm-slim
RUN groupadd --gid 10001 relay && useradd --uid 10001 --gid relay --no-create-home --shell /usr/sbin/nologin relay
WORKDIR /app
COPY --chmod=0555 --from=builder /src/build/relay ./
COPY --from=builder /src/licenses/ ./licenses/
COPY LICENSE ./licenses/UPL
COPY assets/OFL.txt ./licenses/Geist-OFL.txt
COPY assets/htmx-LICENSE ./licenses/htmx-LICENSE
COPY --chmod=0555 deploy/start ./start
EXPOSE 8080
CMD ["./start"]
