# Attach to a container through the docker API with a raw socket and print
# every multiplexed frame with its arrival time.  python3 rawattach.py HOST PORT ID SECONDS [halfclose]
# halfclose: shut down the write side after the upgrade, as the docker CLI
# does when it has no stdin to send.
import socket, struct, sys, time

host, port, cid, secs = sys.argv[1], int(sys.argv[2]), sys.argv[3], float(sys.argv[4])
s = socket.create_connection((host, port))
s.sendall((f"POST /containers/{cid}/attach?stream=1&stdout=1&stderr=1 HTTP/1.1\r\n"
           f"Host: {host}\r\nConnection: Upgrade\r\nUpgrade: tcp\r\nContent-Length: 0\r\n\r\n").encode())
s.settimeout(0.2)
t0 = time.time(); buf = b""; head_done = False; frames = 0
while time.time() - t0 < secs:
    try:
        d = s.recv(65536)
    except socket.timeout:
        continue
    if not d:
        print(f"{time.time()-t0:6.2f}s connection closed"); break
    buf += d
    if not head_done:
        if b"\r\n\r\n" not in buf:
            continue
        head, buf = buf.split(b"\r\n\r\n", 1)
        status = head.split(b"\r\n")[0].decode()
        print(f"{time.time()-t0:6.2f}s {status}")
        head_done = True
        if len(sys.argv) > 5 and sys.argv[5] == "halfclose":
            s.shutdown(socket.SHUT_WR)
            print(f"{time.time()-t0:6.2f}s write side shut down")
    while len(buf) >= 8:
        typ, n = buf[0], struct.unpack(">I", buf[4:8])[0]
        if len(buf) < 8 + n:
            break
        payload, buf = buf[8:8+n], buf[8+n:]
        frames += 1
        print(f"{time.time()-t0:6.2f}s frame stream={typ} {payload!r}")
print(f"frames in {secs:.0f} s: {frames}, unparsed bytes: {len(buf)}")
