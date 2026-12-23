# Capillary

A container engine for Linux, written in Blood. On macOS, the package in `vm/` runs that engine in a small Linux VM, and the package in `mac/` is its native window. `macos/` is an older Mac app in Swift. `README.md` explains the design and what each file does.

- **To run or build containers with it,** read `.claude/skills/capillary/SKILL.md` first.
- **To build the engine,** run `./install.sh`, or `blood build capillary.main -o ./capillary` once Blood is installed in `~/.blood/bin`. On macOS, run `vm/package.sh app`, which writes `vm/out/Capillary.app`.
- **To test a change,** start the new build with `sudo ./capillary`, then run `sudo ./tests/e2e.sh` in another terminal. The tests use the real Docker CLI and take about 90 seconds. On macOS, run `./tests/mac.sh` after `vm/package.sh app`. It starts its own VM, and needs no `sudo`.
- **To build the Mac app,** run `vm/package.sh`. For the older one, run `macos/guest/build.sh` on Linux, copy its `out` folder to an Apple silicon Mac, and run `macos/package.sh` there. It writes `macos/out/Capillary.dmg`. There is no CI for it.
- **After editing `web/index.html`,** run `web/embed.sh`. Don't edit `page.blood` by hand.
- Refuse options the engine does not support. Never ignore them silently.
