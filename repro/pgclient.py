# Connect to PostgreSQL N times, wait for ReadyForQuery, then either send
# Terminate and close (terminate) or only close the socket (close), as a
# client does that drops its connection.  python pgclient.py HOST PORT MODE [N]
import socket, struct, sys

host, port, mode = sys.argv[1], int(sys.argv[2]), sys.argv[3]
n = int(sys.argv[4]) if len(sys.argv) > 4 else 5
body = struct.pack("!I", 196608) + b"user\0postgres\0database\0postgres\0\0"
for _ in range(n):
    s = socket.create_connection((host, port), timeout=10)
    s.sendall(struct.pack("!I", len(body) + 4) + body)
    buf = b""
    while b"Z\x00\x00\x00\x05" not in buf:
        data = s.recv(4096)
        if not data:
            sys.exit("connection closed before ReadyForQuery")
        buf += data
    if mode == "terminate":
        s.sendall(b"X\x00\x00\x00\x04")
    s.close()
print(f"{n} connections, {mode}")
