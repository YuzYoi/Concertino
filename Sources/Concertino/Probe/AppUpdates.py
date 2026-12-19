"""Manual checks for the private checkout. Only an explicit install may build code."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from urllib.request import getproxies

REPO = "idealstarry/Concertino"
APP_ID = "io.github.idealstarry.concertino"
GIT = "/usr/bin/git"
SIGN = "/usr/bin/codesign"
GH = next((p for p in ("/opt/homebrew/bin/gh", "/usr/local/bin/gh")
           if os.access(p, os.X_OK)), None)
SHA = re.compile(r"[0-9a-f]{40}")
VERSION = re.compile(r"(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}")


class UpdateError(Exception):
    pass


def environment():
    # No shell, askpass, inherited repository, untrusted Git filters or token exports.
    env = {key: os.environ[key] for key in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG")
           if key in os.environ}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", GH_HOST="github.com", GH_PROMPT_DISABLED="1",
               GH_NO_UPDATE_NOTIFIER="1", GH_NO_EXTENSION_UPDATE_NOTIFIER="1",
               GIT_TERMINAL_PROMPT="0", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
    # Git and gh launched from Finder don't automatically honor macOS's proxy.
    proxy = getproxies().get("https", "")
    if re.fullmatch(r"http://127\.0\.0\.1:[0-9]{1,5}/?", proxy):
        env["HTTPS_PROXY"] = proxy
    return env


def run(args, *, cwd=None, timeout=20, env=None, discard=False):
    return subprocess.run(args, cwd=cwd or "/", stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL if discard else subprocess.PIPE,
                          stderr=subprocess.PIPE, env=env or environment(), timeout=timeout,
                          check=True).stdout


def api(path, *options):
    if not GH:
        raise UpdateError("needsLogin")
    try:
        return run([GH, "api", "--hostname", "github.com", "repos/" + REPO + "/" + path, *options])
    except subprocess.CalledProcessError as error:
        message = error.stderr.lower()
        if b"rate limit" in message or b"429" in message:
            raise UpdateError("rateLimited")
        if any(s in message for s in (b"gh auth login", b"401", b"403", b"404", b"bad credentials")):
            raise UpdateError("needsLogin")
        raise UpdateError("failed")


def version(data):
    info = plistlib.loads(data)
    if not isinstance(info, dict) or info.get("CFBundleIdentifier") != APP_ID:
        raise UpdateError("failed")
    base, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    if not isinstance(base, str) or not VERSION.fullmatch(base) or not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]{0,8}", build):
        raise UpdateError("failed")
    return tuple(map(int, base.split("."))), int(build)


def target(channel, local):
    if channel == "beta":
        ref, name = "refs/heads/alpha", "alpha"
    elif channel == "stable":
        release = json.loads(api("releases/latest"))
        name = release.get("tag_name")
        if (release.get("draft") is not False or release.get("prerelease") is not False
                or not isinstance(name, str) or not VERSION.fullmatch(name.removeprefix("v"))):
            raise UpdateError("failed")
        ref = "refs/tags/" + name
    else:
        raise UpdateError("failed")
    # Resolve the ref once. The version and later build must be from exactly this commit.
    commit = api("commits/" + name, "--jq", ".sha").decode("ascii").strip()
    if not SHA.fullmatch(commit):
        raise UpdateError("failed")
    data = api("contents/Resources/Info.plist?ref=" + commit, "-H", "Accept: application/vnd.github.raw+json")
    remote = version(data)
    base = ".".join(map(str, remote[0]))
    if channel == "stable" and base != name.removeprefix("v"):
        raise UpdateError("failed")
    # The private release keeps a fixed tag. A channel change never rolls a newer build back.
    newer = remote[0] >= local[0] and remote[1] > local[1]
    status = "available" if newer else "ahead" if remote < local else "current"
    if remote[0] > local[0] and not newer:
        raise UpdateError("failed")
    return dict(status=status, commit=commit, version=base + "-alpha." + str(remote[1])), ref, data


def checkout(root, ref, commit, expected):
    # A new private directory, never the user's branch, working tree, hooks or remotes.
    git = [GIT, "-c", "core.hooksPath=/dev/null", "-c", "credential.helper=",
           "-c", "http.version=HTTP/1.1", "-c", "http.extraHeader=Connection: close",
           "-c", "credential.helper=!" + GH + " auth git-credential", "-c", "http.followRedirects=false"]
    run(git + ["init", "--quiet", "--template="], cwd=root)
    run(git + ["fetch", "--no-tags", "--depth=1", "--no-recurse-submodules",
               "https://github.com/" + REPO + ".git", ref], cwd=root, timeout=100)
    actual = run(git + ["rev-parse", "--verify", "FETCH_HEAD^{commit}"], cwd=root).decode().strip()
    if actual != commit:
        raise UpdateError("changed")
    run(git + ["checkout", "--quiet", "--detach", commit], cwd=root)
    if (root / "Resources/Info.plist").read_bytes() != expected:
        raise UpdateError("changed")


def identity(app, scratch):
    # Reuse only the exact, valid Apple Development leaf of the installed app.
    # The fingerprint is the public certificate selector accepted by codesign.
    import hashlib
    prefix = scratch / "signer"
    run([SIGN, "--verify", "--deep", "--strict", str(app)])
    run([SIGN, "--display", "--extract-certificates=" + str(prefix), str(app)])
    leaf = (scratch / "signer0").read_bytes()
    fingerprint = hashlib.sha1(leaf).hexdigest().upper()
    identities = run(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"])
    if not re.search(rb'\) ' + fingerprint.encode() + rb' "Apple Development: ', identities):
        raise UpdateError("signing")
    return fingerprint


def verify_package(app, fingerprint, expected):
    rule = 'identifier "{}" and anchor apple generic and certificate leaf = H"{}"'
    for path, bundle in [(app, APP_ID), (app / "Contents/Helpers/ConcertinoTUN", APP_ID + ".tun")]:
        run([SIGN, "--verify", "--strict", "--deep", "-R=" + rule.format(bundle, fingerprint), str(path)])
    if (app / "Contents/Info.plist").read_bytes() != expected:
        raise UpdateError("changed")
    run([str(app / "Contents/MacOS/Concertino"), "--check-tun-package"])


def install(app, pid, ref, commit, expected):
    if (pid <= 1 or os.getppid() != pid or app.name != "Concertino.app" or app.parent.name != "build"
            or not (app.parent.parent / ".git").exists()):
        raise UpdateError("stopped")
    with tempfile.TemporaryDirectory(prefix="concertino-update-") as directory:
        scratch = Path(directory).resolve()
        try:
            fingerprint = identity(app, scratch)
        except (OSError, subprocess.SubprocessError):
            raise UpdateError("signing")
        root = scratch / "source"
        root.mkdir(mode=0o700)
        try:
            checkout(root, ref, commit, expected)
            env = environment()
            env["CONCERTINO_SIGN_IDENTITY"] = fingerprint
            env["CONCERTINO_SIGNED_APP"] = str(app)
            run(["/usr/bin/make", "prepare-local"], cwd=root, env=env, timeout=1200, discard=True)
            candidate = root / ".build/local-update/Concertino.app"
            verify_package(candidate, fingerprint, expected)
        except (OSError, subprocess.SubprocessError):
            raise UpdateError("buildFailed")
        if os.getppid() != pid:
            raise UpdateError("stopped")
        # No timeout or output pipes on the owner of the temporary proxy. It
        # may have to keep serving traffic after the initiating app has exited.
        with subprocess.Popen([str(root / ".build/app-checks/RelaunchConcertino"),
                               "--install-from-menu", str(pid), str(app)],
                              cwd=root, env=environment(), start_new_session=True,
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL) as process:
            if process.wait() != 0:
                raise UpdateError("stopped")


def main():
    app = Path(__file__).resolve().parents[3]
    action, channel, *args = sys.argv[1:]
    local = version((app / "Contents/Info.plist").read_bytes())
    result, ref, data = target(channel, local)
    if action == "check" and not args:
        return result
    if action != "install" or len(args) != 2 or result["status"] != "available" or args[0] != result["commit"]:
        raise UpdateError("changed")
    install(app, int(args[1]), ref, result["commit"], data)
    return {"status": "restarted"}


if __name__ == "__main__":
    try:
        reply = main()
    except UpdateError as error:
        reply = {"status": str(error)}
    except Exception:
        # Do not forward git, keychain or network diagnostics to the UI or logs.
        reply = {"status": "failed"}
    print(json.dumps(reply))
