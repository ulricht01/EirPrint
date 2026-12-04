# EirPrint Docker Web & API Bridge

Containerized web UI and REST API that converts PDFs to PostScript (`pdftops`) and submits print jobs to an on-premise Windows / uniFLOW SMB queue (`smbclient`) using per-user domain credentials.

## Quick Start

```bash
cd docker
docker compose up -d --build
```

- **Web UI**: `http://localhost:8080/`
- **Health Check**: `GET http://localhost:8080/health`

> **Note:** The Docker host must be on a network/VLAN that can reach TCP port `445` on your print server (e.g., `192.168.210.50`).

## REST API (`POST /api/print`)

Other web apps can submit print jobs via `multipart/form-data`:

```bash
curl -X POST http://localhost:8080/api/print \
  -F "file=@document.pdf" \
  -F "domain=SPSUL" \
  -F "username=tomasulrich" \
  -F "password=YOUR_PASSWORD" \
  -F "server=192.168.210.50" \
  -F "queue=Vstupni_tiskarna" \
  -F "convert_to_ps=true"
```

If `EIRPRINT_API_KEY` is set in `docker-compose.yml`, include `-H "X-API-Key: <key>"`.

## Pterodactyl Panel Hosting

1. **Import the Egg**: In Pterodactyl Admin → **Nests** → **Import Egg**, upload [egg-eirprint.json](ptero/egg-eirprint.json).
2. **Custom Docker Image (recommended)**: Build [ptero/Dockerfile](ptero/Dockerfile) (includes `smbclient`, `poppler-utils`, `fastapi`, `uvicorn`) and set it as the Egg's Docker image, or use `python:3.12-slim` with `smbclient` + `poppler-utils` installed.
3. **Startup Script**: The Egg runs `bash /home/container/docker/start.sh`, which automatically binds to Pterodactyl's `SERVER_PORT` (`0.0.0.0:$SERVER_PORT`).
4. **Git Repo**: Set `GIT_REPO` in the Egg variables to your GitHub repository URL so Pterodactyl clones it on install.
