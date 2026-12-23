# unity-wine-il2cpp

Build **Windows x64 IL2CPP** players of a Unity project **on Linux**, without a Windows machine or VM.

Unity's Linux Editor can only build Windows players with Mono. This tool runs the official
**Windows** Unity Editor and Microsoft's MSVC compiler under Wine, so IL2CPP works the same way
it does on Windows. Nothing in Unity is patched, and nothing from Unity or Microsoft is shipped
here: everything is downloaded from the official sources on your machine.

> Status: experimental. Tested on one PC (CachyOS) with Unity 6000.7.0f1 and Wine 11.23. A full
> multiplayer game (URP, EOS, Steamworks, packages from git) builds with 0 errors in about half
> an hour and starts under Wine. `setup.sh` was tested step by step, but not yet in one go on a
> clean machine. See [Known problems](#known-problems), and please report what you run into.

## Requirements

- Wine with 32-bit support (only 11.23 has been tested), `curl`, `python3`, `git`, `rsync`, `flock`
- `msitools` (for `msiextract`, used to unpack the Windows SDK)
- About 15 GB of disk per Unity version, plus room for each project's `Library` cache
- A Unity license that can be activated on the Wine prefix

## Usage

### Menu

```sh
./uwi
```

A terminal menu for everything below: it lists your Unity Hub projects, remembers the options of
each one, sets up Unity versions and deletes build caches. It needs nothing beyond `python3`, and
shows every command it runs. Crash symbols are kept by default, in a new folder per build.

### Scripts

```sh
# Once per Unity version. Accepts the Visual Studio Build Tools license on your behalf;
# leave the flag out to be prompted instead.
./setup.sh 6000.7.0f1 --accept-msvc-license

# Once per Unity version: activate a license inside the Wine prefix (asks for your Unity ID).
./activate.sh 6000.7.0f1

# Each build. The Unity version is read from the project.
./build.sh ~/MyGame ~/MyGame/Builds/Win64-IL2CPP
./build.sh ~/MyGame out/ --profile "Assets/Settings/Build Profiles/Windows.asset" --exe MyGame.exe
```

A build counts as successful only if Unity reports success **and** `GameAssembly.dll` exists
in the output, so a silent fall-back to Mono is reported as a failure.

### Debug files

Unity writes gigabytes of debug files next to every IL2CPP player: the generated C++ code and
`GameAssembly.pdb`. Players never need them, so they are deleted after a successful build.

| Option | Effect |
|---|---|
| `--symbols <dir>` | Keeps `GameAssembly.pdb` in `<dir>`. **Use this for every release:** without it, crash reports from that build cannot be read. Until the project's next build, a copy is still in the build cache; `build.sh` prints where. |
| `--keep-debug` | Leaves all of Unity's debug folders next to the player. |
| `--no-cache` | Also deletes the project's build cache under `work/` (often several GB). The next build starts over. |

The files are created during the build either way, so the disk space is needed until it finishes.

### Frozen builds

Unity can freeze under Wine without an error. If it writes nothing at all for 10 minutes,
`build.sh` prints a warning, or with `--retry` stops it and starts again, up to 2 times. Finished
imports are kept. `UWI_FREEZE_MINUTES` changes the time, and 0 turns the check off.

## How it works

| Step | What happens |
|---|---|
| `setup.sh` | Creates a Wine prefix per Unity version under `~/.local/share/unity-wine-il2cpp/editors/<version>`. Looks up the official installers through Unity's release API and installs the Windows Editor and the Windows IL2CPP module silently. Unpacks MSVC and the Windows SDK into `C:\msvc` with [msvc-wine](https://github.com/mstorsjo/msvc-wine). |
| Finding MSVC | Unity's build system reads `VS<nn>0COMNTOOLS` and looks for `..\..\VC\Tools\MSVC\<version>\{bin,lib}`. `build.sh` sets `VS170COMNTOOLS=C:\msvc\Common7\Tools\`. Setup also installs Microsoft's [vswhere](https://github.com/microsoft/vswhere), only because some packages (EOS) stop their build step without it. |
| Finding the SDK | Unity checks `%ProgramFiles(x86)%\Windows Kits\10` for `Platforms\**\Platform.xml`. Setup links that folder to the msvc-wine SDK and writes `Platform.xml` if the SDK has none. |
| Git packages | The Windows editor needs a `git.exe` for packages that come from git URLs. Setup puts the portable [Git for Windows](https://github.com/git-for-windows/git) in `C:\git` of the prefix (version and checksum are pinned in `common.sh`). Only public repositories have been considered; private ones would need credentials inside the prefix. |
| `build.sh` | Mirrors the project into `~/.local/share/unity-wine-il2cpp/work/` (skipping `Library`, `Temp`, `.git`, ...), so the original project is never touched and the Windows editor keeps its own `Library` cache. Adds `WineIl2cppBuild.cs` to the mirror, runs the editor in batch mode, streams the important log lines, and stops Wine once the build has reported. |
| Named pipes (`wine-fixes/`) | Unity starts helper servers (the IL Post Processor runner, the Burst compiler) and waits for their pipe `\\.\pipe\<name>` to appear. Wine cannot query or list the `\\.\pipe\` namespace (`Bad device type`), so the IL Post Processor step retries forever and Burst gives up after 30 s. `wine-fixes/pipe_fix.c` is built with the installed MSVC into two small proxy DLLs in the prefix's `system32`: `iphlpapi.dll` for `Unity.ILPP.Trigger.exe` and `version.dll` for `Unity.exe`, each enabled for that program only through a Wine DllOverride. They answer only pipe-existence checks, using `WaitNamedPipeW`, which Wine supports; everything else is passed to Wine unchanged. No Unity file is modified. |
| `WineIl2cppBuild.cs` | Switches the Windows scripting backend to IL2CPP in the mirror only, builds with the given Build Profile or the enabled scenes, and exits with the result. |

Environment variables: `UWI_HOME` (data folder), `UWI_VS_MAJOR` (Visual Studio major version,
default 17), `UWI_TIMEOUT` (seconds, default 10800),
`UWI_FREEZE_MINUTES` (default 10), `WINEDEBUG`.

## Known problems

### May need something from you

- **Activation:** the Wine prefix counts as its own machine, so run `./activate.sh <version>` once.
  It falls back to Personal when no paid seat is assigned.
- **"No valid Unity Editor license found" after activating:** Unity ties the license to a drive
  serial number, which Wine gets from the `udisks2` service. Run `udisksctl status`: your drive
  should have a name such as `nvme0n1` under DEVICE. If it shows `-`, a known cause is a
  [bug in libnvme 1.17](https://github.com/linux-nvme/libnvme/issues/1166) that affects some NVMe
  drives. Go back to 1.16.2 and hold the package there until it is fixed. Do this before
  activating, because the license stops matching when the serial number comes back.
- **Your Unity password** is passed to Unity's licensing client on its command line, the only way
  it accepts one, so other users logged in to the same PC could see it for a few seconds. Avoid
  `activate.sh` on shared machines. The tool does not store the password.
- **A build can freeze:** seen once, while importing textures on a PC that was low on memory; the
  cause is unknown. Use `--retry`, see [Frozen builds](#frozen-builds).
- **One build at a time** per Unity version: a second one stops with an error instead of starting.
- The Windows editor cannot be used to play-test the build; run the `.exe` with Proton or on Windows.

### Handled automatically

- **Asset Store packages** (FMOD, for example) cannot be downloaded in the prefix, because it has
  no Unity Hub sign-in. `build.sh` reuses the copy in the project's `Library/PackageCache`. That
  copy is only missing if you never opened the project in the Linux editor or deleted its
  `Library`; open the project there once to get it back.
- **Named pipes:** worked around as described above. The proper fix belongs in Wine (named-pipe
  attribute queries, and directory listing, which is
  [Wine bug 55485](https://bugs.winehq.org/show_bug.cgi?id=55485)); the proxies can go once Wine has it.
- **The editor may hang on exit** under Wine; `build.sh` stops Wine after the build reports.

## Legal

You must accept the Unity and Microsoft license terms yourself. This tool does not redistribute,
modify or patch the Unity Editor or Microsoft's tools.

## How this was made

Most of the code here was written with an AI assistant (Claude). Because of that, please do not
submit code from this repository to Wine: Wine does not accept AI-generated code.

## License

[MIT](LICENSE)
