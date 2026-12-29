import asyncio,socket,time
async def finish_rtmp(listener: socket.socket, target: int) -> float:
    """Let a local reader finish acknowledging a bounded RTMP stream after FFmpeg exits."""
    loop = asyncio.get_running_loop()
    incoming, _ = await loop.sock_accept(listener)
    listener.close()
    with incoming, socket.socket() as receiver:
        receiver.setblocking(False)
        receiver.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        await loop.sock_connect(receiver, ("127.0.0.1", target))

        async def publish() -> None:
            while True:
                try:
                    chunk = await loop.sock_recv(incoming, 65536)
                except ConnectionResetError:
                    # A local FFmpeg can exit with unread receiver replies.
                    # Its exit status and final timestamp are checked separately.
                    break
                if not chunk:
                    break
                await loop.sock_sendall(receiver, chunk)
            # Send FIN only in the programme direction. A receiver still
            # reading its queue can send RTMP acknowledgements until EOF.
            receiver.shutdown(socket.SHUT_WR)

        async def replies() -> None:
            forwarding = True
            while chunk := await loop.sock_recv(receiver, 65536):
                if forwarding:
                    try:
                        await loop.sock_sendall(incoming, chunk)
                    except (BrokenPipeError, ConnectionResetError):
                        # The publisher has closed. Keep draining replies.
                        forwarding = False

        packets = asyncio.create_task(publish())
        feedback = asyncio.create_task(replies())
        try:
            await asyncio.wait((packets, feedback), return_when=asyncio.FIRST_COMPLETED)
            if not packets.done():
                await feedback
                raise RuntimeError("RTMP receiver closed before the publisher")
            await packets
            started = time.monotonic()
            await feedback
            return time.monotonic() - started
        finally:
            packets.cancel()
            feedback.cancel()
            await asyncio.gather(packets, feedback, return_exceptions=True)
