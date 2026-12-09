# Saush

Saush is an iOS terminal for connecting to remote servers over SSH. It opens in a local 32-bit x86 Alpine Linux shell with OpenSSH, Git, Bash, and Hand, a terminal-based coding assistant. The Linux environment runs on your device using the [iSH emulator](https://github.com/ish-app/ish).

## Connect to a server

From the Saush prompt, connect with your usual SSH username and hostname. Type `exit` to return to the local shell.

```sh
ssh user@server.example
```

For a server you use often, add an alias to `~/.ssh/config` inside Saush. The same alias works with SSH and both file-transfer commands below.

```sshconfig
Host work
    HostName server.example
    User yourname
    Port 2222
```

## Transfer files with SFTP

Run these commands in the **local Saush shell**. Replace `work` with your SSH alias or `user@host`. OpenSSH handles authentication and host-key prompts in the terminal.

| Command | What it does |
| --- | --- |
| `sftp work` | Opens an interactive SFTP session. Use `ls`, `get`, `put`, and `bye`. |
| `saush-sftp put work` | Opens the iOS Files picker and uploads the selected file to the remote login directory. |
| `saush-sftp put work "/remote/My Documents"` | Uploads the selected file to a specific remote directory. |
| `saush-sftp get work "/remote/My Documents/report.txt"` | Downloads a file and opens the iOS share sheet. Choose **Save to Files** or another app. |

## Use Hand

1. Tap the gear in Saush and open **Hand Settings**. Enter your provider’s OpenAI-compatible **Base URL**, the exact **Model ID** it serves, and an **API key** if the endpoint requires one. Tap **Save**. Saush stores these settings in the device Keychain and applies them the next time Hand starts.
2. From the local shell, change to the project you want Hand to work on. To try it with a small example, run the following commands.

   ```sh
   mkdir -p ~/hand-demo
   cd ~/hand-demo
   printf 'Hello from Saush!\n' > greeting.txt
   hand
   ```

3. At the Hand prompt, ask **“What does greeting.txt contain?”** Hand can read and edit project files and run shell commands in the guest. Your configured model endpoint processes the conversation and any file or command output Hand includes.
4. Swipe down to read earlier messages and up to return to newer ones. Type `/usage` for token counts or `/saush` for phone controls and transfer commands.

**Tool approvals.** Saush starts Hand with automatic approval, so it can run commands and change files without asking. To review tool requests, start it from your project with `hand --dangerously-skip-permissions=false`.

**Workspace and configuration.** Running `hand` without arguments from your home directory opens `~/project`. Run `hand --version` to check the installation without a provider account. To switch endpoints, save the new settings and restart Hand. **Clear Settings** removes the saved connection and restores Hand’s own provider configuration.

## Build for iOS

Clone the repository with its submodules, install the build tools on macOS, and open the Xcode project.

```sh
git clone --recurse-submodules https://github.com/sausheong/saush.git
cd saush
brew install meson ninja llvm lld
open iSH.xcodeproj
```

For an existing checkout, run `git submodule update --init --recursive`. Select the **iSH** scheme in Xcode. To sign for your own device, set your development team and a unique root bundle identifier in [app/iSH.xcconfig](app/iSH.xcconfig), and enable the matching App Group for the app and its Files extension. Choose your device and run the scheme.

### Test the emulator from the command line

Install Python 3, Meson, Ninja, Clang, LLD, SQLite development headers, and libarchive development headers. From the repository root, run:

```sh
meson setup build
meson compile -C build
meson test -C build --print-errorlogs
```

The first end-to-end test run downloads an Alpine filesystem. To create a guest manually, download an Alpine **x86** minirootfs, run `build/tools/fakefsify path/to/minirootfs.tar.gz alpine`, then start it with `build/ish -f alpine /bin/sh`. On 64-bit Linux, `build/tools/ptraceomatic` can compare guest registers against a native process while stepping through instructions.

For emulator tracing, set `ISH_LOG` in Xcode or run `meson configure build -Dlog=strace`. Channels include `strace` for system calls, `instr` for individual instructions, and `verbose` for additional diagnostics.

### Rebuild the bundled Hand executable

Saush includes Hand v0.3.4 from [commit 201bda7](https://github.com/sausheong/hand/tree/201bda7bf531e8622d9f2a06f82237619371dbc0). In a checkout of that commit, apply the [Saush integration patch](tools/hand/saush-settings.patch) with `git apply`. Using Go 1.26.10, build the guest executable with:

```sh
CGO_ENABLED=0 GOOS=linux GOARCH=386 GO386=softfloat go build -trimpath \
  -ldflags='-s -w -X main.version=v0.3.4 -X main.buildCommit=201bda7bf531e8622d9f2a06f82237619371dbc0' \
  -o hand-linux-386 ./cmd/hand
```

Copy the result to `app/Hand/hand-linux-386` in the Saush checkout before building the app. The launcher sets the Go runtime options for the emulator. On first root login, the default Alpine 3.19 guest installs its shell, Git, and SSH tools from the signed packages bundled with Saush.

## Privacy

Read the [Saush privacy policy](PRIVACY.md) for details about local files, Hand requests, and diagnostics.
