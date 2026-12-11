#!/usr/bin/env python3
"""TCP forwarder that can be frozen: tcpfreeze.py LISTEN_PORT TARGET_HOST TARGET_PORT
SIGUSR1 freezes it (open connections stop moving data, new ones hang),
SIGUSR2 thaws it.  Used to cut one kubedock off from the API server."""
import asyncio, signal, sys

frozen = asyncio.Event()  # set = frozen

async def pipe(r, w):
    try:
        while True:
            data = await r.read(65536)
            if not data:
                break
            while frozen.is_set():
                await asyncio.sleep(0.1)
            w.write(data)
            await w.drain()
    except Exception:
        pass
    finally:
        w.close()

async def handle(cr, cw):
    while frozen.is_set():
        await asyncio.sleep(0.1)
    try:
        ur, uw = await asyncio.open_connection(sys.argv[2], int(sys.argv[3]))
    except Exception:
        cw.close(); return
    await asyncio.gather(pipe(cr, uw), pipe(ur, cw))

async def main():
    loop = asyncio.get_running_loop()
    loop.add_signal_handler(signal.SIGUSR1, frozen.set)
    loop.add_signal_handler(signal.SIGUSR2, frozen.clear)
    srv = await asyncio.start_server(handle, "127.0.0.1", int(sys.argv[1]))
    async with srv:
        await srv.serve_forever()

asyncio.run(main())
