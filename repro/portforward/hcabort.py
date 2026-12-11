# Connect, optionally send, read N lines (or nothing), then close the socket
# fully.  python3 hcabort.py HOST PORT SEND LINES
import socket, sys, time
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=5)
if sys.argv[3] != "-": s.sendall(sys.argv[3].encode())
got = b""
while got.count(b"\n") < int(sys.argv[4]):
    got += s.recv(4096)
s.close()
n = got.count(b"\n")
print(f"read {n} lines, closed")
