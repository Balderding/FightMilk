"""Makes the public snapshot of FightMilk in work/pub (its own git repo, remote = GitHub).

- takes only what git tracks at HEAD (keys/, work/, release/ and ledgers are never tracked)
- refuses to run with uncommitted changes
- scans every file for e-mail addresses, keys, passwords and private files; stops on any hit
  (binary files too, by their printable strings; there a build-PC path is a hit as well)
- also checks the owner's private name via work/name_guard.py (kept out of git); without it, exit 2
- commits as the GitHub no-reply address, dated in UTC (+0000) so no local time zone shows
Run: python -I tools/export_public.py "message"   (then push from work/pub)
"""
import datetime, io, os, pathlib, re, subprocess, sys, tarfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
PUB = ROOT / "work" / "pub"
EMAIL = "51464052+Balderding@users.noreply.github.com"
msg = sys.argv[1] if len(sys.argv) > 1 else "Snapshot"


def git(*a, cwd=ROOT):
    return subprocess.run(["git", *a], cwd=cwd, capture_output=True, text=True, check=True).stdout


if git("status", "--porcelain").strip():
    sys.exit("uncommitted changes - commit first")

BAD_NAMES = re.compile(r"\.(jks|keystore|p12|gguf|exe|dll|so|apk|zip)$|(^|/)(keys|work|release|\.superpowers)/|(^|/)test/failures/|key\.properties|local\.properties", re.I)
NOTES = re.compile(r"(^|/)HANDOFF[^/]*\.md$")  # session notes (case-sensitive: "handoff.dart" is the feature)
BAD_TEXT = [
    (re.compile(r"[A-Za-z0-9._%+-]+@(gmail|yahoo|hotmail|outlook)\.[a-z]+", re.I), "e-mail address"),
    (re.compile("tre" + "nss", re.I), "personal handle"),
    (re.compile(r"sk-ant-[A-Za-z0-9_-]{10,}"), "Anthropic key"),
    (re.compile(r"sk-[A-Za-z0-9]{32,}"), "API key"),
    (re.compile(r"AIza[0-9A-Za-z_-]{30,}"), "Google key"),
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "private key"),
    (re.compile(r'(store|key)Password\s*=\s*"[^"]{6,}"'), "password"),
    (re.compile(r"^(store|key)Password=\S{6,}", re.M), "password"),
    (re.compile(r'"seed"\s*:\s*"[A-Za-z0-9+/=]{20,}"'), "pack signing seed"),
]

# binary files (.pyc, .db, .png, .wav ...) are read too, as their printable strings (ASCII and UTF-16)
BIN_TEXT = BAD_TEXT + [
    (re.compile(r"\b[A-Za-z]:[\\/](?:Users|appsnotonc|code\.projects|tools|workout-app|llm|keys)|appsnotonc|code\.projects", re.I), "build-PC path"),
]


def strings(body):
    runs = [x.decode("ascii") for x in re.findall(rb"[\x20-\x7e]{4,}", body)]
    runs += [x.decode("utf-16-le") for x in re.findall(rb"(?:[\x20-\x7e]\x00){4,}", body)]
    return "\n".join(runs)


# the owner's private name check lives in work/ (never exported); without it nothing is exported (exit 2)
try:
    import importlib.util
    _spec = importlib.util.spec_from_file_location("name_guard", ROOT / "work" / "name_guard.py")
    _guard = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(_guard)
    NAME_RX = _guard.name_regexes(_guard.private_names())  # exits 2 itself when it cannot derive the name
except (OSError, AttributeError, ImportError) as e:
    print(f"NAME GUARD missing ({type(e).__name__}) - FAIL CLOSED, nothing exported")
    sys.exit(2)
BAD_TEXT += [(rx, "private name") for rx in NAME_RX]
BIN_TEXT += [(rx, "private name") for rx in NAME_RX]

data = subprocess.run(["git", "archive", "--format=tar", "HEAD"], cwd=ROOT, capture_output=True, check=True).stdout
tar = tarfile.open(fileobj=io.BytesIO(data))
members = [m for m in tar.getmembers() if m.isfile()]
problems = []
for m in members:
    if BAD_NAMES.search(m.name) or NOTES.search(m.name):
        problems.append(f"{m.name}: file type/place not allowed")
        continue
    body = tar.extractfile(m).read()
    try:
        text, checks, kind = body.decode("utf-8"), BAD_TEXT, ""
    except UnicodeDecodeError:
        text, checks, kind = strings(body), BIN_TEXT, " (in a binary file)"
    for rx, what in checks:
        if rx.search(text):
            problems.append(f"{m.name}: {what}{kind}")
if problems:
    print("\n".join(problems))
    sys.exit("SCAN FAILED - nothing exported")

PUB.mkdir(parents=True, exist_ok=True)
if not (PUB / ".git").exists():
    git("init", "-q", "-b", "main", cwd=PUB)
git("config", "user.name", "balderding", cwd=PUB)
git("config", "user.email", EMAIL, cwd=PUB)
# sync: overwrite what HEAD has, drop tracked files HEAD no longer has; build output is left alone
keep = {m.name for m in members}
for f in git("ls-files", cwd=PUB).splitlines():
    if f not in keep:
        (PUB / f).unlink(missing_ok=True)
tar.extractall(PUB, members=members)
git("add", "-A", cwd=PUB)
if not git("status", "--porcelain", cwd=PUB).strip():
    print("nothing changed")
    sys.exit(0)
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S+0000")
env = dict(os.environ, TZ="UTC", GIT_AUTHOR_DATE=now, GIT_COMMITTER_DATE=now)
subprocess.run(["git", "commit", "-q", "-m", msg], cwd=PUB, env=env, capture_output=True, text=True, check=True)
zones = git("log", "-1", "--format=%ai|%ci", cwd=PUB).strip()
if any(not z.endswith("+0000") for z in zones.split("|")):
    sys.exit(f"commit carries a local time zone ({zones}) - not UTC; do not push")
print(f"scanned {len(members)} files, clean; committed in {PUB}: {git('log', '--oneline', '-1', cwd=PUB).strip()}")
