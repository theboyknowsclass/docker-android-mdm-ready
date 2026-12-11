# ril_imei.py <src> <dst> <imei>: the guest RIL library with the IMEI swapped (same length), as
# emu.sh's patch_guest_imei does on the remounted vendor partition. Prints the counts.
import re, sys
src, dst, imei = sys.argv[1:4]
b = open(src, "rb").read()
counts, total = [], 0
def split_prefix(m):
    d1, d2 = m.group(1)[0], m.group(2)[0]
    if d2 != d1 + 3:
        return m.group(0)
    return (b"\xc7\x44\x24" + bytes([d1]) + imei[0:4].encode()
            + b"\xc7\x44\x24" + bytes([d2]) + imei[3:7].encode())
b, split = re.subn(rb"\xc7\x44\x24(.)8674\xc7\x44\x24(.)4000", split_prefix, b, flags=re.S)
counts.append("split-prefix=%d" % split)
total += split
for old, new in ((b"867400022047199", imei), (b"358240051111110", imei),
                 (b"86740002", imei[:8]), (b"22047199", imei[7:])):
    n = b.count(old)
    total += n
    counts.append("%s=%d" % (old.decode(), n))
    b = b.replace(old, new.encode())
open(dst, "wb").write(b)
print("total=%d %s" % (total, " ".join(counts)))
