# The Mac app

One window that shows the dashboard. The engine needs Linux, so the app runs it in the small VM from [`../guest`](../guest/README.md). For Apple silicon Macs with macOS 14 or newer.

```sh
./bundle.sh      # on a Mac, needs ../guest/out from a Linux machine. Writes out/Capillary.app
../package.sh    # the same, and puts it in ../out/Capillary.dmg
swift test       # on a Mac this needs Xcode. Works on Linux too, for the parts without a window or VM
```

The app only starts its VM from a signed bundle, so `swift run` is not enough. `bundle.sh` signs it ad hoc, which needs no Apple account.

| File | What it does |
|---|---|
| `Sources/Capillary/App.swift` | Menus, starting, reopening and quitting |
| `Sources/Capillary/MainWindow.swift` | The starting, dashboard and error views, and where links open |
| `Sources/Capillary/Machine.swift` | The VM, from start to shutdown |
| `AppIcon.svg`, `AppIcon.icns` | The icon. Run `icon.sh` after editing the SVG |
| `Sources/CapillaryCore` | Forwarding, published ports, the VM's answers, the files, and rules for links. No Apple-only code |

## How it behaves

- **The dashboard** is on `127.0.0.1:7117`, or on another free port if a program uses that one. Only this Mac can reach it, and only with the token, which the app keeps out of its log.
- **Closing the window** leaves containers running. Click the Dock icon to get it back. Quitting stops them, which can take 20 seconds.
- **Published ports** open on `127.0.0.1` of the Mac within 2 seconds of the container starting, and close when it stops. This is so for every published port, also one on `0.0.0.0`, which Docker would open to other computers. The guest tells its engine with `/run/tcp-only` to refuse UDP ports and IPv6 addresses. Links to them open in the default browser.
- **A port that cannot be opened** is named above the dashboard, with the reason, for as long as that lasts. Its link shows the same reason instead of another program's page. The app tries again every 10 seconds. Ports below 1024 are refused by macOS, and two containers cannot share a port by using different addresses.
- **The VM** gets 2 GB of memory and half of the processor cores, at least two.

## Where things are

| Path | What it is |
|---|---|
| `~/Library/Application Support/Capillary/data.img` | All images and containers. It holds up to 64 GB and takes about 1.2 GB when empty, whatever size Finder shows. Space does not come back when you remove images |
| `~/Library/Logs/Capillary/console.log` | The VM's console. `console.previous.log` is from the start before |

## Signing and notarizing

This is only needed to give the DMG to others without a warning from macOS. It takes a paid Apple Developer account, with a Developer ID Application certificate in the keychain. Save the notary credentials in the keychain once. It asks for an app-specific password:

```sh
xcrun notarytool store-credentials capillary --apple-id YOU@EXAMPLE.COM --team-id TEAMID
```

Then:

```sh
SIGN="Developer ID Application: YOUR NAME (TEAMID)" NOTARY_PROFILE=capillary ../package.sh
```

Nothing secret goes in the repository or the command. With `SIGN` alone, the DMG is signed but macOS still blocks its first launch elsewhere. Before giving it to anyone, read about licences in [`../guest/README.md`](../guest/README.md#licences).

## Checking it on a Mac

The tests do not cover the window or the VM, so check those by hand:

1. Build the VM and copy it to the Mac as in the [main README](../../README.md#mac-app-older-version), then run `../package.sh`. It checks the DMG, the signature, the entitlement and the VM files itself. Open `../out/Capillary.dmg`, drag the app to Applications and open it from there. The icon should show in Finder and the Dock.
2. The dashboard should appear within a few seconds. Run `nginx:alpine` from it.
3. Run `nginx:alpine` with ports `8080:80` and click the link: the nginx page should open in the browser. Remove the container, and `curl 127.0.0.1:8080` should be refused. Then run `python3 -m http.server 8080` in Terminal and start such a container again: a message above the dashboard should name port 8080. Stop Python, and the message should go away within 15 seconds. Port `80:80` should give a message too.
4. Close the window and click the Dock icon. Copy and paste in a field, and press Command-R.
5. Quit, open the app again, and check that the image and the container are still there.
6. Look in the log for `no hardware clock`, `no power button` or `did not shut down in time`. None of them should be there.
