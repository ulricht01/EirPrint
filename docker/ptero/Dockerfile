FROM python:3.12-slim

LABEL author="EirPrint" maintainer="EirPrint"

RUN apt-get update && apt-get install -y --no-install-recommends \
    smbclient \
    poppler-utils \
    git \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -d /home/container -m container

RUN pip install --no-cache-dir fastapi==0.115.6 uvicorn[standard]==0.34.0 python-multipart==0.0.20

COPY ptero/entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

USER container
ENV USER=container HOME=/home/container
WORKDIR /home/container

ENTRYPOINT ["/bin/bash", "/entrypoint.sh"]
