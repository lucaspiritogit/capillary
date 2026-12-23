# Capillary

A small container engine written in [Blood](https://github.com/anomalyco/blood). It downloads ordinary Docker images, runs them, and works with the Docker command line you already have.

A capillary is the smallest blood vessel. This is the smallest container engine we could make in Blood.

> **Experimental.** Blood is pre-alpha and so is this. Use it on a test machine, and only run images you trust.

## Try it

You need Linux, or Windows with WSL2, on x86-64. For a Mac, see [On macOS](#on-macos). Ubuntu 24.04 is the easiest choice. On Windows, `wsl --install -d Ubuntu-24.04` sets that up, and everything below runs inside Ubuntu.

```sh
./install.sh        # installs the Blood compiler, then builds capillary
sudo capillary      # leave this running
```

In a second terminal, use the normal Docker CLI. If you don't have it, this gets the CLI alone:

```sh
curl -fsSL https://download.docker.com/linux/static/stable/x86_64/docker-29.10.1.tgz | sudo tar xz -C /usr/local/bin --strip-components=1 docker/docker
```

```sh
cap-docker run --rm alpine echo "hello from Blood"
cap-docker run --rm -it alpine sh
cap-docker run -d --name web -p 8080:80 nginx:alpine
curl localhost:8080
cap-docker ps
cap-docker logs web
cap-docker exec -it web sh
cap-docker rm -f web
```

`cap-docker` is a small script that `install.sh` adds. It runs the normal `docker` command against Capillary, with `sudo` if needed.

### On macOS

On a Mac, Capillary is not its own engine. It is a thin daemon in front of Docker: it passes what the Docker CLI sends to `dockerd`, and shows the containers in a window. Containers need Linux, so `dockerd` itself still runs in a Linux virtual machine.

You need macOS 15 or newer on Apple Silicon, the Xcode command line tools 16.3 or newer, and Docker. Any `dockerd` with a unix socket will do, and it must be running.

```sh
./install.sh        # asks for your password, to copy into /usr/local/bin
capillary           # no sudo. Opens the window. Leave this running
```

Then use `cap-docker` as above. Capillary looks for Docker at `/var/run/docker.sock`. For another place, set `DOCKER_HOST=unix:///path/to/docker.sock` when you start it.

- Everything your Docker supports works, including BuildKit, Compose, networks and `docker cp`. Isolation is Docker's too.
- Containers, images and volumes belong to Docker. Plain `docker` shows the same ones, and they stay when you stop Capillary.
- The window is a native app, not a web page, so there is no port or token. Closing it leaves Capillary running, and `capillary-dashboard` opens it again. `capillary --dashboard off` starts without it.
- The socket is in `~/.capillary`, which only you can open.

The rest of this page describes the Linux engine.

### Networking

Each container gets its own address on a private network, internet access, and the ports you publish with `-p`. As in Docker, `-p 8080:80` can be reached from other computers too. Use `-p 127.0.0.1:8080:80` to keep it on this one.

Containers can reach each other by IP address, but not by name yet. Only TCP ports over IPv4 can be published.

### Build an image

```sh
cap-docker build -t my-app .
cap-docker run --rm my-app
```

Capillary has its own builder. `DOCKER_BUILDKIT=0`, which `cap-docker` sets, tells the Docker CLI to use it. The CLI prints a deprecation note each time, which you can ignore. Unchanged steps are reused. `cap-docker builder prune -a` clears the ones no image uses.

It supports several stages, `ARG`, `COPY --from`, `--chown`, `--chmod` and `.dockerignore`. It refuses heredocs, `RUN --mount`, and `ADD` with a URL or an archive. It ignores `VOLUME`, `HEALTHCHECK` and `STOPSIGNAL`, and says so.

### AI agents

[`.claude/skills/capillary/SKILL.md`](.claude/skills/capillary/SKILL.md) teaches coding agents to use Capillary. Claude Code finds it by itself in this repository, and other agents are pointed to it by `AGENTS.md`. To use it in another project, copy the `capillary` folder into that project's `.claude/skills/`, or into `~/.claude/skills/` for all of them.

### Dashboard

`sudo capillary` prints a link such as `http://127.0.0.1:7117/#token=...`. Open it to run and look after containers in the browser:

- **Containers:** CPU and memory with a line for the last 2 minutes, search, sorting, and buttons to start, stop, restart and remove.
- **Details:** click a container for its settings, larger charts and its live log. The log has colours, search and download. Environment values stay hidden until you ask for them.
- **Images:** pull with progress for each layer, see which containers use an image, and clean up untagged ones.
- **Run a container:** a form for ports, variables, volumes and limits. It also shows the same run as a `cap-docker` command to copy.

It works on a phone-sized window, in light and dark, and with the keyboard alone. Press `?` for the shortcuts. The lines start when you open the page, because the engine keeps no history.

The page only answers on this computer, and only with the token from the link. Treat that link like a root password. Change the port with `sudo capillary --dashboard 8000`, or turn the page off with `--dashboard off`.

It can run next to Docker. It has its own socket, and keeps its files in `/var/lib/capillary`.

## How it compares

Measured on one Linux machine on 23 December 2026 with `alpine true` and networking off. Docker was 29.10.1.

| | Capillary | Docker Engine |
|---|---|---|
| Engine memory, idle | 1.6 MB | 151 MB |
| Engine memory, 10 containers | 1.6 MB | 204 MB |
| `docker run --rm`, median of 20 | 44 ms | 175 ms |

With networking on, Capillary takes 51 ms. Docker does more in that time, including system call filtering. These numbers will rise as features are added. The dashboard adds 0.6 MB while it is open, and 1 MB with a log on screen.

## How it works

- **No memory of its own.** Everything the engine knows is a file in `/var/lib/capillary`. The daemon only waits for connections and for finished containers.
- **One process per request.** Each connection gets a short-lived process. A crash there cannot stop the engine.
- **No helper per container.** The daemon adopts each container directly, and containers write straight to their log files. Only containers with a terminal (`-t`) or published ports (`-p`) need one extra process, which takes about 0.7 MB.
- **Images are checked.** curl does the HTTPS, and Blood verifies every SHA-256 digest while it unpacks.

| File | What it does |
|---|---|
| `main.blood` | The daemon loop |
| `api.blood` | The Docker API calls |
| `http.blood` | A small HTTP server |
| `build.blood` | Building images from a Dockerfile |
| `web.blood`, `web/index.html` | The dashboard. Run `web/embed.sh` after editing the page |
| `run.blood` | Namespaces, overlayfs, limits, starting and stopping |
| `net.blood` | Container networking and published ports |
| `registry.blood` | Downloading and unpacking images |
| `store.blood` | The files on disk |
| `sys.blood` | System calls |
| `mac.blood` | The daemon on macOS |
| `mac/` | Its window, a separate Blood package |
| `vm/` | Work in progress: a small Linux VM for macOS that runs Capillary's own engine, so Docker isn't needed. `install.sh` doesn't use it yet. `vm/guest/` builds its Linux image |

## What is missing

- **Custom networks, container names in DNS, and UDP or IPv6 ports.**
- **Compose, restart policies, CPU limits, health checks and registry logins.**
- **A system call filter (seccomp) and user namespaces.** Containers get separate namespaces, fewer privileges and hidden kernel files, but isolation is weaker than Docker's.
- **An engine of its own on macOS, and a Windows app.**

Options it does not support are refused with an error, not ignored.

Known problems:

- Rebuilding an image does not notice that a file downloaded by a `RUN` step has changed. Use `--no-cache`.
- Published connections reach the container from the engine's address, so it does not see the client's.
- `sudo` and other set-user-ID programs don't gain privileges inside a container.
- A program that runs `echo x > /dev/stdout` clears its earlier log.
- Restarting the daemon stops running containers.
- Memory and process limits have been tested with cgroup v1 only. WSL2 and most current systems use v2.

## Tests

With the daemon running:

```sh
sudo ./tests/e2e.sh     # Linux
./tests/mac.sh          # macOS
```
