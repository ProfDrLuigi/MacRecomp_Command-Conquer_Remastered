# Command & Conquer Remastered Collection for macOS

Native Apple silicon wrapper for Command & Conquer Remastered Collection.

## Features

- Tiberian Dawn and Red Alert in a single native macOS app.
- Familiar collection launcher with game and language selection, Steam folder import and a Finder shortcut to the imported game files.
- Native map editor.
- Import of an existing Steam installation into a private local game directory.
- Offline single-player campaigns with classic and remastered graphics.
- Separate game data, saves, configurations and custom maps.
- Quiver Launcher preparation and portable data-directory support.

## Requirements

- Apple silicon Mac with macOS 26.6 or later.
- An installed Steam copy of Command & Conquer Remastered Collection, build 1.153.11.25007.
- Approximately 25 GB of free storage for the import.

Open the wrapper, select the installed `CnCRemastered` folder, and wait for the import to finish. Choose Tiberian Dawn or Red Alert from the launcher. Game files are stored in `~/Library/Application Support/Command and Conquer Remastered Collection/GameData` and personal data in the adjacent `State` folder. Quiver can provide its own portable data location.

## Availability

[Download the macOS ARM64 wrapper v1.0.0](https://github.com/ProfDrLuigi/MacRecomp_Command-Conquer_Remastered/releases/download/v1.0.0/CnC-Remastered-Collection-1.0.0-macos-arm64.zip) · [Release notes and checksum](https://github.com/ProfDrLuigi/MacRecomp_Command-Conquer_Remastered/releases/tag/v1.0.0)

The ARM64 app package has been tested locally with both games' first campaign missions. The app uses the original installed Steam folder as its game input.

## Screenshots

Captured from the native wrapper running on Apple silicon.

![Collection launcher with Steam import and Finder shortcut](screenshots/launcher.png)

| Tiberian Dawn | Red Alert |
| --- | --- |
| ![Tiberian Dawn main menu](screenshots/tiberian-dawn-menu.png) | ![Red Alert main menu](screenshots/red-alert-menu.png) |
| ![Tiberian Dawn remastered gameplay](screenshots/tiberian-dawn-gameplay.png) | ![Red Alert remastered gameplay](screenshots/red-alert-gameplay.png) |

![Native Map Editor game selection](screenshots/map-editor.png)

[Quiver integration](QUIVER.md) · [Development sources](dev/)

Command & Conquer and all original game content belong to their respective owners. A personal copy of the game is required.
