"""The pretend shop: python3 serve.py PORT. GET / is the page, POST /log keeps what was done on it, GET /state says it, GET /reset forgets it."""
import http.server, json, sys
from pathlib import Path

seen={}
class Shop(http.server.BaseHTTPRequestHandler):
    def say(self,body,kind='application/json'):
        self.send_response(200);self.send_header('Content-Type',kind);self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body)
    def do_GET(self):
        if self.path=='/state':return self.say(json.dumps(seen).encode())
        if self.path=='/reset':seen.clear();return self.say(b'{}')
        self.say(Path(__file__).with_name('index.html').read_bytes(),'text/html; charset=utf-8')
    def do_POST(self):
        seen.update(json.loads(self.rfile.read(int(self.headers['Content-Length']))));self.say(b'{}')
    def log_message(self,*_):pass

if __name__=='__main__':http.server.ThreadingHTTPServer(('127.0.0.1',int(sys.argv[1])),Shop).serve_forever()
