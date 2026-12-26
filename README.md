# Android File Transfer Revamped

Browse your Android device and copy files and folders between it and your Mac
over USB. Drag items between the app and Finder to upload or download them. Simple and straight to the point.

<img width="976" height="613" alt="output" src="https://github.com/user-attachments/assets/53d58a85-4fc8-4466-b701-f4e83796d7b7" />

## Why this app exists

The original Android File Transfer for Mac is no longer
maintained, and plugging in a phone is still a useful way to move files.

Most Android devices support USB File Transfer (MTP), which gives you access to
the files and folders Android shares over USB without enabling USB debugging.
If you already have a cable handy, there’s no wireless setup, and USB can be
faster for large transfers.

Other apps offer these functionalities, but they tend to have too many features and complications. Android File Transfer Revamped rekindles the spirit of the original app, and is focused one thing, and one thing right: transfer files.

## Get started

You’ll need an Apple silicon Mac running macOS 14 or later.

1. Download `AndroidFileTransferRevamped-macOS-arm64.zip` from the repository’s
   GitHub **Releases** page. Unzip it and open
   **Android File Transfer Revamped**. You can also build from source using the
   steps below.
2. Connect your Android device to your Mac with a USB cable that supports data.
3. Unlock the device, tap its USB notification, and choose **File Transfer**
   (sometimes labelled **File Transfer / Android Auto** or **MTP**).
4. Open a folder in the app. Drag files or folders from Finder into the app to
   upload them, or from the app into Finder to download them.

If the phone doesn’t appear, check that it’s unlocked and still set to
**File Transfer**. Try another data-capable cable if the USB notification
doesn’t appear.

The release app is ad hoc signed and unnotarized. If Gatekeeper blocks it and
you trust the download, open **System Settings → Privacy & Security** and look
for **Open Anyway** after attempting to launch the app.

## Build from source

Install Xcode, then run this from the repository root:

```bash
./scripts/run.sh
```

If XcodeGen is installed (`brew install xcodegen`), the script regenerates the
Xcode project from `project.yml`. Otherwise it uses the checked-in project.
Homebrew is also needed if the vendored libraries are missing and the script
needs to fetch them.

| Command | What it does |
| --- | --- |
| `./scripts/run.sh demo` | Opens a simulated Pixel 4a with sample files, no phone required |
| `./scripts/run.sh build` | Builds the app without launching it |
| `./scripts/run.sh test` | Runs the Swift and native bridge tests, no phone required |
| `./scripts/run.sh release` | Builds and launches the Release configuration |
| `./scripts/run.sh clean` | Removes the local `build/` directory |

Run `./scripts/run.sh --help` for all options.

## Transfer safety and recovery

When an item with the same name already exists, **Copy New** keeps both items
by adding a number to the incoming name. **Replace** saves the previous file
or entire folder in the destination as
`Android File Transfer Revamped Backup <unique ID>`. Replacing requires space
for both versions. Folders are replaced as a unit. **Cancel** skips the copy.

- **Downloads to your Mac** stage files on the destination volume and check
  their sizes before moving them into place. A failed or cancelled download
  leaves the existing item alone.
- **Replacement uploads** stage the new item as
  `Android File Transfer Revamped Incoming <unique ID>`. If the phone
  disconnects, refresh the folder and check for incoming or backup items. If
  the original name is missing, rename the backup to restore it. Interrupted
  uploads can leave partial files or folders on the phone.
- **Keep the source for important transfers** until you verify the copy. Size
  checks can miss corruption that leaves the file size unchanged. Symbolic
  links and special files are unsupported, and an unreadable entry fails the
  transfer. Deleting from the device is permanent, and a batch deletion can
  stop partway through.

## Project layout

- `AndroidFileTransferRevamped/` contains the SwiftUI app and view models.
- `AndroidFileTransferRevampedCore/` contains the USB transport and simulated
  device.
- `CLibMTP/` bridges Swift to libmtp.
- `Vendor/` contains the bundled libmtp and libusb libraries, sources, patches,
  and licenses.
- `project.yml` defines the generated Xcode project.

## Maintenance

### Publishing a release

Push a tag on a commit containing `.github/workflows/release.yml`. Replace
`YOUR_REMOTE` with the remote where you publish releases.

```bash
git tag v1.2.3
git push YOUR_REMOTE refs/tags/v1.2.3
```

Any tag triggers the workflow. GitHub Actions runs the tests, builds the
Release configuration, verifies the app signature, and publishes a GitHub
Release with generated notes and the arm64 zip. The tag names the release.
The app version comes from `AndroidFileTransferRevamped/Info.plist`.

### Rebuilding native dependencies

- Run `bash scripts/build-libusb.sh` to rebuild arm64 libusb from the
  checksum-verified 1.0.30 archive for macOS 14.
- Run `./scripts/build-patched-libmtp.sh` with Xcode command line tools,
  `pkg-config`, and Homebrew libusb to rebuild the patched libmtp 1.1.23.
  The patch caps each USB cancel/status request at one second and gives
  cancellation cleanup a two-second deadline. The build script checks this
  against simulated unresponsive, busy, and streaming devices.
- Run `./scripts/vendor-libs.sh` to refresh both libraries. It also applies
  the libmtp cancellation patch.
- Run `bash scripts/tests/transfer-safety.sh` to run the native bridge tests
  on their own.

## License

Android File Transfer Revamped is licensed under the [Apache License 2.0](LICENSE).
Bundled dependencies have their own licenses in [Vendor/](Vendor/).
