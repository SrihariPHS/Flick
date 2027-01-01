"""A loopback model stub with independent delays for each stage."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json, sys, time
delay, headers, listing = map(float,sys.argv[1:4])
start=time.monotonic()
def note(msg):
    print(str(round(time.monotonic()-start,2))+'='+msg,flush=True)
class Local(BaseHTTPRequestHandler):
    protocol_version="HTTP/1.1"
    def log_message(self,*args):
        pass
    def begin(self,size,ctype):
        self.send_response(200)
        self.send_header('Content-Type',ctype)
        self.send_header('Content-Length',str(size))
        self.end_headers()
    def do_GET(self):
        note('models')
        body=json.dumps(dict(data=[dict(id="house/model",capabilities=["tools"])])).encode()
        time.sleep(listing)
        self.begin(len(body),'application/json')
        self.wfile.write(body)
        note('listed')
    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length','0')))
        note('received')
        reply=dict(result="done",reply="Ready.",quote="",goal="what was asked")
        text='data: '+json.dumps({"choices":[{"delta":{"content":json.dumps(reply)},"finish_reason":"stop"}]})+'\n\ndata: [DONE]\n\n'
        data=text.encode()
        time.sleep(headers)
        self.begin(len(data),'text/event-stream')
        note('headers')
        if delay < 0:
            self.wfile.write(data[:len(data)//2])
            self.wfile.flush()
            note('dropped')
            self.close_connection=True
            return
        time.sleep(delay)
        self.wfile.write(data)
        self.wfile.flush()
        note('sent')
ThreadingHTTPServer(('127.0.0.1',8099),Local).serve_forever()
