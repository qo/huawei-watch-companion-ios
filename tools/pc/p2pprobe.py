"""Probe the P2P data-dictionary service (0x34): ping, then one class request per argument, waiting long for data.

    python p2pprobe.py 500044 400012 --wait 60

Logs every 0x34 packet (tags and lengths only). Read-only: dictionary queries don't change watch state.
"""
from __future__ import annotations

import asyncio
import sys
import time

from hwlink import open_session
from hwpair import pair
from hwproto import TLV
from pair import install_unsolicited_handler

SRC_PING, SVC = "com.huawei.health", "hw.watch.health.filesync"
MODULE, LOCAL_FP, SVC_FP = "hw.unitedevice.datadictionarysync", "UniteDeviceManagement", "SystemApp"


def p2p(kind: int, seq: int, src: str, dst: str, data: bytes | None = None, fps: bool = False, code: int | None = None) -> TLV:
    t = TLV().add(0x01, bytes([kind])).add(0x02, seq.to_bytes(2, "big")).add(0x03, src).add(0x04, dst)
    if fps:
        t.add(0x05, LOCAL_FP).add(0x06, SVC_FP)
    if data is not None:
        t.add(0x07, data)
    if code is not None:
        t.add(0x08, code.to_bytes(4, "big"))
    return t


def dict_request(dict_class: int, start_ms: int) -> bytes:
    cls = dict_class.to_bytes((dict_class.bit_length() + 7) // 8, "big")
    inner = (TLV().add(0x01, b"\x01").add(0x02, cls).add(0x05, start_ms.to_bytes(8, "big"))
             .add(0x06, int(time.time() * 1000).to_bytes(8, "big")).add(0x0D, b"\x01"))
    return b"\x01" + inner.serialize()


async def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    wait = float(sys.argv[sys.argv.index("--wait") + 1]) if "--wait" in sys.argv else 60
    classes = [int(a) for a in args if a.isdigit() and int(a) > 1000] or [500044]
    s = await open_session(capture="p2pprobe")
    install_unsolicited_handler(s)
    base = s.on_unsolicited
    got: asyncio.Queue = asyncio.Queue()

    def on(p) -> bool:
        if base and base(p):
            return True
        if p.service == 0x34:
            got.put_nowait(p)
            return True
        return False

    s.on_unsolicited = on
    try:
        await pair(s, "GT7", allow_new=False)
        seq = 1
        await s.send(0x34, 0x01, p2p(1, seq, SRC_PING, SVC))
        for dict_class in classes:
            seq += 1
            t0 = time.time()
            await s.send(0x34, 0x01, p2p(2, seq, MODULE, SVC, dict_request(dict_class, 0), fps=True))
            s.log(f"class {dict_class}: request seq {seq} sent, waiting up to {wait:.0f} s")
            while time.time() - t0 < wait:
                try:
                    p = await asyncio.wait_for(got.get(), timeout=wait - (time.time() - t0))
                except asyncio.TimeoutError:
                    break
                t = p.tlv
                kind, pseq = t.int(0x01), t.int(0x02)
                data = t.get(0x07) or b""
                s.log(f"  +{time.time() - t0:5.1f}s kind {kind} seq {pseq} code {t.int(0x08)} data {len(data)} B")
                if kind == 2:  # watch data: ack it like Gadgetbridge (code 0xCF), then look at it
                    await s.send(0x34, 0x01, p2p(3, pseq, t.get(0x04).decode(), t.get(0x03).decode(), code=0xCF))
                    if data[:1] == b"\x01":
                        inner = TLV.parse(data[1:])
                        s.log(f"    tags {[f'{tag:02X}:{len(v)}' for tag, v in inner.items]}")
                    break
            else:
                s.log(f"  no data in {wait:.0f} s")
    finally:
        await s.client.disconnect()


asyncio.run(main())
