"""Pair (HiChain) + capability discovery + optional first-time setup, from a PC.

  python pair.py               reconnect with the saved key, discover capabilities
  python pair.py --new         first pairing (asks the watch for its PIN; accept on the watch)
  python pair.py --setup       also send the first-time setup messages (account-free), like the iOS app
Writes the capability map to captures/capabilities-<time>.json (watch identifiers redacted).
Never sends DeviceConfig 0x0D (factory reset).
"""
from __future__ import annotations

import asyncio
import json
import sys
import time

from hwlink import CAPTURE_DIR, Session, Timeout, open_session
from hwpair import PHONE_MODEL, pair
from hwproto import RESULT_SUCCESS, TLV

KNOWN_SERVICES = [0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x12,
                  0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1D, 0x20, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27,
                  0x2A, 0x2B, 0x2D, 0x2E, 0x30, 0x32, 0x33, 0x34, 0x35]
# Services Gadgetbridge never asks commands for, but which exist (file transfer, data sync, ...): probe them too
EXTRA_SERVICES = [0x1C, 0x1E, 0x1F, 0x21, 0x28, 0x29, 0x2C, 0x2F, 0x31, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C]


def phone_info_answer(tags: list[int]) -> TLV:
    t = TLV()
    for tag in tags:
        if tag in (0x00, 0x0F):
            continue
        if tag in (0x02, 0x04, 0x15):
            t.add(tag)
        elif tag == 0x08:
            t.add(tag, "14")
        elif tag == 0x11:
            t.add(tag, (1600103320).to_bytes(4, "big"))
        else:
            t.add(tag, 0)
    return t


def install_unsolicited_handler(s: Session) -> None:
    def handle(p) -> bool:
        t = p.tlv
        if p.service == 0x01 and p.command == 0x10 and t is not None:
            if len(t.items) == 1 and t.int(0x7F) == RESULT_SUCCESS:
                return True
            asyncio.get_running_loop().create_task(s.send(0x01, 0x10, phone_info_answer([tag for tag, _ in t.items])))
            s.log("   answered PhoneInfo as Android 14 / Health 16.1.3.320")
            return True
        return False
    s.on_unsolicited = handle


async def supported_commands(s: Session, services: list[int]) -> dict[int, list[int]]:
    result: dict[int, list[int]] = {}
    probe = list(range(0x01, 0x40))
    batch: list[int] = []

    async def flush(batch: list[int]) -> None:
        inner = TLV()
        for svc in batch:
            inner.add(0x02, svc).add(0x03, bytes(probe))
        p = await s.request(0x01, 0x03, TLV().add(0x81, inner.serialize()), label=f"SupportedCommands {len(batch)} svc")
        cont = p.tlv.sub(0x81)
        cur = None
        for tag, v in cont.items:
            if tag == 0x02:
                cur = v[0]
            elif tag == 0x04 and cur is not None:
                result[cur] = [probe[i] for i, f in enumerate(v) if f == 1 and i < len(probe)]

    for svc in services:
        batch.append(svc)
        if len(batch) == 8:
            await flush(batch)
            batch = []
    if batch:
        await flush(batch)
    return result


async def main() -> None:
    new = "--new" in sys.argv
    s = await open_session(capture="pair")
    install_unsolicited_handler(s)
    caps: dict = {"time": time.strftime("%Y-%m-%dT%H:%M:%S%z")}
    try:
        caps["negotiation"] = await pair(s, "GT7", allow_new=new)
        li = s.link
        caps["link"] = {"protocol": li.protocol_version, "slice": li.slice_size, "mtu": li.mtu, "auth_version": li.auth_version,
                        "support_type": li.support_type, "encrypt_method": li.encrypt_method, "bond_state": li.bond_state}

        pi = await s.request(0x01, 0x07, TLV().add(0x01).add(0x02).add(0x03).add(0x07).add(0x09).add(0x0A).add(0x11)
                             .add(0x12).add(0x16).add(0x1A).add(0x1D).add(0x1E).add(0x1F).add(0x20).add(0x21).add(0x22)
                             .add(0x23), label="ProductInfo")
        t = pi.tlv
        txt = lambda tag: (t.get(tag) or b"").decode("utf-8", "replace").strip("\0 ")  # noqa: E731
        caps["product"] = {"model": txt(0x0A), "name": txt(0x11).split("-")[0] + "-***", "firmware": txt(0x07),
                           "hardware": txt(0x03), "tags": [f"{tag:02X}:{len(v)}" for tag, v in t.items]}
        s.log(f"model {txt(0x0A)!r}, firmware {txt(0x07)!r}, hardware {txt(0x03)!r}")

        now = int(time.time())
        off = time.localtime().tm_gmtoff
        hours = (-off // 3600 + 128) if off < 0 else off // 3600
        tr = await s.request(0x01, 0x05, TLV().add(0x01, now.to_bytes(4, "big")).add(0x02, bytes([hours & 0xFF, (abs(off) // 60) % 60])),
                             label="SetTime")
        caps["set_time_result"] = tr.tlv.int(0x7F)
        bat = await s.request(0x01, 0x08, TLV().add(0x01), label="Battery")
        caps["battery"] = bat.tlv.int(0x01)

        sv = await s.request(0x01, 0x02, TLV().add(0x01, bytes(KNOWN_SERVICES)), label="SupportedServices")
        flags = sv.tlv.get(0x02) or b""
        services = [0x01] + [svc for svc, f in zip(KNOWN_SERVICES, flags) if f == 1]
        caps["services"] = [f"{x:02X}" for x in services]
        s.log(f"supported services: {' '.join(caps['services'])}")

        cmds = await supported_commands(s, services + EXTRA_SERVICES)
        caps["commands"] = {f"{svc:02X}": [f"{c:02X}" for c in cl] for svc, cl in sorted(cmds.items()) if cl}
        for svc, cl in caps["commands"].items():
            s.log(f"  service {svc}: {' '.join(cl)}")

        try:
            ec = await s.request(0x01, 0x37, TLV().add(0x01), label="ExpandCapability")
            bits = ec.tlv.get(0x01) or b""
            caps["expand_capabilities_hex"] = bits.hex()
            caps["expand_capability_bits"] = [i for i in range(len(bits) * 8) if bits[i // 8] & (1 << (i % 8))]
            s.log(f"expand capabilities: {len(caps['expand_capability_bits'])} bits set of {len(bits) * 8}")
        except Timeout as e:
            caps["expand_capabilities_error"] = str(e)

        if "--setup" in sys.argv:
            from setup import first_time_setup
            caps["setup"] = await first_time_setup(s, caps)
    finally:
        out = CAPTURE_DIR / f"capabilities-{time.strftime('%Y%m%d-%H%M%S')}.json"
        out.write_text(json.dumps(caps, indent=1))
        s.log(f"capability map -> {out}")
        await asyncio.sleep(1.0)
        await s.client.disconnect()


if __name__ == "__main__":
    print(f"phone model sent in negotiation: {PHONE_MODEL}")
    asyncio.run(main())
