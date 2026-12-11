# Send a request, half-close, read the reply.  python3 eofclient.py HOST PORT
import socket, sys, time
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=10)
t0 = time.time(); s.sendall(b"hello"); s.shutdown(socket.SHUT_WR)
reply = b""
try:
    while True:
        d = s.recv(4096)
        if not d: break
        reply += d
except socket.timeout:
    print("timeout")
print(f"reply after {time.time()-t0:.2f}s: {reply!r}")
