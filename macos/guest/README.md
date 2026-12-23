# The Linux VM for the Mac app

The engine needs Linux, so the Mac app runs it in a small ARM64 virtual machine. This folder builds that machine from pinned Debian 13 packages.

```sh
./build.sh          # on Debian or Ubuntu, needs the Blood compiler (../../install.sh)
sudo ./test.py      # boots the result in QEMU, takes about a minute
```

`build.sh` writes to `out/`, which is not committed:

| File | What it is |
|---|---|
| `Image` | The kernel, uncompressed as `VZLinuxBootLoader` needs it |
| `initrd.img` | Finds and mounts the root disk |
| `root.img` | The read-only root disk, with the engine |
| `licenses/` | Licences and source locations. Ship this folder with the app |

Together they are about 50 MB, or 25 MB compressed. The same inputs give the same bytes.

## What the Mac app can rely on

**Boot.** `VZLinuxBootLoader` with `Image`, `initrd.img` and the command line `console=hvc0 quiet panic=1`. The VM needs `VZGenericPlatformConfiguration`, memory (tested with 768 MB; 2 GB is a good default), and these virtio devices:

- Block: `root.img`, attached read-only, and a writable data disk. Their order does not matter.
- Network with a NAT attachment. The address comes by DHCP.
- vsock, entropy, and a console (`hvc0`). The dashboard token is never written to the console, so it can be logged.

**Data disk.** Create it as an empty (sparse) raw file. The first boot formats it as ext4. Later boots only check it. It holds everything the engine keeps, so replacing the other files updates the app without losing images or containers. A disk that holds anything else is never formatted. Making the file larger later has no effect yet.

**vsock ports.** The app connects to these. It should not listen on vsock itself, because containers can connect to the host's ports.

| Port | What it does |
|---|---|
| 7117 | Forwards each connection to the dashboard on `127.0.0.1:7117` in the VM. The dashboard requires the header `Host: 127.0.0.1` or `localhost`, with any port |
| 7118 | Sends one line of JSON and closes, once the engine can be used |
| 7119 | Reads one line, answers `ok` or `error: ...`, and closes |
| 7120 | Reads one line such as `127.0.0.1 8080`, then forwards the connection to that address and port in the VM |

Connections are refused or reset for the first moments of booting, so retry until they work.

Port 7118 answers `{"token":"64 hex digits","ip":"192.168.64.5"}`. `ip` is the VM's address, where ports published on all addresses can be reached too. It can change, so ask again when needed, and it is `""` if there is no network after 30 seconds. If the VM cannot run the engine, the answer is `{"error":"a sentence for the user"}`.

Port 7120 is how the app reaches published container ports, also those published on `127.0.0.1` in the VM. Use `127.0.0.1` for a port on `0.0.0.0`. If nothing listens there, the connection closes without an answer.

Port 7119 takes:

- `time SECONDS`, with the current Unix time. Send it when the Mac wakes up. The VM also compares its clock with the virtual hardware clock every 5 seconds, so this only makes the correction immediate, and covers a missing hardware clock.
- `shutdown`. Containers get 8 seconds to stop, then the data disk is unmounted and the VM powers off. Allow 20 seconds before forcing it. `requestStop()` should do the same through the virtual power button.

After a crash or a forced stop, at most the last few seconds of changes are lost.

## Updating the packages

`./pin.sh 20261220T000000Z` writes `packages.lock` with the newest packages of that moment, from Debian's signed package lists. Do this for security updates to the kernel, OpenSSL and curl, because the VM does not update itself.

## Licences

`out/licenses/PACKAGES.txt` lists every package, its exact version, and where Debian publishes its source. Several, including the kernel, are under the GPL. Whoever distributes the DMG has to make sure that source stays available, for example by keeping a copy: a link to Debian's archive may not be enough for GPL version 2.

## What was tested

`test.py` passes in QEMU with an emulated ARM64 processor and the same kinds of devices. It has not been started with Apple's Virtualization framework yet. There, check first the hardware clock (the console says `no hardware clock` if it is missing) and the power button (`no power button`).
