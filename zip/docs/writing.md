# Writing archives

## `ZipWriter`: bytes in, bytes out

`ZipWriter` (import `zip_writer`) touches no file or socket. Every call returns the bytes that come next in the archive, so you decide where they go. `w.offset` is the number of bytes returned so far.

```tigr
from zip_writer import ZipWriter, METHOD_STORED, METHOD_DEFLATE

def main() -> None:
    w: ZipWriter = ZipWriter(False, -1)                 # force_zip64, compression level
    out: list[int] = []
    out.extend(w.add_dir("docs", 1700000000, 0))
    out.extend(w.add("docs/a.txt", [104, 105], METHOD_DEFLATE, 1700000000, 0))
    out.extend(w.begin_file("docs/b.bin", METHOD_STORED, 1700000000, 0, False))
    out.extend(w.write([1, 2, 3]))
    out.extend(w.write([4, 5]))
    out.extend(w.end_file())
    out.extend(w.finish("archive comment"))
    print(len(out) == w.offset)                         # True

main()
```

| Call | Result |
|---|---|
| `ZipWriter(force_zip64, level)` | `level` is 0 to 9, or -1 for the default (6) |
| `add(name, data, method, mtime, mode)` | a whole file entry; sizes are in the local header |
| `add_dir(name, mtime, mode)` | a directory entry; a missing trailing `/` is added |
| `begin_file(name, method, mtime, mode, large)` | starts a streaming entry |
| `write(data)` | bytes of the open entry |
| `end_file()` | ends the entry and writes its data descriptor |
| `finish(comment)` | central directory and end record; call once |

Arguments:

- `method` is `METHOD_STORED` (0) or `METHOD_DEFLATE` (8).
- `mtime` is Unix time in UTC.
- `mode` is the Unix mode as an integer. 0 means 0o644 (420) for files and 0o755 (493) for directories.
- Calls go in order. A wrong order, an empty name or a name with NUL raises `ValueError`.

Names are written as UTF-8 and carry the language flag only when they are not ASCII.

### ZIP64

ZIP64 is used when the format needs it (an entry or the archive beyond 4 GiB, 65535 entries or more) and everywhere with `force_zip64`. A streaming entry cannot switch to ZIP64 after its header is written: pass `large=True` to `begin_file` when it may reach 4 GiB, otherwise `write` or `end_file` raises `ValueError` when it crosses the limit.

### Time

`mtime` is stored twice: as MS-DOS UTC time (2 second steps, clamped to 1980 through 2107) and in the extended timestamp field with the exact second. The extended field is written only for times from 1 to 4294967295. `dos_datetime(unix)` returns the `[time, date]` pair.

## `build_zip`: a whole archive in memory

```tigr
from zip_writer import build_zip, METHOD_DEFLATE

def main() -> None:
    archive: list[int] = build_zip(["a.txt", "b.txt"], [[97], [98]], METHOD_DEFLATE, 1700000000)
    print(len(archive) > 0)

main()
```

## `ZipFileWriter`: straight to disk

`ZipFileWriter` (import `zip_file`) wraps the writer around a file. On Linux see [Platforms](platforms.md).

```tigr
from zip_file import ZipFileWriter

def main() -> None:
    source: ZipFileWriter = ZipFileWriter("source.zip", False, -1)
    source.add_bytes("x", [1, 2, 3], 0, 1700000000, 0)
    source.close("")

    w: ZipFileWriter = ZipFileWriter("made.zip", False, 6)
    w.add_dir("data", 1700000000, 0)
    w.add_path("data/source.zip", "source.zip", 8, 1700000002, 0)    # streamed from disk
    w.add_bytes("note.txt", [104, 105], 8, 1700000004, 0)
    w.begin_file("parts.bin", 0, 1700000006, 0, False)
    w.write([1, 2])
    w.write([3, 4])
    w.end_file()
    w.close("made")
    print("ok")

main()
```

`add_path` reads the source 64 KiB at a time, never holding it whole, and switches to ZIP64 by itself for a file of 4 GiB or more. `close` writes the central directory and closes the file.


ZipFileWriter.abort() releases an incomplete archive's output handle without writing a central directory. The caller can then remove the incomplete output.
