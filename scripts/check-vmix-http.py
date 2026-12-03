"""Exercise the built vMix inspector against an ephemeral, loopback-only fixture server."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
from threading import Thread

root = Path(__file__).resolve().parents[1]
fixtures = root / "Tests/SwitcherTests/Fixtures"
binary = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / ".build/debug/tallycam-switcher"
profile = fixtures / "synthetic-profile.json"


class FixtureServer(ThreadingHTTPServer):
    requests_seen = None
    sequence = None
    status = 200
    filename = "main.xml"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        server = self.server
        server.requests_seen.append((self.command, self.path))
        if server.sequence:
            server.status, server.filename = server.sequence.pop(0)
        body = (fixtures / server.filename).read_bytes()
        self.send_response(server.status)
        if server.status == 302:
            self.send_header("Location", "/unexpected-redirect")
        self.send_header("Content-Type", "application/xml")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


with FixtureServer(("127.0.0.1", 0), Handler) as server:
    server.requests_seen = []
    Thread(target=server.serve_forever, daemon=True).start()
    endpoint = f"http://127.0.0.1:{server.server_port}"
    try:
        for filename, expected in [("main.xml", "program"), ("cut-reorder.xml", "preview"), ("black.xml", "unknown")]:
            server.filename = filename
            run = subprocess.run([binary, "inspect", endpoint, profile], check=True, capture_output=True, timeout=8)
            result = json.loads(run.stdout)
            assert result["inputs"][0]["tally"] == expected, result
            print(f"{filename}: {expected}, fetch and decode {result['elapsedMs']} ms")
        for status, reason in [(302, "http302"), (403, "accessDenied"), (503, "http503")]:
            server.status = status
            run = subprocess.run([binary, "inspect", endpoint, profile], capture_output=True, timeout=8)
            assert run.returncode == 1 and run.stderr.decode().strip() == reason, (status, run.stderr)
        assert server.requests_seen == [("GET", "/api/")] * 6, server.requests_seen
        print("Six parameterless GET /api/ requests verified, including redirect refusal and HTTP errors.")
        server.sequence = [(200, "main.xml"), (200, "black.xml"), (200, "cut-reorder.xml"),
                           (503, "main.xml"), (200, "main.xml"), (403, "main.xml")]
        watch = subprocess.run([binary, "watch", endpoint, profile], capture_output=True, timeout=10)
        assert watch.returncode == 1, watch.stderr
        events = [json.loads(line) for line in watch.stdout.splitlines()]
        observed = [(event["phase"], event.get("reason"),
                     event["inputs"][0]["tally"] if event["inputs"] else None)
                    for event in events if event["phase"] != "connecting"]
        assert observed == [
            ("ready", None, "program"), ("restricted", "fadeToBlackActive", "unknown"),
            ("ready", None, "preview"), ("retrying", "http503", None),
            ("ready", None, "program"), ("failed", "accessDenied", None)
        ], observed
        assert server.requests_seen == [("GET", "/api/")] * 12
        print("Watched cut, blackout, recovery, transient loss, reconnect and terminal access denial.")
    finally:
        server.shutdown()
