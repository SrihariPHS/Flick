"""Stands in for GitHub and for Codex while setting up is tested. Prints its port, then serves the folder it is given.
/slow/x comes in pieces, /drop/x breaks off halfway the first time, /bad/x is damaged, and all of them can carry on from a byte."""
import http.server,json,pathlib,sys,threading,time
root=pathlib.Path(sys.argv[1]);tried=set();log=root/'log.txt'
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*a):pass
    def do_GET(self):
        how,_,name=self.path.lstrip('/').partition('/')
        if not name:how,name='',how
        file=root/name
        if not file.is_file():self.send_error(404);return
        data=file.read_bytes();first=0
        if self.headers.get('Range'):first=int(self.headers['Range'][6:].split('-')[0])
        with log.open('a') as f:f.write(f'{self.path} {first}\n')
        if how=='bad':data=bytes(len(data))
        body=data[first:]
        self.send_response(206 if first else 200);self.send_header('Content-Length',str(len(body)));self.end_headers()
        if how=='drop' and name not in tried:
            tried.add(name);self.wfile.write(body[:len(body)//2]);self.wfile.flush()
            time.sleep(0.3)  # What came first has been taken in by then, as on a line that breaks later on.
            self.close_connection=True;return
        step=max(1,len(body)//(12 if how=='slow' else 1))
        for i in range(0,len(body),step):
            self.wfile.write(body[i:i+step]);self.wfile.flush()
            if how=='slow':time.sleep(0.12)
server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
print(server.server_port,flush=True)
threading.Thread(target=lambda:(sys.stdin.read(),server.shutdown()),daemon=True).start()
server.serve_forever()
