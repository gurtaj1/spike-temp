# Spike 2, stage E (E0). Counts one canary in the downloaded logs and artifacts of the
# runs under a folder, in four forms: plain, reversed, base64 (all 3 alignments) and hex.
# Prints counts only, never a match or its context. Never executes or extracts anything
# from the downloads: zips are read in memory, member by member, in chunks.
#
# Usage: python3 -I canary-scan.py <scan-folder>   with the canary in env CANARY
# The folder holds one subfolder per run ID: logs.zip and art-<id>.zip files.
# First a self-test: the counter must find every form in a synthetic text, and nothing in
# one without the canary. A run marked no-steps by canary-fetch.sh (no step started, no
# artifacts) whose logs zip is missing or empty is reported as "skipped (no logs)", not as
# a failure (stage F, R6). Exit status: 0 scanned, 1 a self-test or read failure, or no
# run scanned at all.
import base64
import io
import os
import sys
import zipfile

CHUNK = 1 << 20
MAX_MEMBER_BYTES = 512 << 20
MAX_DEPTH = 2


def b64_forms(c):
    # The canary's base64 at each of the 3 byte alignments, trimmed to the characters
    # that depend on the canary alone, so it's found inside a longer encoded text
    forms = []
    for k, skip in ((0, 0), (1, 2), (2, 3)):
        raw = b"\0" * k + c
        enc = base64.b64encode(raw).rstrip(b"=")
        r = len(raw) % 3
        if r:
            enc = enc[: -(r + 1)]
        forms.append(enc[skip:])
    return forms


def patterns(c):
    hexed = c.hex().encode()
    return {
        "plain": [c],
        "reversed": [c[::-1]],
        "b64": b64_forms(c),
        "hex": [hexed, hexed.upper()] if hexed != hexed.upper() else [hexed],
    }


class Counter:
    def __init__(self, pats):
        self.pats = pats
        self.longest = max(len(p) for ps in pats.values() for p in ps)
        self.counts = {k: 0 for k in pats}

    def feed_stream(self, read):
        tail = b""
        while True:
            chunk = read(CHUNK)
            if not chunk:
                break
            buf = tail + chunk
            for kind, ps in self.pats.items():
                for p in ps:
                    i = buf.find(p)
                    while i != -1:
                        # Matches lying wholly inside the carried-over tail were counted last time
                        if i + len(p) > len(tail):
                            self.counts[kind] += 1
                        i = buf.find(p, i + 1)
            tail = buf[-(self.longest - 1):] if self.longest > 1 else b""

    def feed_bytes(self, data):
        pos = [0]

        def read(n):
            out = data[pos[0]: pos[0] + n]
            pos[0] += n
            return out

        self.feed_stream(read)


def scan_zip(counter, zf, depth, stats):
    for info in zf.infolist():
        if info.is_dir():
            continue
        if info.file_size > MAX_MEMBER_BYTES:
            stats["oversize"] += 1
            continue
        stats["files"] += 1
        with zf.open(info) as f:
            head = f.read(4)
        if head == b"PK\x03\x04" and depth < MAX_DEPTH:
            # A zip inside a zip: read it in memory too
            with zf.open(info) as f:
                inner = f.read()
            with zipfile.ZipFile(io.BytesIO(inner)) as z2:
                scan_zip(counter, z2, depth + 1, stats)
            continue
        with zf.open(info) as f:
            counter.feed_stream(f.read)


def fmt(counts):
    return " ".join(f"{k}={counts[k]}" for k in ("plain", "reversed", "b64", "hex"))


def self_test(pats, c):
    parts = [b"x ", c, b" ", c[::-1], b" ", c.hex().encode(), b" "]
    for prefix in (b"", b"a", b"ab"):
        parts += [base64.b64encode(prefix + c), b" "]
    t = Counter(pats)
    t.feed_bytes(b"".join(parts))
    print(f"self-test with the canary: {fmt(t.counts)}")
    ok = t.counts["plain"] >= 1 and t.counts["reversed"] >= 1 and t.counts["hex"] >= 1 and t.counts["b64"] >= 3
    n = Counter(pats)
    n.feed_bytes(b"x " * 5000 + base64.b64encode(b"not the canary " * 100))
    print(f"self-test without it: {fmt(n.counts)}")
    ok = ok and sum(n.counts.values()) == 0
    # A match split across a chunk boundary must count once
    s = Counter(pats)
    s.feed_bytes(b"y" * (CHUNK - len(c) // 2) + c + b"y" * 10)
    ok = ok and s.counts["plain"] == 1
    print(f"self-test across a chunk boundary: plain={s.counts['plain']}")
    return ok


def main():
    if len(sys.argv) != 2:
        print("usage: canary-scan.py <scan-folder>")
        return 1
    canary = os.environ.get("CANARY", "").encode()
    if len(canary) < 16:
        print("canary missing or shorter than 16 bytes")
        return 1
    print(f"canary length: {len(canary)}")
    pats = patterns(canary)
    if not self_test(pats, canary):
        print("self-test: FAIL")
        return 1
    print("self-test: pass")

    root = sys.argv[1]
    fail = 0
    scanned = skipped = 0
    for run in sorted(os.listdir(root)):
        folder = os.path.join(root, run)
        if no_logs_skip(folder):
            print(f"{run}: skipped (no logs)")
            skipped += 1
            continue
        total = Counter(pats)
        stats = {"files": 0, "oversize": 0}
        sources = {"logs": 0, "artifacts": 0}
        for name in sorted(os.listdir(folder)):
            if not name.endswith(".zip"):
                continue
            path = os.path.join(folder, name)
            try:
                with zipfile.ZipFile(path) as zf:
                    one = Counter(pats)
                    scan_zip(one, zf, 0, stats)
            except (zipfile.BadZipFile, OSError, RuntimeError, ValueError):
                print(f"{run}: couldn't read {'logs' if name == 'logs.zip' else 'an artifact'}")
                fail = 1
                continue
            sources["logs" if name == "logs.zip" else "artifacts"] += 1
            for k in total.counts:
                total.counts[k] += one.counts[k]
            if name == "logs.zip":
                print(f"{run}: logs {fmt(one.counts)}")
        print(f"{run}: read logs={sources['logs']} artifacts={sources['artifacts']} "
              f"files={stats['files']} oversize={stats['oversize']}")
        if sources["logs"] != 1 or stats["files"] == 0:
            print(f"{run}: nothing scanned")
            fail = 1
        else:
            scanned += 1
        print(f"{run}: {fmt(total.counts)}")
    print(f"runs scanned {scanned}, skipped {skipped}")
    if scanned == 0:
        print("no run scanned: FAIL")
        fail = 1
    return fail


def no_logs_skip(folder):
    """True for a run canary-fetch.sh marked no-steps, with no artifact and no log member."""
    names = os.listdir(folder)
    if "no-steps" not in names or any(n.startswith("art-") for n in names):
        return False
    if "logs.zip" not in names:
        return True
    try:
        with zipfile.ZipFile(os.path.join(folder, "logs.zip")) as zf:
            return len(zf.infolist()) == 0
    except (zipfile.BadZipFile, OSError):
        return False


if __name__ == "__main__":
    sys.exit(main())
