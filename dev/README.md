# Native wrapper development

The game-independent wrapper code is developed in [PCNative's C&C port](https://github.com/ProfDrLuigi/PCNative/tree/main/ports/cnc-remastered). The checked-in files document the native launcher, Steam folder importer, pinned version and packaging workflow. The native recompiler and runtime are maintained in PCNative.

Build products and original game inputs belong outside Git. The prepared release app is assembled from native client and server hosts, the native editor, graphics dependencies and the native folder importer. End users select their installed Steam game folder.
