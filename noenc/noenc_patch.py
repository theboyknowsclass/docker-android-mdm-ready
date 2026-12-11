# noenc_patch.py <system.img>: one-off, build-time, in place. Same-length byte patches only (the
# partitions are ext4 with shared_blocks and no free space, so e2fsprogs cannot write them).
#  1. vendor fstab: /data without fileencryption= / keydirectory= (unencrypted /data, no metadata encryption)
#  2. vbmeta: hashtree disabled (system/build.prop is edited and /system is the only verified partition)
#  3. build.prop: model / manufacturer / brand / display id keys commented out in every partition, and
#     ro.build.fingerprint made explicit (it is derived from the brand otherwise)
#  4. system_ext init.system_ext.rc grows (in its own block) by init actions that set those props from the
#     bootconfig (ro.boot.mdm.*, emulator -append-userspace-opt) and bind-mount per-container RIL
#     libraries (IMEI) from /data/mdm, so the per-container identity needs no system change.
import mmap, re, struct, subprocess, sys

path = sys.argv[1]
parts = {}
for line in subprocess.check_output([sys.executable, __import__('os').path.join(__import__('os').path.dirname(__file__), 'lp.py'), path], text=True).splitlines():
    name, ext = line.split()
    o, s = ext.split(':')
    parts[name] = (int(o), int(o) + int(s))
f = open(path, 'r+b')
m = mmap.mmap(f.fileno(), 0)

def find_all(part, needle):
    a, b = parts[part]
    out, i = [], m.find(needle, a, b)
    while i >= 0:
        out.append(i)
        i = m.find(needle, i + 1, b)
    return out

def put(off, new, what):
    old = m[off:off + len(new)]
    m[off:off + len(new)] = new
    print('%-48s @%d %r -> %r' % (what, off, old[:40], new[:40]))

def one(part, needle):
    hits = find_all(part, needle)
    if len(hits) != 1:
        sys.exit('%s: %r found %d times' % (part, needle, len(hits)))
    return hits[0]

STEPS = sys.argv[2] if len(sys.argv) > 2 else "fvbr"  # f=fstab v=vbmeta b=build.prop r=rc
# 1. fstab
for w in (b'fileencryption=aes-256-xts:aes-256-cts', b'keydirectory=/metadata/vold/metadata_encryption') if 'f' in STEPS else ():
    for o in find_all('vendor', w):
        put(o, b'mdmnoenc' + b'x' * (len(w) - 8), 'fstab ' + w.decode()[:20])

# 2. vbmeta flags (big-endian u32 at 120 in the AVB header; bit 0 = hashtree disabled)
vb = 1048576
assert m[vb:vb + 4] == b'AVB0'
if 'v' in STEPS: put(vb + 120, struct.pack('>I', struct.unpack('>I', m[vb + 120:vb + 124])[0] | 1), 'vbmeta flags')

# 3. build.prop keys
for part, keys in (('system', [b'ro.product.system.']), ('system_ext', [b'ro.product.system_ext.']),
                   ('product', [b'ro.product.product.']), ('vendor', [b'ro.product.vendor.', b'ro.product.odm.'])) if 'b' in STEPS else ():
    for k in keys:
        for field in (b'model=', b'manufacturer=', b'brand='):
            for o in find_all(part, b'\n' + k + field):
                put(o + 1, b'#', 'comment ' + part + ' ' + (k + field).decode())
if 'b' in STEPS:
    o = one('system', b'\nro.build.display.id=')
    put(o + 1, b'#', 'comment ro.build.display.id')
    fp = re.match(rb'[^\n]*', m[one('system', b'\nro.system.build.fingerprint=') + 29:][:200]).group(0)
    # the comment block that opens the file (same text on API 34-36) is free space for one line
    hdr = b"####################################\n# from generate-common-build-props\n# These properties identify this partition image.\n####################################\n"
    o = one("system", hdr)
    line = b'ro.build.fingerprint=' + fp + b'\n'
    assert len(line) + 2 <= len(hdr), (len(line), len(hdr))
    put(o, line + b'#' * (len(hdr) - len(line) - 1) + b'\n', 'ro.build.fingerprint line')

# 4. /system_ext/etc/init/init.system_ext.rc (system side: runs in the init domain, unlike vendor rc
#    files, which run as vendor_init and may not set build props or mount). The file is 659 bytes in a
#    4 KiB block: the hook goes into the unused rest of that block and the inode's size grows to match.
if 'r' in STEPS:
    import os, tempfile
    a, b = parts['system_ext']
    tmp = tempfile.mktemp(suffix='.img')
    open(tmp, 'wb').write(m[a:b])
    def dbg(cmd):
        return subprocess.run(['debugfs', '-R', cmd, tmp], capture_output=True, text=True).stdout
    rc = '/etc/init/init.system_ext.rc'
    st = dbg('stat ' + rc)
    size = int(re.search(r'Size: (\d+)', st).group(1))
    blk = int(re.search(r'EXTENTS:\n\(0\):(\d+)\n', st).group(1))
    im = re.search(r'located at block (\d+), offset (0x[0-9a-f]+)', dbg('imap ' + rc))
    ino_off = a + int(im.group(1)) * 4096 + int(im.group(2), 16)
    os.unlink(tmp)
    hook = (b"\non early-init\n"
            b"    setprop ro.product.model ${ro.boot.mdm.model}\n"
            b"    setprop ro.product.manufacturer ${ro.boot.mdm.maker}\n"
            b"    setprop ro.product.brand ${ro.boot.mdm.brand}\n"
            b"    setprop ro.build.display.id ${ro.boot.mdm.display}\n"
            b"    setprop ro.test_harness 0\n"
            b"\n# report FBE like a real phone while /data stays unencrypted (set-once: init's own later set fails)\n"
            b"on early-init && property:ro.boot.mdm.encrypted=1\n"
            b"    setprop ro.crypto.state encrypted\n"
            b"    setprop ro.crypto.type file\n"
            b"\n# init itself may not mount on vendor files (no mounton); su may (userdebug)\n"
            b"on post-fs-data && property:ro.boot.mdm.ril=1\n"
            b"    exec u:r:su:s0 root root -- /system/bin/mount -o bind /data/mdm/ril2.so /vendor/lib64/libcuttlefish-ril-2.so\n"
            b"    exec u:r:su:s0 root root -- /system/bin/mount -o bind /data/mdm/rilm.so /vendor/lib64/libril-modem-lib.so\n")
    data = a + blk * 4096
    k = m.find(b"\non early-init\n    setprop ro.product.model", data, data + 4096)
    if k >= 0:  # re-run: drop the earlier hook first
        size = k - data
        m[data + size:data + 4096] = b'\0' * (4096 - size)
        m[ino_off + 4:ino_off + 8] = struct.pack('<I', size)
    assert struct.unpack('<I', m[ino_off + 4:ino_off + 8])[0] == size, 'inode size mismatch'
    assert size + len(hook) <= 4096 and m[data + size:data + size + len(hook)] == b'\0' * len(hook), 'no room'
    put(data + size, hook, 'rc hook appended to ' + rc)
    put(ino_off + 4, struct.pack('<I', size + len(hook)), 'inode size %d -> %d' % (size, size + len(hook)))
m.flush()
print('done')
