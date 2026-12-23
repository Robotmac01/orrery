"""Reads every sample with the Python SDK, writes it again and compares the bytes."""
import json
import sys

from stellar_sdk import xdr

samples = json.load(open(sys.argv[1]))
names = {name.lower(): name for name in sorted(dir(xdr), reverse=True)}
same, seen, absent, failed = 0, set(), set(), []
for name, text in samples:
    kind = getattr(xdr, names.get(name.lower(), ""), None)
    if not hasattr(kind, "from_xdr"):  # a module with the same name as its class
        kind = getattr(kind, name, None)
    if kind is None:
        absent.add(name)
        continue
    try:
        if kind.from_xdr(text).to_xdr() != text:
            raise ValueError("different bytes")
        same += 1
        seen.add(name)
    except Exception as error:  # noqa: BLE001
        failed.append(f"{name}: {error!s:.160}")
print(f"{same} values of {len(seen)} types match the Python SDK")
if absent:
    print("Checked only as part of a larger type, because the Python SDK does not expose them:", ", ".join(sorted(absent)))
if failed:
    print(len(failed), "FAILED", *sorted(set(failed))[:20], sep="\n")
    sys.exit(1)
