# Capillary

A container engine for Linux, written in Blood. `README.md` explains the design and what each file does.

- **To run or build containers with it,** read `.claude/skills/capillary/SKILL.md` first.
- **To build the engine,** run `./install.sh`, or `blood build capillary.main -o ./capillary` once Blood is installed in `~/.blood/bin`.
- **To test a change,** start the new build with `sudo ./capillary`, then run `sudo ./tests/e2e.sh` in another terminal. The tests use the real Docker CLI and take about 20 seconds.
- **After editing `web/index.html`,** run `web/embed.sh`. Don't edit `page.blood` by hand.
- Refuse options the engine does not support. Never ignore them silently.
