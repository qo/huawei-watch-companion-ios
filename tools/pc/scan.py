"""BLE scan for Huawei watches from a Windows/macOS/Linux PC (bleak). Read-only: never connects or pairs.

Usage: python pctools/scan.py [seconds]
Prints name, address (redacted unless --show-id), RSSI, service UUIDs and manufacturer data length.
"""
import asyncio
import sys

from bleak import BleakScanner

HUAWEI_SERVICE = "0000fe86-0000-1000-8000-00805f9b34fb"


def redact(addr: str, show: bool) -> str:
    return addr if show else addr[:8] + ":xx:xx:xx"


async def main() -> None:
    show = "--show-id" in sys.argv
    secs = next((float(a) for a in sys.argv[1:] if a.replace(".", "").isdigit()), 12.0)
    found = await BleakScanner.discover(timeout=secs, return_adv=True)
    rows = []
    for addr, (dev, adv) in found.items():
        name = adv.local_name or dev.name or ""
        uuids = [u.lower() for u in (adv.service_uuids or [])]
        huawei = HUAWEI_SERVICE in uuids or "huawei" in name.lower() or "honor" in name.lower()
        rows.append((huawei, adv.rssi, name, addr, uuids, adv.manufacturer_data, adv.service_data))
    rows.sort(key=lambda r: (not r[0], -r[1]))
    for huawei, rssi, name, addr, uuids, mfr, sdata in rows:
        if not huawei and "--all" not in sys.argv:
            continue
        print(f"{'*' if huawei else ' '} {rssi:4d} dBm  {name or '(no name)':32s} {redact(addr, show)}")
        for u in uuids:
            print(f"      service {u}")
        for cid, data in mfr.items():
            print(f"      manufacturer 0x{cid:04x}: {len(data)} bytes")
        for u, data in sdata.items():
            print(f"      service data {u}: {data.hex() if show else str(len(data)) + ' bytes'}")
    print(f"{sum(1 for r in rows if r[0])} Huawei-like device(s), {len(rows)} total")


asyncio.run(main())
