# Servers that do not end the connection on the client's EOF.
#   python3 hcleak.py   (8082: hold, 8083: flood)
# 8082 "hold": never reads, never writes, keeps the connection open.
# 8083 "flood": never reads, writes a line every 0.1 s until a write fails.
import socket, threading, time
def listen(port, fn):
    l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    l.bind(("0.0.0.0", port)); l.listen(16)
    while True:
        c, addr = l.accept(); threading.Thread(target=fn, args=(c, addr), daemon=True).start()
held = []
def hold(c, addr):
    print(f"hold {addr}: accepted", flush=True); held.append(c)
def flood(c, addr):
    t0 = time.time(); n = 0
    print(f"flood {addr}: accepted", flush=True)
    try:
        while True:
            n += 1; c.sendall(f"line{n}\n".encode()); time.sleep(0.1)
            if n % 50 == 0: print(f"flood {addr}: {n} lines sent, {time.time()-t0:.1f}s", flush=True)
    except OSError as e:
        print(f"flood {addr}: write failed after {n} lines, {time.time()-t0:.1f}s: {e}", flush=True)
threading.Thread(target=listen, args=(8082, hold), daemon=True).start()
listen(8083, flood)
