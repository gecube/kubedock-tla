# Reads the request until EOF (the client's half-close), then answers.
#   python3 hcserver.py PORT
# On PORT+1 the server speaks first: it sends a line and closes, without
# reading (the client does not half-close there).
# The request selects the reply: "instant" answers at once, "delay3" 3 s
# after the EOF, "stream5" one line per second for 5 s after the EOF.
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
        if data == b"delay3":
            time.sleep(3); c.sendall(b"got " + data + b"\n")
        elif data == b"stream5":
            for i in range(1, 6):
                c.sendall(f"line{i}\n".encode()); time.sleep(1)
        else:
            c.sendall(b"got " + data + b"\n")
        c.close()
        print(f"{addr} reply sent, {time.time()-t0:.2f}s", flush=True)
    except OSError as e:
        print(f"{addr} reply failed after {time.time()-t0:.2f}s: {e}", flush=True)
def first():
    l2 = socket.socket(); l2.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    l2.bind(("0.0.0.0", port + 1)); l2.listen(16)
    while True:
        c, addr = l2.accept()
        c.sendall(b"bye\n"); c.close()
        print(f"{addr} server-first: sent and closed", flush=True)
threading.Thread(target=first, daemon=True).start()
while True:
    c, addr = l.accept(); threading.Thread(target=serve, args=(c, addr), daemon=True).start()
