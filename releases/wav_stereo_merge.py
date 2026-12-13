#!/usr/bin/env python3
# MIT License
#
# Copyright (c) 2026 Rodimus
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
"""Two mono WAVs (left, right) -> one interleaved stereo WAV, sample for sample (lossless).

    wav_stereo_merge.py <left> <right> <out.wav>

<left> / <right> are WAV files, or members of a zip written as `archive.zip:member.wav`
(e.g. MAME's twotiger.zip:left.wav). Both must have the same rate and sample width; the
shorter one is padded with silence (reported). Streams in chunks, so any length fits.
Made for tape-stream cores (Two Tigers' 8-track = one stereo recording dumped as two files).
"""
import sys
import wave
import zipfile
import array

CHUNK = 1 << 16


def open_wav(spec):
    if ":" in spec and spec.split(":", 1)[0].lower().endswith(".zip"):
        zpath, member = spec.split(":", 1)
        return wave.open(zipfile.ZipFile(zpath).open(member), "rb")
    return wave.open(spec, "rb")


def main(argv):
    if len(argv) != 4:
        sys.exit(__doc__)
    left, right = open_wav(argv[1]), open_wav(argv[2])
    for name, w in (("left", left), ("right", right)):
        if w.getnchannels() != 1:
            sys.exit(f"{name}: {w.getnchannels()} channels, expected mono")
    if left.getframerate() != right.getframerate() or left.getsampwidth() != right.getsampwidth():
        sys.exit(f"format mismatch: left {left.getframerate()} Hz {8 * left.getsampwidth()}-bit, "
                 f"right {right.getframerate()} Hz {8 * right.getsampwidth()}-bit")
    sw = left.getsampwidth()
    nl, nr = left.getnframes(), right.getnframes()
    if nl != nr:
        print(f"lengths differ: left {nl} frames, right {nr}; shorter padded with silence")
    n = max(nl, nr)
    silence = b"\x80" if sw == 1 else b"\x00" * sw
    out = wave.open(argv[3], "wb")
    out.setnchannels(2)
    out.setsampwidth(sw)
    out.setframerate(left.getframerate())
    done = 0
    while done < n:
        k = min(CHUNK, n - done)
        a = left.readframes(k)
        b = right.readframes(k)
        a += silence * (k - len(a) // sw)
        b += silence * (k - len(b) // sw)
        buf = bytearray(2 * k * sw)
        for i in range(sw):
            buf[i::2 * sw] = a[i::sw]
            buf[sw + i::2 * sw] = b[i::sw]
        out.writeframes(bytes(buf))
        done += k
    out.close()
    print(f"{argv[3]}: {n} frames, {left.getframerate()} Hz, {8 * sw}-bit stereo, {n / left.getframerate():.2f} s")


if __name__ == "__main__":
    main(sys.argv)
