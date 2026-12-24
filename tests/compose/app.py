# Counts its visitors in Postgres and in Redis.
import http.server, os, pg8000.native, redis, signal

# Python can lose an exception that a signal raises, so this does not use sys.exit.
signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
password = open("/run/secrets/password").read().strip()


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        text = "ok"
        if self.path == "/":
            db = pg8000.native.Connection("shop", host="db", password=password)
            db.run("CREATE TABLE IF NOT EXISTS visits (at timestamptz)")
            db.run("INSERT INTO visits VALUES (now())")
            rows = db.run("SELECT count(*) FROM visits")[0][0]
            db.close()
            text = f"{os.environ['GREETING']} {rows} {redis.Redis('cache').incr('hits')}"
        self.send_response(200)
        self.end_headers()
        self.wfile.write(text.encode())


http.server.ThreadingHTTPServer(("", 8000), Page).serve_forever()
