# Build context contains the Linux worker executable from the repository CI build.
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends \
    libffi8 libgmp10 libpq5 libsqlite3-0 libssl3t64 libzstd1 zlib1g \
    && rm -rf /var/lib/apt/lists/*
COPY masc-msx-addon-worker /usr/local/bin/masc-msx-addon-worker
WORKDIR /addon
# MASC starts the worker with lane.toml's command, which passes the
# package's max_reply_bytes and its saved-slot cap. This default is for
# running the image by hand and repeats those values.
CMD ["/usr/local/bin/masc-msx-addon-worker", "--base-path", "/state", "--max-reply-bytes", "4194304", "--max-saved-slots", "100"]
