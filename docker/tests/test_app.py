import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from fastapi.testclient import TestClient

from app.main import app


class EirPrintDockerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.client = TestClient(app)

    def test_health(self) -> None:
        res = self.client.get("/health")
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json(), {"status": "ok"})

    def test_index_renders_web_ui(self) -> None:
        res = self.client.get("/")
        self.assertEqual(res.status_code, 200)
        self.assertIn("EirPrint Web Bridge", res.text)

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
                    "username": "tomasulrich",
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


if __name__ == "__main__":
    unittest.main()
