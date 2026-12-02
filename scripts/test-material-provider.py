#!/usr/bin/env python3
"""Run the native provider acceptance check against an original localhost fixture."""

import argparse
import http.server
import json
import subprocess
import threading
from pathlib import Path


class Fixture(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/material":
            self.send_error(404)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 8192:
                raise ValueError("invalid content length")
            request = json.loads(self.rfile.read(length))
            if request != {"version": 1, "prompt": "Original magenta gradient"}:
                raise ValueError("unexpected request fields")
        except (ValueError, TypeError):
            self.send_error(400)
            return
        response = json.dumps({
            "name": "Generated Gradient",
            "expression": "vec4(uv.x, 0, uv.y, 1)",
            "credit": "Local test fixture",
        }).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    executable = parser.parse_args().executable.resolve(strict=True)
    with http.server.HTTPServer(("127.0.0.1", 0), Fixture) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            endpoint = f"http://127.0.0.1:{server.server_port}/material"
            return subprocess.run([str(executable), "--material-provider-test", endpoint], timeout=40).returncode
        finally:
            server.shutdown()
            worker.join()


if __name__ == "__main__":
    raise SystemExit(main())
