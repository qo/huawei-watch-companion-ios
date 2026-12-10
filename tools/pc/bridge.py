"""Run the companion app's Swift sync code (Packages/WatchCore, executable target `watchsync`) against the paired watch.

Python owns the Bluetooth link (saved pairing key, HiChain, AES-GCM); the Swift process gets decrypted bodies as JSON
lines over stdin/stdout. On Windows the Swift side runs in the Linux Swift container (Docker Desktop), so the exact
engine, parsers, SQLite store and exporters that ship in the iOS app are exercised on real hardware.

    python bridge.py                          # sync every stream the watch offers
    python bridge.py --streams motion,workouts

The SQLite store lives in the Docker volume `watchsync-data` (cursors persist, so a second run is incremental);
exports go to tools/pc/captures/export/ (gitignored). Nothing leaves this machine.
"""
from __future__ import annotations

import asyncio
import json
import os
import subprocess
import sys
import time
from pathlib import Path

from hwlink import CAPTURE_DIR, Timeout, open_session
from hwpair import pair
from hwproto import TLV
from pair import install_unsolicited_handler

ROOT = Path(__file__).resolve().parents[2]
PKG = ROOT / "Packages" / "WatchCore"
IMAGE = "watchcore-swift:6.2"
BUILD_VOLUME = os.environ.get("WATCHCORE_BUILD_VOLUME", "watchcore-build")
DATA_VOLUME = os.environ.get("WATCHSYNC_DATA_VOLUME", "watchsync-data")


class Raw(TLV):
    """A pre-serialized body that hwlink.Session can send like a TLV."""

    def __init__(self, body: bytes) -> None:
        super().__init__()
        self.body = body
        try:
            self.items = TLV.parse(body).items
        except Exception:  # noqa: BLE001
            self.items = []

    def serialize(self) -> bytes:
        return self.body


def docker(*args: str) -> list[str]:
    CAPTURE_DIR.mkdir(exist_ok=True)
    return ["docker", "run", "--rm", "-i", "-v", f"{PKG}:/pkg", "-v", f"{BUILD_VOLUME}:/build",
            "-v", f"{DATA_VOLUME}:/data", "-v", f"{CAPTURE_DIR}:/work", "-w", "/pkg", IMAGE, *args]


def build() -> None:
    print("building watchsync in the Swift container ...", flush=True)
    r = subprocess.run(docker("swift", "build", "--scratch-path", "/build", "--product", "watchsync"),
                       capture_output=True, text=True)
    if r.returncode:
        print(r.stdout[-4000:], r.stderr[-4000:])
        sys.exit(1)


async def main() -> int:
    build()  # before connecting, so the watch link doesn't sit idle during compilation
    s = await open_session(capture="bridge")
    install_unsolicited_handler(s)
    answer_phone_info = s.on_unsolicited
    proc = None
    ok = False
    started = time.time()
    try:
        await pair(s, "GT7", allow_new=False)
        s.quiet = True
        proc = await asyncio.create_subprocess_exec(
            *docker("/build/debug/watchsync", "--db", "/data/companion.sqlite", "--out", "/work/export", *sys.argv[1:]),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)

        def write(msg: dict) -> None:
            if proc.stdin and not proc.stdin.is_closing():
                proc.stdin.write((json.dumps(msg) + "\n").encode())

        def forward(p) -> bool:
            if answer_phone_info and answer_phone_info(p):
                return True
            write({"op": "packet", "s": p.service, "c": p.command, "body": p.body.hex()})
            return True

        s.on_unsolicited = forward

        async def serve(msg: dict) -> None:
            mid = msg.get("id")
            try:
                if msg["op"] == "request":
                    p = await s.request(msg["s"], msg["c"], Raw(bytes.fromhex(msg["body"])),
                                        timeout=float(msg.get("timeout", 10)), label="engine")
                    write({"id": mid, "op": "reply", "body": p.body.hex()})
                elif msg["op"] == "send":
                    await s.send(msg["s"], msg["c"], Raw(bytes.fromhex(msg["body"])), encrypted=bool(msg.get("enc", True)))
                    write({"id": mid, "op": "ok"})
            except Timeout as e:
                write({"id": mid, "op": "error", "msg": f"timeout {e}"})
            except Exception as e:  # noqa: BLE001
                write({"id": mid, "op": "error", "msg": f"{type(e).__name__}: {e}"})

        assert proc.stdout is not None
        while True:
            line = await proc.stdout.readline()
            if not line:
                break
            try:
                msg = json.loads(line)
            except json.JSONDecodeError:
                continue
            if msg.get("op") == "done":
                ok = bool(msg.get("ok"))
                break
            asyncio.get_running_loop().create_task(serve(msg))
    finally:
        if proc:
            if proc.stdin and not proc.stdin.is_closing():
                proc.stdin.close()
            await proc.wait()
        await s.client.disconnect()
        s.log(f"bridge finished in {time.time() - started:.0f} s, ok={ok}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
