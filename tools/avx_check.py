"""Whether the build for processors without AVX2 (.cargo/avx.toml) has all instructions that it needs: every one that the engine asks for by name has to be one of AVX
or older, or stand in base/x86/halves.rs. A missing one compiles all the same, and ends the program on such a processor.

    python tools/avx_check.py

Takes what each of them needs from the sources of Rust's library: rustup component add rust-src
"""
import glob, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HALVES = os.path.join(ROOT, "crates", "furl-engine", "src", "base", "x86", "halves.rs")
GOOD = {"sse", "sse2", "sse3", "ssse3", "sse4.1", "sse4.2", "avx"}
ASKED = {"sha256.rs"}  # asks the processor itself, before it uses them


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def main():
    sysroot = subprocess.run(["rustc", "--print", "sysroot"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    library = glob.glob(os.path.join(glob.escape(sysroot), "lib/rustlib/src/rust/library/stdarch/crates/core_arch/src/x86*/*.rs"))
    if not library:
        sys.exit("The sources of Rust's library are missing: rustup component add rust-src")
    needs = {}
    for path in library:
        for marks, name in re.findall(r"((?:#\[[^\n]*\n)+)pub (?:const |unsafe )*fn (_[a-z0-9_]+)", read(path)):
            features = re.search(r'target_feature\(enable = "([^"]+)"', marks)
            needs[name] = set(features[1].split(",")) if features else set()
    ours = set(re.findall(r"^    (_\w+) = \w+;|\bfn (_\w+)", read(HALVES).split("#[cfg(test)]")[0], re.M))
    ours = {a or b for a, b in ours}
    bad = {}
    for path in glob.glob(os.path.join(ROOT, "crates", "**", "*.rs"), recursive=True):
        if path == HALVES or os.path.basename(path) in ASKED:
            continue
        text = read(path)
        for name in set(re.findall(r"\b_[a-z][a-z0-9_]+\b", text)):
            if not needs.get(name, set()) <= GOOD and (name not in ours or "arch::x86_64::*" in text and "x86" + os.sep + "mod.rs" not in path):
                bad.setdefault(name, []).append(os.path.relpath(path, ROOT))
    for name, where in sorted(bad.items()):
        print(f"{name} needs {','.join(sorted(needs[name] - GOOD))}: {', '.join(where)}")
    print(f"{len(ours)} instructions in halves.rs, " + (f"{len(bad)} missing" if bad else "none missing"))
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
