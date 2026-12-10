"""Reconnect with the saved pairing key and fetch stored health data as raw (decrypted) packet bodies.

  python fetch.py [--hours 24]
Writes captures/fetch-<time>.json: {"request": ..., "responses": [{"svc","cmd","body"}]} per stream, for building
WatchCore test fixtures (run fixture.py to strip identifiers before anything goes into the repository).
Read-only towards the watch: only "get" commands are sent (plus the usual time sync).
"""
from __future__ import annotations

import asyncio
import json
import sys
import time

from hwlink import CAPTURE_DIR, Session, Timeout, open_session
from hwpair import pair
from hwproto import TLV
from pair import install_unsolicited_handler


async def count_and_fetch(s: Session, name: str, count_cmd: int, data_cmd: int, start: int, end: int, out: dict) -> None:
    req = TLV().add(0x81).add(0x03, start.to_bytes(4, "big")).add(0x04, end.to_bytes(4, "big"))
    entry = {"count_request": req.serialize().hex(), "responses": []}
    out[name] = entry
    try:
        p = await s.request(0x07, count_cmd, req, label=f"{name} count")
    except Timeout as e:
        entry["error"] = str(e)
        return
    entry["count_response"] = p.body.hex()
    cont = p.tlv.sub(0x81)
    count = cont.int(0x02) if cont else 0
    s.log(f"{name}: {count} packet(s) between {time.strftime('%H:%M', time.localtime(start))} and now")
    s.quiet = True
    for i in range(count or 0):
        dreq = TLV().add(0x81, TLV().add(0x02, i.to_bytes(2, "big")).serialize())
        try:
            d = await s.request(0x07, data_cmd, dreq, label=f"{name} {i}")
            entry["responses"].append(d.body.hex())
        except Timeout as e:
            entry["responses"].append({"error": str(e)})
    s.quiet = False


async def main() -> None:
    hours = float(sys.argv[sys.argv.index("--hours") + 1]) if "--hours" in sys.argv else 24
    s = await open_session(capture="fetch")
    install_unsolicited_handler(s)
    out: dict = {"time": int(time.time())}
    try:
        await pair(s, "GT7", allow_new=False)
        end = int(time.time())
        start = end - int(hours * 3600)
        t = await s.request(0x07, 0x03, TLV().add(0x01), label="FitnessTotals")
        out["totals"] = t.body.hex()
        await count_and_fetch(s, "motion", 0x0A, 0x0B, start, end, out)
        await count_and_fetch(s, "sleep", 0x0C, 0x0D, start, end, out)
    finally:
        path = CAPTURE_DIR / f"fetch-{time.strftime('%Y%m%d-%H%M%S')}.json"
        path.write_text(json.dumps(out, indent=1))
        s.log(f"raw bodies -> {path}")
        await s.client.disconnect()


asyncio.run(main())
