#!/usr/bin/env python3
"""Best-effort reader for Microsoft SQM (.sqm) telemetry files, as written by the
Zune client (and other MS apps using sqmapi). The format is undocumented; this
extracts the parts that are stable and legible:

  - header magic + file size
  - the two header GUIDs (machine / session id)
  - Windows FILETIME timestamps in the header, decoded to UTC
  - every UTF-16LE and ASCII string in the file
  - the flat datapoint table: (id, 64-bit value) records

Datapoint IDs come from Microsoft's private per-app SQM schema, so they print as
numbers, not names -- there is no public dictionary. SQM data is aggregate
counters/metrics, not a detailed event trace.

Usage:  python -I parse_sqm.py <file.sqm>
"""
import sys, struct, datetime

def filetime_to_utc(ft):
    # 100-ns ticks since 1601-01-01
    if ft == 0:
        return None
    try:
        return datetime.datetime(1601, 1, 1) + datetime.timedelta(microseconds=ft / 10)
    except OverflowError:
        return None

def guid(b):
    d1, d2, d3 = struct.unpack_from('<IHH', b, 0)
    d4 = b[8:16]
    return '{%08X-%04X-%04X-%s-%s}' % (
        d1, d2, d3, d4[:2].hex().upper(), d4[2:].hex().upper())

def utf16_strings(data, minlen=2):
    out, i, n = [], 0, len(data)
    while i + 1 < n:
        if 0x20 <= data[i] <= 0x7e and data[i + 1] == 0:
            j = i
            chars = []
            while j + 1 < n and data[j + 1] == 0 and 0x20 <= data[j] <= 0x7e:
                chars.append(chr(data[j])); j += 2
            if len(chars) >= minlen:
                out.append((i, ''.join(chars)))
            i = j
        else:
            i += 2 if False else 1
    return out

def main():
    if len(sys.argv) != 2:
        print(__doc__); sys.exit(1)
    data = open(sys.argv[1], 'rb').read()
    print('=== SQM file: %s (%d bytes) ===' % (sys.argv[1], len(data)))
    print('magic        :', data[:4].decode('latin1'), '(%s)' % data[:5].hex())
    if data[:4] != b'MSQM':
        print('  !! not an MSQM file');

    # Header GUIDs observed at offsets 72 and 88 in Zune .sqm files.
    if len(data) >= 104:
        print('guid #1      :', guid(data[72:88]))
        print('guid #2      :', guid(data[88:104]))

    # FILETIME scan over the header: plausible dates 2005-2035.
    print('\n--- timestamps (FILETIME in header) ---')
    lo = int((datetime.datetime(2005,1,1) - datetime.datetime(1601,1,1)).total_seconds()*1e7)
    hi = int((datetime.datetime(2035,1,1) - datetime.datetime(1601,1,1)).total_seconds()*1e7)
    seen = set()
    for off in range(0, min(len(data), 128) - 7, 4):
        (ft,) = struct.unpack_from('<Q', data, off)
        if lo <= ft <= hi and ft not in seen:
            seen.add(ft)
            print('  offset %3d : %s UTC' % (off, filetime_to_utc(ft)))

    print('\n--- strings (UTF-16LE) ---')
    for off, s in utf16_strings(data):
        print('  offset %4d : %r' % (off, s))

    # Flat datapoint table: 12-byte records [u32 id][u64 value].
    # Scan the body; report records whose id is a plausible small datapoint id
    # and that are followed by more such records (to skip header/heap noise).
    print('\n--- datapoint records [id] = value (best-effort) ---')
    best = []
    for start in range(96, 160, 4):
        recs, off = [], start
        while off + 12 <= len(data):
            dpid, val = struct.unpack_from('<IQ', data, off)
            if dpid == 0 or dpid > 0x4000:
                break
            recs.append((dpid, val)); off += 12
        if len(recs) > len(best):
            best = recs
    for dpid, val in best:
        print('  [0x%04X / %5d] = %d' % (dpid, dpid, val))
    print('\n(%d datapoint records; ids are Zune-internal, no public names)' % len(best))

if __name__ == '__main__':
    main()
