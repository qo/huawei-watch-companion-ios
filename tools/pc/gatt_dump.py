"""Connect to a Huawei watch and list its GATT services/characteristics. Never pairs, never writes.

Usage: python pctools/gatt_dump.py [name-substring]   (default "HUAWEI WATCH")
Reads only characteristics of the standard Device Information service (0x180A); everything else is listed, not read.
"""
import asyncio
import sys

from bleak import BleakClient, BleakScanner

DIS = "0000180a-0000-1000-8000-00805f9b34fb"
REDACT_DIS = {"00002a25-0000-1000-8000-00805f9b34fb"}  # serial number


async def main() -> None:
    needle = (sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else "HUAWEI WATCH").lower()
    show = "--show-id" in sys.argv
    dev = await BleakScanner.find_device_by_filter(lambda d, a: needle in (a.local_name or d.name or "").lower(), timeout=20)
    if dev is None:
        print("watch not found")
        return
    print(f"connecting to {dev.name}")
    async with BleakClient(dev, timeout=30) as client:
        print(f"connected, mtu={client.mtu_size}")
        for svc in client.services:
            print(f"service {svc.uuid}  {svc.description}")
            for ch in svc.characteristics:
                print(f"   char {ch.uuid}  [{','.join(ch.properties)}]  {ch.description}")
                for d in ch.descriptors:
                    print(f"      desc {d.uuid}")
                if svc.uuid == DIS and "read" in ch.properties:
                    try:
                        val = await client.read_gatt_char(ch)
                        txt = val.decode("utf-8", "replace")
                        if ch.uuid in REDACT_DIS and not show:
                            txt = f"<redacted {len(val)} bytes>"
                        print(f"      value: {txt!r}")
                    except Exception as e:  # noqa: BLE001
                        print(f"      read failed: {e}")


asyncio.run(main())
