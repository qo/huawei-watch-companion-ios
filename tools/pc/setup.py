"""First-time setup after HiChain (account-free). Mirrors PairingSetup.swift / HuaweiSession.completeSetup().

The account ID is always EMPTY here: this harness only sets up watches that were never set up with Huawei Health.
(On a watch set up with Huawei Health an empty/wrong account makes the watch offer a factory reset.)
"""
from __future__ import annotations

import time

from hwlink import Session, Timeout
from hwproto import RESULT_SUCCESS, TLV

MULTI_DEVICE = 109
DIFF_ACCOUNT_PAIRING = 0xAC


def has_cap(caps: dict, bit: int) -> bool:
    return bit in caps.get("expand_capability_bits", [])


def has_cmd(caps: dict, svc: int, cmd: int) -> bool:
    return f"{cmd:02X}" in caps.get("commands", {}).get(f"{svc:02X}", [])


async def step(s: Session, name: str, svc: int, cmd: int, tlv: TLV, out: dict, timeout: float = 6) -> None:
    try:
        p = await s.request(svc, cmd, tlv, label=name, timeout=timeout)
        code = p.tlv.int(0x7F) if p.tlv else None
        out[name] = "ok" if code in (None, RESULT_SUCCESS) else f"rejected 0x{code:X}"
    except Timeout:
        out[name] = "no answer"


async def first_time_setup(s: Session, caps: dict) -> dict:
    out: dict = {}
    if has_cmd(caps, 0x1A, 0x05) and has_cmd(caps, 0x1A, 0x06):
        t = TLV().add(0x01, b"\x00")
        if has_cap(caps, DIFF_ACCOUNT_PAIRING):
            t.add(0x03, 0x01)
        await step(s, "account (empty)", 0x1A, 0x05, t, out)
    else:
        out["account"] = "skipped (not supported)"

    if has_cmd(caps, 0x01, 0x31):
        try:
            p = await s.request(0x01, 0x31, TLV().add(0x01).add(0x02).add(0x03).add(0x04).add(0x05).add(0x06),
                                label="setting related (read)")
            v = (p.tlv.get(0x02) or b"\x00")[0]
            out["file sync support"] = {"truSleepNewSync": bool(v & 2), "rriNewSync": bool(v & 4), "gpsNewSync": bool(v & 8)}
            caps["setting_related"] = {f"{t:02X}": val.hex() for t, val in p.tlv.items}
        except Timeout:
            out["setting related"] = "no answer"

    if has_cmd(caps, 0x01, 0x30):
        ts = str(int(time.time() * 1000)).encode()
        lst = TLV()
        for name in ("software_update_service_statement", "device_information_management", "user_license_agreement"):
            lst.add(0x82, TLV().add(0x03, name).add(0x04, 1).add(0x05, "20230508-20230508-0-0").add(0x06, ts).serialize())
        await step(s, "agreements", 0x01, 0x30, TLV().add(0x81, lst.serialize()), out)

    if has_cmd(caps, 0x01, 0x37) and has_cap(caps, MULTI_DEVICE):
        name = caps.get("product", {}).get("model") or "HUAWEI WATCH GT 7"
        await step(s, "setup status (main device)", 0x01, 0x3E, TLV().add(0x01, 1).add(0x02, name).add(0x03, 0), out, timeout=3)
    for k, v in out.items():
        s.log(f"setup: {k}: {v}")
    return out
