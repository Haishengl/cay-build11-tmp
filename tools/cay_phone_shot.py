import asyncio
import inspect
import sys

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.screenshot import ScreenshotService


class Shot(ScreenshotService):
    def __init__(self, lockdown):
        super().__init__(lockdown)
        self._is_developer_service = False


async def main():
    udid = sys.argv[1]
    out = sys.argv[2]
    lockdown = create_using_usbmux(udid)
    if inspect.isawaitable(lockdown):
        lockdown = await lockdown
    async with Shot(lockdown) as service:
        data = await service.take_screenshot()
    with open(out, "wb") as f:
        f.write(data)
    print("saved", out, len(data))


asyncio.run(main())
