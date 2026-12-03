"""Upgrade the installation that owns this helper."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


REPO = "aalexlin/rex-native-sim"
NAME = "rex-native-sim"


def fetch_installer(destination):
    url = f"https://github.com/{REPO}/releases/latest/download/install.sh"
    result = subprocess.run(["curl", "-q", "-fsSL", "--proto", "=https", url, "-o", destination])
    if result.returncode:
        if not shutil.which("gh"):
            raise ValueError("Cannot download the latest release. For a private release, sign in with gh or use update --offline DIR.")
        subprocess.run(["gh", "release", "download", "--repo", REPO, "--pattern", "install.sh",
                        "--output", destination, "--clobber"], check=True)


def script_update(root, directory):
    prefix = root.parent.parent
    binary = prefix / "bin" / NAME
    target = Path(os.readlink(binary)) if binary.is_symlink() else Path()
    if len(target.parents) < 3 or target != target.parents[2] / "current/bin" / NAME or target.parents[2].resolve() != root:
        raise ValueError(f"Cannot identify the script-managed command at {binary}")
    # Keep the spelling originally recorded by install.sh (e.g. /var vs /private/var).
    prefix = target.parents[2].parent.parent
    active = os.readlink(root / "current")
    installed = subprocess.check_output([binary, "--version"], text=True).strip()
    with tempfile.TemporaryDirectory() as tmp:
        installer = (directory if directory else Path(tmp)) / "install.sh"
        if not directory:
            fetch_installer(installer)
        match = re.search(r"^version='([0-9]+\.[0-9]+\.[0-9]+)'$", installer.read_text(), re.MULTILINE)
        if not match:
            raise ValueError(f"Unrecognized release installer: {installer}")
        target = match[1]
        if target == installed:
            print(f"{NAME} {installed} is already installed.")
            return
        if tuple(map(int, target.split("."))) < tuple(map(int, installed.split("."))):
            raise ValueError(f"Installed {installed} is newer than release {target}.")
        args = ["sh", str(installer)]
        if directory:
            archive = directory / f"{NAME}-{target}-source.tar.gz"
            if not archive.is_file():
                raise ValueError(f"Missing offline release archive: {archive}")
            args.extend(["--archive", str(archive)])
        env = dict(os.environ, REX_NATIVE_SIM_PREFIX=str(prefix), REX_NATIVE_SIM_UPDATE_FROM=active)
        hint = root / "current/share" / NAME / "developer-dir"
        if not env.get("DEVELOPER_DIR") and hint.is_file():
            developer = hint.read_text().strip()
            if os.access(Path(developer) / "usr/bin/simctl", os.X_OK):
                env["DEVELOPER_DIR"] = developer
        subprocess.run(args, env=env, check=True)


def main():
    payload = Path(__file__).resolve().parents[2]
    root = payload.parent
    directory = Path(sys.argv[2]).resolve() if len(sys.argv) == 3 else None
    marker = root / ".installer"
    if marker.is_file() and marker.read_text().strip() == NAME and root.name == NAME:
        script_update(root, directory)
        return
    receipt = payload / "INSTALL_RECEIPT.json"
    if root.name == NAME and receipt.is_file():
        if json.loads(receipt.read_text()).get("source", {}).get("tap") != REPO:
            raise ValueError("This installation belongs to another tap. Upgrade it with Homebrew.")
        if directory:
            raise ValueError("Homebrew installations use online updates. Run rex-native-sim update.")
        brew = shutil.which("brew") or str(root.parent.parent / "bin/brew")
        formula = f"{REPO}/{NAME}"
        cellar = subprocess.check_output([brew, "--cellar", formula], text=True).strip()
        if Path(cellar).resolve() != root:
            raise ValueError("Run update with the Homebrew that owns this installation.")
        tap = subprocess.check_output([brew, "--repo", REPO], text=True).strip()
        subprocess.run(["git", "-C", tap, "pull", "--ff-only"], check=True)
        # For a named formula Homebrew exits 1 when an update is available.
        outdated = subprocess.run([brew, "outdated", "--formula", "--quiet", formula],
                                  stdout=subprocess.PIPE, text=True)
        if not (outdated.returncode == 1 and outdated.stdout.strip()):
            outdated.check_returncode()
        if not outdated.stdout.strip():
            print(f"{NAME} is already up to date.")
            return
        env = dict(os.environ, PATH=str(Path(brew).parent) + os.pathsep + os.environ.get("PATH", ""))
        subprocess.run(["sh", Path(tap) / "scripts/install-brew.sh"], env=env, check=True)
        return
    raise ValueError("This is a manual installation. Update your source checkout and rebuild with make.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"{NAME} update: {error}")
