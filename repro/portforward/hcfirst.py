# Connect, do not send or half-close, read until EOF.
#   python3 hcfirst.py HOST PORT
import socket, sys, time
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=15)
t0 = time.time(); chunks = []
try:
    while True:
        d = s.recv(4096)
        if not d: break
        chunks.append(f"{time.time()-t0:.2f}s {d!r}")
    end = f"EOF after {time.time()-t0:.2f}s"
except socket.timeout:
    end = f"timeout after {time.time()-t0:.2f}s"
print("server-first: " + ("; ".join(chunks) if chunks else "no data") + f"; {end}")
