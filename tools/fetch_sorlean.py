"""Fetch SORlean at one release into a folder.

    python3 tools/fetch_sorlean.py <folder> <version>

The Dockerfile (the image a deployment runs) and ./test.sh (the same code on a scratch database) both call this with
the content of SORLEAN_VERSION, so what is tested is what is deployed. A version is a release tag (v0.5.0) or a full
commit id. The folder is replaced only once the whole release has been downloaded and unpacked."""
import io, os, re, shutil, sys, tarfile, time, urllib.request

REPO = "https://github.com/callmefredcom/sorlean"
SKIP = (".mp3", ".mp4")   # recordings kept in the repository, which no server needs


def fetch(dest, version):
    if re.fullmatch(r"v\d+\.\d+\.\d+", version):
        url = f"{REPO}/archive/refs/tags/{version}.tar.gz"
    elif re.fullmatch(r"[0-9a-f]{40}", version):
        url = f"{REPO}/archive/{version}.tar.gz"
    else:
        sys.exit(f"SORLEAN_VERSION must be a release tag like v0.5.0 or a full commit id, not {version!r}")
    data = None
    for attempt in range(1, 5):
        try:
            data = urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "sorlean-starter"}), timeout=120).read()
            break
        except Exception as e:
            if getattr(e, "code", None) == 404:
                sys.exit(f"SORlean {version} does not exist at {REPO} (releases: {REPO}/tags)")
            if attempt == 4:
                sys.exit(f"SORlean {version} could not be downloaded ({type(e).__name__}); nothing was changed")
            time.sleep(3 * attempt)
    dest = os.path.abspath(dest)
    tmp = f"{dest}.tmp-{os.getpid()}"
    shutil.rmtree(tmp, ignore_errors=True)
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        for m in tar.getmembers():   # files and folders only, below the archive's top folder, never outside the folder
            rel = m.name.split("/", 1)[1] if "/" in m.name else ""
            if not rel or not (m.isfile() or m.isdir()) or rel.startswith("/") or ".." in rel.split("/") or rel.endswith(SKIP):
                continue
            out = os.path.join(tmp, rel)
            if m.isdir():
                os.makedirs(out, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(out), exist_ok=True)
            with open(out, "wb") as f:
                f.write(tar.extractfile(m).read())
            os.chmod(out, 0o755 if m.mode & 0o100 else 0o644)
    if not os.path.isfile(os.path.join(tmp, "server", "bootstrap.py")):
        shutil.rmtree(tmp, ignore_errors=True)
        sys.exit(f"the archive of {version} does not look like SORlean (no server/bootstrap.py); nothing was changed")
    with open(os.path.join(tmp, ".sorlean-version"), "w", encoding="utf-8") as f:
        f.write(version + "\n")
    shutil.rmtree(dest, ignore_errors=True)
    os.replace(tmp, dest)
    print(f"SORlean {version} fetched into {dest}", flush=True)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    fetch(sys.argv[1], sys.argv[2].strip())
