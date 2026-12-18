# Quiver integration

- Platform: macOS, Apple silicon (arm64), macOS 26.6 or later
- Game version: Steam 1.153.11.25007
- App version: 1.0.0
- Release: [v1.0.0](https://github.com/ProfDrLuigi/MacRecomp_Command-Conquer_Remastered/releases/tag/v1.0.0)
- Download: [CnC-Remastered-Collection-1.0.0-macos-arm64.zip](https://github.com/ProfDrLuigi/MacRecomp_Command-Conquer_Remastered/releases/download/v1.0.0/CnC-Remastered-Collection-1.0.0-macos-arm64.zip)
- Manifest: [recomplauncher.json](recomplauncher.json)

The preparation command takes the installed Steam game folder, checks the supported original executable and files, and imports the collection into the data directory. Both games use the same imported installation. The app supports a portable data directory supplied through `--home=`; its standalone launcher uses Application Support. The release archive contains the app and the manifest at its root.

The manifest follows the [RecompLauncher developer format](https://github.com/elripalda/RecompLauncher/blob/main/docs/DEVELOPERS.md). The manifest passes the official JSON schema. The native preparation command, default and portable data roots, repeat import, rejection of unsupported input, both game launch targets and first campaign missions were tested locally. Direct launch through Quiver itself is pending.
