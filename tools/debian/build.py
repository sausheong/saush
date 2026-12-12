"""Build a Debian guest on Apple Silicon using Saush's own emulator."""

import concurrent.futures
import hashlib
import subprocess
import tarfile
import tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
repo = here.parents[1]
out = repo / "build/debian"
cache = out / "cache"
cache.mkdir(parents=True, exist_ok=True)
base = "https://raw.githubusercontent.com/debuerreotype/docker-debian-artifacts/657d5664bd8e7d6833fa48225b8110774cc17666/trixie/slim/oci/blobs/rootfs.tar.gz"
base_hash = "48fb00926fe468d83ca04ee6775f36350d17e0f328dfcb03aadb5de0c52ae3f6"


def download(name, digest, urls):
    dest = cache / name
    if dest.exists() and hashlib.sha256(dest.read_bytes()).hexdigest() == digest:
        return dest
    for url in urls:
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as tmp:
            path = Path(tmp.name)
        try:
            result = subprocess.run(
                ["curl", "--retry", "2", "-fsSL", url, "-o", path], check=False
            )
            if (
                not result.returncode
                and hashlib.sha256(path.read_bytes()).hexdigest() == digest
            ):
                path.replace(dest)
                return dest
        finally:
            path.unlink(missing_ok=True)
    raise RuntimeError(f"Cannot retrieve verified {name}")


def package(line):
    digest, path = line.split()
    return download(
        Path(path).name,
        digest,
        [
            "https://deb.debian.org/debian/" + path,
            "https://snapshot.debian.org/archive/debian/20261123T000000Z/" + path,
        ],
    )


def run(*args):
    subprocess.run(args, check=True, cwd=repo)


def main():
    build = out / "host"
    if not (build / "build.ninja").exists():
        run("meson", "setup", build, "-Dguest_arch=arm64", "--buildtype=release")
    run("ninja", "-C", build, "ish", "tools/fakefsify")
    source = download("debian.tar.gz", base_hash, [base])
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        packages = list(
            pool.map(package, (here / "packages.sha256").read_text().splitlines())
        )
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        work = Path(tmp)
        stage = work / "stage.tar.gz"
        root = work / "root"
        with (
            tarfile.open(source) as src,
            tarfile.open(stage, "w:gz", compresslevel=1) as dest,
        ):
            for entry in src:
                dest.addfile(entry, src.extractfile(entry) if entry.isfile() else None)
            directory = tarfile.TarInfo("opt/debs")
            directory.type = tarfile.DIRTYPE
            directory.mode = 0o755
            dest.addfile(directory)
            for deb in packages:
                entry = tarfile.TarInfo("opt/debs/" + deb.name)
                entry.size = deb.stat().st_size
                with deb.open("rb") as stream:
                    dest.addfile(entry, stream)
        importer = build / "tools/fakefsify"
        run(importer, stage, root)
        run(
            build / "ish",
            "-f",
            root,
            "/bin/sh",
            "-ec",
            (here / "provision.sh").read_text(),
        )
        exporter = work / "unfakefsify"
        exporter.symlink_to(importer)
        archive = work / "root.tar.gz"
        run(exporter, root, archive)
        with tarfile.open(archive) as tar:
            names = {n.removeprefix("./") for n in tar.getnames()}
            for n in (
                "usr/sbin/init",
                "usr/bin/ssh",
                "usr/local/bin/saush-login",
                "usr/share/perl/5.40.1/Pod",
                "usr/share/perl/5.40.1/pod",
            ):
                if n not in names:
                    raise RuntimeError(f"Missing {n} in exported root")
        archive.replace(out / "root.tar.gz")


if __name__ == "__main__":
    main()
