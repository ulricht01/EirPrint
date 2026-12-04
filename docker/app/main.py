import os
import subprocess
import tempfile
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, File, Form, Header, HTTPException, UploadFile
from fastapi.responses import HTMLResponse

DEFAULT_SERVER = os.getenv("EIRPRINT_SERVER", "192.168.210.50")
DEFAULT_QUEUE = os.getenv("EIRPRINT_QUEUE", "Vstupni_tiskarna")
DEFAULT_DOMAIN = os.getenv("EIRPRINT_DOMAIN", "SPSUL")
DEFAULT_CONVERT_PS = os.getenv("EIRPRINT_CONVERT_PDF_TO_PS", "true").lower() in ("1", "true", "yes")
API_KEY = os.getenv("EIRPRINT_API_KEY", "").strip()

app = FastAPI(title="EirPrint Bridge API", version="1.0.0")


def _safe_smb_component(value: str, field: str) -> str:
    cleaned = value.strip()
    if not cleaned or any(c in cleaned for c in ("\n", "\r", "/", "\\", "\x00")):
        raise HTTPException(status_code=400, detail=f"Invalid {field}.")
    return cleaned


def _convert_pdf_to_ps(pdf_path: Path, ps_path: Path) -> None:
    proc = subprocess.run(
        ["pdftops", str(pdf_path), str(ps_path)],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0 or not ps_path.exists():
        detail = (proc.stderr or proc.stdout or "pdftops failed").strip()
        raise HTTPException(status_code=500, detail=f"PDF-to-PostScript conversion failed: {detail}")


def _send_via_smb(
    server: str,
    queue: str,
    domain: str,
    username: str,
    password: str,
    job_path: Path,
) -> None:
    # Use a 0600 Samba auth file so credentials never appear in process arguments.
    with tempfile.NamedTemporaryFile("w", delete=False, encoding="utf-8") as auth_file:
        auth_path = Path(auth_file.name)
        auth_file.write(f"username = {username}\n")
        auth_file.write(f"password = {password}\n")
        if domain:
            auth_file.write(f"domain = {domain}\n")

    try:
        os.chmod(auth_path, 0o600)
        unc = f"//{server}/{queue}"
        proc = subprocess.run(
            ["smbclient", unc, "-A", str(auth_path), "-c", f'print "{job_path}"'],
            capture_output=True,
            text=True,
            timeout=25,
        )
        if proc.returncode != 0:
            msg = (proc.stderr or proc.stdout or f"smbclient exited with {proc.returncode}").strip()
            raise HTTPException(status_code=502, detail=f"SMB print failed: {msg}")
    except subprocess.TimeoutExpired:
        raise HTTPException(status_code=504, detail="SMB print timed out after 25s.")
    finally:
        auth_path.unlink(missing_ok=True)


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok"}


@app.post("/api/print")
async def print_document(
    file: UploadFile = File(...),
    username: str = Form(...),
    password: str = Form(...),
    domain: str = Form(DEFAULT_DOMAIN),
    server: str = Form(DEFAULT_SERVER),
    queue: str = Form(DEFAULT_QUEUE),
    convert_to_ps: bool = Form(DEFAULT_CONVERT_PS),
    x_api_key: Optional[str] = Header(default=None),
) -> dict[str, object]:
    if API_KEY and x_api_key != API_KEY:
        raise HTTPException(status_code=401, detail="Invalid or missing X-API-Key.")

    clean_server = _safe_smb_component(server, "server")
    clean_queue = _safe_smb_component(queue, "queue")
    clean_user = username.strip()
    clean_domain = domain.strip()
    if not clean_user or not password:
        raise HTTPException(status_code=400, detail="Username and password are required.")

    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        in_path = tmp / "input.bin"
        in_path.write_bytes(raw_bytes)

        is_pdf = raw_bytes.startswith(b"%PDF")
        if convert_to_ps and is_pdf:
            out_path = tmp / "job.ps"
            _convert_pdf_to_ps(in_path, out_path)
            send_format = "postscript"
        else:
            out_path = in_path
            send_format = "raw"

        _send_via_smb(
            server=clean_server,
            queue=clean_queue,
            domain=clean_domain,
            username=clean_user,
            password=password,
            job_path=out_path,
        )

        sent_bytes = out_path.stat().st_size

    display_user = f"{clean_domain}\\{clean_user}" if clean_domain else clean_user
    return {
        "status": "sent",
        "filename": file.filename or "document",
        "user": display_user,
        "server": clean_server,
        "queue": clean_queue,
        "format": send_format,
        "bytes": sent_bytes,
    }


@app.get("/", response_class=HTMLResponse)
def index() -> str:
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>EirPrint Web Bridge</title>
  <style>
    body {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: #f5f7fa; margin: 0; padding: 32px 16px; color: #1f2937; }}
    .card {{ max-width: 560px; margin: 0 auto; background: #fff; border-radius: 12px; padding: 24px; box-shadow: 0 4px 20px rgba(0,0,0,0.06); }}
    h1 {{ margin: 0 0 4px; font-size: 22px; }}
    p.sub {{ margin: 0 0 20px; color: #6b7280; font-size: 14px; }}
    label {{ display: block; font-size: 13px; font-weight: 600; margin: 12px 0 4px; }}
    input[type=text], input[type=password], input[type=file] {{ width: 100%; box-sizing: border-box; padding: 9px 11px; border: 1px solid #d1d5db; border-radius: 8px; font-size: 14px; }}
    .row {{ display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }}
    .check {{ display: flex; align-items: center; gap: 8px; margin-top: 14px; font-size: 13px; }}
    button {{ margin-top: 18px; width: 100%; padding: 11px; background: #2563eb; color: #fff; border: 0; border-radius: 8px; font-size: 15px; font-weight: 600; cursor: pointer; }}
    button:disabled {{ opacity: 0.6; cursor: wait; }}
    #status {{ margin-top: 16px; padding: 10px 12px; border-radius: 8px; font-size: 13px; display: none; }}
    .ok {{ background: #ecfdf5; color: #065f46; border: 1px solid #a7f3d0; }}
    .err {{ background: #fef2f2; color: #991b1b; border: 1px solid #fecaca; }}
  </style>
</head>
<body>
  <div class="card">
    <h1>EirPrint Web Bridge</h1>
    <p class="sub">Submit PDF or PostScript jobs to your on-premise Windows / uniFLOW SMB queue.</p>
    <form id="printForm">
      <div class="row">
        <div>
          <label>Domain</label>
          <input type="text" name="domain" value="{DEFAULT_DOMAIN}" />
        </div>
        <div>
          <label>Username</label>
          <input type="text" name="username" placeholder="tomasulrich" required />
        </div>
      </div>
      <label>Domain Password</label>
      <input type="password" name="password" required />
      <div class="row">
        <div>
          <label>Print Server</label>
          <input type="text" name="server" value="{DEFAULT_SERVER}" required />
        </div>
        <div>
          <label>Queue / Share</label>
          <input type="text" name="queue" value="{DEFAULT_QUEUE}" required />
        </div>
      </div>
      <label>Document (PDF or PostScript)</label>
      <input type="file" name="file" accept=".pdf,.ps,application/pdf,application/postscript" required />
      <label class="check">
        <input type="checkbox" name="convert_to_ps" value="true" checked />
        Convert PDF to PostScript (recommended for uniFLOW / PostScript printers)
      </label>
      <button type="submit" id="submitBtn">Print Document</button>
    </form>
    <div id="status"></div>
  </div>
  <script>
    const form = document.getElementById('printForm');
    const statusEl = document.getElementById('status');
    const btn = document.getElementById('submitBtn');
    form.addEventListener('submit', async (e) => {{
      e.preventDefault();
      btn.disabled = true;
      statusEl.style.display = 'none';
      const fd = new FormData(form);
      if (!form.convert_to_ps.checked) fd.set('convert_to_ps', 'false');
      try {{
        const res = await fetch('/api/print', {{ method: 'POST', body: fd }});
        const data = await res.json();
        statusEl.style.display = 'block';
        if (res.ok) {{
          statusEl.className = 'ok';
          statusEl.textContent = `Sent ${{data.filename}} (${{data.format}}, ${{data.bytes}} bytes) to ${{data.server}}/${{data.queue}} as ${{data.user}}.`;
        }} else {{
          statusEl.className = 'err';
          statusEl.textContent = data.detail || 'Print failed.';
        }}
      }} catch (err) {{
        statusEl.style.display = 'block';
        statusEl.className = 'err';
        statusEl.textContent = err.message;
      }} finally {{
        btn.disabled = false;
      }}
    }});
  </script>
</body>
</html>"""
