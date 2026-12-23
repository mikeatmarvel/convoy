fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios test

```sh
[bundle exec] fastlane ios test
```

Run the tests against local Firebase emulators. Options: device:"iPhone 17"

### ios build

```sh
[bundle exec] fastlane ios build
```

Signed App Store build, not uploaded. Options: build_number:12 version:1.0.1

### ios version

```sh
[bundle exec] fastlane ios version
```

Set the version for the next release, in project.yml and the Xcode project. Options: number:1.0.2

### ios beta

```sh
[bundle exec] fastlane ios beta
```

Build and upload to TestFlight. Options: build_number:12 version:1.0.1

### ios check

```sh
[bundle exec] fastlane ios check
```

Check the App Store Connect key and show the latest TestFlight build, changing nothing

### ios listing_check

```sh
[bundle exec] fastlane ios listing_check
```

Check the App Store text, links and screenshots, sending nothing

### ios listing

```sh
[bundle exec] fastlane ios listing
```

Send the App Store text, categories, age rating and screenshots. Never submits for review. Options: yes:true (don't ask first)

### ios free_everywhere

```sh
[bundle exec] fastlane ios free_everywhere
```

Set the price to free and make the app available in every country. Countries already set are left alone

### ios privacy

```sh
[bundle exec] fastlane ios privacy
```

Send the App Privacy answers in fastlane/app_privacy.json and publish them. Asks for your Apple ID and a code

### ios submit

```sh
[bundle exec] fastlane ios submit
```

Submit a build for App Store review, released as soon as Apple approves it. Options: build_number:8 (default: the newest)

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
