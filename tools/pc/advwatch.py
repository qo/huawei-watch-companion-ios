"""Characterize the watch's advertising after a disconnect: prints, per time bucket, whether it was seen.

  python advwatch.py [seconds=180] [bucket=10]
Read-only (passive observation). Uses the MAC stored by pairing to recognize the watch.
"""
import asyncio
import json
import os
import sys
import time

from bleak import BleakScanner


async def main() -> None:
    total = int(sys.argv[1]) if len(sys.argv) > 1 else 180
    bucket = int(sys.argv[2]) if len(sys.argv) > 2 else 10
    mac = json.load(open(os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "gt7-harness", "GT7.json")))["negotiationMAC"].upper()
    t0 = time.time()
    hits: dict[int, list[int]] = {}
    names: set = set()

    def cb(d, a):
        if d.address.upper() == mac:
            hits.setdefault(int((time.time() - t0) // bucket), []).append(a.rssi)
            names.add(a.local_name)

    async with BleakScanner(cb, scanning_mode="active"):
        for b in range(total // bucket):
            await asyncio.sleep(bucket)
            h = hits.get(b, [])
            print(f"{(b + 1) * bucket:4d}s  {'SEEN ' + str(len(h)) + 'x, rssi ' + str(max(h)) if h else '-'}", flush=True)
    print("names:", names)


asyncio.run(main())
