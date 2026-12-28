"""Offline privacy checks for a staged tree, a source bundle or outgoing Git history."""
import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import zipfile

MANIFEST = "Tools/source-files.txt"
IMAGES = "Tools/reviewed-images.sha256"
FISH = "Tools/reviewed-fish.sha256"
REQUIRED = {MANIFEST, IMAGES, "Tools/check-source.py", "README.md", "RIGHTS.md",
            "Package.swift", ".gitignore", "build.sh"}
ALLOWED = re.compile(
    r"\.gitattributes|\.gitignore|\.swift-format|Package\.swift|(?:README|RIGHTS)\.md|build\.sh"
    r"|Docs/[\w-]+\.(?:md|png)|(?:Sources|Tests)/\w+/\w+\.swift"
    r"|Sources/CSQLite/(?:shim\.h|module\.modulemap)"
    r"|Resources/Fish/[一-鿿-]+\.mov"
    r"|Resources/Gemini/[0-9]{1,2}\.webp"
    r"|Resources/(?:(?:Orange|Bell|薄荷啾/\w+)\.png|Info\.plist|Credits\.txt|PrivacyInfo\.xcprivacy)"
    r"|Tools/(?:[\w-]+\.(?:swift|sh)|T3Fixture/(?:provider\.cjs|check\.sh)|source-files\.txt"
    r"|check-source\.py|reviewed-(?:images|fish)\.sha256)"
    r"|Integrations/Orca/(?:main\.mjs|main\.test\.ts|orca-plugin\.json)"
)
PRIVATE = {"Docs/验收记录.md", "Docs/发布与回退.md", "Tools/install-local-media.sh"}
RULES = {
    "local path": r"/(?:Users|home|Volumes)/[^/\s\"'<>|)]+/|/(?:private/)?var/folders/|[A-Z]:\\Users\\",
    "email": r"[\w.+-]+@(?!(?:users\.)?noreply\.github\.com\b)(?:[\w-]+\.)+[a-z]{2,}\b",
    "key": r"-----BEGIN [\w ]*PRIVATE KEY-----|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b",
    "token": r"\b(?:gh[pousr]_|github_pat_|sk-(?:proj-|ant-)?|xox[baprs]-)[\w-]{20,}"
             r"|\beyJ[\w-]{12,}\.[\w-]{8,}\.[\w-]{8,}|Bearer\s+[\w./+=-]{16,}",
    "credentials": r"(?:password|passwd|api[_-]?key|access[_-]?token|secret|client[_-]?secret)"
                   r"""["']?\s*[:=]\s*["']?[\w+/=.-]{12,}|https?://[^\s/\"']+:[^\s/\"']+@""",
}
PATTERNS = {label: re.compile(pattern, re.I) for label, pattern in RULES.items()}


def require(ok, reason):
    if not ok:
        raise SystemExit("PetBell privacy check failed: " + reason)


def git(*args, data=None):
    return subprocess.check_output(["git", "--no-replace-objects", *args], input=data)


def check_text(text, name):
    require("\0" not in text, "binary data in " + name)
    for label, pattern in PATTERNS.items():
        hit = pattern.search(text)
        if hit:
            line = text.count("\n", 0, hit.start()) + 1
            require(False, f"{label} in {name} at line {line} (value hidden)")


def check_notices(files):
    credits = files["Resources/Credits.txt"]
    # Hash only each verbatim upstream notice, not the editable surrounding credits.
    for author, digest in (
        (b"jiangnanquan", "c3a14cb0d09b6b3bf97c05c1350b2cc678a6498bb80d1c2fea48b2d96b9530b7"),
        (b"PC2005-cloud", "22757dc9c895b2729a2fc684d227cadfb54d5af3dd300029926839e8c4e269ce"),
    ):
        start = credits.find(b"MIT License\n\nCopyright (c) 2026 " + author + b"\n")
        end = b"OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE\nSOFTWARE.\n"
        pos = credits.find(end, start)
        require(start >= 0 and pos >= start and
                hashlib.sha256(credits[start:pos + len(end)]).hexdigest() == digest,
                "missing or modified MIT notice for " + author.decode())
    require(b"creativecommons.org/licenses/by-nc-sa/4.0/" in credits and
            b"@ZipZipPipe" in credits and "@上善无形".encode() in credits,
            "missing character attribution or CC BY-NC-SA 4.0 link")


def check_tree(files, *, historical=False):
    require(REQUIRED <= files.keys(), "missing required source files")
    if not historical:
        require("Resources/Credits.txt" in files, "missing third-party notices")
        check_notices(files)
    paths = files[MANIFEST].decode().splitlines()
    require(len(paths) == len(set(paths)) and set(paths) == files.keys(),
            "files differ from Tools/source-files.txt, review staged paths and manifest")
    images, fish = [], []
    for name in paths:
        require(ALLOWED.fullmatch(name) and name not in PRIVATE, "unapproved source path")
        data = files[name]
        if name.endswith(".mov"):
            require(data[4:8] == b"ftyp" and len(data) <= 2500000, "invalid fish clip")
            fish.append(hashlib.sha256(data).hexdigest() + "  " + Path(name).name)
        elif name.endswith((".png", ".webp")):
            if name.endswith(".png"):
                require(data.startswith(b"\x89PNG\r\n\x1a\n"), "invalid PNG")
            else:
                require(data[:4] == b"RIFF" and data[8:12] == b"WEBP", "invalid WebP")
            images.append(hashlib.sha256(data).hexdigest() + "  " + name)
        else:
            check_text(data.decode(), name)
    # Ancestors before the first bundled movies have neither clips nor a checksum list.
    # Staged trees, source archives and all pushed tips always require the complete pack.
    if not historical or fish or FISH in files:
        require(FISH in files and len(fish) == 15 and fish == files[FISH].decode().splitlines(),
                "unexpected or modified fish clips")
    require(images == files[IMAGES].decode().splitlines(),
            "image changed, review visible content and metadata before updating image hashes")


def check_git_tree(tree, *, historical=False):
    objects = {}
    for entry in git("ls-tree", "-rz", tree).split(b"\0")[:-1]:
        meta, path = entry.split(b"\t", 1)
        mode, kind, oid = meta.split()
        require(kind == b"blob" and mode == (b"100755" if path.endswith(b".sh") else b"100644"),
                "symlink, submodule or unexpected executable mode")
        objects[path.decode()] = oid
    batch = git("cat-file", "--batch", data=b"\n".join(objects.values()) + b"\n")
    contents, offset = {}, 0
    for path, oid in objects.items():
        end = batch.index(b"\n", offset)
        actual, kind, size = batch[offset:end].split()
        require(actual == oid and kind == b"blob", "invalid object")
        offset = end + 1 + int(size)
        contents[path] = batch[end + 1:offset]
        offset += 1
    check_tree(contents, historical=historical)


def check_identity(line):
    require(re.search(r"<[a-z0-9+-]+@users\.noreply\.github\.com> \d+ [+-]\d{4}$", line, re.I),
            "use a GitHub noreply address for author and committer")


def check_push():
    tips = []
    for line in sys.stdin:
        local, oid, remote, _ = line.split()
        if not oid.strip("0"):
            continue
        check_text(local + "\n" + remote, "ref name")
        if git("cat-file", "-t", oid).strip() == b"tag":
            tag = git("cat-file", "tag", oid).decode()
            require("\ntype commit\n" in tag.split("\n\n", 1)[0], "only commit tags supported")
            check_text(tag, "tag")
        tips.append(git("rev-parse", "--verify", oid + "^{commit}").strip())
    if not tips:
        return
    require(git("rev-parse", "--is-shallow-repository").strip() == b"false",
            "full history required for push checks")
    seen = set()
    for rev in git("rev-list", "--stdin", data=b"\n".join(tips) + b"\n").splitlines():
        commit = git("cat-file", "commit", rev).decode()
        headers, message = commit.split("\n\n", 1)
        for line in headers.splitlines():
            if line.startswith(("author ", "committer ")):
                check_identity(line)
        check_text(message, "commit " + rev[:10].decode())
        tree = headers.splitlines()[0].split()[1]
        if tree not in seen or rev in tips:
            check_git_tree(tree, historical=rev not in tips)
            seen.add(tree)


def install():
    hooks = Path(git("rev-parse", "--git-path", "hooks").decode().strip())
    require(subprocess.run(["git", "config", "--get", "core.hooksPath"],
                           stdout=subprocess.DEVNULL).returncode == 1,
            "existing core.hooksPath detected, integrate checks manually")
    hooks.mkdir(parents=True, exist_ok=True)
    plans = {}
    for name, args in (("pre-commit", "--staged"), ("commit-msg", '--message "$1"'), ("pre-push", "--push")):
        path = hooks / name
        script = "#!/bin/sh\nexec /usr/bin/xcrun python3 -I Tools/check-source.py " + args + "\n"
        require(not path.is_symlink() and (not path.exists() or path.read_text() == script),
                "existing hook will not be overwritten")
        plans[path] = script
    for path, script in plans.items():
        if not path.exists():
            with path.open("x") as f:
                f.write(script)
        path.chmod(0o755)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    for mode in ("staged", "install", "push"):
        group.add_argument("--" + mode, action="store_true")
    group.add_argument("--message", type=Path)
    group.add_argument("--archive", type=Path)
    args = parser.parse_args()
    if args.install:
        install()
    elif args.archive:
        # Check the bytes actually distributed, excluding filesystem sidecars on network volumes.
        with zipfile.ZipFile(args.archive) as archive:
            require(not archive.comment, "unexpected ZIP comment")
            files = {}
            for info in archive.infolist():
                name = info.filename.removeprefix("PetBell/")
                expected_mode = 0o100755 if name.endswith(".sh") else 0o100644
                require(info.filename == "PetBell/" + name and name not in files
                        and (info.external_attr >> 16) == expected_mode
                        and not info.extra and not info.comment, "unexpected ZIP entry or metadata")
                files[name] = archive.read(info)
            check_tree(files)
    elif args.push:
        check_push()
    elif args.message:
        check_text(args.message.read_text(), "commit message")
    else:
        for role in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"):
            check_identity(git("var", role).decode().strip())
        check_git_tree(git("write-tree").strip())
    print("PetBell Git checks installed" if args.install else "PetBell privacy check passed")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile):
        raise SystemExit("PetBell privacy check failed: unreadable source, Git object or configuration")
