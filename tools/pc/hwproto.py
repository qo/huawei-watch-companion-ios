"""Huawei wearable link protocol: framing, TLV, VarInt, CRC16, crypto.

Python mirror of the iOS app's HuaweiProtocol.swift / HuaweiAuth.swift (which are ports of Gadgetbridge's
HuaweiPacket.java / HuaweiTLV.java / HuaweiCrypto.java, AGPL-3.0). Used by the PC test harness to check the protocol
against a real watch before the same logic runs on the iPhone. Pure functions only: no I/O here.
"""
from __future__ import annotations

import hashlib
import hmac as _hmac
import os
from dataclasses import dataclass, field

from cryptography.hazmat.primitives import padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.hashes import SHA256
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

MAGIC = 0x5A
RESULT_SUCCESS = 0x186A0
NON_TLV = {(0x0A, 0x05), (0x28, 0x06), (0x2C, 0x05), (0x1C, 0x05)}


def crc16(data: bytes) -> int:
    """CRC-16/XMODEM as Gadgetbridge's CheckSums.getCRC16(seq, 0)."""
    crc = 0
    for b in data:
        crc = ((crc >> 8) | (crc << 8)) & 0xFFFF
        crc ^= b
        crc ^= (crc & 0xFF) >> 4
        crc ^= (crc << 12) & 0xFFFF
        crc ^= ((crc & 0xFF) << 5) & 0xFFFF
    return crc & 0xFFFF


def varint_encode(value: int) -> bytes:
    out = [value & 0x7F]
    value >>= 7
    while value:
        out.insert(0, (value & 0x7F) | 0x80)
        value >>= 7
    return bytes(out)


def varint_decode(data: bytes, offset: int) -> tuple[int, int]:
    result = 0
    i = offset
    while i < len(data):
        b = data[i]
        result += b & 0x7F
        if not b & 0x80:
            return result, i - offset + 1
        result <<= 7
        i += 1
    raise ValueError("truncated varint")


@dataclass
class TLV:
    items: list[tuple[int, bytes]] = field(default_factory=list)

    def add(self, tag: int, value: bytes | int | str = b"") -> "TLV":
        if isinstance(value, str):
            value = value.encode()
        elif isinstance(value, int):
            value = bytes([value]) if value < 0x100 else value.to_bytes((value.bit_length() + 7) // 8, "big")
        self.items.append((tag, bytes(value)))
        return self

    def serialize(self) -> bytes:
        return b"".join(bytes([t]) + varint_encode(len(v)) + v for t, v in self.items)

    @staticmethod
    def parse(data: bytes) -> "TLV":
        tlv = TLV()
        i = 0
        while i < len(data):
            tag = data[i]
            i += 1
            if i == len(data) and tag == 0:  # encrypted payloads may end with one 0x00
                break
            size, n = varint_decode(data, i)
            i += n
            if size > len(data) - i:
                raise ValueError("malformed TLV")
            tlv.items.append((tag, data[i:i + size]))
            i += size
        return tlv

    def get(self, tag: int) -> bytes | None:
        return next((v for t, v in self.items if t == tag), None)

    def all(self, tag: int) -> list[bytes]:
        return [v for t, v in self.items if t == tag]

    def int(self, tag: int) -> int | None:
        v = self.get(tag)
        if not v or len(v) > 8:
            return None
        return int.from_bytes(v, "big")

    def sub(self, tag: int) -> "TLV | None":
        v = self.get(tag)
        return TLV.parse(v) if v is not None else None

    def describe(self, redact: set[int] | None = None, max_len: int = 24) -> str:
        parts = []
        for t, v in self.items:
            if redact and t in redact:
                parts.append(f"{t:02X}=<{len(v)}B>")
            elif len(v) > max_len:
                parts.append(f"{t:02X}={v[:max_len].hex()}…({len(v)}B)")
            else:
                parts.append(f"{t:02X}={v.hex() or '∅'}")
        return " ".join(parts)


@dataclass
class Packet:
    service: int
    command: int
    body: bytes

    @property
    def tlv(self) -> TLV | None:
        if (self.service, self.command) in NON_TLV:
            return None
        try:
            return TLV.parse(self.body)
        except ValueError:
            return None

    @property
    def encrypted_tlv(self) -> TLV | None:
        """The 7C/7D/7E TLV of an encrypted body. File blocks (2C/05) are raw unless they start with 7C 01 01
        (Gadgetbridge FileDownloadService2C.BlockResponse)."""
        t = self.tlv
        if t is None and self.body[:3] == b"\x7c\x01\x01":
            try:
                t = TLV.parse(self.body)
            except ValueError:
                return None
        return t if t is not None and t.get(0x7C) == b"\x01" else None

    @property
    def encrypted(self) -> bool:
        return self.encrypted_tlv is not None


def serialize(service: int, command: int, body: bytes) -> bytes:
    length = 2 + len(body) + 1
    frame = bytes([MAGIC, length >> 8, length & 0xFF, 0x00, service, command]) + body
    return frame + crc16(frame).to_bytes(2, "big")


def serialize_sliced(service: int, command: int, body: bytes, slice_size: int) -> list[bytes]:
    header, footer = 5, 2
    max_body = slice_size - header - footer
    count = (len(body) + 2 + max_body - 1) // max_body
    if count <= 1:
        return [serialize(service, command, body)]
    frames, offset, slice_flag, flag = [], 0, 1, 0
    for i in range(count):
        size = min(slice_size, len(body) - offset + header + footer)
        content = size - header - footer
        if i == count - 1:
            slice_flag = 3
        frame = bytes([MAGIC]) + (size - header).to_bytes(2, "big") + bytes([slice_flag, flag & 0xFF])
        flag += 1
        if slice_flag == 1:
            frame += bytes([service, command])
            slice_flag = 2
            content -= 2
        frame += body[offset:offset + content]
        offset += content
        frames.append(frame + crc16(frame).to_bytes(2, "big"))
    return frames


class PacketParser:
    """Reassembles notification bytes into packets (HuaweiPacket.parseData)."""

    def __init__(self) -> None:
        self.pending = b""
        self.slices = b""

    def feed(self, data: bytes) -> list[Packet | Exception]:
        self.pending += data
        out: list[Packet | Exception] = []
        while self.pending:
            if self.pending[0] != MAGIC:
                out.append(ValueError(f"bad magic {self.pending[0]:02x}"))
                self.pending = b""
                self.slices = b""
                break
            if len(self.pending) < 3:
                break
            expected = (self.pending[1] << 8) | self.pending[2]
            total = 3 + expected + 2
            if len(self.pending) < total:
                break
            frame, self.pending = self.pending[:total], self.pending[total:]
            slice_flag = frame[3]
            sliced = slice_flag in (1, 2, 3)
            extra = 2 if sliced else 1
            if crc16(frame[:3 + expected]) != int.from_bytes(frame[3 + expected:], "big"):
                out.append(ValueError("bad crc"))
                self.slices = b""
                continue
            payload = frame[3 + extra:3 + expected]
            if sliced:
                self.slices += payload
                if slice_flag != 3:
                    continue
                payload, self.slices = self.slices, b""
            out.append(Packet(payload[0], payload[1], payload[2:]))
        return out


# --- crypto -----------------------------------------------------------------------------------------------------

def random_bytes(n: int) -> bytes:
    return os.urandom(n)


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def hmac256(key: bytes, msg: bytes) -> bytes:
    return _hmac.new(key, msg, hashlib.sha256).digest()


def hkdf(ikm: bytes, salt: bytes, info: str, n: int) -> bytes:
    return HKDF(algorithm=SHA256(), length=n, salt=salt, info=info.encode()).derive(ikm)


def gcm_seal(plain: bytes, key: bytes, nonce: bytes, aad: bytes = b"") -> bytes:
    return AESGCM(key).encrypt(nonce, plain, aad or None)


def gcm_open(data: bytes, key: bytes, nonce: bytes, aad: bytes = b"") -> bytes:
    return AESGCM(key).decrypt(nonce, data, aad or None)


def cbc_encrypt(data: bytes, key: bytes, iv: bytes) -> bytes:
    p = padding.PKCS7(128).padder()
    enc = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return enc.update(p.update(data) + p.finalize()) + enc.finalize()


def cbc_decrypt(data: bytes, key: bytes, iv: bytes) -> bytes:
    dec = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    u = padding.PKCS7(128).unpadder()
    return u.update(dec.update(data) + dec.finalize()) + u.finalize()


@dataclass
class LinkInfo:
    protocol_version: int = 0
    slice_size: int = 0xF4
    mtu: int = 0x14
    auth_version: int = 0
    support_type: int = 0
    auth_algo: int = 0
    bond_state: int = 0
    encrypt_method: int = 0
    server_nonce: bytes = b""

    @staticmethod
    def from_tlv(t: TLV) -> "LinkInfo":
        li = LinkInfo()
        li.protocol_version = t.int(0x01) or 0
        li.slice_size = t.int(0x02) or 0xF4
        li.mtu = t.int(0x03) or 0x14
        v = t.get(0x05) or b""
        if len(v) >= 2:
            li.auth_version = v[1]
        if len(v) >= 18:
            li.server_nonce = v[2:18]
        li.support_type = t.int(0x07) or 0
        li.auth_algo = t.int(0x08) or 0
        li.bond_state = t.int(0x09) or 0
        li.encrypt_method = t.int(0x0C) or 0
        return li

    @property
    def uses_gcm(self) -> bool:
        return self.encrypt_method == 1 or self.support_type == 4
