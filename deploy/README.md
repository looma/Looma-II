# Installing Looma

One command installs Looma on any supported machine. The installer then runs
**unattended**: it asks no questions and uses sensible defaults.

| Machine | CPU | Run |
|---|---|---|
| Mac | Apple Silicon (arm64) or Intel (x86_64) | `./deploy/install.sh` (as the desktop user, without `sudo`) |
| Linux PC or server (Ubuntu, Debian, Raspberry Pi OS 64-bit, Fedora, RHEL, openSUSE, Arch…) | amd64 or arm64 | `./deploy/install.sh` |
| ODROID box | arm64 | `./deploy/install.sh` (it picks the ODROID installer) |
| Windows 10 (2004 or later) or 11 | amd64 or arm64 | double-click `deploy\windows\install-looma.cmd` |

Run it from the install disk, where the repo sits next to `content/` and
`maps2018/`:

```
<disk>/Looma/deploy/install.sh
<disk>/content/
<disk>/maps2018/
```

`content/` (the textbooks and media) is **optional**. Without it, Looma still
installs and runs, but the books, PDFs, videos and ePaath activities are missing.
To add them later, copy `content/` into the install folder, or run the installer
again with `content/` on the disk. Only the missing files are copied.

When it finishes, Looma starts on its own after every restart. Open
**http://localhost:48080/home** on Linux and Windows. On a native Mac or ODROID
install, open **http://localhost/home**.

## What you may still see

- **Mac:** your password, once. If the Xcode Command Line Tools are missing,
  Apple's install dialog opens, and the installer waits for it.
- **Linux:** the `sudo` password, once, if you did not start it with `sudo`.
- **Windows:** one administrator (UAC) prompt. If WSL 2 has to be turned on, the
  PC restarts by itself. The install continues by itself after you log in again.

## Options

All options are optional. The most common:

| Option | Mac / Linux / ODROID | Windows |
|---|---|---|
| Semantic search, AI Assistant and exams (heavy, 8 GB RAM advised) | `--search` | `-Search` |
| Send traces/logs to the Looma data server | `--remote-obs HOST` | `-RemoteObs HOST` |
| Name of this machine in that data | `--box-name NAME` | `-BoxName NAME` |
| Open Looma fullscreen at login | default on Mac/ODROID; `--kiosk` on Linux | `-Kiosk` |

Each installer has `--help` (Windows: read the top of `looma-installer.ps1`).

## Details

- [macos/README-MACOS.md](macos/README-MACOS.md)
- [odroid/README-ODROID.md](odroid/README-ODROID.md)
- Linux: [linux/looma-installer.sh](linux/looma-installer.sh) runs Looma in Docker
  Engine and installs Docker first if it is missing.
- Windows: [windows/looma-installer.ps1](windows/looma-installer.ps1) runs Looma in
  Docker Desktop on WSL 2.
- [../docs/deployment.md](../docs/deployment.md), section 4.y, covers the CPU
  differences. One example: older ARM boards get MongoDB 4.4.
