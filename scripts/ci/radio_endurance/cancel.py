"""Publish the actual test console and examine user cancellation on the first picture."""
from pathlib import Path
import asyncio,sys
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
async def main():
    station=MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        node=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),station.origin,sys.argv[1])
        try:
            async with asyncio.timeout(460):
                assert await node.wait()==0
        finally:
            if node.returncode is None:node.kill();await node.wait()
    finally:
        await station.asyncTearDown()
asyncio.run(main())
