"""Loopback TLS pass-through for a scoped packet-loss trial."""
import asyncio
import pathlib
import sys

directory = pathlib.Path(sys.argv[1])
upstream = int(sys.argv[2])

async def link(reader, writer):
    remote = None
    try:
        other, remote = await asyncio.open_connection("127.0.0.1", upstream)
        async def copy(src, dest):
            while data := await src.read(65536):
                if not (directory / "offline").exists():
                    dest.write(data)
                    await dest.drain()
        tasks = [asyncio.create_task(copy(reader, remote)), asyncio.create_task(copy(other, writer))]
        try:
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
    except OSError:
        pass
    finally:
        writer.close()
        if remote:
            remote.close()

async def main():
    server = await asyncio.start_server(link, "127.0.0.1", 0)
    port = directory / "port.tmp"
    port.write_text(str(server.sockets[0].getsockname()[1]))
    port.rename(directory / "port")
    async with server:
        await server.serve_forever()

asyncio.run(main())
