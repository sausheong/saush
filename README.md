# Saush 2.0.0

Saush is a free, open-source SSH and SFTP terminal for iPhone and iPad. Connect to a remote server, or work locally in a 64-bit Debian 13 ARM64 shell with Bash, Git, OpenSSH and [Hand](#use-hand). A built-in browser lets you test web apps without leaving Saush.

[日本語](README_JP.md) · [한국어](README_KO.md) · [中文](README_ZH.md)

## Get started

| To do this | Start here |
| --- | --- |
| [Use Debian locally](#local-debian-shell) | Open Saush and run `dpkg --print-architecture` to check for `arm64`. |
| [Connect over SSH](#connect-to-a-server) | Tap **… → Sessions → +** or run `ssh user@host`. |
| [Transfer files](#transfer-files-with-sftp) | Open **… → Sessions**, tap **…** beside a saved host and choose **Browse Files**. |
| [Import or export local files](#move-files-between-saush-and-files) | Tap **… → Import from Files…** or **Export a File…**. |
| [Preview a local web app](#preview-a-web-server) | Start the server, tap the globe and enter its local address. |
| [Work with Hand](#use-hand) | Configure **… → Settings → Hand Settings**, then run `hand` in your project. |

## Local Debian shell

Saush 2.0.0 ships with Debian 13 (Trixie) for ARM64 as its only local Linux environment. You can open a shell offline. Bash starts in `/root` with Git, curl, SSH, SFTP and SCP ready to use.

Run these commands in a **local tab** to check the distribution and CPU architecture. In an SSH tab they describe the remote server.

```sh
cat /etc/os-release
dpkg --print-architecture
```

Use APT to install more tools. The local shell runs as root, so you can run these commands directly when online.

```sh
apt update
apt install python3
```

Saush emulates Linux userspace and starts processes with `tini`. Run development servers in a terminal tab. Services that require a running systemd instance won't start with `systemctl`.

### Upgrading from a 32-bit installation

Back up important files before upgrading and allow space for both filesystems. If you already use Debian ARM64, you can skip these steps.

1. On first launch, Saush creates the Debian filesystem and copies files, directories and symbolic links from the active `/root`, including SSH keys and projects. Debian keeps its own login files where names overlap. Saush resets custom boot and launch commands so Bash can start.
2. Check your projects and SSH configuration. Reinstall packages with APT and rebuild any x86 binaries for ARM64.
3. Open **… → Settings → Filesystems** to browse or export the old filesystem. Files outside `/root` remain there. Saush cannot boot the old 32-bit filesystem.

## Connect to a server

Tap **… → Sessions**, then **+** to save a host. Search by host or session name. Tap a host to open SSH, or tap its **…** for SFTP, key setup, and tmux. Recent sessions appear at the top. On iPhone the picker opens as a sheet. On a wide iPad it opens beside the terminal.

The tab strip appears as you open sessions. Tap a tab to switch, or **×** to close the selected connection. SSH errors leave the transcript available with a reconnect button. The local shell uses the full screen when it is the only live tab.

- **Resume with tmux** opens or creates a named session on the remote host. Leave the name blank for the existing `saush` session. Choose **Detach** to leave remote programs running. Tap the saved name after relaunching Saush to reattach. **End Remote Session…** stops the remote programs after confirmation. **Choose Remote Session…** opens the server’s tmux session chooser. The remote host must have tmux installed.
- **Browse Files** lists remote files over SFTP. Enter a number to open a folder or download a file to the share sheet. Enter `u` to upload from Files, `..` for the parent folder, or press `q` to close the Files tab immediately. Existing remote files are preserved.
- **Set Up SSH Key…** generates a named Ed25519 key or reuses one generated earlier. It copies the public key and prompts you to assign it to the host. Add the public key to the server account’s `authorized_keys`.

The menu lists literal aliases in the local `/root/.ssh/config`. OpenSSH handles passwords and first-connection server fingerprint verification.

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

## Move files between Saush and Files

Tap **Terminal actions** (the ellipsis) on the terminal toolbar and choose **Import from Files…**. Select one or more files. Saush copies them into `/root/Imports` and shows the filenames. Run `cd /root/Imports` to work with them. Existing files with matching names are skipped.

Choose **Export a File…** to browse the local Linux filesystem. Tap a file, then choose **Save to Files** or a sharing app. The browser starts in `/root`. Both actions work during an SSH session and operate on local files. For files on a remote server, use SFTP.

## Terminal controls

Open **Terminal actions → Find in Scrollback** to search the current terminal. Use the arrows for earlier or later matching rows. **Back to Live Output** returns to the bottom. A **Live output** button also appears while you are reading older lines. With a hardware keyboard, use **⌘K** for Sessions and **⌘F** for search. Hand reports its task state in the tab and session list when its interactive interface is running.

On a wide iPad, **Terminal actions → Split Terminal** opens a local shell beside the current session. Long-press an inactive tab and choose **Show Beside Current Session** to pair existing sessions. Drag the divider to resize the panes. Tap a pane title to maximize it, or tap the divider to maximize the focused pane.

## Transfer files with SFTP

Run these commands in the **local Saush shell**. Replace `work` with your SSH alias or `user@host`. OpenSSH handles authentication and host-key prompts in the terminal.

| Command | What it does |
| --- | --- |
| `sftp work` | Opens an interactive SFTP session. Use `ls`, `get`, `put`, and `bye`. |
| `saush-sftp put work` | Opens the iOS Files picker and uploads the selected file to the remote login directory. |
| `saush-sftp put work "/remote/My Documents"` | Uploads the selected file to a specific remote directory. |
| `saush-sftp get work "/remote/My Documents/report.txt"` | Downloads a file and opens the iOS share sheet. Choose **Save to Files** or another app. |

## Preview a web server

To try a local website, [install Python](#local-debian-shell) and run the following in Saush. The server shares only the demo directory and listens on the device’s loopback address.

```sh
mkdir -p ~/web-demo
printf '<h1>Hello from Saush!</h1>\n' > ~/web-demo/index.html
python3 -m http.server 8080 --bind 127.0.0.1 --directory ~/web-demo
```

Tap the **globe** on the terminal or Hand toolbar. The browser starts with a blank tab. Tap the address field at the top, enter `127.0.0.1:8080` and press **Go**. If you already have a server running, enter its address instead.

Tap **+** to open a new blank tab. Tap the overlapping squares to see your tabs, select a page or close a tab using the **×** on its preview. Closing the last tab gives you a blank page.

Tap **×** on the top toolbar to return to the terminal. The globe reopens your tabs in the same Saush window. Tap **Reload** after changing files. Keep Saush in the foreground while testing because iOS can suspend the server when you switch apps. Press **Ctrl+C** in the terminal to stop the demo server.

## Use Hand

To launch from the toolbar, tap **Terminal actions → Open Folder in Hand…**, browse to the project, and tap **Open This Folder in Hand**. Review the workspace and endpoint, then tap **Open** to start Hand in its own tab.

1. In **Terminal actions → Settings**, open **Hand Settings**. Enter your provider’s OpenAI-compatible **Base URL**, the exact **Model ID** it serves, and an **API key** if the endpoint requires one. Tap **Save**. Saush stores these settings in the device Keychain and applies them the next time Hand starts.
2. From the local shell, change to the project you want Hand to work on. To try it with a small example, run the following commands.

   ```sh
   mkdir -p ~/hand-demo
   cd ~/hand-demo
   printf 'Hello from Saush!\n' > greeting.txt
   hand
   ```

3. At the Hand prompt, ask **“What does greeting.txt contain?”** Hand can read and edit project files and run shell commands in the guest. Your configured model endpoint processes the conversation and any file or command output Hand includes.
4. Tap **Send** or press Return. While Hand works, tap **Stop** to cancel or type a follow-up and press Return to queue it. Pasting multiple lines leaves them in the input for review.

### Hand on a touch screen

- Tap **+** to choose a workspace file or **@** to type its path. Tap the curved arrow to recall earlier prompts.
- Tap **/** in an empty prompt, type to filter commands, then tap a command to put it in the input. Add any arguments and tap **Send**. Tap the model in the header to start a `/model` command.
- Tap a tool summary to expand or collapse it. Failures stay visible. Use `/output` for captured output, `/usage` for token counts, `/timing` for turn details and `/saush` for quick help.
- Swipe down through the conversation to read earlier messages. Tap the floating down arrow to return to the latest reply. Swipe down on the input to hide the keyboard.
- Hold a completed reply to copy it or tap a fenced code block to copy just the code. For selections or text over 256 KiB, use `/mouse off` and the terminal’s text selection. Use `/mouse on` to restore Hand gestures.

The header shows the workspace, model and **Auto** when automatic tool approval is active. Context usage appears at 80%. Run `SAUSH_HAND_MONO=1 hand` for a monochrome interface.

Hand starts with guidance for the local Debian 13 ARM64 shell, including Bash, APT and limited parallelism. Name the SSH host explicitly when you want it to work on a remote machine.

**Tool approvals.** Saush starts Hand with automatic approval, so it can run commands and change files without asking. To review tool requests, start it from your project with `hand --dangerously-skip-permissions=false`.

**Workspace and configuration.** Running `hand` without arguments from your home directory opens `~/project`. Run `hand --version` to check the installation without a provider account. To switch endpoints, save the new settings and restart Hand. **Clear Settings** removes the saved connection and restores Hand’s own provider configuration.

## Build for iOS

Use an Apple Silicon Mac with Xcode and Python 3.9 or later.

```sh
git clone --recurse-submodules https://github.com/sausheong/saush.git
cd saush
brew install meson ninja llvm lld libarchive
python3 tools/debian/build.py
tools/debian/verify.sh
open iSH.xcodeproj
```

For an existing checkout, run `git submodule update --init --recursive`. Select the **iSH** scheme in Xcode. To sign for your own device, set your development team and a unique root bundle identifier in [app/iSH.xcconfig](app/iSH.xcconfig), and enable the matching App Group for the app and its Files extension. Choose your device and run the scheme.

The builder verifies the pinned Debian slim layer and package checksums, installs the packages inside a temporary emulated guest and exports `build/debian/root.tar.gz`. Xcode builds this archive if missing. Rerun the builder after changing the [package manifest](tools/debian/packages.sha256) or [provisioning script](tools/debian/provision.sh). The verifier reimports the archive and checks package state, case-sensitive filenames and ARM64 instructions.

### Test the app

After building the image, run the offline Debian and shell checks from the repository root. The first run imports the image into `e2e_out/debian-arm64`. Later runs reuse that filesystem.

```sh
bash tests/e2e/e2e.bash -y
```

To start a disposable local shell on the Mac, run the following with an unused destination directory.

```sh
build/debian/host/tools/fakefsify build/debian/root.tar.gz build/debian/test-root
build/debian/host/ish -f build/debian/test-root /usr/local/bin/saush-login
```

To test the iOS app, supply a disposable booted simulator UDID and the full path to the simulator build of Saush.app. The test installs the app, uses an ephemeral SSH key for loopback SSH, SFTP and SCP, and checks Hand against a local model fixture. It creates guest files and temporarily overrides the launch command.

```sh
HAND_TOOLS=20 uv run --with asyncssh python tools/arm64-smoke.py "$UDID" "$APP"
xcrun simctl launch --terminate-running-process "$UDID" com.sausheong.saush
```

### Rebuild Hand and the remote file browser

Run [tools/build-arm64-tools.sh](tools/build-arm64-tools.sh) with Go 1.26.10. It builds Hand v0.3.4 from [commit 201bda7](https://github.com/sausheong/hand/tree/201bda7bf531e8622d9f2a06f82237619371dbc0) with the Saush patches and compiles the SFTP browser for Linux ARM64.

## Credits and licensing

Saush builds on [iSH](https://github.com/ish-app/ish) and its [ARM64 port](https://github.com/rohomelab/ish-arm64/tree/de124dd66124a15239cea1465164f74980ada245). See [LICENSE.md](LICENSE.md) and [LICENSE.IOS](LICENSE.IOS) for licensing terms. The repository also includes the [Hand license](app/Hand/LICENSE) and [SFTP dependency notices](app/Hand/SFTP-LICENSES).

## Privacy

Read the [Saush privacy policy](PRIVACY.md) for details about local files, Hand requests, and diagnostics.
