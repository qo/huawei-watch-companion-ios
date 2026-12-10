"""Pretty-print a fetch.py capture as nested TLV trees (local use; captures are not redacted)."""
import datetime
import json
import sys
from pathlib import Path

from hwproto import TLV


def tree(b: bytes, depth: int = 1) -> None:
    for tag, v in TLV.parse(b).items:
        if tag & 0x80:
            print("  " * depth + f"{tag:02X}:")
            tree(v, depth + 1)
            continue
        note = ""
        if len(v) == 4 and 0x60000000 < int.from_bytes(v, "big") < 0x70000000:
            note = f"  ({datetime.datetime.fromtimestamp(int.from_bytes(v, 'big'))})"
        print("  " * depth + f"{tag:02X} = {v.hex()}{note}")


path = Path(sys.argv[1]) if len(sys.argv) > 1 else sorted(Path(__file__).parent.joinpath("captures").glob("fetch-*.json"))[-1]
d = json.loads(path.read_text())
print("TOTALS")
tree(bytes.fromhex(d["totals"]))
for k in ("motion", "sleep"):
    if k not in d:
        continue
    print(k.upper(), "count response", d[k].get("count_response"))
    for r in d[k]["responses"]:
        if isinstance(r, str):
            tree(bytes.fromhex(r))
        else:
            print(r)
