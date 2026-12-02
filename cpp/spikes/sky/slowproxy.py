import http.server, socketserver, urllib.request, time, sys
UP = 'http://127.0.0.1:%s' % sys.argv[2]; DELAY = float(sys.argv[3])
class H(http.server.BaseHTTPRequestHandler):
    def _go(self, body=None):
        if self.path.startswith('/search'): time.sleep(DELAY)
        req = urllib.request.Request(UP + self.path, data=body, method=self.command, headers={k: v for k, v in self.headers.items() if k.lower() not in ('host', 'accept-encoding')})
        try: r = urllib.request.urlopen(req, timeout=60); code = r.status; data = r.read(); hdr = r.headers
        except urllib.error.HTTPError as e: code = e.code; data = e.read(); hdr = e.headers
        self.send_response(code)
        for k, v in hdr.items():
            if k.lower() not in ('transfer-encoding', 'connection', 'content-length', 'content-encoding'): self.send_header(k, v)
        self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self): self._go()
    def do_POST(self): self._go(self.rfile.read(int(self.headers.get('Content-Length') or 0)))
    def log_message(self, *a): pass
class S(socketserver.ThreadingMixIn, http.server.HTTPServer): daemon_threads = True
S(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
