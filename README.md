# Capillary

A small container engine written in [Blood](https://github.com/anomalyco/blood). It downloads ordinary Docker images, runs them, and works with the Docker command line you already have.

A capillary is the smallest blood vessel. This is the smallest container engine we could make in Blood.

> **Experimental.** Blood is pre-alpha and so is this. Use it on a test machine, and only run images you trust.

## Try it

You need Linux, or Windows with WSL2, on x86-64. ARM64 Linux works too, see [below](#arm64-linux). For a Mac, see [On macOS](#on-macos). Ubuntu 24.04 is the easiest choice. On Windows, `wsl --install -d Ubuntu-24.04` sets that up, and everything below runs inside Ubuntu.

```sh
./install.sh        # installs the Blood compiler, then builds capillary
sudo capillary      # leave this running
```

In a second terminal, use the normal Docker CLI. If you don't have it, this gets the CLI alone:

```sh
curl -fsSL https://download.docker.com/linux/static/stable/$(uname -m)/docker-29.10.1.tgz | sudo tar xz -C /usr/local/bin --strip-components=1 docker/docker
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

Containers need Linux, so Capillary runs its engine in a small Linux virtual machine. It starts in about half a second. You need no other Docker engine, only the `docker` command if you want to use it.

You need a Mac with Apple silicon, macOS 15 or newer, and the Xcode command line tools 16.3 or newer. There is no download yet. There are two ways to build it:

- **As a command:** `./install.sh` asks for your password, to copy it into `/usr/local`. Then run `capillary`, without `sudo`, and leave it running. It opens the window. Closing the window leaves the containers running, and `capillary-dashboard` opens it again. `capillary --dashboard off` starts without it, and Ctrl-C stops everything.
- **As an app:** with Blood installed, `vm/package.sh` writes `vm/out/Capillary.dmg`. Drag Capillary to Applications. The app starts the engine, and closing its window or quitting it stops the engine and the containers. It asks first if any are running.

Then use `cap-docker` as above, or the Docker context that Capillary creates when it starts:

```sh
docker --context capillary run --rm alpine echo hello
docker context use capillary    # makes it the default. Capillary never does this by itself
```

With the context, set `DOCKER_BUILDKIT=0` to build images if you have the buildx plugin. See [Compose](#compose).

- **The window** is a native app, not a web page. There is no port or token. The engine's socket is in `~/.capillary`, which only you can open.
- **Published ports** open on `127.0.0.1`, also those below 1024. Unlike in Docker, other computers cannot reach them. If another program has the port, the container runs without it, and the window and the terminal say so.
- **Folders** below `/Users` can be mounted with `-v`. Any other folder of the Mac, such as `/tmp`, is refused.
- **Your data** is in `~/.capillary/vm`. The disk grows up to 64 GB. Containers stop when Capillary stops, and stay until you remove them. Those with a restart policy start again with Capillary. If Capillary is killed or the Mac loses power, the last four seconds or so of changes can be lost, except what a program has written with `fsync`, or left in a volume when it ended. A container that `docker create` or `run` has reported is still there, unless it has `--rm`.
- **Memory:** the virtual machine can use up to 2 GB and 4 processors. Idle, it takes about 180 MB.

The app is not notarized. If macOS blocks a copy that came from another Mac, see [Mac app](#mac-app-older-version). An older version of the app, in Swift, is described there too. Both can be installed: they share no data, but both are called Capillary, so don't put them in the same folder.

### Networking

Each container gets its own address on a private network, internet access, and the ports you publish with `-p`. As in Docker, `-p 8080:80` can be reached from other computers too. Use `-p 127.0.0.1:8080:80` to keep it on this one.

On a network that you make, containers find each other by name:

```sh
cap-docker network create shop
cap-docker run -d --name db --network shop redis:alpine
cap-docker run --rm --network shop redis:alpine redis-cli -h db ping
```

- **Names:** the container's name, its short ID and any `--network-alias` work, also as `db.shop`. Several containers can share an alias. On the default network there are only IP addresses, as in Docker.
- **Isolation:** networks cannot reach each other. With `--internal`, a network has no way out either, and outside names do not resolve on it. As in Docker, its containers can still reach this computer at the network's gateway address, and ports of a container that is only on internal networks are not published. The CLI prints a warning then. If you connect it to another network later, restart it to open them.
- **Several networks:** give `--network` more than once, or use `network connect` and `network disconnect`, also while the container runs. `--network container:NAME` shares the network of another container.
- **Addresses:** networks get a /24 from `10.214.0.0/16`, or from `192.168.0.0/16` if this computer already has routes there, unless you give a `--subnet`. `--ip`, `--add-host` with `host-gateway`, and `--dns` work too. On a Mac, `host-gateway` is the Mac. It reaches programs there that listen on all addresses, not only on `127.0.0.1`.

Only TCP ports over IPv4 can be published, and networks are IPv4 only. A container on a network of your own cannot run a DNS server on port 53 of all its addresses, because the engine answers names at `127.0.0.11:53` there.

### Compose

The normal Compose plugin works, also on macOS. It was tested with version 5.5.0:

```sh
cap-docker compose up -d --wait
cap-docker compose logs -f
cap-docker compose down        # volumes stay, unless you add -v
```

- **Commands:** `up` with and without `-d`, `ps`, `logs`, `exec`, `run`, `build`, `stop`, `start`, `restart`, `pause`, `kill`, `cp` and `down`, also with `--scale`, `--profile` and several projects at once. A second `up` only replaces the services that changed.
- **Services:** `build`, `depends_on` with all its conditions, health checks, restart policies, `env_file`, `configs` and `secrets` from files, networks, volumes, `tmpfs`, `init`, `ulimits`, `shm_size`, `sysctls`, `cap_add`, `cap_drop`, `extra_hosts`, `post_start`, and limits for processors, memory and processes.
- **Refused by name:** what is on [the list below](#what-is-missing). In public files, the usual ones are `logging` options such as `max-size`, and `RUN --mount` or heredocs in a Dockerfile.
- **Dropped by Compose:** with this kind of builder, Compose ignores `shm_size`, `ulimits`, `platforms`, `cache_from` and `dockerfile_inline` below `build`. Capillary never sees them, so it cannot refuse them. With `dockerfile_inline`, Compose builds the `Dockerfile` in the folder instead.

**If you have the buildx plugin,** Compose builds with BuildKit unless `DOCKER_BUILDKIT=0` is set. `cap-docker` sets it. With plain `docker compose`, run `export DOCKER_BUILDKIT=0` first. It has no effect in the project's `.env` file. Without buildx you need no setting: Compose prints a warning and uses Capillary's builder.

### Build an image

```sh
cap-docker build -t my-app .
cap-docker run --rm my-app
```

Capillary has its own builder. `DOCKER_BUILDKIT=0`, which `cap-docker` sets, tells the Docker CLI to use it. The CLI prints a deprecation note each time, which you can ignore. Unchanged steps are reused. `cap-docker builder prune -a` clears the ones no image uses.

It supports several stages, `ARG`, `COPY --from`, `--chown`, `--chmod` and `.dockerignore`. It refuses heredocs in the stages it builds, `RUN --mount`, and `ADD` with a URL or an archive.

### Keep a container running

```sh
cap-docker run -d --name web --restart unless-stopped --health-cmd 'wget -qO- localhost' nginx:alpine
cap-docker ps       # Up 40 seconds (healthy)
cap-docker events   # what happens, as it happens
```

Restart policies work as in Docker: a program that keeps failing is started again after 100 ms, then after twice as long each time, up to a minute. They also start containers again when Capillary itself starts. `docker update` can change the policy, but nothing else.

A health check comes from the image or from the `--health-` options. One that takes too long is ended. The engine keeps the latest few thousand events, which `docker events --since` shows.

`docker pause` needs cgroup v2. `docker logs --since` only works with a time before the container was created, because the logs hold no times.

### Volumes and files

```sh
cap-docker run -d --name db -e MYSQL_ROOT_PASSWORD=secret -v dbdata:/var/lib/mysql mysql:8.4
cap-docker volume ls
cap-docker cp db:/etc/my.cnf .
```

Volumes work as in Docker. A new, empty volume starts with what the image has in that folder. Folders that an image declares with `VOLUME` get an unnamed volume, which `rm -v` and `run --rm` delete with the container. Images pulled before the engine had this must be pulled again for it. Volumes always use the local disk: other drivers and driver options are refused.

`docker cp` works in both directions, also with a stopped container.

### ARM64 Linux

```sh
./build-arm64.sh    # writes ./capillary-arm64
```

On x86-64 Debian or Ubuntu this cross-compiles. The result needs glibc 2.34 or newer and a processor of the Raspberry Pi 5 or Graviton2 generation or later.

It has passed the full end-to-end tests on Debian 13 in an emulated ARM64 machine (QEMU). It has not been run on real ARM64 hardware yet.

### Mac app, older version

This app in `macos/` came before the one [above](#on-macos), and shows the web dashboard. It stays until the new one replaces it. It is one window with the [dashboard](#dashboard). The engine needs Linux, so the app runs it in a small virtual machine.

> **Not tried on a Mac yet.** The virtual machine passes its tests in an emulator, but the app and the DMG were written on Linux and have not been built or opened on a Mac.

You need a Mac with Apple silicon and macOS 14 or newer. Intel Macs are not supported. There is no download, so you build it yourself, in two steps:

1. The virtual machine can only be built on Debian or Ubuntu. There, after `./install.sh`:

   ```sh
   macos/guest/build.sh
   tar -C macos/guest -cf guest.tar out/Image out/initrd.img out/root.img out/licenses
   ```

2. Copy `guest.tar` (about 53 MB) to the same repository on the Mac. That needs Xcode or its command line tools (`xcode-select --install`). There:

   ```sh
   mkdir -p macos/guest/out
   tar -C macos/guest -xf guest.tar
   macos/package.sh        # writes macos/out/Capillary.dmg
   ```

**Install.** Open `Capillary.dmg`, drag Capillary to Applications, and open it from there.

**If macOS blocks it.** Without an Apple developer account the app is not notarized. It opens normally on the Mac that built it, but macOS blocks the first launch when the DMG was downloaded or came by AirDrop. If you trust where it came from:

1. Open Capillary once, and click **Done** in the warning. Don't move it to the Trash.
2. Open **System Settings > Privacy & Security** and scroll down to **Security**.
3. Click **Open Anyway** next to the message about Capillary. The button is there for about an hour after step 1.
4. Confirm, and enter your login password if asked.

macOS remembers this for that copy of the app. To avoid it for others, [sign and notarize the DMG](macos/app/README.md#signing-and-notarizing).

**Limits.** The `docker` command on the Mac is not connected to Capillary, so use the dashboard. "Share this computer's network" shares the virtual machine's network, so ports opened that way are not reachable from the Mac. Publish them instead.

**Published ports.** `8080:80` opens port 8080 on the Mac, but only for the Mac itself. This differs from Docker, where other computers can reach it too. If a port cannot be opened, for example because another program uses it or because it is below 1024, the window says which one and why.

**Your data.** Images and containers are in `~/Library/Application Support/Capillary`, and logs in `~/Library/Logs/Capillary`. Installing a newer version keeps them.

**Remove it.** Quit Capillary and move it from Applications to the Trash. To also delete all its images and containers:

```sh
rm -r ~/Library/"Application Support"/Capillary ~/Library/Logs/Capillary
```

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

With networking on, Capillary takes 51 ms. Docker does more in that time, including system call filtering. These numbers will rise as features are added. On a Mac with an M-series processor, `docker run --rm` takes about 27 ms with networking, of which the `docker` command itself is about 19 ms. With a volume it takes about 53 ms. The dashboard adds 0.6 MB while it is open, and 1 MB with a log on screen.

## How it works

- **No memory of its own.** Everything the engine knows is a file in `/var/lib/capillary`. The daemon only waits for connections, for finished containers, and for the next restart or health check that is due.
- **One process per request.** Each connection gets a short-lived process. A crash there cannot stop the engine.
- **No helper per container.** The daemon adopts each container directly, and containers write straight to their log files. Only containers with a terminal (`-t`) or published ports (`-p`) need one extra process, which takes about 0.7 MB.
- **One small DNS server for all names.** It runs only while a container is on a network that you made, and listens inside each of them at `127.0.0.11`, as Docker's does. It reads every answer from the files on disk, so names follow containers at once. Hosts files would have been simpler, but tools that only ask DNS, such as nginx's `resolver`, ignore them, and they would have to be changed inside running containers.
- **No waiting for the disk where nothing has to last.** Containers with `--rm` and the steps of a build are deleted after a crash of the computer anyway. So `fsync` does nothing in their files, and their end does not write out the disk. Containers with a volume or a mounted folder are left out of this, because what they write there stays. Linux before 5.10 cannot do this, so there they are slower.
- **Images are checked.** curl does the HTTPS, and Blood verifies every SHA-256 digest while it unpacks.

| File | What it does |
|---|---|
| `main.blood` | The daemon loop |
| `api.blood` | The Docker API calls |
| `http.blood` | A small HTTP server |
| `build.blood` | Building images from a Dockerfile |
| `web.blood`, `web/index.html` | The dashboard. Run `web/embed.sh` after editing the page |
| `settings.blood` | Limits, capabilities and other options of a container, and refusing the rest |
| `run.blood` | Namespaces, overlayfs, limits, starting and stopping |
| `life.blood` | Restart policies, `stop`, `wait`, `pause`, `rename` and `update` |
| `health.blood` | Health checks |
| `events.blood` | `docker events` |
| `volumes.blood` | Volumes |
| `copy.blood` | `docker cp` |
| `usage.blood` | `docker stats` and `docker system df` |
| `networks.blood` | Networks, and which containers are on them |
| `net.blood` | Bridges, firewall rules and published ports |
| `dns.blood` | Container names |
| `registry.blood` | Downloading and unpacking images |
| `store.blood` | The files on disk |
| `sys.blood` | System calls |
| `vm/` | Capillary on macOS: starts the virtual machine and opens published ports. A separate Blood package |
| `vm/guest` | The Linux system in that virtual machine |
| `vm/package.sh` | Builds the Mac app and its DMG |
| `mac/` | The window on macOS, a separate Blood package |
| `macos/guest` | The small Linux virtual machine for the older Mac app |
| `macos/app` | The older Mac app, in Swift |
| `macos/package.sh` | Builds the app and `Capillary.dmg`, on a Mac |

## What is missing

- **UDP or IPv6 ports, a range of host ports for one container port, IPv6 networks, and network drivers other than bridge.**
- **Registry logins and `push`.**
- **Log options and drivers, and times in logs.** Logs are plain files that containers write to directly, so they are not rotated.
- **`docker top`, devices, `--gpus`, `--group-add`, `--volumes-from`,** and sharing the process, IPC, host name or user namespace of the host or of another container.
- **Build options** for limits, extra hosts, security or a cache from another image, and the size of containers in `docker ps -s`.
- **Limits for processors, and most others, with cgroup v1.** Only `--memory` and `--pids-limit` work there.
- **A system call filter (seccomp) and user namespaces.** Containers get separate namespaces, fewer privileges and hidden kernel files, but isolation is weaker than Docker's.
- **On macOS:** Intel processors, and ports that other computers can reach.
- **A Windows app.**

Options it does not support are refused with an error, not ignored.

Known problems:

- Rebuilding an image does not notice that a file downloaded by a `RUN` step has changed. Use `--no-cache`.
- Published connections reach the container from the engine's address, so it does not see the client's.
- `sudo` and other set-user-ID programs don't gain privileges inside a container.
- A program that runs `echo x > /dev/stdout` clears its earlier log.
- Restarting the daemon stops running containers. Those with a restart policy start again.
- Device files and named pipes in an image are left out, and device files do not work inside containers except for the usual ones in `/dev`.
- `docker stats` always shows 0 for block I/O.
- Process limits have been tested with cgroup v1 only. WSL2 and most current systems use v2. Memory limits have been tested with both.

## Tests

```sh
sudo ./tests/e2e.sh     # Linux, with the daemon running
sudo ./tests/restart.sh # Linux, with the daemon running. Restarts it, which stops all containers
./tests/mac.sh          # macOS, after vm/package.sh app. Starts its own virtual machine
```

`e2e.sh` and `mac.sh` include Compose, with a Postgres, Redis and web app stack, if its plugin is installed, on Linux for root. Otherwise they say that they skip it. On a slow or busy machine, `sudo SLOW=5 ./tests/e2e.sh` makes the time limits and pauses 5 times longer.
