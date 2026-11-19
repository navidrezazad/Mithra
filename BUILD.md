# Building and installing Mithra

This fork ships as `Mithra.app` (it was `CodeEditV2.app` until November 2026). Day-to-day use runs from `/Applications/Mithra.app`, not from Xcode's DerivedData.

The bundle ID is still `app.codeedit.CodeEditV2`, and the app keeps its files under that name (`~/Library/Application Support/CodeEditV2`, see `AppRuntime.storageName`), so settings, themes, editor state and Agents tab names carry over. Changing either would start the app with empty settings.

Use the **Release** configuration for the copy you use every day. Debug builds compile Swift without optimization (`-Onone`) and C, including the tree-sitter syntax highlighters, at `-O0`, so typing, highlighting and scrolling are noticeably slower and use more CPU.

## Build

```
xcodebuild -project CodeEdit.xcodeproj \
           -scheme CodeEdit \
           -configuration Release \
           -destination 'platform=macOS' \
           -skipPackagePluginValidation \
           -skipMacroValidation \
           ENABLE_CODE_COVERAGE=NO \
           CODE_SIGN_IDENTITY=- \
           build
```

`ENABLE_CODE_COVERAGE=NO` matters: Xcode otherwise builds this scheme with code-coverage instrumentation, which adds counters to every function and slows the app down. Builds made without it, including the Debug builds used until November 2026, carry that overhead.

`CODE_SIGN_IDENTITY=-` signs the app ad hoc, like the Debug build. Without it, the Release configuration asks for a development team.

The built bundle lands in the scheme's `BUILT_PRODUCTS_DIR`:

```
xcodebuild -project CodeEdit.xcodeproj -scheme CodeEdit -configuration Release -showBuildSettings \
  | awk -F' = ' '/BUILT_PRODUCTS_DIR/ {print $2; exit}'
```

For a debugging session, build with `-configuration Debug` instead.

## Install to `/Applications`

A successful build does **not** update the app launched from Dock/Spotlight. The running app is the one in `/Applications`, so code changes are only observable after replacing it:

```
killall Mithra 2>/dev/null
BUILT="$(xcodebuild -project CodeEdit.xcodeproj -scheme CodeEdit -configuration Release -showBuildSettings \
          | awk -F' = ' '/BUILT_PRODUCTS_DIR/ {print $2; exit}')/Mithra.app"
BACKUPS="$HOME/Developer/CodeEditV2-app-backups"
mkdir -p "$BACKUPS"
ditto -c -k --keepParent "/Applications/Mithra.app" "$BACKUPS/Mithra-$(date +%Y%m%d-%H%M%S).zip"
ls -t "$BACKUPS"/Mithra-*.zip | tail -n +4 | xargs rm -f   # keep the three newest backups
rm -rf "/Applications/Mithra.app"
ditto "$BUILT" "/Applications/Mithra.app"
open "/Applications/Mithra.app"
```

Backups are zipped outside `/Applications`. Unzipped copies there register several apps with the same bundle ID, and macOS can then launch or use an old copy. For the same reason, remove an old `/Applications/CodeEditV2.app` once Mithra is installed. Backups made before the rename unzip as `CodeEditV2.app`.

If a bug fix appears to have no effect at runtime, check the install step before anything else.

To roll back, quit the app and unzip a backup over `/Applications/Mithra.app`:

```
rm -rf "/Applications/Mithra.app"
ditto -x -k "$HOME/Developer/CodeEditV2-app-backups/<backup>.zip" /Applications
```
