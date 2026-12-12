FROM python:3.12-slim
WORKDIR /addon
COPY protocol.py /protocol.py
COPY shared-folders/server.py shared-folders/lane.toml /addon/
USER 65534:65534
CMD ["python3", "server.py"]
