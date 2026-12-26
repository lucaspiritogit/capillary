# To do

What Capillary still needs for daily use, for less processor time and memory, and to do what Docker and OrbStack do. From a review of the code on 26 December 2026, most valuable first. A ticked item is done and has a check in `tests/`.

- [ ] **1. Dashboard Stop and Restart must respect the container's own grace period**
- [x] **2. No hang when the inotify limit is used up**
- [x] **3. Do not leak host ports when a container is killed while it starts**
- [x] **4. Restart the container DNS server when it dies**
- [x] **5. Stop, kill, rm -f and exit codes must work on a full disk**
- [x] **6. Protect the engine and its log collector from the OOM killer**
- [x] **7. Builder: right results after --no-cache, for ARG and defaults, and with a byte order mark**
- [x] **8. `capillary build` picks BuildKit for every BuildKit option, and NAME.dockerignore is honoured**
- [ ] **9. Images by ID with a list of tags: replaced images stay as <none>, rmi as in Docker**
- [x] **10. Repair the network after another program flushes the firewall**
- [x] **11. Large port ranges: network setup without the argument limit, and one rule per range**
- [x] **12. Configuration file with registry mirrors and defaults for logs and DNS**
- [x] **13. Opt-in group for using the engine without sudo**
- [x] **14. systemd service, readiness message, --version and --help, and no token in the log**
- [x] **15. Installer for more distributions, and an uninstaller**
- [ ] **16. Pulls: byte progress, no wait for the oldest layer, stop when the client leaves, shared layers once**
- [ ] **17. Store the unpacked size of each layer, and count right**
- [ ] **18. Limit the build cache by itself, and support --keep-storage**
- [ ] **19. A cached COPY must not write its files again**
- [ ] **20. One disk flush per pull or build instead of one per layer**
- [x] **21. Builder: check the whole file first, and skip stages that the target does not need**
- [ ] **22. Options of network create, and address pools**
- [ ] **23. Mount propagation (rslave, rshared) and bind-recursive**
- [ ] **24. Upgrade the engine without stopping containers**
- [x] **25. Builder: extra hosts, limits, shm size and custom networks**
- [ ] **26. Logging options compress, tag, labels, env and mode=non-blocking**
- [x] **27. New DNS servers for running containers after a change of Wi-Fi or VPN**
- [ ] **28. --link on the default network, and rm --link**
- [ ] **29. Complete container and exec inspect and stats, and refuse fields that are dropped today**
- [ ] **30. GET /distribution, docker search, and Docker's own answers for plugins and swarm**
- [x] **31. ONBUILD, symbolic --chmod, character patterns and escape in the own builder**
- [ ] **32. Let BuildKit use images that exist only in Capillary**
- [ ] **33. Dashboard: disk use and clean-up**
- [ ] **34. Dashboard: a shell in a container**
- [ ] **35. Less work while idle or busy: dashboard refresh, DNS answers, firewall writes, health checks**
- [ ] **36. Reach containers by name in the browser: NAME.capillary.localhost**
- [ ] **37. Images as mounts, --platform for save, load, history and inspect, and API version 1.48**
- [ ] **38. macvlan networks**
- [ ] **39. Volumes on block devices and network shares (driver_opts type, o, device)**
- [ ] **40. Dashboard: browse, download and upload files of containers and volumes**
- [x] **41. BuildKit behind a proxy: use this computer's certificates and proxy settings**

## Later

These could not be finished or checked on the Linux machine where this list was made.

- **File watchers in containers notice edits made on the Mac (FSEvents forwarding).** Probably the most valuable gap on macOS, since hot reload depends on it, but FSEvents and virtiofs need a real Mac. This sandbox has no macOS, no KVM and no vhost-vsock (CONFIG_VHOST_VSOCK is not set). What can be done now is a README note on the limit and on polling variables such as CHOKIDAR_USEPOLLING.
- **Mac app: keep containers running when the window closes, start at login, a quit command, settings page.** LaunchAgent, launchctl and the window's dialogs can only be checked on a Mac. Only option parsing and the plist text could be tested with blood test.
- **Mac: SSH agent in containers, ports of --network host containers, IPv6 ports.** Need vsock and a Mac. guest.sh and fakemac.sh cannot run on this kernel, and there is no IPv6 here.
- **Mac window: one /capillary/stats call instead of one per container, and no polling in the guest's port news.** mac/ needs the ui packages and macOS to run, and vm/guest needs vhost-vsock for its tests. An IR build alone does not show that the window still works.
- **GPU support through CDI (--gpus, --device vendor.com/class=name).** Parsing and device files could be tested with a made-up spec, but NVIDIA's specs rely on hooks that run host programs during the start. Whether that works, and is safe, needs a machine with an NVIDIA GPU.
- **User namespaces (userns-remap).** Opt-in work of XL size that touches layers, volumes, devices, cp, commit and exec, and needs the whole test suite run twice. Too large and too risky for one night next to the rest.
- **firewalld integration (a zone for the engine's bridges).** The need follows from firewalld's design and was not reproduced. It requires a guest with systemd and firewalld. Item 10 already repairs rules that another program removes.
- **Real checks of NFS, CIFS and ipvlan.** This kernel has no NFS, CIFS or ipvlan. Item 39 can only check the shared code path with a loop device and the time limit; a guest with these modules and a server is needed for the rest. The Mac's kernel would also need NFS and CIFS built in.
- **Logging drivers syslog, journald, gelf and fluentd.** Large, and journald cannot be checked here without systemd. The options in item 26 bring most of the value. Drivers stay refused by name.
- **Build independent stages at the same time.** Needs stages as separate processes with their own work folders, locked output and handed-over layer holds. Better done once items 7, 19, 20 and 21 have settled in the same code.
- **Published releases with ready-made binaries, and an update check.** What gets published, signed and versioned is the owner's decision. Item 15 prepares for it with --binary.
- **The systemd service and the installer on other distributions.** On Ubuntu 24.04 in QEMU, the service passed a restart, a crash and a reboot. `tests/install.sh` uses a stand-in for `dnf`, `pacman` and `zypper`, because their servers could not be reached. `REAL=1` lets them install the packages, which should be tried once.

## Not planned

- **CPU, cpuset, blkio and pause with cgroup v1.** Real, but current distributions use cgroup v2, where all of this works. The README names the limit and the options are refused, so it is of little use for daily driving.
- **Give the VM's memory back with a balloon device.** Already tried and measured (commit afbc36b, replaced by 5906ffc): macOS kept the memory. Stopping the idle VM is the better answer and is there.
- **Cache container specs in the daemon's memory.** The efficiency reader measured 2.4 ms for 200 containers. That is not worth giving up the design without state in memory.
- **BuildKit inside of the engine (/session, /grpc), and secrets or SSH in the own builder.** The classic client cannot send them, and BuildKit in a container already does this. An embedded one would cost memory all the time.
- **A DNS server for the host with resolvectl.** Merged into item 36. Names below .localhost need no change of the system's DNS, work without systemd-resolved, and can be tested here.
- **Splice and sleeping timers in the port relay.** The relay only serves ::1 and IPv6 clients of IPv4-only containers, one wakeup per second while such a connection is open. It cannot be tested here without IPv6, and the gain is small.
- **SCTP ports, --cgroup-parent, --squash, links to swarm.** Little demand. They are refused by name, which is the project's rule. SCTP is also not in this kernel.
- **Separate entries for restarting DNS, firewall flush, mirrors, image tags, dry COPY, cache limits, pull progress and propagation.** Reported by two or three readers each. Merged into items 4, 10, 12, 9, 19, 18, 16 and 23.
