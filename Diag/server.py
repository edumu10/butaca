import json, os, re, sys
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import unquote
D = os.path.dirname(os.path.abspath(__file__)); B = "http://127.0.0.1:9000"
M = {"id": "tt0111161", "type": "movie", "name": "The Shawshank Redemption", "description": "Prueba"}
def stream(n, t, f): return {"name": n, "title": t, "url": f"{B}/{f}", "behaviorHints": {"filename": "The.Shawshank.Redemption.1994.1080p.BluRay." + f}}
import datetime
def ep(s, e, d): return {"id": f"sp1:{s}:{e}", "season": s, "episode": e, "title": f"Capitulo {e}", "released": (datetime.datetime.utcnow() + datetime.timedelta(days=d)).strftime("%Y-%m-%dT%H:%M:%S.000Z")}
S = {"id": "sp1", "type": "series", "name": "Serie Prueba", "description": "Prueba", "videos": [ep(1, 1, -400), ep(1, 2, -393), ep(1, 3, -386), ep(2, 1, -9), ep(2, 2, -2), ep(2, 3, 5)]}
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, f, *a): sys.stderr.write("REQ " + f % a + "\n")
    def do_HEAD(self): self.do_GET()
    def do_GET(self):
        p = unquote(self.path)
        if p.startswith("/largo"):
            data = open(os.path.join(D, p[1:]), "rb").read(); r = self.headers.get("Range"); a, b = 0, len(data) - 1
            if r:
                m = re.match(r"bytes=(\d+)-(\d*)", r); a = int(m[1]); b = min(int(m[2]) if m[2] else b, b)
            self.send_response(206 if r else 200); self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Type", "video/mp4" if p.endswith("mp4") else "video/x-matroska")
            if r: self.send_header("Content-Range", f"bytes {a}-{b}/{len(data)}")
            body = data[a:b + 1]
        else:
            name = "Torrentio" if p.startswith("/uno") else "Selection"
            if p.endswith("manifest.json"):
                o = {"id": name, "name": name, "version": "1.0.0", "types": ["movie", "series"], "resources": ["stream", "meta"] + (["catalog"] if name == "Torrentio" else []),
                     "catalogs": [{"type": "movie", "id": "x", "name": "Prueba"}] if name == "Torrentio" else []}
            elif "/catalog/" in p: o = {"metas": [M, {"id": "sp1", "type": "series", "name": "Serie Prueba"}]}
            elif "/meta/" in p: o = {"meta": S if "/series/" in p else M}
            else: o = {"streams": [stream("Italiano", "Film 2160p 🇮🇹", "largo.mp4"), stream("MKV", "Movie 1080p 💾 8.2 GB 🇬🇧", "largo.mkv"), stream("MP4", "Movie 2160p 💾 20.1 GB 🇬🇧", "largo.mp4")]}
            body = json.dumps(o).encode(); self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        if self.command == "GET":
            try: self.wfile.write(body)
            except OSError: pass
ThreadingHTTPServer(("127.0.0.1", 9000), H).serve_forever()
