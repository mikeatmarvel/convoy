fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## Android

### android internal

```sh
[bundle exec] fastlane android internal
```

Build and upload to the Android Automotive OS internal testing track

### android all

```sh
[bundle exec] fastlane android all
```

Everything at once: build, upload to automotive:internal, and update the listing text, icon, feature graphic, phone screenshots and release notes

### android promote

```sh
[bundle exec] fastlane android promote
```

Promote the current internal build to production, staged

### android listing

```sh
[bundle exec] fastlane android listing
```

Upload the store listing: text, icon, feature graphic and phone screenshots

### android screenshots

```sh
[bundle exec] fastlane android screenshots
```

Take the store screenshots on a running Android Automotive emulator, then frame them as the phone screenshots and feature graphic. Uploads nothing. Options: phone:false (car shots only)

### android check

```sh
[bundle exec] fastlane android check
```

Check the service account key and listing without changing anything

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
