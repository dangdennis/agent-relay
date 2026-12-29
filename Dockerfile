FROM debian:bookworm-slim AS builder
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl zstd git python3 python3-cryptography && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY scripts/ scripts/
RUN scripts/setup
COPY *.roc ./
COPY tests/ tests/
RUN build/roc/roc check main.roc && build/roc/roc test main.roc && build/roc/roc build --opt=dev --output=build/relay main.roc && python3 tests/test_callback.py && python3 tests/smoke.py

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates python3-cryptography && rm -rf /var/lib/apt/lists/*
COPY scripts/callback.py /app/scripts/callback.py
WORKDIR /app
COPY --from=builder /src/build/relay ./
COPY --from=builder /src/build/web/*LICENSE* ./licenses/
COPY LICENSE ./licenses/UPL
COPY scripts/start ./start
EXPOSE 8080
CMD ["./start"]
