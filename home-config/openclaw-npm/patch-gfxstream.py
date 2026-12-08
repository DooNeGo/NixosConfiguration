"""Patch the emulator's libgfxstream_backend.so for EGL rendering without X (see android-emulator.nix).

Exits non-zero when a pattern is missing or ambiguous, so an emulator update fails the build
instead of bringing back a black screen.
"""

import os
import re
import sys

# Host shaders written for desktop GL; on the EGL/ANGLE context they must be GLSL ES. Same length.
SHADER_OLD = b"#version 330 core\n"
SHADER_NEW = b"#version 300 es  \n"

# ColorBufferGl::readPixelsScaled: for an RGB888 read (format GL_RGB 0x1907, type GL_UNSIGNED_BYTE 0x1401)
# it reads RGBA and converts only for the renderers 8, 11 and 9 (SwiftShader, SwANGLE, ANGLE indirect);
# otherwise it calls glReadPixels(GL_RGB), which GLES rejects, and Rider's RGB888 stream comes back black.
# The patch turns the final `jne` into NOPs so the conversion path is always taken.
READ_RGB_CHECK = re.compile(
    rb"\x35\x07\x19\x00\x00.{0,24}?\x81\xf1\x01\x14\x00\x00.{0,24}?"
    rb"\xe8.{4}\x83\xf8\x08\x74.\xe8.{4}\x83\xf8\x0b\x74.\xe8.{4}\x83\xf8\x09(\x0f\x85.{4})",
    re.DOTALL,
)


def patch(data: bytes) -> bytes:
    if data.count(SHADER_OLD) == 0:
        sys.exit(f"patch-gfxstream: no {SHADER_OLD!r} shaders")
    data = data.replace(SHADER_OLD, SHADER_NEW)

    matches = list(READ_RGB_CHECK.finditer(data))
    if len(matches) != 1:
        sys.exit(
            f"patch-gfxstream: expected one RGB readback check, found {len(matches)}"
        )
    start = matches[0].start(1)
    return data[:start] + b"\x90" * 6 + data[start + 6 :]


def main() -> None:
    args = sys.argv[1:]
    dry_run = "--dry-run" in args
    paths = [a for a in args if a != "--dry-run"]
    if len(paths) != 1:
        print(
            "usage: patch-gfxstream.py [--dry-run] LIBGFXSTREAM_BACKEND_SO",
            file=sys.stderr,
        )
        sys.exit(2)
    path = paths[0]
    with open(path, "rb") as f:
        patched = patch(f.read())
    if dry_run:
        print(f"patch-gfxstream: {path} would be patched")
        return
    tmp = f"{path}.tmp"
    with open(tmp, "wb") as f:
        f.write(patched)
    os.chmod(tmp, os.stat(path).st_mode)
    os.replace(tmp, path)


if __name__ == "__main__":
    main()
