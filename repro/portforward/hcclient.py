# Send a request, half-close, read the reply.
#   python3 hcclient.py HOST PORT REQUEST
import socket, sys, time
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=15)
req = sys.argv[3].encode()
t0 = time.time(); s.sendall(req); s.shutdown(socket.SHUT_WR)
chunks = []
try:
    while True:
        d = s.recv(4096)
        if not d: break
        chunks.append(f"{time.time()-t0:.2f}s {d!r}")
    end = f"EOF after {time.time()-t0:.2f}s"
except socket.timeout:
    end = f"timeout after {time.time()-t0:.2f}s"
except OSError as e:
    end = f"{e} after {time.time()-t0:.2f}s"
print(f"{req.decode()}: " + ("; ".join(chunks) if chunks else "no data") + f"; {end}")
