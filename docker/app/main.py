import html
import os
import subprocess
import tempfile
import threading
import time
from collections import defaultdict, deque
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, File, Form, Header, HTTPException, Request, UploadFile
from fastapi.responses import HTMLResponse
from fastapi.staticfiles import StaticFiles

DEFAULT_SERVER = os.getenv("EIRPRINT_SERVER", "192.168.210.50")
DEFAULT_QUEUE = os.getenv("EIRPRINT_QUEUE", "Vstupni_tiskarna")
DEFAULT_DOMAIN = os.getenv("EIRPRINT_DOMAIN", "SPSUL")
SERVERS_LIST = [s.strip() for s in os.getenv("EIRPRINT_SERVERS", DEFAULT_SERVER).split(",") if s.strip()]
QUEUES_LIST = [q.strip() for q in os.getenv("EIRPRINT_QUEUES", DEFAULT_QUEUE).split(",") if q.strip()]
DEFAULT_CONVERT_PS = os.getenv("EIRPRINT_CONVERT_PDF_TO_PS", "true").lower() in ("1", "true", "yes")
API_KEY = os.getenv("EIRPRINT_API_KEY", "").strip()

RATE_LIMIT_MAX = int(os.getenv("EIRPRINT_RATE_LIMIT_MAX", "10"))
RATE_LIMIT_WINDOW = int(os.getenv("EIRPRINT_RATE_LIMIT_WINDOW", "60"))
AUTH_MAX_FAILS = int(os.getenv("EIRPRINT_AUTH_MAX_FAILS", "3"))
AUTH_FAIL_WINDOW = int(os.getenv("EIRPRINT_AUTH_FAIL_WINDOW", "300"))
MAX_UPLOAD_BYTES = int(os.getenv("EIRPRINT_MAX_UPLOAD_MB", "25")) * 1024 * 1024
TRUST_PROXY = os.getenv("EIRPRINT_TRUST_PROXY", "true").lower() in ("1", "true", "yes")

BASE_DIR = Path(__file__).resolve().parent
STATIC_DIR = BASE_DIR / "static"

app = FastAPI(title="SPŠUL EirPrint", version="1.2.0")
if STATIC_DIR.exists():
    app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")


class SlidingWindowLimiter:
    """Thread-safe in-memory sliding window rate & failed-auth limiter."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._hits: dict[str, deque[float]] = defaultdict(deque)

    def check_and_record(self, key: str, max_hits: int, window_sec: int) -> int:
        """Records a hit if under `max_hits`; returns 0 if allowed, or retry-after seconds if blocked."""
        now = time.monotonic()
        cutoff = now - window_sec
        with self._lock:
            q = self._hits[key]
            while q and q[0] <= cutoff:
                q.popleft()
            if len(q) >= max_hits:
                return max(1, int(q[0] + window_sec - now) + 1)
            q.append(now)
            return 0

    def is_blocked(self, key: str, max_hits: int, window_sec: int) -> int:
        """Checks whether `key` has reached `max_hits` without recording a new hit."""
        now = time.monotonic()
        cutoff = now - window_sec
        with self._lock:
            q = self._hits[key]
            while q and q[0] <= cutoff:
                q.popleft()
            if len(q) >= max_hits:
                return max(1, int(q[0] + window_sec - now) + 1)
            return 0

    def record(self, key: str, window_sec: int) -> None:
        now = time.monotonic()
        cutoff = now - window_sec
        with self._lock:
            q = self._hits[key]
            while q and q[0] <= cutoff:
                q.popleft()
            q.append(now)

    def reset(self, key: str) -> None:
        with self._lock:
            self._hits.pop(key, None)


ip_limiter = SlidingWindowLimiter()
auth_fail_limiter = SlidingWindowLimiter()


def _client_ip(request: Request) -> str:
    if TRUST_PROXY:
        xff = request.headers.get("x-forwarded-for", "")
        if xff:
            first = xff.split(",")[0].strip()
            if first:
                return first
        xri = request.headers.get("x-real-ip", "").strip()
        if xri:
            return xri
    return request.client.host if request.client else "unknown"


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


def _is_auth_error(msg: str) -> bool:
    upper = msg.upper()
    return any(
        token in upper
        for token in (
            "NT_STATUS_LOGON_FAILURE",
            "NT_STATUS_WRONG_PASSWORD",
            "NT_STATUS_ACCOUNT_LOCKED_OUT",
            "NT_STATUS_NO_SUCH_USER",
            "LOGON_FAILURE",
        )
    )


def _send_via_smb(
    server: str,
    queue: str,
    domain: str,
    username: str,
    password: str,
    job_path: Path,
) -> None:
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
            if _is_auth_error(msg):
                auth_key = f"{domain.lower()}\\{username.lower()}"
                auth_fail_limiter.record(auth_key, AUTH_FAIL_WINDOW)
                raise HTTPException(status_code=401, detail=f"Domain authentication failed: {msg}")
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
    request: Request,
    file: UploadFile = File(...),
    username: str = Form(...),
    password: str = Form(...),
    domain: str = Form(DEFAULT_DOMAIN),
    server: str = Form(DEFAULT_SERVER),
    queue: str = Form(DEFAULT_QUEUE),
    convert_to_ps: bool = Form(DEFAULT_CONVERT_PS),
    x_api_key: Optional[str] = Header(default=None),
) -> dict[str, object]:
    client_ip = _client_ip(request)
    ip_retry = ip_limiter.check_and_record(client_ip, RATE_LIMIT_MAX, RATE_LIMIT_WINDOW)
    if ip_retry > 0:
        raise HTTPException(
            status_code=429,
            detail=f"Rate limit exceeded. Try again in {ip_retry}s.",
            headers={"Retry-After": str(ip_retry)},
        )

    if API_KEY and x_api_key != API_KEY:
        raise HTTPException(status_code=401, detail="Invalid or missing X-API-Key.")

    clean_server = _safe_smb_component(server, "server")
    clean_queue = _safe_smb_component(queue, "queue")
    raw_user = username.strip()
    # Allow Microsoft/UPN format (e.g. tomasulrich@spsul.cz -> tomasulrich)
    clean_user = raw_user.split("@", 1)[0].strip() if "@" in raw_user else raw_user
    clean_domain = domain.strip()
    if not clean_user or not password:
        raise HTTPException(status_code=400, detail="Username and password are required.")

    auth_key = f"{clean_domain.lower()}\\{clean_user.lower()}"
    auth_retry = auth_fail_limiter.is_blocked(auth_key, AUTH_MAX_FAILS, AUTH_FAIL_WINDOW)
    if auth_retry > 0:
        raise HTTPException(
            status_code=429,
            detail=f"Too many failed logins for this account (AD lockout protection). Try again in {auth_retry}s.",
            headers={"Retry-After": str(auth_retry)},
        )

    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")
    if len(raw_bytes) > MAX_UPLOAD_BYTES:
        raise HTTPException(
            status_code=413,
            detail=f"File exceeds maximum size of {MAX_UPLOAD_BYTES // (1024 * 1024)} MB.",
        )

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

        auth_fail_limiter.reset(auth_key)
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
    if len(SERVERS_LIST) > 1:
        server_options = "\n".join(
            f'<option value="{html.escape(s)}"{" selected" if s == DEFAULT_SERVER else ""}>{html.escape(s)}</option>'
            for s in SERVERS_LIST
        )
        server_field_html = f"""
        <div>
          <label class="field-label" for="serverSelect">Tiskový server</label>
          <select id="serverSelect" name="server" required>
            {server_options}
          </select>
        </div>"""
    else:
        server_field_html = f'<input type="hidden" name="server" value="{html.escape(DEFAULT_SERVER)}" />'

    if len(QUEUES_LIST) > 1:
        queue_options = "\n".join(
            f'<option value="{html.escape(q)}"{" selected" if q == DEFAULT_QUEUE else ""}>{html.escape(q)}</option>'
            for q in QUEUES_LIST
        )
        queue_field_html = f"""
        <div>
          <label class="field-label" for="queueSelect">Fronta / Sdílení</label>
          <select id="queueSelect" name="queue" required>
            {queue_options}
          </select>
        </div>"""
    else:
        queue_field_html = f'<input type="hidden" name="queue" value="{html.escape(DEFAULT_QUEUE)}" />'

    server_row_class = "row" if (len(SERVERS_LIST) > 1 and len(QUEUES_LIST) > 1) else ""
    server_queue_block = (
        f'<div class="{server_row_class}">{server_field_html}{queue_field_html}</div>'
        if (len(SERVERS_LIST) > 1 or len(QUEUES_LIST) > 1)
        else f"{server_field_html}\n        {queue_field_html}"
    )

    return f"""<!DOCTYPE html>
<html lang="cs">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>EirPrint · SPŠUL Tisková brána</title>
  <link rel="preconnect" href="https://fonts.googleapis.com" />
  <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin />
  <link href="https://fonts.googleapis.com/css2?family=Roboto:wght@400;500;600&display=swap" rel="stylesheet" />
  <link rel="stylesheet" href="/static/tokens.css" />
  <link rel="stylesheet" href="/static/base.css" />
  <style>
    *, *::before, *::after {{ box-sizing: border-box; }}
    .topbar {{
      border-bottom: 1px solid var(--color-line);
      background: var(--color-surface);
    }}
    .topbar-inner {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 16px;
      padding-block: 12px;
    }}
    .brand {{
      display: flex;
      align-items: center;
      gap: 12px;
      text-decoration: none;
    }}
    .brand img {{
      height: 36px;
      width: auto;
      display: block;
    }}
    .brand-title {{
      font-weight: 600;
      font-size: 17px;
      color: var(--color-ink);
      line-height: 1.2;
    }}
    .brand-sub {{
      font-size: 12px;
      color: var(--color-muted);
    }}
    .theme-btn {{
      background: var(--color-neutral-tint);
      color: var(--color-ink);
      border: 1px solid var(--color-line);
      border-radius: 8px;
      padding: 6px 12px;
      font-size: 13px;
      font-weight: 500;
      cursor: pointer;
      flex-shrink: 0;
    }}
    .theme-btn:hover {{
      border-color: var(--color-accent);
    }}
    .card {{
      max-width: 560px;
      margin: 0 auto;
      background: var(--color-surface);
      border: 1px solid var(--color-line);
      border-radius: 12px;
      padding: 24px;
      box-shadow: var(--shadow-card);
    }}
    .card-header {{
      margin-bottom: 18px;
    }}
    .card-header h1 {{
      font-size: 1.5rem;
      margin: 0 0 6px;
    }}
    .card-header p {{
      margin: 0;
      color: var(--color-muted);
      font-size: 14px;
    }}
    label.field-label {{
      display: block;
      font-size: 13px;
      font-weight: 500;
      color: var(--color-ink);
      margin: 14px 0 5px;
    }}
    input[type=text],
    input[type=password],
    select {{
      width: 100%;
      padding: 10px 12px;
      background: var(--color-canvas);
      color: var(--color-ink);
      border: 1px solid var(--color-line);
      border-radius: 8px;
      transition: border-color 150ms var(--ease-out);
    }}
    input[type=text]:focus,
    input[type=password]:focus,
    select:focus {{
      border-color: var(--color-accent);
      outline: none;
    }}
    .row {{
      display: grid;
      grid-template-columns: 1fr 1fr;
      gap: 12px;
    }}
    @media (max-width: 520px) {{
      .row {{ grid-template-columns: 1fr; }}
    }}
    .file-drop {{
      position: relative;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      padding: 12px 14px;
      background: var(--color-canvas);
      border: 1.5px dashed var(--color-line);
      border-radius: 10px;
      cursor: pointer;
      transition: border-color 150ms var(--ease-out), background-color 150ms var(--ease-out);
    }}
    .file-drop:hover,
    .file-drop.dragover {{
      border-color: var(--color-accent);
      background: var(--color-accent-tint);
    }}
    .file-drop input[type=file] {{
      position: absolute;
      inset: 0;
      opacity: 0;
      cursor: pointer;
      width: 100%;
      height: 100%;
    }}
    .file-info {{
      display: flex;
      flex-direction: column;
      gap: 2px;
      min-width: 0;
    }}
    .file-name {{
      font-size: 14px;
      font-weight: 500;
      color: var(--color-ink);
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }}
    .file-hint {{
      font-size: 12px;
      color: var(--color-muted);
    }}
    .file-btn {{
      flex-shrink: 0;
      padding: 7px 12px;
      border-radius: 7px;
      font-size: 13px;
      font-weight: 500;
      background: var(--color-neutral-tint);
      color: var(--color-ink);
      border: 1px solid var(--color-line);
      pointer-events: none;
    }}
    .check {{
      display: flex;
      align-items: center;
      gap: 8px;
      margin-top: 16px;
      font-size: 14px;
      color: var(--color-body);
      cursor: pointer;
    }}
    .check input {{
      accent-color: var(--color-accent);
      width: 16px;
      height: 16px;
    }}
    .btn-primary {{
      margin-top: 20px;
      width: 100%;
      padding: 11px 16px;
      background: var(--color-accent);
      color: #fff;
      border: 0;
      border-radius: 8px;
      font-size: 15px;
      font-weight: 600;
      cursor: pointer;
      transition: background-color 150ms var(--ease-out);
    }}
    .btn-primary:hover {{
      background: var(--color-accent-hover);
    }}
    .btn-primary:disabled {{
      opacity: 0.6;
      cursor: wait;
    }}
    #status {{
      margin-top: 16px;
      padding: 12px 14px;
      border-radius: 8px;
      font-size: 14px;
      display: none;
    }}
    .ok {{
      background: var(--color-uspech-tint);
      color: var(--color-uspech);
      border: 1px solid var(--color-uspech);
    }}
    .err {{
      background: var(--color-chyba-tint);
      color: var(--color-chyba);
      border: 1px solid var(--color-chyba);
    }}
    .meta-note {{
      margin-top: 16px;
      font-size: 12px;
      color: var(--color-faint);
      text-align: center;
    }}
  </style>
  <script>
    if (localStorage.getItem('spsul-theme') === 'dark') {{
      document.documentElement.classList.add('dark');
    }}
  </script>
</head>
<body>
  <header class="topbar">
    <div class="shell topbar-inner">
      <div class="brand">
        <img src="/static/spsul-logo.webp" alt="SPŠUL" class="ui-logo" />
        <div>
          <div class="brand-title">EirPrint</div>
          <div class="brand-sub">Školní tisková brána · uniFLOW SMB</div>
        </div>
      </div>
      <button type="button" class="theme-btn" id="themeToggle">Tmavý režim</button>
    </div>
  </header>

  <main class="obsah">
    <div class="card">
      <div class="card-header">
        <h1>Odeslat dokument k tisku</h1>
        <p>Přihlaste se svým školním účtem. Dokument se zařadí do vaší fronty uniFLOW.</p>
      </div>
      <form id="printForm">
        <input type="hidden" name="domain" value="{html.escape(DEFAULT_DOMAIN)}" />
        <label class="field-label" for="usernameInput">Uživatelské jméno</label>
        <input id="usernameInput" type="text" name="username" placeholder="jmenoprijmeni" autocomplete="username" required />

        <label class="field-label" for="passwordInput">Heslo</label>
        <input id="passwordInput" type="password" name="password" autocomplete="current-password" required />

        {server_queue_block}

        <label class="field-label" for="fileInput">Soubor (PDF nebo PostScript, max {MAX_UPLOAD_BYTES // (1024 * 1024)} MB)</label>
        <div class="file-drop" id="fileDrop">
          <input id="fileInput" type="file" name="file" accept=".pdf,.ps,application/pdf,application/postscript" required />
          <div class="file-info">
            <span class="file-name" id="fileName">Vyberte nebo přetáhněte PDF soubor…</span>
            <span class="file-hint" id="fileHint">Podporováno: .pdf, .ps</span>
          </div>
          <span class="file-btn">Vybrat soubor</span>
        </div>

        <label class="check">
          <input type="checkbox" name="convert_to_ps" value="true" checked />
          Převést PDF na PostScript (doporučeno pro uniFLOW)
        </label>
        <button type="submit" class="btn-primary" id="submitBtn">Odeslat do tiskárny</button>
      </form>
      <div id="status"></div>
      <div class="meta-note">Limit požadavků: {RATE_LIMIT_MAX} / {RATE_LIMIT_WINDOW}s · Ochrana proti uzamčení účtu AD aktivní</div>
    </div>
  </main>

  <script>
    const toggle = document.getElementById('themeToggle');
    const syncLabel = () => {{
      toggle.textContent = document.documentElement.classList.contains('dark') ? 'Světlý režim' : 'Tmavý režim';
    }};
    syncLabel();
    toggle.addEventListener('click', () => {{
      const isDark = document.documentElement.classList.toggle('dark');
      localStorage.setItem('spsul-theme', isDark ? 'dark' : 'light');
      syncLabel();
    }});

    const fileInput = document.getElementById('fileInput');
    const fileDrop = document.getElementById('fileDrop');
    const fileName = document.getElementById('fileName');
    const fileHint = document.getElementById('fileHint');
    const updateFileLabel = () => {{
      if (fileInput.files && fileInput.files.length > 0) {{
        const f = fileInput.files[0];
        fileName.textContent = f.name;
        fileHint.textContent = `${{(f.size / 1024).toFixed(1)}} KB`;
      }} else {{
        fileName.textContent = 'Vyberte nebo přetáhněte PDF soubor…';
        fileHint.textContent = 'Podporováno: .pdf, .ps';
      }}
    }};
    fileInput.addEventListener('change', updateFileLabel);
    ['dragenter', 'dragover'].forEach(ev => fileDrop.addEventListener(ev, () => fileDrop.classList.add('dragover')));
    ['dragleave', 'drop'].forEach(ev => fileDrop.addEventListener(ev, () => fileDrop.classList.remove('dragover')));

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
          statusEl.textContent = `Odesláno: ${{data.filename}} (${{data.format}}, ${{data.bytes}} B) na ${{data.server}}/${{data.queue}} jako ${{data.user}}.`;
        }} else {{
          statusEl.className = 'err';
          statusEl.textContent = data.detail || 'Odeslání se nezdařilo.';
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
