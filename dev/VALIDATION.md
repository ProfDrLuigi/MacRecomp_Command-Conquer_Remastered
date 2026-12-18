# Steam edition wrapper (1.153.11.25007)

The signed Steam build uses a different PE layout from the previous private C&C port. The new `steam-profile.json` pins the exact original and relocated images of both the client and the mission server. The game-independent Swift importer copies and verifies user-supplied assets, creates the required private PE mappings, extracts the original launcher artwork at import time and atomically installs the result. The application stores game assets under GameData and persistent state under State. Re-imports retain personal data.

## Native build

Use the existing pinned PCNative environment, with `PCNATIVE_DEPS_ROOT=/Volumes/Swap/Recomp-Stuff/PCNative`. Run `build_recomp.py --profile steam-profile.json --input ORIGINAL_FILE --module FILE_NAME --output BUILD/OUTPUT --allow-partial` separately for each row in the profile. Use `--platform offline` for ClientG.exe only. Run the same command with `runtime-profile.json` for each pinned Microsoft runtime input. The original source files and native outputs remain in private local storage.

Link the two ARM64 hosts with `build_bootstrap.py --steam-wrapper --platform offline --output BUILD --runtime-profile runtime-profile.json`. Supply the pinned native DXVK/COM graphics build through `--graphics-root` for the client and `--instance-server` for the server. Use the existing native dependency options for SDL, FAudio and FreeType. The native map editor can be built with `editor_build.py`.

Assemble a local app using `package_steam_wrapper.py`, specifying the private build location, compatible native frameworks, pinned runtime input folder, native editor and license directories, and the previous collection app icon (`--icon /Volumes/Swap/Recomp-Stuff/PCNative/builds/cnc-remastered/assets/AppIcon.icns`). The packager verifies the icon hash and installs it as the bundle icon. It builds and signs the launcher, session supervisor and importer and rewrites native dependency paths so the app is relocatable.

Standalone import uses the folder selected in the launcher. Quiver invokes the same wrapper with `--prepare --game=FOLDER --home=DATA_DIRECTORY`. The app stores all imported files below that root.

## Validation

- Native client and mission server code generation completed for the new pinned input.
- The importer accepted the supplied Steam installation and copied all 335 recorded game data files (25,824,590,872 bytes).
- All nine launcher bitmaps were extracted and validated against their source DIB hashes. A native 560-point-wide window rendered the original layout with the added import row.
- The standalone default Application Support directory and a separate portable data root both passed the native import. Re-import retained the language preference; invalid input returned exit 20 and retained the previous import.
- Tiberian Dawn reached the first GDI mission, and the space-bar switch to HD graphics rendered the units and terrain. Red Alert reached the Allies mission "In the Thick of It" after restoring the old PSLLD, cooperative scheduling, blitter and line-clipper implementations. The original signed Steam DLL's pinned code ranges matched the earlier mapped inputs byte-for-byte; the native PSLLD fixture passed 23,680 cases.
- Both main menus, campaign selection, Bink briefings, local mission server and the map editor's game chooser were exercised on Apple silicon. The launcher Finder button opened the actual GameData directory.
- All five host executables are ARM64 and the assembled app passed strict deep ad-hoc code signature verification. Original game data and extracted artwork are imported at runtime. The app supplies the five pinned Microsoft runtime DLL inputs in addition to the native host and graphics libraries.
- The release manifest passed validation against the official RecompLauncher JSON schema. The CLI preparation and both game target arguments were exercised locally. The Quiver application itself and Internet multiplayer have not been tested.
