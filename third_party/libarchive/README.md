# libarchive

`archive.dll` is libarchive 3.8.12 for x64 with zlib 1.4, bzip2 1.0.8, liblzma 5.8.5, zstd 1.6.0 and lz4 1.12.0 inside, all of them unchanged. `build.ps1` makes it from the sources of
these projects, whose checksums stand there.

Windows has a libarchive of its own, and Furl uses that if it is new enough (3.7.5). That of Windows 10 is not: it makes no 7z and TAR.XZ files, and no TAR archives with names beyond Latin-1.
There this one takes its place. Furl works without it, but can do less on such a Windows.

- The licences are in `License.txt`, which has to go along with the library.
- It needs no C runtime and runs on any x86-64 processor.
