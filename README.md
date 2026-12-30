# PlayRedirect

Send the Mac Play/Pause key to your preferred music app, even when a browser has the active media session. If the player is closed, the first press opens it. Subsequent presses toggle playback. Other media keys keep their usual behavior.

**[Download for macOS 13+](https://github.com/tigran-halatrian/PlayRedirect/releases/download/v2.1.1/PlayRedirect-macOS.zip?download=1)** · Apple Silicon and Intel · [Инструкция на русском](README.ru.md) · [Release notes and checksums](https://github.com/tigran-halatrian/PlayRedirect/releases/latest)

While the screen is locked, macOS handles Play/Pause using its current media session. The selected app takes priority again after unlock.

## Get started

1. Extract the ZIP and open **Install.command**. Choose whether to start at login. PlayRedirect starts immediately either way.
2. Allow PlayRedirect in **System Settings → Privacy & Security → Accessibility**. After an update you may need to remove the old entry and add the installed copy again. Allow up to 10 seconds for detection.
3. Choose a player in the settings window. Reopen PlayRedirect from your home Applications folder to change players, pause interception or change login behavior. The installed path is `~/Applications/PlayRedirect.app`.

The ZIP includes a prebuilt app with an ad hoc signature and no Apple notarization. If macOS blocks launch, verify the release source and checksum before using **Open Anyway** under Privacy & Security. You can also build from source.

| Player | How it works |
| --- | --- |
| Yandex Music (default) | Finds the current playback button through Accessibility. If the window was closed, reopen it once to expose the controls. Player updates can change these controls. |
| Apple Music | Uses the playpause Apple Event. Allow Automation when prompted. |
| Other apps | Launch works for installed apps. Playback requires one accessible Play or Pause button with a supported English or Russian label. |

For apps that bind playback to Space, enable **Send Space to this app**. This per-app option replaces automatic control and sends a keystroke directly to the selected process. Some apps ignore background keys. A focused text field can receive a space.

PlayRedirect runs locally. It filters the Play/Pause media key, reads player controls and stores preferences on your Mac. A per-user LaunchAgent handles login and crash recovery.

## Build and maintain

With Apple Command Line Tools installed, run `./build.sh` for a native build or `./package.sh` for the universal ZIP and SHA256SUMS. Set SIGN_IDENTITY to use your own signing identity.

Run these commands from the source directory or extracted release folder. Installation saves a backup and prints its path. Keep the extracted folder for removal or rollback.

```sh
./install.sh                  # preserve login preference, default on
./install.sh install --login
./install.sh install --no-login
./install.sh uninstall
./install.sh rollback "/path/to/backup"
```

## Verify playback

With Yandex Music open, check that Play/Pause changes playback twice without switching focus. Repeat after restarting the player and waking the Mac. To inspect recent events, run the following command.

```sh
/usr/bin/log show --last 15m --style compact --predicate 'process == "PlayRedirect" AND eventMessage BEGINSWITH "PlayRedirect:"'
```

[MIT license](LICENSE)
