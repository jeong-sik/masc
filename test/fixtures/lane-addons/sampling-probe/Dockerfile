# The workflow builds the worker on the same Ubuntu release as this image and
# passes the binary as the only file of the build context.
FROM ubuntu:24.04
COPY addon_sampling_probe_worker.exe /usr/local/bin/addon-sampling-probe-worker
WORKDIR /addon
USER 65534:65534
CMD ["addon-sampling-probe-worker", "--max-message-bytes", "4194304"]
