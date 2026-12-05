import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from fastapi.testclient import TestClient

from app.main import app, auth_fail_limiter, ip_limiter


class EirPrintDockerTests(unittest.TestCase):
    def setUp(self) -> None:
        ip_limiter._hits.clear()
        auth_fail_limiter._hits.clear()
        self.client = TestClient(app)

    def test_health(self) -> None:
        res = self.client.get("/health")
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json(), {"status": "ok"})

    def test_index_renders_spsul_branded_ui(self) -> None:
        res = self.client.get("/")
        self.assertEqual(res.status_code, 200)
        self.assertIn("EirPrint", res.text)
        self.assertIn("/static/tokens.css", res.text)
        self.assertIn("/static/spsul-logo.webp", res.text)
        self.assertIn('placeholder="jmenoprijmeni"', res.text)
        self.assertIn(">Heslo<", res.text)
        self.assertIn('<input type="hidden" name="domain"', res.text)
        self.assertIn('<input type="hidden" name="queue"', res.text)
        self.assertIn('<input type="hidden" name="server"', res.text)
        self.assertIn('<input type="hidden" name="convert_to_ps" value="true"', res.text)

        prefilled = self.client.get("/?username=tomasulrich@spsul.cz")
        self.assertEqual(prefilled.status_code, 200)
        self.assertIn('value="tomasulrich"', prefilled.text)

    def test_print_pdf_converts_to_ps_and_calls_smbclient(self) -> None:
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[0] == "pdftops":
                Path(cmd[2]).write_bytes(b"%!PS-Adobe-3.0\n%%EOF\n")
            m = MagicMock()
            m.returncode = 0
            m.stdout = ""
            m.stderr = ""
            return m

        with patch("app.main.subprocess.run", side_effect=fake_run):
            res = self.client.post(
                "/api/print",
                files={"file": ("report.pdf", b"%PDF-1.4\nhello", "application/pdf")},
                data={
                    "domain": "SPSUL",
                    "username": "tomasulrich@spsul.cz",
                    "password": "secret",
                    "server": "192.168.210.50",
                    "queue": "Vstupni_tiskarna",
                    "convert_to_ps": "true",
                },
            )

        self.assertEqual(res.status_code, 200)
        body = res.json()
        self.assertEqual(body["status"], "sent")
        self.assertEqual(body["user"], "SPSUL\\tomasulrich")
        self.assertEqual(body["format"], "postscript")
        self.assertEqual(calls[0][0], "pdftops")
        self.assertEqual(calls[1][0], "smbclient")
        self.assertEqual(calls[1][1], "//192.168.210.50/Vstupni_tiskarna")

    def test_ip_rate_limit_blocks_excess_requests(self) -> None:
        with patch("app.main.RATE_LIMIT_MAX", 2), patch("app.main.subprocess.run") as mock_run:
            mock_run.return_value = MagicMock(returncode=0, stdout="", stderr="")
            payload = {
                "domain": "SPSUL",
                "username": "tomasulrich",
                "password": "secret",
                "server": "192.168.210.50",
                "queue": "Vstupni_tiskarna",
                "convert_to_ps": "false",
            }
            for _ in range(2):
                r = self.client.post(
                    "/api/print",
                    files={"file": ("a.ps", b"%!PS", "application/postscript")},
                    data=payload,
                    headers={"X-Forwarded-For": "203.0.113.10"},
                )
                self.assertEqual(r.status_code, 200)

            blocked = self.client.post(
                "/api/print",
                files={"file": ("a.ps", b"%!PS", "application/postscript")},
                data=payload,
                headers={"X-Forwarded-For": "203.0.113.10"},
            )
            self.assertEqual(blocked.status_code, 429)
            self.assertIn("Retry-After", blocked.headers)

    def test_failed_auth_triggers_ad_lockout_protection(self) -> None:
        with patch("app.main.AUTH_MAX_FAILS", 2), patch("app.main.RATE_LIMIT_MAX", 20):
            with patch("app.main.subprocess.run") as mock_run:
                mock_run.return_value = MagicMock(
                    returncode=1,
                    stdout="",
                    stderr="session setup failed: NT_STATUS_LOGON_FAILURE",
                )
                for idx in range(2):
                    r = self.client.post(
                        "/api/print",
                        files={"file": ("a.ps", b"%!PS", "application/postscript")},
                        data={
                            "domain": "SPSUL",
                            "username": "tomasulrich",
                            "password": "wrong",
                            "server": "192.168.210.50",
                            "queue": "Vstupni_tiskarna",
                            "convert_to_ps": "false",
                        },
                        headers={"X-Forwarded-For": f"203.0.113.{20 + idx}"},
                    )
                    self.assertEqual(r.status_code, 401)

                locked = self.client.post(
                    "/api/print",
                    files={"file": ("a.ps", b"%!PS", "application/postscript")},
                    data={
                        "domain": "SPSUL",
                        "username": "tomasulrich",
                        "password": "wrong",
                        "server": "192.168.210.50",
                        "queue": "Vstupni_tiskarna",
                        "convert_to_ps": "false",
                    },
                    headers={"X-Forwarded-For": "203.0.113.99"},
                )
                self.assertEqual(locked.status_code, 429)
                self.assertIn("AD lockout protection", locked.json()["detail"])


if __name__ == "__main__":
    unittest.main()
