"""Fetch the companion app's export over the local network (Health tab > Local network sync).

    python lan_pull.py 192.168.1.23:52344 1a2b-3c4d-5e6f-7a8b-9c0d-1e2f-3a4b-5c6d [--out DIR]

The phone shows the address and the code. The code never crosses the network: it derives the AES-256-GCM key that
sealed the response (format watch-companion-lan-v1, see HuaSideload/Companion/LocalNetworkSync.swift). Files are
written to DIR (default tools/pc/captures/lan-<time>/, gitignored). Only private (LAN) addresses are accepted.
"""
from __future__ import annotations

import base64
import hashlib
import ipaddress
import json
import sys
import time
import urllib.request
from pathlib import Path

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

CONTEXT = b"watch-companion-lan-v1"


def derive_key(code: str) -> bytes:
    raw = bytes.fromhex(code.replace("-", "").strip())
    if len(raw) != 16:
        raise SystemExit("the code is 32 hex digits (8 groups of 4)")
    return hashlib.sha256(CONTEXT + raw).digest()


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) < 2:
        raise SystemExit(__doc__)
    address, code = args[0], args[1]
    host = address.rsplit(":", 1)[0]
    if not ipaddress.ip_address(host).is_private:
        raise SystemExit(f"{host} is not a local network address")
    out = Path(sys.argv[sys.argv.index("--out") + 1]) if "--out" in sys.argv else \
        Path(__file__).parent / "captures" / f"lan-{time.strftime('%Y%m%d-%H%M%S')}"

    with urllib.request.urlopen(f"http://{address}/export", timeout=60) as response:  # noqa: S310 (LAN only, checked above)
        sealed = response.read()
    plain = AESGCM(derive_key(code)).decrypt(sealed[:12], sealed[12:], None)
    payload = json.loads(plain)
    if payload.get("format") != CONTEXT.decode():
        raise SystemExit(f"unexpected format {payload.get('format')!r}")
    out.mkdir(parents=True, exist_ok=True)
    for f in payload["files"]:
        name = Path(f["name"]).name  # no paths from the network
        (out / name).write_bytes(base64.b64decode(f["data"]))
        print(f"  {name}")
    print(f"{len(payload['files'])} files -> {out}")


if __name__ == "__main__":
    main()
