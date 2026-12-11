# lp.py <disk.img> [super_offset]: print the logical partitions (name, byte offset in the disk file, size)
# of the Android dynamic-partition "super" inside an emulator system.img (GPT: vbmeta + super).
import struct, sys
path = sys.argv[1]
f = open(path, 'rb')

def gpt():
    f.seek(512); h = f.read(92)
    ent_lba, n, esz = struct.unpack('<QII', h[72:88])
    f.seek(ent_lba * 512)
    out = {}
    for _ in range(n):
        e = f.read(esz)
        if e[:16] == b'\0' * 16: continue
        first, last = struct.unpack('<QQ', e[32:48])
        out[e[56:128].decode('utf-16le').rstrip('\0')] = (first * 512, (last - first + 1) * 512)
    return out

base = int(sys.argv[2]) if len(sys.argv) > 2 else gpt()['super'][0]
f.seek(base + 4096)
g = f.read(52)
magic, ssize = struct.unpack('<II', g[:8])
assert magic == 0x616c4467, hex(magic)
max_size, slots, lbs = struct.unpack('<III', g[40:52])
f.seek(base + 4096 + 4096 * 2)  # primary geometry + backup geometry, then metadata slot 0
hdr = f.read(256)
hmagic, major, minor, hsize = struct.unpack('<IHHI', hdr[:12])
assert hmagic == 0x414C5030, hex(hmagic)
tables = []
off = 12 + 32 + 4 + 32
for i in range(4):
    tables.append(struct.unpack('<III', hdr[off + 12 * i: off + 12 * i + 12]))
f.seek(base + 4096 * 3 + hsize)
blob = f.read(max_size)
(po, pn, pe), (eo, en, ee) = tables[0], tables[1]
for i in range(pn):
    p = blob[po + i * pe: po + (i + 1) * pe]
    name = p[:36].rstrip(b'\0').decode()
    attr, fe, ne, gi = struct.unpack('<IIII', p[36:52])
    exts = []
    for j in range(fe, fe + ne):
        x = blob[eo + j * ee: eo + (j + 1) * ee]
        nsec, ttype, tdata, tsrc = struct.unpack('<QIQI', x[:24])
        exts.append((base + tdata * 512, nsec * 512))
    print(name, ' '.join('%d:%d' % e for e in exts))
