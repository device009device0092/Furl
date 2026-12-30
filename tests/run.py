"""Tries the plugin from outside: host.exe calls it like Total Commander, and furl.exe says independently whether archives are what they should be.

    python tests/run.py --plugin out/quick --furl path/to/furl.exe [--only NAME]

Both widths, 32 and 64 bits. Everything happens in a new folder for temporary files.
"""
import argparse, filecmp, os, random, shutil, subprocess, sys, tempfile, time, traceback
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
MOVE, PATHS, ENCRYPT = 1, 2, 4
END = dict(ok=0, bad_data=12, bad_archive=13, unknown=14, create=16, read=18, aborted=21, not_supported=24)


class Bench:
    def __init__(self, a, bits, folder):
        self.bits, self.folder, self.furl = bits, folder, a.furl
        self.host = os.path.join(HERE, "..", "out", f"host{bits}.exe")
        self.plugin = os.path.join(a.plugin, "furl.wcx64" if bits == 64 else "furl.wcx")

    def path(self, *names):
        return os.path.join(self.folder, *names)

    def call(self, *args, password="", stop=None, ini=""):
        env = dict(os.environ, FURL_WCX_SILENT="1", TEST_PASSWORD=password, TEST_STOP="" if stop is None else str(stop), TEST_INI=ini or self.path("x.ini"))
        p = subprocess.run([self.host, self.plugin, *map(str, args)], capture_output=True, env=env, timeout=120)
        lines = p.stdout.decode("utf-8").splitlines()
        assert lines and lines[-1].startswith("result "), (p.returncode, lines[-5:], p.stderr)
        assert not any(l.startswith(("exception", "percent goes back")) for l in lines), lines
        return int(lines[-1].split()[1]), lines[:-1]

    def listing(self, archive, **k):
        r, lines = self.call("list", archive, **k)
        assert r == 0, r
        return {l.split("\t")[4]: [int(x) for x in l.split("\t")[:4]] for l in lines}

    def pack(self, archive, base, names, sub="", flags=PATHS, **k):
        """names: as Total Commander writes them, folders with a backslash at the end."""
        with open(self.path("list.txt"), "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(names))
        r, lines = self.call("pack", archive, sub or "-", base, self.path("list.txt"), flags, **k)
        return r

    def delete(self, archive, names, **k):
        with open(self.path("list.txt"), "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(names))
        return self.call("delete", archive, self.path("list.txt"), **k)[0]

    def window(self, archive, phrase, mask="-", flags=""):
        """Looks for text in the window of furlfind.wlx: what it lists (name: times), what it says of the end, and the lines of the first file."""
        plugin = os.path.join(os.path.dirname(self.plugin), "furlfind.wlx64" if self.bits == 64 else "furlfind.wlx")
        host = os.path.join(HERE, "..", "out", f"viewhost{self.bits}.exe")
        p = subprocess.run([host, plugin, archive, phrase, mask, flags], capture_output=True, env=dict(os.environ, FURL_WCX_SILENT="1"), timeout=120)
        lines = p.stdout.decode("utf-8").splitlines()
        assert p.returncode == 0 and lines[-1] == "closed", (p.returncode, lines[-5:])
        files = [l.split("\t") for l in lines if l.startswith("file\t")]
        assert len({f[1] for f in files}) == len(files), "a file is listed twice"
        rest = {l.split("\t")[0]: l.split("\t", 1)[-1] for l in lines if not l.startswith("file\t")}
        return {f[1]: int(f[2]) for f in files}, rest.get("status", ""), rest.get("lines", ""), lines

    def by_furl(self, *args):
        return subprocess.run([self.furl, *map(str, args)], capture_output=True, timeout=120)

    def good(self, archive, *more):
        p = self.by_furl("t", archive, "-q", *more)
        assert p.returncode == 0, p.stderr


def write(path, data, when=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    if when:
        os.utime(path, (when, when))


def names_of(base, *tops):
    """What Total Commander lists for files and folders that are selected."""
    out = []
    for top in tops:
        full = os.path.join(base, top)
        if os.path.isdir(full):
            out.append(top + "\\")
            for r, folders, files in os.walk(full):
                rel = os.path.relpath(r, base)
                out += [os.path.join(rel, x) + "\\" for x in folders] + [os.path.join(rel, x) for x in files]
        else:
            out.append(top)
    return out


def same(a, b, times=True):
    """Two folders: names, contents, dates of files."""
    def all_of(x):
        out = {}
        for r, folders, files in os.walk(x):
            for f in folders:
                out[os.path.relpath(os.path.join(r, f), x)] = None
            for f in files:
                p = os.path.join(r, f)
                with open(p, "rb") as h:
                    out[os.path.relpath(p, x)] = (h.read(), int(os.stat(p).st_mtime) if times else 0)
        return out
    x, y = all_of(a), all_of(b)
    assert x.keys() == y.keys(), (sorted(x.keys() ^ y.keys())[:10])
    for k in x:
        assert x[k] == y[k], k


def left_over(folder):
    return [os.path.join(r, f) for r, folders, _ in os.walk(folder) for f in folders if f.startswith(".furl-")]


def tree(b, count=300):
    base, rnd = b.path("in"), random.Random(5)
    words = [bytes(rnd.choices(b"abcdefghijklmnop ", k=rnd.randint(2, 9))) for _ in range(500)]
    for i in range(count):
        size = rnd.choice([0, 10, 700, 5000, 40000])
        text = b" ".join(rnd.choices(words, k=size // 6))
        write(os.path.join(base, f"docs\\part{i % 7}\\file{i:04}.txt"), text, 1_600_000_000 + 86400 * i)
    write(os.path.join(base, "docs\\Привіт, світе ї€ 日本 🐞.txt"), "вміст".encode(), 1_720_000_000)
    write(os.path.join(base, "docs\\big.bin"), rnd.randbytes(3 << 20) + bytes(20 << 20), 1_700_000_000)
    os.makedirs(os.path.join(base, "docs\\empty"))
    write(os.path.join(base, "single.txt"), b"alone", 1_500_000_000)
    return base


# ---- the tests

def everyday(b):
    base, a = tree(b), b.path("a.furl")
    assert b.pack(a, base, names_of(base, "docs", "single.txt")) == 0
    b.good(a)
    there = b.listing(a)
    want = {n.rstrip("\\") for n in names_of(base, "docs", "single.txt")}
    assert there.keys() == want, there.keys() ^ want
    assert there["docs\\empty"][0] & 16 and there["docs\\big.bin"][1] == 23 << 20
    r, lines = b.call("extract", a, b.path("out"))
    assert r == 0, lines[-3:]
    total = sum(x[1] for x in there.values())
    assert lines[-1] == f"told {total} bad 0", (lines[-1], total)
    os.makedirs(b.path("out\\docs\\empty"))  # folders are made by Total Commander itself
    same(base, b.path("out"))
    assert not left_over(b.folder)
    assert b.by_furl("x", a, "-o", b.path("out2"), "-q").returncode == 0
    same(base, b.path("out2"))
    r, lines = b.call("test", a)
    assert r == 0 and lines[-1] == f"told {total} bad 0", lines
    # over what is there already, also over a file that is marked as read only
    os.chmod(b.path("out\\single.txt"), 0o444)
    write(b.path("out\\docs\\part1\\file0001.txt"), b"old")
    assert b.call("extract", a, b.path("out"))[0] == 0
    same(base, b.path("out"))


def some_files(b):
    started = time.time()
    base, a = tree(b, 1000), b.path("a.furl")
    assert b.by_furl("a", a, os.path.join(base, "docs"), "-q").returncode == 0
    for every in (2, 9, 100):
        out = b.path(f"out{every}")
        assert b.call("extract", a, out, every)[0] == 0
        found = [os.path.join(r, f) for r, _, files in os.walk(out) for f in files]
        listed = [n for i, (n, x) in enumerate(b.listing(a).items()) if i % every == 0 and not x[0] & 16]
        assert sorted(os.path.relpath(f, out) for f in found) == sorted(listed), every
        for f in found:
            assert filecmp.cmp(f, os.path.join(base, os.path.relpath(f, out)), shallow=False), f
    name = "docs\\Привіт, світе ї€ 日本 🐞.txt"
    assert b.call("extract", a, b.path("one"), name)[0] == 0
    with open(b.path("one", name), "rb") as f:
        assert f.read().decode() == "вміст"
    assert not left_over(b.folder)
    return f"{time.time() - started:.1f} s"


def adding_and_deleting(b):
    base, a = tree(b, 20), b.path("a.furl")
    assert b.pack(a, base, ["single.txt"]) == 0
    assert b.pack(a, os.path.join(base, "docs"), names_of(os.path.join(base, "docs"), "part1", "empty"), sub="new\\place") == 0
    there = b.listing(a)
    assert {"single.txt", "new\\place\\empty", "new\\place\\part1\\file0001.txt"} <= there.keys(), there.keys()
    write(os.path.join(base, "single.txt"), b"another text")
    assert b.pack(a, base, ["single.txt"]) == 0
    assert b.listing(a)["single.txt"][1] == 12
    # without paths
    assert b.pack(a, base, ["docs\\part1\\", "docs\\part1\\file0008.txt"], sub="flat", flags=0) == 0
    assert "flat\\file0008.txt" in b.listing(a)
    b.good(a)
    assert b.delete(a, ["new\\*.*", "SINGLE.TXT"]) == 0
    assert set(b.listing(a)) - {"flat"} == {"flat\\file0008.txt"}, b.listing(a)
    b.good(a)
    assert b.delete(a, ["is not there.txt"]) != 0
    b.good(a)


def only_what_was_named(b):
    """Total Commander can be told to leave some files out: then the folder must not bring them along."""
    base, a = tree(b, 20), b.path("a.furl")
    names = [n for n in names_of(base, "docs") if not n.endswith("big.bin") and "part2\\" not in n]
    assert b.pack(a, base, names + ["docs\\part2\\"]) == 0
    there = b.listing(a)
    assert "docs\\big.bin" not in there and not any(n.startswith("docs\\part2\\") for n in there), there.keys()
    assert there["docs\\part2"][0] == 16 and "docs\\part1\\file0001.txt" in there, there["docs\\part2"]


def moving(b):
    base, a = tree(b, 30), b.path("a.furl")
    keep = b.path("copy")
    shutil.copytree(base, keep)
    held = open(os.path.join(base, "docs\\part1\\file0001.txt"), "r+b")  # somebody is writing to it
    r = b.pack(a, base, names_of(base, "docs", "single.txt"), flags=PATHS | MOVE)
    held.close()
    left = [os.path.relpath(os.path.join(r_, f), base) for r_, _, files in os.walk(base) for f in files]
    assert r == END["read"] and left == ["docs\\part1\\file0001.txt"], (r, left)
    b.good(a)
    assert b.call("extract", a, b.path("out"))[0] == 0
    os.makedirs(b.path("out\\docs\\empty"), exist_ok=True)
    same(keep, b.path("out"))
    # nothing goes if there is no archive in the end
    write(b.path("in2\\x.txt"), b"x")
    assert b.pack(b.path("no such folder\\a.furl"), b.path("in2"), ["x.txt"], flags=PATHS | MOVE) != 0
    assert os.path.exists(b.path("in2\\x.txt"))


def passwords(b):
    base, a = tree(b, 20), b.path("a.furl")
    assert b.by_furl("a", a, os.path.join(base, "docs"), "-p", "таємниця", "-q").returncode == 0
    assert b.call("list", a)[0] == END["aborted"]  # nobody there who could be asked
    assert b.call("list", a, password="wrong")[0] == END["aborted"]
    assert b.call("extract", a, b.path("out"), password="таємниця")[0] == 0
    assert b.pack(a, base, ["single.txt"], password="таємниця") == 0
    assert b.pack(a, base, ["single.txt"]) == END["aborted"]
    assert "single.txt" in b.listing(a, password="таємниця")
    b.good(a, "-p", "таємниця")
    assert b.delete(a, ["docs\\*.*"], password="таємниця") == 0
    assert b.listing(a, password="таємниця").keys() == {"single.txt"}
    # a file that is to be encrypted does not go into an archive that is not
    plain = b.path("plain.furl")
    assert b.pack(plain, base, ["single.txt"]) == 0
    assert b.pack(plain, base, names_of(base, "docs"), flags=PATHS | ENCRYPT) == END["not_supported"]
    assert b.listing(plain).keys() == {"single.txt"}
    # a password that is remembered from another archive of that name does no harm, and nobody believes that it was used
    assert b.pack(plain, base, ["docs\\big.bin"], password="old") == 0
    assert b.listing(plain, password="old").keys() == {"single.txt", "docs\\big.bin"}
    assert b.delete(plain, ["docs\\big.bin"], password="old") == 0
    b.good(plain)
    # without an answer to the question for the new password there is no archive
    assert b.pack(b.path("new.furl"), base, ["single.txt"], flags=PATHS | ENCRYPT) == END["aborted"]
    assert not os.path.exists(b.path("new.furl"))


def damage(b):
    base, a = tree(b, 200), b.path("a.furl")
    assert b.by_furl("a", a, os.path.join(base, "docs"), "-1", "-q").returncode == 0
    with open(a, "r+b") as f:
        f.seek(2000)
        f.write(b"damage" * 5)
    r, lines = b.call("extract", a, b.path("out"))
    bad = {l.split("\t")[1] for l in lines if l.startswith("error")}
    there = {n for n, x in b.listing(a).items() if not x[0] & 16}
    assert r == END["bad_data"] and bad and bad < there, (r, len(bad), len(there))
    for n in there - bad:
        assert filecmp.cmp(b.path("out", n), os.path.join(base, n), shallow=False), n
    for n in bad:
        assert not os.path.exists(b.path("out", n)), n
    r, lines = b.call("test", a)
    assert {l.split("\t")[1] for l in lines if l.startswith("error")} == bad, r
    assert not left_over(b.folder)
    write(b.path("no.furl"), b"this is no archive at all")
    assert b.call("list", b.path("no.furl"))[0] == END["unknown"]
    with open(a, "rb") as f:
        write(b.path("half.furl"), f.read(5000))
    assert b.call("list", b.path("half.furl"))[0] in (END["bad_archive"], END["unknown"])
    assert b.call("list", b.path("is not there.furl"))[0] == 15


def cancelling(b):
    base = b.path("in")
    rnd = random.Random(7)
    for i in range(6):
        write(os.path.join(base, f"big{i}.bin"), rnd.randbytes(1 << 20) * 60)
    a, names = b.path("a.furl"), [f"big{i}.bin" for i in range(6)]
    assert b.pack(a, base, names, stop=2) == END["aborted"]
    assert not os.path.exists(a) and [x for x in os.listdir(b.folder) if x not in ("in", "list.txt")] == []
    assert b.pack(a, base, names) == 0
    size = os.path.getsize(a)
    write(os.path.join(base, "more.bin"), rnd.randbytes(150 << 20))
    assert b.pack(a, base, ["more.bin"], stop=1) == END["aborted"]
    assert os.path.getsize(a) == size
    b.good(a)
    r, lines = b.call("extract", a, b.path("out"), stop=1)
    assert r == END["aborted"], lines
    assert not left_over(b.folder)


def kinds(b):
    base, a = tree(b, 10), b.path("a.furl")
    assert b.by_furl("a", a, os.path.join(base, "docs"), "-q").returncode == 0
    own = b.path("self.furl.exe")
    assert b.by_furl("a", own, os.path.join(base, "docs"), "-q").returncode == 0
    for file, yes in [(a, 1), (own, 1), (b.furl, 0), (os.path.join(base, "single.txt"), 0), (b.path("nothing"), 0)]:
        assert b.call("handles", file)[0] == yes, file
    assert b.listing(own).keys() == b.listing(a).keys()
    # an archive that keeps versions: a new file makes another version
    v = b.path("v.furl")
    assert b.by_furl("s", v, os.path.join(base, "docs"), "-q").returncode == 0
    assert b.pack(v, base, ["single.txt"]) == 0
    assert "single.txt" in b.listing(v)
    assert "single.txt" not in b.by_furl("l", v, "-v", "1").stdout.decode()
    # another kind of archive is not for this plugin, whatever its name
    assert b.by_furl("a", b.path("z.zip"), os.path.join(base, "single.txt"), "-q").returncode == 0
    os.rename(b.path("z.zip"), b.path("z.furl"))
    assert b.call("list", b.path("z.furl"))[0] == END["unknown"]
    assert b.call("caps")[0] == 1 + 2 + 4 + 8 + 16 + 64 + 128 + 512


def other_kinds(b):
    """What the plugin makes when somebody gives it other extensions as well. Names in Ukrainian and Japanese are in all of them: on Windows 10 that takes 7z.dll."""
    base = tree(b, 60)
    os.remove(os.path.join(base, "docs\\big.bin"))
    names = names_of(base, "docs", "single.txt")
    for kind in ("7z", "zip", "tar", "tar.gz", "tar.bz2", "tar.xz", "tar.zst"):
        a, out = b.path("звіт." + kind), b.path("out " + kind)
        made = b.pack(a, base, names)
        if kind == "tar.zst" and made == END["not_supported"]:  # that takes Windows 11
            assert not os.path.exists(a)
            continue
        assert made == 0, kind
        b.good(a)
        there = b.listing(a)
        assert "docs\\Привіт, світе ї€ 日本 🐞.txt" in there and "single.txt" in there, (kind, there.keys())
        assert b.call("extract", a, out)[0] == 0, kind
        os.makedirs(os.path.join(out, "docs\\empty"), exist_ok=True)
        same(base, out, times=False)
        assert b.call("test", a)[0] == 0, kind
        assert b.pack(a, os.path.join(base, "docs"), ["part1\\file0001.txt"], sub="ще") == 0, kind
        assert b.delete(a, ["single.txt", "docs\\part2\\*.*"]) == 0, kind
        there = b.listing(a)
        assert "single.txt" not in there and "ще\\part1\\file0001.txt" in there and not any(n.startswith("docs\\part2\\") for n in there), (kind, there.keys())
        b.good(a)
        moved = b.path("move " + kind)
        shutil.copytree(base, moved)
        assert b.pack(b.path("moved." + kind), moved, names, flags=PATHS | MOVE) == 0, kind
        assert not [f for _, _, files in os.walk(moved) for f in files], kind
        b.good(b.path("moved." + kind))
    for kind in ("7z", "zip"):
        a = b.path("locked." + kind)
        assert b.by_furl("a", a, os.path.join(base, "docs"), "-p", "таємниця", "-q").returncode == 0
        assert b.call("extract", a, b.path("open " + kind), password="таємниця")[0] == 0, kind
        assert b.call("extract", a, b.path("shut " + kind), password="wrong")[0] != 0, kind
    # what cannot be made is refused, and nothing is left behind
    assert b.pack(b.path("a.rar"), base, ["single.txt"]) == END["not_supported"]
    assert not os.path.exists(b.path("a.rar"))
    assert not left_over(b.folder)


def levels(b):
    base = tree(b, 100)
    sizes = {}
    for level in range(5):
        ini, a = b.path(f"{level}.ini"), b.path(f"{level}.furl")
        write(ini, f"[Furl]\r\nLevel={level}\r\n".encode())
        assert b.pack(a, base, names_of(base, "docs"), ini=ini) == 0
        want = [b"store", b"fast", b"balanced", b"maximum", b"ultra"][level]
        assert want in b.by_furl("i", a).stdout, b.by_furl("i", a).stdout
        sizes[level] = os.path.getsize(a)
        assert b.call("extract", a, b.path(f"out{level}"))[0] == 0
        os.makedirs(b.path(f"out{level}\\docs\\empty"), exist_ok=True)
        same(os.path.join(base, "docs"), b.path(f"out{level}\\docs"))
    assert sizes[0] > sizes[1] > sizes[2] > sizes[4], sizes
    # other kinds know nothing beyond "maximum", which is no reason to refuse
    assert b.pack(b.path("4.zip"), base, names_of(base, "docs"), ini=b.path("4.ini")) == 0


def unpacking_themselves(b):
    """With its mark "Create self extracting archive" Total Commander gives the name ".exe"."""
    base = tree(b, 40)
    names = names_of(base, "docs", "single.txt")
    def alone(program, out, *more):
        return subprocess.run([program, "-s", "-o", out, *more], timeout=60).returncode
    for name in ("photos.exe", "фото.furl.exe"):
        a, out = b.path(name), b.path("out of " + name)
        assert b.pack(a, base, names) == 0, name
        assert alone(a, out) == 0
        same(base, out)
        assert b.call("handles", a)[0] == 1 and b.call("test", a)[0] == 0
        # it can be changed, and still does it
        write(b.path("in2\\more.txt"), b"more")
        assert b.pack(a, b.path("in2"), ["more.txt"]) == 0
        assert b.delete(a, ["docs\\*.*"]) == 0
        assert alone(a, out + " again") == 0 and sorted(os.listdir(out + " again")) == ["more.txt", "single.txt"]
    # with a password nobody gets in without it
    a = b.path("locked.exe")
    assert b.by_furl("a", a, os.path.join(base, "single.txt"), "-p", "таємниця", "-q").returncode == 0
    assert alone(a, b.path("shut")) != 0 and alone(a, b.path("open"), "-p", "таємниця") == 0
    assert b.pack(a, base, names, password="таємниця") == 0 and alone(a, b.path("open2"), "-p", "таємниця") == 0
    same(base, b.path("open2"))
    # an ordinary program of that name is not touched
    b_exe = b.path("program.exe")
    shutil.copyfile(b.host, b_exe)
    assert b.pack(b_exe, base, ["single.txt"]) != 0 and filecmp.cmp(b_exe, b.host, shallow=False)


def moving_into_a_damaged_archive(b):
    """The originals stay if anything in the archive cannot be read, also if that was so before."""
    base, a = tree(b, 60), b.path("a.furl")
    assert b.by_furl("a", a, os.path.join(base, "docs"), "-1", "-q").returncode == 0
    with open(a, "r+b") as f:
        f.seek(2000)
        f.write(b"damage" * 5)
    write(b.path("in2\\precious.txt"), b"the only copy")
    r = b.pack(a, b.path("in2"), ["precious.txt"], flags=PATHS | MOVE)
    assert r != 0 and os.path.exists(b.path("in2\\precious.txt")), r


def a_file_and_a_folder_of_one_name(b):
    a = b.path("a.furl")
    write(b.path("one\\notes"), b"a file")
    write(b.path("two\\notes\\in it.txt"), b"in a folder")
    for gone, left in (("notes\\*.*", {"notes"}), ("notes", {"notes", "notes\\in it.txt"})):
        assert b.pack(a, b.path("one"), ["notes"]) == 0
        assert b.pack(a, b.path("two"), ["notes\\", "notes\\in it.txt"]) == 0
        there = {n for n, x in b.listing(a).items() if not x[0] & 16}
        assert there == {"notes", "notes\\in it.txt"}, there
        assert b.delete(a, [gone]) == 0
        there = b.listing(a)
        files = {n for n, x in there.items() if not x[0] & 16}
        assert files == left - ({"notes"} if gone == "notes" else set()), (gone, there)
        b.good(a)
        os.remove(a)


def long_names_and_many_files(b):
    base = b.path("in")
    deep = "d" + "\\папка з довгою назвою" * 14
    write("\\\\?\\" + os.path.join(base, deep, "file.txt"), b"deep")
    for i in range(6000):
        write(os.path.join(base, f"many\\{i // 500}\\{i}.txt"), b"%d" % i)
    a = b.path("a.furl")
    assert b.by_furl("a", a, os.path.join(base, "many"), os.path.join(base, "d"), "-q").returncode == 0
    start = time.time()
    assert b.call("extract", a, b.path("out"))[0] == 0
    took = time.time() - start
    count = sum(len(f) for _, _, f in os.walk(b.path("out", "many")))
    assert count == 6000, count
    with open("\\\\?\\" + b.path("out", deep, "file.txt"), "rb") as f:
        assert f.read() == b"deep"
    assert took < 40, took
    return f"6,000 files in {took:.1f} s"


def at_the_same_time(b):
    """Two windows add something to one archive: both are in there, or one is told that it was not done."""
    base, a = tree(b, 40), b.path("a.furl")
    assert b.pack(a, base, ["single.txt"]) == 0
    def one(i):
        write(b.path(f"w{i}\\new{i}.bin"), random.Random(i).randbytes(20 << 20))
        with open(b.path(f"list{i}.txt"), "w") as f:
            f.write(f"new{i}.bin")
        return b.call("pack", a, "-", b.path(f"w{i}"), b.path(f"list{i}.txt"), PATHS)[0]
    with ThreadPoolExecutor(3) as pool:
        results = list(pool.map(one, range(3)))
    there = b.listing(a)
    assert results.count(0) >= 1 and "single.txt" in there, results
    for i, r in enumerate(results):
        assert (r == 0) == (f"new{i}.bin" in there), (i, results, there.keys())
    b.good(a)


def finding(b):
    """furlfind.wlx finds what somebody finds who reads the files themselves."""
    base, a = tree(b, 200), b.path("a.furl")
    text = "Перший рядок\r\n    шукай Їжака тут, їжака\r\nкінець"
    for name, code in (("utf8.txt", "utf-8"), ("utf16.txt", "utf-16"), ("old.txt", "cp1251")):
        write(os.path.join(base, "docs\\words", name), text.encode(code))
    write(os.path.join(base, "docs\\far.bin"), bytes(9 << 20) + "їжака".encode() + bytes(5 << 20))
    assert b.by_furl("a", a, os.path.join(base, "docs"), "-q").returncode == 0
    disk = {}
    for r, _, files in os.walk(base):
        for f in files:
            with open(os.path.join(r, f), "rb") as h:
                disk[os.path.relpath(os.path.join(r, f), base)] = h.read()
    disk.pop("single.txt")
    some = max((d for n, d in disk.items() if n.endswith(".txt")), key=len).split()[3].decode()
    for phrase in (some, "e", "a b", "zzzzz"):
        want = {n: d.count(phrase.encode()) for n, d in disk.items() if phrase.encode() in d}
        assert b.window(a, phrase, flags="c")[0] == want, phrase
        assert b.window(a, phrase.upper())[0] == {n: d.lower().count(phrase.encode()) for n, d in disk.items() if phrase.encode() in d.lower()}
        assert b.window(a, phrase, "part2\\*.txt; *.none | *7.txt", "c")[0] == {}  # a mask with a folder is about the whole path
        assert b.window(a, phrase, "docs\\part2\\*.txt | *7.txt", "c")[0] == {n: c for n, c in want.items() if "part2\\" in n and not n.endswith("7.txt")}
    words = "docs\\words\\"
    found, status, lines, _ = b.window(a, "їжака")
    assert found == {words + "utf8.txt": 2, words + "utf16.txt": 2, words + "old.txt": 2, "docs\\far.bin": 1}, found
    for name in ("utf8", "utf16", "old"):
        found, _, lines, _ = b.window(a, "їжака", name + ".*")
        assert found == {f"{words}{name}.txt": 2} and lines.strip() == "2  шукай Їжака тут, їжака", (found, lines)
    assert b.window(a, "їжака", flags="c")[0] == {words + "utf8.txt": 1, words + "utf16.txt": 1, words + "old.txt": 1, "docs\\far.bin": 1}
    # once more in the same window, after the next file of the viewer, and closed or stopped in the middle
    want = b.window(a, "e")[0]
    assert b.window(a, "e", flags="2")[0] == want
    found, _, _, said = b.window(a, "e", flags="n")
    assert found == want and "next 0" in said and "rows 0" in said, said[-4:]
    b.window(a, "e", flags="x")
    assert b.window(a, "e", flags="s")[0].items() <= want.items()
    # nobody types the password here: nothing is found, and nothing waits
    assert b.by_furl("a", b.path("p.furl"), os.path.join(base, "docs"), "-q", "-p", "secret").returncode == 0
    assert b.window(b.path("p.furl"), "e")[0] == {}
    assert b.window(b.path("is not there.furl"), "e")[0] == {}
    # what is damaged is lost, and the rest is found
    with open(a, "r+b") as f:
        f.seek(os.path.getsize(a) // 2)
        x = f.read(1)
        f.seek(-1, 1)
        f.write(bytes([x[0] ^ 85]))
    assert b.by_furl("t", a, "-q").returncode != 0
    found = b.window(a, "їжака")[0]
    assert found and found.items() <= {words + "utf8.txt": 2, words + "utf16.txt": 2, words + "old.txt": 2, "docs\\far.bin": 1}.items(), found


TESTS = [everyday, some_files, adding_and_deleting, only_what_was_named, moving, passwords, damage, cancelling, kinds, other_kinds, unpacking_themselves, levels, moving_into_a_damaged_archive, a_file_and_a_folder_of_one_name, at_the_same_time, long_names_and_many_files, finding]


def remove(folder):
    def again(f, path, _):
        os.chmod(path, 0o666)
        f(path)
    shutil.rmtree("\\\\?\\" + folder, onerror=again)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--plugin", required=True)
    p.add_argument("--furl", required=True)
    p.add_argument("--only")
    a = p.parse_args()
    a.plugin, a.furl = os.path.abspath(a.plugin), os.path.abspath(a.furl)
    top = tempfile.mkdtemp(prefix="furl-tc-")

    def one(job):
        test, bits = job
        folder = os.path.join(top, f"{test.__name__}{bits}")
        os.mkdir(folder)
        start = time.time()
        try:
            said = test(Bench(a, bits, folder)) or ""
            return True, f"ok      {bits} {test.__name__:28}{time.time() - start:5.1f} s  {said}"
        except Exception:
            return False, f"FAILED  {bits} {test.__name__}\n{traceback.format_exc()[-1800:]}"
    jobs = [(t, bits) for t in TESTS if not a.only or a.only in t.__name__ for bits in (64, 32)]
    with ThreadPoolExecutor(6) as pool:
        results = list(pool.map(one, jobs))
    for _, text in results:
        print(text)
    try:
        remove(top)
    except OSError as e:
        print("not removed:", e)
    bad = sum(not ok for ok, _ in results)
    print(f"{len(results) - bad} of {len(results)} passed")
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
