#!/usr/bin/env python3
"""Repack a numpy wheel as np4android: rename internal METADATA name and RECORD."""
import base64
import csv
import hashlib
import io
import os
import sys
import zipfile

WHL = sys.argv[1]
OUT = sys.argv[2]
NEW_NAME = "np4android"
NEW_VERSION = sys.argv[3] if len(sys.argv) > 3 else "2.5.5"

with zipfile.ZipFile(WHL) as zin:
    names = zin.namelist()

    # Find METADATA
    meta_name = [n for n in names if n.endswith(".dist-info/METADATA")][0]
    meta_text = zin.read(meta_name).decode("utf-8")
    lines = meta_text.splitlines()
    new_lines = []
    for line in lines:
        if line.startswith("Name:"):
            new_lines.append(f"Name: {NEW_NAME}")
        else:
            new_lines.append(line)
    new_meta = "\n".join(new_lines) + "\n"

    # Find RECORD
    record_name = [n for n in names if n.endswith(".dist-info/RECORD")][0]
    record_text = zin.read(record_name).decode("utf-8")

    # Find WHEEL
    wheel_name = [n for n in names if n.endswith(".dist-info/WHEEL")][0]

    # Find top_level.txt (may not exist)
    top_level_name = [n for n in names if n.endswith(".dist-info/top_level.txt")]
    top_level_name = top_level_name[0] if top_level_name else None

    # Read all other entries
    entries = {}
    for n in names:
        if n not in (meta_name, record_name):
            entries[n] = zin.read(n)

# Compute new dist-info dir name
old_dist_info = meta_name.split("/")[0]
new_dist_info = f"{NEW_NAME}-{NEW_VERSION}.dist-info"
new_meta_name = f"{new_dist_info}/METADATA"
new_record_name = f"{new_dist_info}/RECORD"
new_wheel_name = f"{new_dist_info}/WHEEL"
new_top_level_name = f"{new_dist_info}/top_level.txt"

# Rename directory paths in all entries
new_entries = {}
for n, data in entries.items():
    if n.startswith(old_dist_info + "/"):
        n = n.replace(old_dist_info + "/", new_dist_info + "/", 1)
    new_entries[n] = data

# Update top_level.txt (it says "numpy")
if top_level_name and new_top_level_name in new_entries:
    new_entries[new_top_level_name] = b"np4android\n"

# Write the new wheel
rows = []
with zipfile.ZipFile(OUT, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    # Write METADATA (modified)
    data = new_meta.encode("utf-8")
    zi = zipfile.ZipInfo(new_meta_name, date_time=(2026, 12, 13, 0, 0, 0))
    zi.compress_type = zipfile.ZIP_DEFLATED
    zi.external_attr = 0o644 << 16
    zout.writestr(zi, data)
    h = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
    rows.append((new_meta_name, f"sha256={h}", str(len(data))))

    # Write other entries
    for arc in sorted(new_entries.keys()):
        data = new_entries[arc]
        zi = zipfile.ZipInfo(arc, date_time=(2026, 12, 13, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zi.external_attr = 0o644 << 16
        zout.writestr(zi, data)
        h = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
        rows.append((arc, f"sha256={h}", str(len(data))))

    # RECORD last
    rows.append((new_record_name, "", ""))
    buf = io.StringIO()
    csv.writer(buf, lineterminator="\n").writerows(rows)
    zout.writestr(new_record_name, buf.getvalue())

print(f"repacked {WHL} -> {OUT}")
