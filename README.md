# MacPanel

**English** · [Français](README.fr.md)

A native macOS app (SwiftUI, macOS 26) to manage disk space, clean up caches, and check your packages and files.

## Install

You need a Mac running macOS 26 or later.

### With the .dmg file

1. Download the `.dmg` from the [latest release](https://github.com/devDavidjs/MacPanel/releases/latest), open it and drag MacPanel to **Applications**.
2. Open MacPanel from Applications. macOS blocks it, because Apple hasn't verified it yet.
3. Go to **System Settings → Privacy & Security**, scroll down to the message about MacPanel and click **Open Anyway**.

### From source

You also need [Xcode](https://apps.apple.com/app/xcode/id497799835) (free; open it once to finish its installation) and [Homebrew](https://brew.sh).

In Terminal, from the project folder:

    brew install xcodegen
    scripts/build.sh --install

This builds MacPanel, puts it in Applications and opens it.

### First launch

1. Click **Open Settings** on the welcome screen and turn on MacPanel under **Full Disk Access**. Without it, scans stay incomplete.
2. Quit MacPanel, then open it again.

The menu bar icon, opening at login and the low disk space alert are in **MacPanel → Settings…**.

### Antivirus (optional)

Scanning for known viruses uses [ClamAV](https://www.clamav.net). In **Files and Apps → Antivirus**, copy the command shown and paste it into Terminal.

### Update

MacPanel looks for a new version every day and offers to download it. You can turn this off in Settings.

Quit MacPanel, then replace it with the one from the new `.dmg`, or get the new version of the project and run `scripts/build.sh --install` again. With the `.dmg`, or without an Apple signing certificate on your Mac, macOS may ask for Full Disk Access again after each update.

### Uninstall

Turn off **Open at login** in Settings, quit MacPanel, then move it from Applications to the Trash.

## Develop

    scripts/build.sh            # builds dist/MacPanel.app
    scripts/build.sh --install  # and puts it in /Applications
    scripts/dmg.sh              # builds dist/MacPanel-<version>.dmg
    scripts/test.sh             # builds the app and runs the tests

The Xcode project is generated from `project.yml`. Code comments are in French.

### Publish a version

Commit your changes on `main`, then:

    scripts/release.sh 1.3

This runs the tests and builds the `.dmg` on your Mac. Only if everything passes, it pushes the code and creates the GitHub release with the `.dmg`. It needs the [GitHub CLI](https://cli.github.com) (`brew install gh`), signed in with `gh auth login`.

## Structure

- `Sources/Core`: the engine, with no interface, covered by `Tests/`.
- `Sources/Model`: the state of each section.
- `Sources/Views`: the interface.

## Safety rules

- Every deletion goes through `DeletionGuard` ([SafeDelete.swift](Sources/Core/SafeDelete.swift)), which refuses anything that isn't explicitly allowed.
- Permanent deletion is only for caches and folders that tools recreate. Everything else goes to the Trash.
- Docker is cleaned with its own commands, and volumes are never touched.
- A project folder tracked by Git is never offered for deletion.
- Only the names and versions of packages leave your Mac, to [OSV.dev](https://osv.dev). The update check reads the latest release on GitHub and sends nothing else.

## Translate

The app follows your Mac's language: French or English, and English for every other language. Texts are in `Resources/Localizable.xcstrings`, which you can open in Xcode to add a language (also declare it under `CFBundleLocalizations` in `project.yml`). In the code, displayed text is written in French, either in a SwiftUI view or with `tr("…")`. `scripts/test.sh` fails if a translation is missing.

## License

[MIT](LICENSE)
