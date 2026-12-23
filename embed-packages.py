"""Copy packages that need a Unity sign-in from the project's own cache into the mirror.

    python3 embed-packages.py <project-dir> <mirror-dir>

Asset Store packages (FMOD, for example) come from Unity's registry like any other
package, but their download is refused without a signed-in Unity account, and the editor
in the Wine prefix has none. The Linux editor is signed in and has already downloaded
them to Library/PackageCache, so reuse that copy: a package folder inside Packages/ takes
priority over the registry. No account details are read or passed on.
"""
import json
import pathlib
import subprocess
import sys


def main(project, mirror):
    lock = project / "Packages" / "packages-lock.json"
    if not lock.is_file():
        return
    dependencies = json.loads(lock.read_text(encoding="utf-8-sig")).get("dependencies", {})
    for name, info in dependencies.items():
        # Unity's own packages download without signing in.
        if info.get("source") != "registry" or name.startswith("com.unity."):
            continue
        version = info["version"]
        cached = find_cached(project, name, version)
        if cached is None:
            print(f"{name} {version} is not in the project's Library/PackageCache. If Unity cannot "
                  "download it, open the project in the Linux editor once and build again.")
            continue
        subprocess.run(["rsync", "-a", "--delete", f"{cached}/", f"{mirror / 'Packages' / name}/"], check=True)
        print(f"Using {name} {version} from the project's Library/PackageCache")


def find_cached(project, name, version):
    for folder in sorted((project / "Library" / "PackageCache").glob(f"{name}@*")):
        try:
            package = json.loads((folder / "package.json").read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            continue
        if package.get("name") == name and package.get("version") == version:
            return folder
    return None


main(pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]))
