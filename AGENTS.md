# Capillary

A container engine for Linux, written in Blood. On macOS it is a thin daemon that forwards to an existing dockerd, with a native window from the separate package in `mac/`. A separate Mac app in `macos/` runs the Linux engine itself in a small VM. `README.md` explains the design and what each file does.

- **To run or build containers with it,** read `.claude/skills/capillary/SKILL.md` first.
- **To build the engine,** run `./install.sh`, or `blood build capillary.main -o ./capillary` once Blood is installed in `~/.blood/bin`. For the macOS window, run `blood build dashboard.main -o ../capillary-dashboard` inside `mac/`.
- **To test a change,** start the new build with `sudo ./capillary`, then run `sudo ./tests/e2e.sh` in another terminal. The tests use the real Docker CLI and take about 20 seconds. On macOS, start it with `./capillary --dashboard off` and run `./tests/mac.sh`, both without `sudo`.
- **To build the Mac app,** run `macos/guest/build.sh` on Linux, copy its `out` folder to an Apple silicon Mac, and run `macos/package.sh` there. It writes `macos/out/Capillary.dmg`. There is no CI for it.
- **After editing `web/index.html`,** run `web/embed.sh`. Don't edit `page.blood` by hand.
- Refuse options the engine does not support. Never ignore them silently. With the macOS daemon, dockerd decides what is supported.
