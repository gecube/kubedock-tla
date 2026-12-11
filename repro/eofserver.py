# A server that reads the request until EOF (the client's half-close), then
# answers with what it read.  Like a request/response protocol that ends the
# request with shutdown(SHUT_WR).  python3 eofserver.py PORT
import socket, sys, threading, time
port = int(sys.argv[1])
l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
l.bind(("0.0.0.0", port)); l.listen(16)
def serve(c, addr):
    t0 = time.time(); data = b""
    while True:
        d = c.recv(4096)
        if not d: break
        data += d
    print(f"{addr} EOF after {time.time()-t0:.2f}s, read {data!r}", flush=True)
    try:
        c.sendall(b"got " + data + b"\n"); c.close()
    except OSError as e:
        print(f"{addr} reply failed: {e}", flush=True)
while True:
    c, addr = l.accept(); threading.Thread(target=serve, args=(c, addr)).start()
