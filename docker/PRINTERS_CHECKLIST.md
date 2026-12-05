# Checklist: Adding Another Printer or Print Server

Use this checklist when adding a second printer queue or print server to **EirPrint**.

## 1. On the Print Server (Windows / uniFLOW)
- [ ] Confirm the Windows share name (e.g. `Druha_tiskarna`) on the print server (`\\<SERVER_IP>\<QUEUE_NAME>`).
- [ ] Confirm whether the new printer expects **PostScript** (keep `convert_to_ps=true`) or raw **PDF / PCL**.
- [ ] Verify TCP port **`445` (SMB)** is reachable from the Pterodactyl node (`sporitelna2` / `192.168.3.9`) to the print server IP:
  ```bash
  nc -zv -G 2 <NEW_SERVER_IP> 445
  ```

## 2. In EirPrint Configuration (Pterodactyl / Docker)
- [ ] **If adding another queue on the same server**:
  - Set `EIRPRINT_QUEUES` to a comma-separated list (e.g. `Vstupni_tiskarna,Druha_tiskarna`).
  - Once `EIRPRINT_QUEUES` has more than 1 item, the **Fronta / Sdílení** dropdown automatically appears in the Web UI (when there is only 1 queue, it stays hidden).
- [ ] **If adding another print server**:
  - Set `EIRPRINT_SERVERS` to a comma-separated list (e.g. `192.168.210.50,192.168.210.51`).
  - It will appear in the **Tiskový server** dropdown.

## 3. Calling from Other Apps (`POST /api/print`)
- [ ] Pass `server=<NEW_SERVER_IP>` and `queue=<NEW_QUEUE_NAME>` in the `multipart/form-data` payload.
- [ ] Test with `curl` before rolling out:
  ```bash
  curl -X POST https://<YOUR_DOMAIN>/api/print \
    -F "file=@test.pdf" \
    -F "username=jmenoprijmeni" \
    -F "password=YOUR_PASSWORD" \
    -F "server=<NEW_SERVER_IP>" \
    -F "queue=<NEW_QUEUE_NAME>"
  ```
