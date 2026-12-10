"""BLE transport + request/response session for the PC harness (bleak). Mirrors HuaweiSession.swift's send/receive.

Logging is redacted by default: TLV values longer than 8 bytes are shown as lengths unless HW_SHOW_ID=1.
Every packet in/out is also appended, unredacted, to a local capture file (pctools/captures/, git-ignored) so parsers
can be developed offline; never commit those files.
"""
from __future__ import annotations

import asyncio
from collections.abc import Callable
import json
import os
import time
from pathlib import Path

from bleak import BleakClient, BleakScanner

from hwproto import (TLV, LinkInfo, Packet, PacketParser, cbc_decrypt, cbc_encrypt, gcm_open, gcm_seal, random_bytes,
                     serialize, serialize_sliced)

SERVICE = "0000fe86-0000-1000-8000-00805f9b34fb"
WRITE = "0000fe01-0000-1000-8000-00805f9b34fb"
NOTIFY = "0000fe02-0000-1000-8000-00805f9b34fb"
SHOW_ID = os.environ.get("HW_SHOW_ID") == "1"
CAPTURE_DIR = Path(__file__).parent / "captures"


def short(t: TLV | None, body: bytes) -> str:
    if t is None:
        return f"<{len(body)}B non-TLV>"
    if SHOW_ID:
        return t.describe(max_len=64)
    return " ".join(f"{tag:02X}={v.hex() or '∅'}" if len(v) <= 8 else f"{tag:02X}=<{len(v)}B>" for tag, v in t.items)


class Timeout(Exception):
    pass


class Session:
    def __init__(self, client: BleakClient, capture_name: str = "session") -> None:
        self.client = client
        self.parser = PacketParser()
        self.waiters: list[tuple[int, int, asyncio.Future]] = []
        self.link: LinkInfo | None = None
        self.session_key: bytes | None = None
        self.unsolicited: asyncio.Queue[Packet] = asyncio.Queue()
        self.on_unsolicited: Callable[[Packet], bool] | None = None  # True = handled
        CAPTURE_DIR.mkdir(exist_ok=True)
        self.capture = open(CAPTURE_DIR / f"{time.strftime('%Y%m%d-%H%M%S')}-{capture_name}.jsonl", "a", encoding="utf-8")
        self.quiet = False

    # --- capture/log ---
    def _cap(self, direction: str, p: Packet, encrypted: bool) -> None:
        self.capture.write(json.dumps({"t": time.time(), "dir": direction, "svc": p.service, "cmd": p.command,
                                       "enc": encrypted, "body": p.body.hex()}) + "\n")
        self.capture.flush()

    def log(self, msg: str) -> None:
        print(f"{time.strftime('%H:%M:%S')} {msg}", flush=True)

    # --- receive ---
    def _on_notify(self, _char, data: bytearray) -> None:
        for item in self.parser.feed(bytes(data)):
            if isinstance(item, Exception):
                self.log(f"!! parse error: {item}")
                continue
            self._receive(item)

    def _receive(self, p: Packet) -> None:
        t = p.encrypted_tlv
        was_enc = t is not None
        if t is not None and self.session_key and self.link:
            iv, cipher = t.get(0x7D) or b"", t.get(0x7E) or b""
            try:
                plain = gcm_open(cipher, self.session_key, iv) if self.link.uses_gcm else cbc_decrypt(cipher, self.session_key, iv)
                p = Packet(p.service, p.command, plain)
            except Exception as e:  # noqa: BLE001
                self.log(f"!! decrypt failed {p.service:02X}/{p.command:02X}: {e}")
        self._cap("in", p, was_enc)
        for i, (s, c, fut) in enumerate(self.waiters):
            if s == p.service and c == p.command and not fut.done():
                del self.waiters[i]
                fut.set_result(p)
                if not self.quiet:
                    self.log(f"<- {p.service:02X}/{p.command:02X}{' [enc]' if was_enc else ''} {short(p.tlv, p.body)}")
                return
        self.log(f"<~ unsolicited {p.service:02X}/{p.command:02X}{' [enc]' if was_enc else ''} {short(p.tlv, p.body)}")
        if self.on_unsolicited and self.on_unsolicited(p):
            return
        self.unsolicited.put_nowait(p)

    # --- send ---
    def _encrypt(self, raw: bytes) -> bytes:
        assert self.session_key and self.link
        iv = random_bytes(16)
        cipher = gcm_seal(raw, self.session_key, iv) if self.link.uses_gcm else cbc_encrypt(raw, self.session_key, iv)
        return TLV().add(0x7C, 1).add(0x7D, iv).add(0x7E, cipher).serialize()

    def _frames(self, svc: int, cmd: int, tlv: TLV, encrypted: bool, sliced: bool) -> list[bytes]:
        # Same rule as WatchCore's WatchCommandPolicy: never a factory reset, never firmware-update (OTA) traffic
        if (svc, cmd) == (0x01, 0x0D) or svc == 0x09:
            raise PermissionError(f"refused to send {svc:02X}/{cmd:02X}: factory reset and OTA are never sent")
        body = self._encrypt(tlv.serialize()) if encrypted else tlv.serialize()
        slice_size = min(self.link.slice_size if self.link else 0xF4, self.client.mtu_size - 3)
        if sliced or len(body) + 8 > slice_size:
            return serialize_sliced(svc, cmd, body, slice_size)
        return [serialize(svc, cmd, body)]

    async def _write(self, frames: list[bytes]) -> None:
        for f in frames:
            await self.client.write_gatt_char(WRITE, f, response=False)

    async def send(self, svc: int, cmd: int, tlv: TLV, encrypted: bool = True) -> None:
        self._cap("out", Packet(svc, cmd, tlv.serialize()), encrypted)
        if not self.quiet:
            self.log(f"-> {svc:02X}/{cmd:02X}{' [enc]' if encrypted else ''} {short(tlv, b'')}")
        await self._write(self._frames(svc, cmd, tlv, encrypted, False))

    async def request(self, svc: int, cmd: int, tlv: TLV, encrypted: bool = True, sliced: bool = False,
                      timeout: float = 10, label: str = "") -> Packet:
        fut = asyncio.get_running_loop().create_future()
        self.waiters.append((svc, cmd, fut))
        self._cap("out", Packet(svc, cmd, tlv.serialize()), encrypted)
        if not self.quiet:
            self.log(f"-> {svc:02X}/{cmd:02X}{' [enc]' if encrypted else ''} {label} {short(tlv, b'')}")
        await self._write(self._frames(svc, cmd, tlv, encrypted, sliced))
        try:
            return await asyncio.wait_for(fut, timeout)
        except asyncio.TimeoutError:
            self.waiters = [w for w in self.waiters if w[2] is not fut]
            raise Timeout(f"{svc:02X}/{cmd:02X} {label}: no answer in {timeout}s") from None

    async def link_params(self) -> LinkInfo:
        p = await self.request(0x01, 0x01, TLV().add(1).add(2).add(3).add(4), encrypted=False, label="LinkParams")
        self.link = LinkInfo.from_tlv(p.tlv)
        return self.link


async def connect(name_substring: str = "HUAWEI WATCH", timeout: float = 25) -> BleakClient:
    needle = name_substring.lower()
    dev = await BleakScanner.find_device_by_filter(lambda d, a: needle in (a.local_name or d.name or "").lower(), timeout=timeout)
    if dev is None:
        raise SystemExit("watch not found (is it awake and not connected elsewhere?)")
    client = BleakClient(dev, timeout=30)
    await client.connect()
    return client


async def open_session(name: str = "HUAWEI WATCH", capture: str = "session") -> Session:
    client = await connect(name)
    s = Session(client, capture)
    await client.start_notify(NOTIFY, s._on_notify)
    s.log(f"connected to {client.address[:8] if not SHOW_ID else client.address}…, mtu {client.mtu_size}")
    return s
