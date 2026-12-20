# G4™ Sandbox Builder

A fully portable sandbox builder for the **G4™ automation ecosystem**.

## 📚 Table of Contents

* [One-line installation](#one-line-installation)
* [Docker sandbox](#-docker-sandbox)
* [Overview](#-overview)
* [Features](#-features)
* [Requirements](#-requirements)
* [Quick Start](#-quick-start)
* [PowerShell Installation (macOS/Linux)](#-powershell-installation-macoslinux)
* [Usage](#usage)
* [LiteLLM Subsystem](#-litellm-subsystem)
* [Appium Server](#-appium-server)
* [Sandbox runtimes](#-sandbox-runtimes)
* [Air-gapped use](#-air-gapped-use)
* [Windows Firewall Rules](#-windows-firewall-rules)
* [Output](#-output)
* [Compatibility Notes](#compatibility-notes)
* [License](#-license)

---

### One-line installation

#### Windows

```powershell
irm https://raw.githubusercontent.com/g4-api/g4-sandbox/main/install-g4-sandbox.ps1 | iex
````

#### Linux

```bash
curl -fsSL https://raw.githubusercontent.com/g4-api/g4-sandbox/main/install-g4-sandbox.sh | bash
```

#### macOS

```bash
curl -fsSL https://raw.githubusercontent.com/g4-api/g4-sandbox/main/install-g4-sandbox-osx.sh | bash
```

Run it as your normal user (not `sudo`). It needs only the stock macOS tools plus the Xcode Command Line Tools for `git` (`xcode-select --install`); Homebrew and a separately installed PowerShell are not required. The sandbox is published to `~/g4-sandbox`; pass another folder, or arguments for `Publish-G4Sandbox.ps1` after `--`:

```bash
curl -fsSL https://raw.githubusercontent.com/g4-api/g4-sandbox/main/install-g4-sandbox-osx.sh | bash -s -- --output-dir ~/g4 -- -SkipScm
```

The installer bootstraps a portable PowerShell runtime, pulls the repository, runs the sandbox publish script, and cleans up temporary bootstrap files when complete.

The script assembles a deterministic, offline-ready runtime bundle that includes required runtimes, browsers, drivers, tools, and configuration assets — suitable for local execution, CI/CD pipelines, containers, and air-gapped environments.

---

## 🐳 Docker sandbox

Runs the G4™ services as containers instead of a portable folder. It needs only Docker with the Compose plugin (Docker Desktop on Windows, Docker Engine on Linux); nothing is cloned or installed.

### One-line deployment

#### Windows

```powershell
irm https://raw.githubusercontent.com/g4-api/g4-sandbox/main/src/docker-compose/docker-compose.yml | docker compose -p g4-sandbox -f - up -d --pull always
```

#### Linux

```bash
curl -fsSL https://raw.githubusercontent.com/g4-api/g4-sandbox/main/src/docker-compose/docker-compose.yml | docker compose -p g4-sandbox -f - up -d --pull always
```

The command reads the compose file straight from the repository, pulls the images, and starts the stack in the background. Run the same command again to update to the newest images.

### What it starts

| Service | Address on the host | Purpose |
| --- | --- | --- |
| G4™ Hub | `http://localhost:9944` | Automation engine, API, and MCP |
| Selenium Grid | `http://localhost:4444` | Runs browser automations on Chrome nodes |
| Chromium recorder | `http://localhost:9956` | Recorder API |
| Recording browser | `http://localhost:7901` | The browser being recorded, shown in your browser (noVNC); a VNC client can use port `5901` |

The recorded browser runs inside the recorder container, so you watch and drive it through the recording browser page, not a window on your desktop.

> **Docker sandbox:** only the Chromium recorder runs inside the Docker sandbox. The desktop (UIA), SAP and Android
> recorders run on a Windows machine or a device outside it, until running them in a container is technically
> possible.

Inside the stack the services reach each other by name: the Hub uses `http://router:4444/wd/hub` for the Grid and `http://chromium-recorder:9956` for the recorder. Use these names, not `localhost`, in settings the Hub reads. In VS Code, choose **Docker Sandbox** when you create a new project and these values are filled in for you.

### Options

Set a variable before the command to change a default.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SE_VERSION` | `latest` | Selenium Grid image tag |
| `G4_RECORDER_VERSION` | `latest` | Chromium recorder image tag |
| `NODE_MAX_SESSIONS` | `1` | Sessions one Chrome node runs at once |

To run more Chrome nodes, add `--scale chrome=3` to the end of the command.

### Stop and remove

```bash
docker compose -p g4-sandbox down
```

The host ports `9944`, `4444`, `9956`, `7901`, and `5901` must be free before you start, along with the Grid event ports `4442`, `4443`, and `5557`; stop a local Hub or Grid that uses them first.

---

## 🔍 Overview

**G4 Sandbox Builder** creates a portable runtime environment for G4 automation workloads.

It is designed for:

* 🧪 Local development
* 🤖 CI/CD artifact generation
* 📦 Offline / air-gapped deployments
* 🐳 Container volume mounting
* 🧱 Deterministic environment builds

The produced sandbox is self-contained and ready to run.

---

## ✨ Features

* Fully portable sandbox output
* Deterministic builds
* Cross-platform support
* Automatic dependency retrieval
* Offline-friendly packaging
* CI/CD ready
* Clean rebuild support
* Chrome for Testing integration
* G4 tools staging
* Portable LiteLLM proxy subsystem
* Portable Appium server and Android SDK tools for Android sessions

---

## 📦 Requirements

### Windows

* PowerShell 5.x **or** PowerShell Core
* Internet access (for initial build)
* Sufficient disk space

### Linux / macOS

* **PowerShell Core (x64 only)**
* `tar` available on PATH
* Internet access
* x64 architecture

⚠️ **ARM is currently not supported**

---

## 🚀 Quick Start

### 1️⃣ Clone the repository

```bash
git clone https://github.com/g4-api/g4-sandbox.git
cd g4-sandbox
```

---

### 2️⃣ Run the sandbox builder

#### Windows (PowerShell)

```powershell
pwsh ./Publish-G4Sandbox.ps1 `
  -BotVolume "C:\g4-bot" `
  -OperatingSystem Windows `
  -OutputDirectory "C:\G4"
```

---

#### Linux / macOS (PowerShell Core)

```bash
pwsh ./Publish-G4Sandbox.ps1 \
  -BotVolume "/opt/g4-bot" \
  -OperatingSystem Linux \
  -OutputDirectory "/opt/g4"
```

---

## 🧰 PowerShell Installation (macOS/Linux)

PowerShell Core **must be installed manually** on non-Windows systems when you are running the builder directly instead of using the one-line bootstrap installer.

### 🔗 Official Microsoft installation guide

👉 [https://learn.microsoft.com/powershell/scripting/install/installing-powershell](https://learn.microsoft.com/powershell/scripting/install/installing-powershell)

---

### Quick install examples

#### Ubuntu (x64)

```bash
sudo apt-get update
sudo apt-get install -y powershell
```

---

#### macOS (Homebrew, x64)

```bash
brew install --cask powershell
```

---

### Verify installation

```bash
pwsh --version
```

---

## Usage

Run the script with your desired parameters:

```powershell
pwsh ./Publish-G4Sandbox.ps1 [parameters]
```

### Common parameters

| Parameter         | Description                                                   |
| ----------------- | ------------------------------------------------------------- |
| `BotVolume`       | Root working volume for the bot                               |
| `ChromeVersion`   | Optional Chrome version selector                              |
| `DotnetVersion`   | Optional .NET major version (default: the latest active LTS) |
| `HubUri`          | G4 Hub endpoint                                               |
| `OperatingSystem` | Target OS (Windows/Linux/MacOs)                               |
| `OutputDirectory` | Final sandbox location                                        |
| `Clean`           | Force clean rebuild                                           |
| `SkipLiteLLM`     | Skip the LiteLLM subsystem build                              |
| `SkipDebugger`    | Do not download Microsoft's vsdbg debugger (see [Air-gapped use](#-air-gapped-use)) |

### Runtime versions

The builder pins no versions. Each runtime resolves its **latest LTS release** at build time, and pre-release, preview and non-LTS releases are never used:

| Runtime    | Source                         | Rule                                                            |
| ---------- | ------------------------------ | --------------------------------------------------------------- |
| .NET SDK   | `releases-index.json`          | Newest channel with `release-type: lts` and `support-phase: active` |
| Java       | Eclipse Temurin (Adoptium API) | `most_recent_lts`, latest GA build, SHA-256 verified            |
| Node.js    | `nodejs.org/dist/index.json`   | Newest release whose `lts` field names an LTS line              |
| PowerShell | `tools/metadata.json`          | `LTSReleaseTag`                                                 |

Python and the Android SDK have no LTS releases, so they take the latest stable release instead:

| Runtime     | Source                                      | Rule                                                                   |
| ----------- | ------------------------------------------- | ---------------------------------------------------------------------- |
| Python      | `python.org/api/v2/downloads/release`       | Latest final release (no alpha, beta or release candidate)             |
| Android SDK | `dl.google.com/android/repository` manifest | Newest stable-channel platform-tools and build-tools, SHA-1 verified, no release candidate or preview |

---

## 🧠 LiteLLM Subsystem

The builder deploys a **fully portable LiteLLM proxy stack** into the sandbox, so the published bundle ships with LiteLLM already installed. Nothing is installed globally and no machine, user, registry, or profile state is changed.

### How it is built

The deployment scripts live under `src/scripts-subsystems/` and are **build-time tooling only** — they are not copied into the published sandbox. `Publish-G4Sandbox.ps1` selects one based on the `OperatingSystem` parameter:

| Target OS | Deployment script          |
| --------- | -------------------------- |
| `Windows` | `deploy-litellm-win.ps1`   |
| `Linux`   | `deploy-litellm-linux.ps1` |
| `MacOs`   | Not supported — skipped    |

The subsystem is deployed after all other downloads and staging steps, immediately before the stage is copied into the final sandbox directory. The portable PostgreSQL server is stopped once the deployment completes, so the bundle can safely be moved or archived.

If the deployment fails (for example, due to a network error), a warning is emitted and the publish continues **without** the LiteLLM subsystem. Use `-SkipLiteLLM` to skip the step entirely.

### Layout and usage

The box is created at the sandbox root as `litellm/`, and launchers are placed beside it in the sandbox root:

```text
<sandbox>/
  litellm/                  the portable LiteLLM box (runtimes, data, state, cache)
    start-litellm.cmd|sh    generated mirror — starts PostgreSQL + the LiteLLM proxy
    stop-litellm.cmd|sh     generated mirror — stops the LiteLLM proxy, then PostgreSQL
  start-litellm.cmd         Windows launcher (forwards to litellm/start-litellm.cmd)
  start-litellm.sh          Linux launcher   (forwards to litellm/start-litellm.sh)
  stop-litellm.cmd          Windows launcher (forwards to litellm/stop-litellm.cmd)
  stop-litellm.sh           Linux launcher   (forwards to litellm/stop-litellm.sh)
```

The `litellm/start-litellm.*` and `litellm/stop-litellm.*` mirror scripts are self-contained: they are generated by the deployment script at build time from standalone runtime logic and do **not** depend on `deploy-litellm-*.ps1` being present in the shipped sandbox (it isn't). Only Start/Stop are supported at runtime — Update, Rollback, Verify, and Status require the original build-time deployment tooling and are not available on a published sandbox.

Start/stop the proxy from the sandbox root:

```powershell
# Windows
.\start-litellm.cmd
.\stop-litellm.cmd
```

```bash
# Linux
./start-litellm.sh
./stop-litellm.sh
```

### Defaults

| Setting             | Default                     |
| ------------------- | --------------------------- |
| LiteLLM endpoint    | `127.0.0.1:4000`            |
| LiteLLM master key  | `sk-1234`                   |
| PostgreSQL endpoint | `127.0.0.1:54321`           |
| Upstream API base   | `http://127.0.0.1:8000/v1`  |
| Upstream model      | `Qwen/Qwen3-0.6B`           |

The proxy configuration is created once at `litellm/state/config.yaml` and is never overwritten afterwards, so hand-edited `model_list` entries survive. Models can also be managed from the admin UI, because `STORE_MODEL_IN_DB` is enabled by default.

> **Note:** The upstream inference server is **not** deployed. The default configuration expects an OpenAI-compatible endpoint to be reachable at `http://127.0.0.1:8000/v1`.

---

## 📱 Appium Server

The sandbox ships a portable Appium server for G4 Android sessions. The builder installs the latest `appium` package into the bundled Node.js runtime and the latest UiAutomator2 driver that fits it into `appium-home/` at the sandbox root. Nothing is installed globally, and Appium's drivers stay out of the user profile.

Start the server from the sandbox root. It listens on Appium's default address and port (`0.0.0.0:4723`), and any arguments go to Appium:

```powershell
# Windows
.\start-appium.cmd
```

```bash
# Linux and macOS
./start-appium.sh
```

The sandbox also ships the Android SDK tools that Android sessions need, in `runtime/android/`, beside the other runtimes:

```text
<sandbox>/
  runtime/
    android/
      platform-tools/         adb, used by Appium and the G4 Android recorder
      build-tools/<version>/  apksigner and aapt2, used by the UiAutomator2 driver
```

The emulator and system images are not included. Connect a device, or start an emulator from a separate Android SDK.

The launcher sets `APPIUM_HOME` to `appium-home/`, and `add-runtime` (see [Sandbox runtimes](#-sandbox-runtimes)) points `JAVA_HOME`, `ANDROID_HOME` and `ANDROID_SDK_ROOT` at the sandbox's JDK and Android SDK. It warns when the sandbox has no SDK and `ANDROID_HOME` is not set. Appium records absolute paths for its drivers (a link to the Appium package inside each driver and the driver's install path in its manifest), so on every start the launchers re-create those links for the sandbox folder they run from and let Appium rebuild the manifest. A moved or copied sandbox therefore keeps working.

> **Note:** An Android emulator takes ports 5554 (console) and 5555 (adb) by default, and 5555 is the UIA driver's port. When UIA automation runs on the same machine, start the emulator on another even port, for example `emulator -avd <name> -port 5556` (ports 5556 and 5557).

---

## 🧰 Sandbox runtimes

Every launcher in the sandbox root runs with the sandbox's own runtimes, never with whatever the machine happens to have installed. The shared `add-runtime.cmd` (Windows) and `add-runtime.sh` (Linux and macOS) are called first by each launcher, and by everything the launcher starts, such as VS Code, its terminals and its extensions (for example the Java language server that SonarQube for IDE needs).

| Variable | Value |
| --- | --- |
| `JAVA_HOME` | `runtime/jdk` |
| `DOTNET_ROOT` | `runtime/dotnet` |
| `ANDROID_HOME`, `ANDROID_SDK_ROOT` | `runtime/android` |
| `PATH` (added in front) | `runtime/jdk/bin`, `runtime/dotnet`, `runtime/nodejs` (`bin` on Linux and macOS), `runtime/git/cmd` (Windows), `runtime/android/platform-tools`, the newest `runtime/android/build-tools/<version>`, `bot-utilities/curl` |

The values always replace the caller's own, so an old `JAVA_HOME` or `ANDROID_HOME` from the machine cannot win. A runtime that the sandbox was published without is skipped and the caller's value for it stays as it was. The values exist only in the launched process and its children; nothing is written to the user profile or the machine environment. A launcher that is already running keeps the environment it started with, so close every VS Code window before you start VS Code again from the sandbox, otherwise the new window joins the running one.

---

## 🛫 Air-gapped use

Everything the sandbox needs is downloaded while it is built, so it can be moved into an environment without internet access. One extension needed a build step for that:

* **C# Dev Tools** downloads its language server (about 99 MB) from GitHub the first time it starts. The builder does that download instead: it reads `lspVersion` from the bundled VSIX, downloads the matching `csharp-dev-tools-lsp-<platform>.zip`, verifies the SHA-256 digest that GitHub publishes for it, and extracts it into `bot-utilities/vs-code/data/user-data/User/globalStorage/jakubkozera.csharp-dev-tools/lsp/<lspVersion>`, where the extension looks first. If that download fails during the build, the build warns and the extension downloads the server itself on first use, as before. The sandbox for macOS has no VS Code portable, so it is not affected.

Some C# Dev Tools features still need internet and are not bundled. The extension also keeps its debugger and its diagrams in the user profile, not in VS Code's portable `data` folder, so `start-vscode.cmd` / `start-vscode.sh` link `~/.vscode-csharp-dev-tools` (a junction on Windows, a symbolic link on Linux) to `bot-utilities/vs-code/data/home/.vscode-csharp-dev-tools`. An existing folder of that name is moved into the sandbox first, a link left by another sandbox is pointed at this one, and a failure only prints a warning. The profile then holds nothing but the link.

The features that still need internet:

* **Debugging.** Inside VS Code the extension debugs with Microsoft's `vsdbg` and downloads it the first time it runs. The builder does that same download, straight from Microsoft, on the machine that builds the sandbox, and puts it in `bot-utilities/vs-code/data/home/.vscode-csharp-dev-tools/debuggers/vscode`. `start-vscode` links the profile folder the extension uses to that folder (see above), so the extension finds a complete install and never goes online. If the download fails during the build, the build warns and the extension downloads the debugger itself on first start, as before. The macOS sandbox is not affected.

> **License notice.** `vsdbg` is Microsoft's software, licensed as the .NET Core Debugger Components. The license lets you use it with VS Code on your own machines. It does not allow you to share or publish it, or to offer it to others. A built sandbox that holds it belongs on your own machines only: do not upload it or hand it to other people. To pass a sandbox on, use one of these:
>
> * **Build without it:** pass `-SkipDebugger` to `Publish-G4Sandbox.ps1`.
> * **Remove it from a built sandbox:** close VS Code and run `remove-debugger.cmd` (Windows) or `./remove-debugger.sh` (Linux) in the sandbox root. Or delete the folder `bot-utilities/vs-code/data/home/.vscode-csharp-dev-tools/debuggers` yourself. Delete only `debuggers`: the folder above it also holds your own diagrams. Nothing else in the sandbox changes.
>
> Whoever receives a sandbox without the debugger can still use everything else. When their VS Code starts with internet access, the extension downloads the debugger from Microsoft into their own copy of the folder. Without internet access, C# debugging is unavailable and the extension reports that the debugger could not be installed.
* **Secret scanning** downloads TruffleHog the first time you run a scan.
* **The code coverage dashboard** loads Chart.js from a CDN.

---

## 🔥 Windows Firewall Rules

Windows asks whether to allow a program the first time that program listens on a network port. Every sandbox version installs into its own folder, so without rules these prompts come back with every release, and an unanswered prompt covers the screen that UI automation drives.

On Windows, the builder therefore adds an inbound allow rule for each sandbox program that opens a port: the .NET host, the driver and tool executables, Java, Node.js, the Android SDK's `adb`, Chrome, ChromeDriver, VS Code, the LiteLLM Python runtime, Gitea and OpenCode. Each rule names the exact program path, because Windows Firewall does not accept wildcards in program paths, and covers every network profile. The rules of one sandbox share the group `G4 Sandbox (<sandbox folder>)`.

Each run also removes the earlier rules for programs in the same folder, including rules created by answering a prompt, and the rules of `g4-sandbox-*` folders that no longer exist beside it.

Changing firewall rules requires administrator rights. When the builder is not elevated, Windows asks for one User Account Control consent during the install. Run the installer from an elevated PowerShell to skip that consent. If the consent is declined, the install still completes; add the rules later from the sandbox root:

```powershell
.\set-firewall-rules.cmd
```

---

## 📁 Output

The script produces a **fully portable G4 sandbox layout** ready for:

* Local execution
* CI artifacts
* Container mounting
* Offline environments

The output directory will contain all required runtime assets.

---

## Compatibility Notes

* Linux/macOS support is **x64 only**
* ARM is not currently supported (on Apple Silicon the macOS sandbox runs under Rosetta 2)
* `MacOs` publishes a reduced sandbox. These are omitted, together with their launchers: standalone Chrome for Testing and ChromeDriver, OpenJDK (and with it the Selenium Grid launchers), VS Code portable, MinGit, the LiteLLM and source-control subsystems, G4 Test Wright, and the Windows-only tools
* Requires outbound network access during build
* `tar` must be available for certain extractions
* Helper functions must be loaded in scope
* The LiteLLM subsystem is built for `Windows` and `Linux` targets only; `MacOs` targets skip it
* Building the LiteLLM subsystem executes the downloaded toolchain, so the build host must match the target platform (use `-SkipLiteLLM` for cross-platform builds)

---

## 📜 License

This project is licensed under the **MIT License**. See the [LICENSE](LICENSE) file for details.
