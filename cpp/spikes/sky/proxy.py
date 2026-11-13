# a loopback proxy for the headless reference run: adds the dev copy's key cookie and API token, and puts the test
# script at the top of the served page (so it can wrap getContext before the page's own scripts run)
import sys,json,http.server,socketserver,urllib.request,threading
KEY,TOK,UP,PORT=sys.argv[1],sys.argv[2],int(sys.argv[3]),int(sys.argv[4])
INJ=open(sys.argv[5]).read().replace("__TOK__",TOK)
class H(http.server.BaseHTTPRequestHandler):
    def _do(self):
        n=int(self.headers.get('Content-Length') or 0);body=self.rfile.read(n) if n else None
        rq=urllib.request.Request("http://127.0.0.1:%d%s"%(UP,"/" if self.path.startswith("/?") else self.path),data=body,method=self.command)
        for k,v in self.headers.items():
            if k.lower() not in('host','cookie','content-length','x-api-token','accept-encoding'):rq.add_header(k,v)
        rq.add_header('Host','127.0.0.1:%d'%UP);rq.add_header('Cookie','millen_key_%d=%s'%(UP,KEY));rq.add_header('X-Api-Token',TOK)
        try:r=urllib.request.urlopen(rq,timeout=60);code=r.status;hd=r.getheaders();data=r.read()
        except urllib.error.HTTPError as e:code=e.code;hd=e.headers.items();data=e.read()
        except Exception:
            self.send_response(502);self.end_headers();return
        ct=dict((k.lower(),v) for k,v in hd).get('content-type','')
        if 'text/html' in ct and self.path.split('?')[0]=='/':
            data=data.replace(b'<head>',b'<head><script>'+INJ.encode()+b'</script>',1)
        self.send_response(code)
        for k,v in hd:
            if k.lower() in('content-length','transfer-encoding','connection','set-cookie','content-security-policy'):continue
            self.send_header(k,v)
        self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
    do_GET=do_POST=do_PUT=do_DELETE=_do
    def log_message(self,*a):pass
class S(socketserver.ThreadingMixIn,http.server.HTTPServer):daemon_threads=True
S(('127.0.0.1',PORT),H).serve_forever()
