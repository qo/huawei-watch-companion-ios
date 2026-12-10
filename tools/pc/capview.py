"""Print a capture (pctools/captures/*.jsonl) with nested TLVs decoded. Local use only: captures are unredacted.

  python capview.py [capture.jsonl] [--svc 37] [--text]
"""
import json
import sys
from pathlib import Path

from hwproto import TLV


def show(data: bytes, depth: int, text: bool) -> None:
    try:
        t = TLV.parse(data)
        if not t.items:
            raise ValueError
    except Exception:  # noqa: BLE001
        print("  " * depth + (repr(data.decode("utf-8", "replace")) if text else data.hex()))
        return
    for tag, v in t.items:
        nested = tag & 0x80
        if nested:
            print("  " * depth + f"{tag:02X}:")
            show(v, depth + 1, text)
        else:
            printable = v and all(32 <= b < 127 for b in v)
            val = repr(v.decode()) if (printable and len(v) > 2) else v.hex()
            print("  " * depth + f"{tag:02X} = {val}")


def main() -> None:
    files = [a for a in sys.argv[1:] if a.endswith(".jsonl")]
    path = Path(files[0]) if files else sorted(Path(__file__).parent.joinpath("captures").glob("*.jsonl"))[-1]
    svc = int(sys.argv[sys.argv.index("--svc") + 1], 16) if "--svc" in sys.argv else None
    for line in path.read_text().splitlines():
        r = json.loads(line)
        if svc is not None and r["svc"] != svc:
            continue
        print(f"{r['dir']:3} {r['svc']:02X}/{r['cmd']:02X}{' enc' if r['enc'] else ''}")
        show(bytes.fromhex(r["body"]), 1, "--text" in sys.argv)


main()
