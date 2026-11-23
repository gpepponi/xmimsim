#!/usr/bin/env python3
"""Make an installed XMI-MSIM tree relocatable on macOS.

Usage: macos-relocatable.py <bindir> <libdir> (both relative to the prefix)

On install Meson gives our dylibs an absolute install name, and every binary
linked against them records that absolute path, which defeats the
@loader_path rpaths. This script, run by `meson install`, switches the ids of
our dylibs and the references to them to @rpath/<name>, then re-signs the
changed files (arm64 refuses to run binaries with an invalidated signature).
"""
import os
import subprocess
import sys

bindir, libdir = sys.argv[1], sys.argv[2]
prefix = os.environ['MESON_INSTALL_PREFIX']                   # final location
staged = os.environ.get('MESON_INSTALL_DESTDIR_PREFIX', prefix)  # where the files are now
quiet = bool(os.environ.get('MESON_INSTALL_QUIET'))

final_libdir = os.path.join(prefix, libdir)
MACHO_MAGIC = {b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'}


def is_macho(path):
    if os.path.islink(path) or not os.path.isfile(path):
        return False
    with open(path, 'rb') as f:
        return f.read(4) in MACHO_MAGIC


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def dylib_id(path):
    lines = run('otool', '-D', path).splitlines()
    return lines[1].strip() if len(lines) > 1 else None


def dependencies(path):
    # first line is the file name; for a dylib the second is its own id
    deps = []
    for line in run('otool', '-L', path).splitlines()[1:]:
        line = line.strip()
        if line:
            deps.append(line.split(' (compatibility')[0])
    return deps


files = []
for d in (bindir, libdir):
    top = os.path.join(staged, d)
    for root, _, names in os.walk(top):
        files += [os.path.join(root, n) for n in names if is_macho(os.path.join(root, n))]

# our own shared libraries: the ones whose id points into the final libdir
ours = {}
for f in files:
    if f.endswith('.dylib'):
        ident = dylib_id(f)
        if ident and ident.startswith(final_libdir + '/'):
            ours[ident] = '@rpath/' + os.path.basename(ident)

if not ours:
    sys.exit(0)

for f in files:
    args = []
    ident = dylib_id(f) if f.endswith('.dylib') else None
    if ident in ours:
        args += ['-id', ours[ident]]
    for dep in dependencies(f):
        if dep in ours and dep != ident:
            args += ['-change', dep, ours[dep]]
    if args:
        if not quiet:
            print('Making {} relocatable'.format(os.path.relpath(f, staged)))
        run('install_name_tool', *args, f)
        run('codesign', '--force', '--sign', '-', f)
