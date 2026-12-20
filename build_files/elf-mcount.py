#!/usr/bin/python3 -I
"""Hide a kernel module's ftrace record list from the module loader.

usage: elf-mcount.py strip MODULE.ko   rename __mcount_loc, drop the signature
       elf-mcount.py check MODULE.ko   exit 1 unless MODULE.ko was stripped

When a module loads, ftrace checks every record in its __mcount_loc section
with kallsyms_lookup(), which walks the module's whole symbol table: for i915,
6895 records x 24045 symbols, ~0.9 s of CPU inside the load the boot waits for
(function_graph trace of an xe load, 2026-12-20; xe without the section loads
in 0.10 s instead of 1.07 s). The kernel finds the section by name, so renaming
it to __mcount_off in the section-name table (same length, nothing moves) leaves
the module with no ftrace records. Its functions keep their call to the empty
__fentry__ stub instead of a patched-in nop, and ftrace cannot trace them.

Any changed byte breaks the module signature, and a signature that fails to
verify is fatal even when signatures are not enforced. An absent one only
taints the kernel, so the signature is removed. With Secure Boot (or
module.sig_enforce=1) the kernel would refuse the module.
"""

import os
import struct
import sys

MAGIC = b"~Module signature appended~\n"
OLD, NEW = b"__mcount_loc", b"__mcount_off"


def section_names(data):
    """(offset of the name in the file, name) for every section header."""
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        sys.exit("elf-mcount: not a little-endian ELF64 file")
    (shoff,) = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    (strtab,) = struct.unpack_from("<Q", data, shoff + shstrndx * shentsize + 0x18)
    names = []
    for i in range(shnum):
        (name,) = struct.unpack_from("<I", data, shoff + i * shentsize)
        start = strtab + name
        names.append((start, bytes(data[start:data.index(b"\0", start)])))
    return names


def without_signature(data):
    # [module][signature][struct module_signature, 12 bytes, sig_len last][MAGIC]
    if not data.endswith(MAGIC):
        return data
    (sig_len,) = struct.unpack_from(">I", data, len(data) - len(MAGIC) - 4)
    return data[:len(data) - len(MAGIC) - 12 - sig_len]


def strip(path):
    with open(path, "rb") as f:
        data = bytearray(without_signature(f.read()))
    hits = [start for start, name in section_names(data) if name == OLD]
    if len(hits) != 1:
        sys.exit(f"elf-mcount: {path}: expected one {OLD.decode()} section, found {len(hits)}")
    data[hits[0]:hits[0] + len(OLD)] = NEW
    tmp = f"{path}.tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def check(path):
    with open(path, "rb") as f:
        data = f.read()
    names = [name for _, name in section_names(data)]
    if data.endswith(MAGIC):
        sys.exit(f"elf-mcount: {path} is still signed; the kernel would reject it")
    if OLD in names or NEW not in names:
        sys.exit(f"elf-mcount: {path} still has its {OLD.decode()} section")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("strip", "check"):
        sys.exit(__doc__.split("\n\n")[1])
    (strip if sys.argv[1] == "strip" else check)(sys.argv[2])
