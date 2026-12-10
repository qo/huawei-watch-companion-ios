"""HiChain pairing for the PC harness. Line-for-line mirror of HuaweiSession.pair()/hiChain() in the iOS app.

Identity and keys are stored OUTSIDE the repository in %LOCALAPPDATA%/gt7-harness/<watch>.json (or ~/.gt7-harness)
so they can never be committed. They can be exported to the iOS app (same deviceId + authToken = same client to the
watch) with `pair.py --export`.
"""
from __future__ import annotations

import json
import os
import time
from pathlib import Path

from hwlink import Session
from hwproto import (RESULT_SUCCESS, TLV, cbc_decrypt, gcm_open, gcm_seal, hkdf, hmac256, random_bytes, sha256)

GROUP_ID = "7B0BC0CBCE474F6C238D9661C63400B797B166EA7849B3A370FC73A9A236E989"
PHONE_MODEL = "SM-S918B"  # same as the iOS app's PhoneInfo.phoneModel
FORBIDDEN = {(0x01, 0x0D)}  # DeviceConfig.FactoryResetRequest: never sent by this project

DIGEST_SECRET = {
    1: bytes.fromhex("70FB6C24035FDB552F38898AEEDE3F69"),
    4: bytes.fromhex("70FB6C24035FDB552F38898AEEDE3F69"),
    2: bytes.fromhex("93ACDEF76ACB09857DBFE5261AABCD78"),
}
DIGEST_SECRET_V3 = bytes.fromhex("9C2763A9CCE134766DE3FF6118200553")


def state_dir() -> Path:
    base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")
    d = Path(base) / "gt7-harness"
    d.mkdir(exist_ok=True)
    return d


class Identity:
    def __init__(self, watch: str) -> None:
        self.path = state_dir() / f"{watch.replace(' ', '_')}.json"
        self.data = json.loads(self.path.read_text()) if self.path.exists() else {}
        if "deviceId" not in self.data:
            self.data["deviceId"] = random_bytes(16).hex().upper()
            self.save()

    @property
    def device_id(self) -> bytes:
        return self.data["deviceId"].encode()

    @property
    def auth_token(self) -> bytes | None:
        v = self.data.get("authToken")
        return bytes.fromhex(v) if v else None

    def set_auth_token(self, token: bytes) -> None:
        self.data["authToken"] = token.hex().upper()
        self.save()

    def save(self) -> None:
        self.path.write_text(json.dumps(self.data, indent=1))


def ordered_json(obj) -> str:
    """org.json-like compact JSON in insertion order, '/' escaped like Android."""
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False).replace("/", "\\/")


def decode_hichain_json(raw: bytes) -> dict:
    """Tolerant decode like HiChainJSON.swift: skip NUL/space, first top-level object, raw control chars allowed."""
    text = raw.decode("utf-8", "replace").lstrip("﻿\x00 \t\r\n")
    obj, _ = json.JSONDecoder(strict=False).raw_decode(text)
    return obj


def hichain_tlv(op: int, request_id: int, self_auth_id: bytes, message: int, payload: list[tuple[str, object]],
                device_level: bool) -> TLV:
    version = {"minVersion": "1.0.0", "currentVersion": "2.0.16"}
    value: dict = {"authForm": 0, "payload": dict([("version", version)] + payload), "groupAndModuleVersion": "2.0.1",
                   "message": message | 0x10 if op == 2 else message}
    if op == 1:
        did = self_auth_id.decode()
        value.update({"requestId": str(request_id), "groupId": GROUP_ID, "groupName": "health_group_name", "groupOp": 2,
                      "groupType": 256, "peerDeviceId": did, "connDeviceId": did, "appId": "com.huawei.health",
                      "ownerName": ""})
    if device_level:
        value["isDeviceLevel"] = False
    return TLV().add(0x01, ordered_json(value).encode()).add(0x02, op).add(0x03, request_id.to_bytes(8, "big"))


async def hichain_step(s: Session, tlv: TLV, label: str, timeout: float = 10) -> tuple[int, dict]:
    p = await s.request(0x01, 0x28, tlv, encrypted=False, sliced=True, timeout=timeout, label=label)
    t = p.tlv
    code = t.int(0x7F)
    if code is not None and code != RESULT_SUCCESS:
        raise RuntimeError(f"{label}: HiChain result 0x{code:X}")
    typ = (t.get(0x04) or b"\xff")[0]
    if typ != 0:
        return 99, {}
    obj = decode_hichain_json(t.get(0x01))
    if "groupErrorMsg" in obj:
        raise RuntimeError(f"{label}: watch no longer knows this pairing ({obj['groupErrorMsg']})")
    payload = obj.get("payload") or {}
    err = obj.get("errorCode") or payload.get("errorCode")
    if err:
        raise RuntimeError(f"{label}: HiChain errorCode {err}")
    for step, key in ((1, "isoSalt"), (2, "returnCodeMac"), (3, "encAuthToken")):
        if key in payload:
            return step, payload
    return 0, payload


async def hichain(s: Session, op: int, key: bytes, device_id: bytes) -> bytes:
    rid = int(time.time() * 1000)
    seed, rand_self = random_bytes(32), random_bytes(16)
    name = "HiChain auth" if op == 1 else "HiChain bind"

    pl = [("isoSalt", rand_self.hex().upper()), ("peerAuthId", device_id.hex().upper()), ("operationCode", op),
          ("seed", seed.hex().upper()), ("peerUserType", 0)]
    if op == 2:
        pl += [("pkgName", "com.huawei.devicegroupmanage"), ("serviceType", GROUP_ID), ("keyLength", 0x20)]
    step, p1 = await hichain_step(s, hichain_tlv(op, rid, device_id, 1, pl, op == 2), f"{name} 1", 60 if op == 1 else 10)
    if step != 1:
        raise RuntimeError(f"{name} 1: unexpected reply {p1}")
    rand_peer, auth_id_peer, peer_token = (bytes.fromhex(p1[k]) for k in ("isoSalt", "peerAuthId", "token"))
    psk = hmac256(key, seed)
    if hmac256(psk, rand_peer + rand_self + device_id + auth_id_peer) != peer_token:
        raise RuntimeError(f"{name}: watch token mismatch ({'PIN decrypted wrong?' if op == 1 else 'saved key invalid'})")
    s.log(f"{name}: watch token valid")

    self_token = hmac256(psk, rand_self + rand_peer + auth_id_peer + device_id)
    step, p2 = await hichain_step(s, hichain_tlv(op, rid, device_id, 2, [("peerAuthId", device_id.hex().upper()),
                                                                          ("token", self_token.hex().upper())], op == 2), f"{name} 2")
    if step != 2 or bytes.fromhex(p2["returnCodeMac"]) != hmac256(psk, b"\0\0\0\0"):
        raise RuntimeError(f"{name} 2: returnCodeMac mismatch")
    salt = rand_self + rand_peer
    iso_key = hkdf(psk, salt, "hichain_iso_session_key", 32)

    auth_token = None
    if op == 1:
        nonce, challenge = random_bytes(12), random_bytes(16)
        enc = gcm_seal(challenge, iso_key, nonce, b"hichain_iso_exchange")
        step, p3 = await hichain_step(s, hichain_tlv(op, rid, device_id, 3, [("nonce", nonce.hex().upper()),
                                                                              ("encData", enc.hex().upper())], False), f"{name} 3")
        if step != 3:
            raise RuntimeError(f"{name} 3: unexpected {p3}")
        auth_token = gcm_open(bytes.fromhex(p3["encAuthToken"]), iso_key, bytes.fromhex(p3["nonce"]), challenge)

    nonce = random_bytes(12)
    enc_result = gcm_seal(b"\0\0\0\0", iso_key, nonce, b"hichain_iso_result")
    step, _ = await hichain_step(s, hichain_tlv(op, rid, device_id, 4 if op == 1 else 3,
                                                [("nonce", nonce.hex().upper()), ("encResult", enc_result.hex().upper()),
                                                 ("operationCode", op)], False), f"{name} 4")
    if step != 99:
        raise RuntimeError(f"{name} 4: not finished")
    return auth_token if auth_token else hkdf(iso_key, salt, "hichain_return_key", 32)


async def pair(s: Session, watch: str, allow_new: bool) -> dict:
    """Returns negotiation facts. Raises if a new pairing would be needed and allow_new is False."""
    ident = Identity(watch)
    link = await s.link_params()
    s.log(f"link: auth v{link.auth_version}, support type {link.support_type}, bond state {link.bond_state}, "
          f"{'GCM' if link.uses_gcm else 'CBC'}")
    nego = TLV().add(0x01, 0x04 if link.support_type == 4 else 0x02).add(0x02, 0x01).add(0x05, ident.device_id) \
        .add(0x03, 0x01).add(0x04, 0x00)
    if link.support_type == 4:
        nego.add(0x06).add(0x07, PHONE_MODEL)
    if link.encrypt_method == 1:
        nego.add(0x0D, 0x01)
    p = await s.request(0x01, 0x33, nego, encrypted=False, label="SecurityNegotiation")
    t = p.tlv
    facts = {"auth_type_raw": t.describe(redact={0x05, 0x09})}
    auth_type = -1
    pw = -1
    if t.get(0x01):
        if t.get(0x01)[0] == 0x01:
            auth_type = 0x186A0
        if t.get(0x01)[0] == 0x04:
            pw = 4
    if t.get(0x02):
        auth_type = int.from_bytes(t.get(0x02)[:1], "big", signed=True)
        if pw != -1:
            auth_type ^= pw
    if t.get(0x7F):
        auth_type = int.from_bytes(t.get(0x7F)[:1], "big", signed=True)
    facts["auth_type"] = auth_type
    is_hichain = auth_type == 0x186A0 or (auth_type ^ 1) == 4 or (auth_type ^ 2) == 4
    s.log(f"security negotiation: auth type 0x{auth_type:X} -> {'HiChain' if is_hichain else 'NOT HiChain'}")
    if t.get(0x05) and len(t.get(0x05)) == 64:
        ident.data["watchUDID"] = t.get(0x05).decode()
    if t.get(0x09):
        ident.data["negotiationMAC"] = t.get(0x09).rstrip(b"\0").decode(errors="replace")
    ident.save()
    if not is_hichain:
        raise RuntimeError("watch did not ask for HiChain; this harness only implements HiChain")

    token = ident.auth_token
    if token is None:
        if not allow_new:
            raise RuntimeError("no saved pairing key for this watch; run pair.py --new to pair")
        pin_reply = await s.request(0x01, 0x2C, TLV().add(0x01), encrypted=False, label="PinCode", timeout=30)
        pt = pin_reply.tlv
        key = DIGEST_SECRET.get(link.auth_version, DIGEST_SECRET_V3)
        msg, iv = pt.get(0x01), pt.get(0x02)
        pin = gcm_open(msg, key, iv) if link.encrypt_method == 1 else cbc_decrypt(msg, key, iv)
        s.log(f"PIN decrypted ({len(pin)} bytes). >>> If the watch asks to confirm pairing, ACCEPT it now (60 s) <<<")
        token = await hichain(s, 1, sha256(pin.hex().upper().encode()), ident.device_id)
        s.log("permanent pairing key received")
    s.session_key = await hichain(s, 2, token, ident.device_id)
    if ident.auth_token is None:
        ident.set_auth_token(token)
        s.log(f"pairing key saved to {ident.path}")
    s.log("HiChain finished: connection encrypted")
    return facts
