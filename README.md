# Capillary

A small container engine written in [Blood](https://github.com/anomalyco/blood). It downloads ordinary Docker images, runs them, and works with the Docker command line you already have.

A capillary is the smallest blood vessel. This is the smallest container engine we could make in Blood.

> **Experimental.** Blood is pre-alpha and so is this. Use it on a test machine, and only run images you trust.

## Try it

You need Linux, or Windows with WSL2, on x86-64. ARM64 Linux works too, see [below](#arm64-linux). For a Mac, see [On macOS](#on-macos). Ubuntu 24.04 is the easiest choice. On Windows, `wsl --install -d Ubuntu-24.04` sets that up, and everything below runs inside Ubuntu.

```sh
./install.sh        # installs the Blood compiler, builds capillary, and starts it as a service
```

The script installs what it needs with `apt-get`, `dnf`, `pacman` or `zypper`, and Blood needs clang 16 or newer. For a computer without a compiler, build `./capillary` on another one with the same kind of processor, copy it into a clone of this repository, and run `./install.sh --binary ./capillary`. That needs glibc 2.34 or newer.

The engine then also starts with the computer. Without systemd, as in some setups of WSL2, or with `./install.sh --no-service`, start it yourself with `sudo capillary` and leave it running in its terminal. See [The service](#the-service).

Now use the normal Docker CLI. If you don't have it, this gets the CLI alone:

```sh
curl -fsSL https://download.docker.com/linux/static/stable/$(uname -m)/docker-29.10.1.tgz | sudo tar xz -C /usr/local/bin --strip-components=1 docker/docker
```

```sh
capillary run --rm alpine echo "hello from Blood"
capillary run --rm -it alpine sh
capillary run -d --name web -p 8080:80 nginx:alpine
curl localhost:8080
capillary ps
capillary logs web
capillary exec -it web sh
capillary rm -f web
```

`capillary COMMAND` runs the normal `docker` command against Capillary, with `sudo` if needed. All of Docker's commands work, also `compose`. Without a command, `capillary` is the engine itself.

### On macOS

Containers need Linux, so Capillary runs its engine in a small Linux virtual machine. It starts in about half a second. You need no other Docker engine, only the `docker` command if you want to use it.

You need a Mac with Apple silicon, macOS 15 or newer, the Xcode command line tools 16.3 or newer, and GitHub's [`gh`](https://cli.github.com), signed in to an account that can read this repository. The build downloads the parts of Capillary's Linux system with it. There is no download of the app yet. There are two ways to build it:

- **As a command:** `./install.sh` asks for your password, to copy it into `/usr/local`. Then run `capillary`, without `sudo`, and leave it running. It opens the window. Closing the window leaves the containers running, and `capillary-dashboard` opens it again. `capillary --dashboard off` starts without it, and Ctrl-C stops everything. A command such as `capillary ps` also starts the engine if it is not running, in the background and without the window. That engine then stays until you end it with `pkill -x capillary`, or restart the Mac.
- **As an app:** with Blood installed, `vm/package.sh` writes `vm/out/Capillary.dmg`. Drag Capillary to Applications. The app starts the engine, and closing its window or quitting it stops the engine and the containers. It asks first if any are running. For commands in a terminal, run `sudo ln -s /Applications/Capillary.app/Contents/MacOS/capillary /usr/local/bin/` once.

Then use `capillary` as above, or the Docker context that Capillary creates when it starts:

```sh
docker --context capillary run --rm alpine echo hello
docker context use capillary    # makes it the default. Capillary never does this by itself
```

With the context, `docker build` uses BuildKit if you have the buildx plugin. `DOCKER_BUILDKIT=0` selects Capillary's own, smaller builder. See [Build an image](#build-an-image).

- **The window** is a native app, not a web page. It shows containers by Compose project, images, volumes and networks. A click on a container shows its ports, volumes, folders, networks, image and command, and a click on one of those leads to it. ⌘F searches, and ⌘1 to ⌘4 change the page. There is no port or token. The engine's socket is in `~/.capillary`, which only you can open.
- **Published ports** open on `127.0.0.1`, also those below 1024 and those for UDP. Unlike in Docker, other computers cannot reach them with `-p 8080:80`. To let them, name the address: `-p 0.0.0.0:8080:80`. IPv6 addresses are refused. If another program has the port, the container runs without it, and the window and the terminal say so.
- **Folders** in `/Users`, `/tmp` and `/var/folders`, where `$TMPDIR` is, can be mounted with `-v`. Any other folder of the Mac is refused, also if a link leads there.
- **Your data** is in `~/.capillary/vm`. The disk takes up only what is in use, up to 64 GB. Containers stop when Capillary stops, and stay until you remove them. Those with a restart policy start again with Capillary. If Capillary is killed or the Mac loses power, the last four seconds or so of changes can be lost. What a program has written with `fsync`, or left in a volume when it ended, stays. Only a loss of power can also take the last moments of that: see `--sync` [below](#memory-processors-and-sleep-on-a-mac). A container that `docker create` or `run` has reported is still there, unless it has `--rm`.
- **Memory and sleep:** the virtual machine stops when there is nothing to do, which frees all of its memory. The next command starts it again in about half a second. See [Memory, processors and sleep on a Mac](#memory-processors-and-sleep-on-a-mac).

The app is not notarized. If macOS blocks a copy that came from another Mac, see [Mac app](#mac-app-older-version). An older version of the app, in Swift, is described there too. Both can be installed: they share no data, but both are called Capillary, so don't put them in the same folder.

### Memory, processors and sleep on a Mac

| Option | What it sets | Without it |
| --- | --- | --- |
| `--memory 6g` | The most memory the virtual machine can use, from 1 GB up to all that the Mac has | A quarter of the Mac's memory, but at least 2 and at most 8 GB |
| `--cpus 4` | Its processors | All of them, but at most 8 |
| `--disk 128g` | The most that images, containers and volumes can take up, from 8 GB. The disk can only grow | 64 GB, or what the disk already has |
| `--sleep 300` | After how many seconds without work it sleeps, from 5 to 86400, or `off` | 60 |
| `--sync full` | What `fsync` waits for: `ordered` or `full`, see below | `ordered` |

Give them to `capillary` when you start it, or write them into `~/.capillary/options`, which the app reads too. A line there that begins with `#` is a note. Options after `capillary` come after those in the file, so they win. A change counts from the next start.

- **It sleeps** after a minute in which no container ran, nothing was connected, and no restart or health check was due. Sleeping means that the virtual machine is off: it uses no processor time and no memory. The next `docker` command waits about half a second while it starts. Images, volumes and stopped containers are as before. The open window does not keep it awake, and says when it is asleep.
- **What keeps it awake:** a running container, and any open connection to the engine, such as a build, a pull or `docker events`. Some editors and tools hold one all the time. `cat ~/.capillary/vm/state` says `awake` or `asleep`.
- **While it is awake, memory does not go back.** The virtual machine takes memory when containers need it, uses it again for the next ones, and keeps the most it has used until it sleeps. macOS has no way to take it back earlier. `--memory` limits it. Beyond that, Linux ends programs as on any computer.
- **Syncs are ordered.** After an `fsync`, macOS has passed the data to the drive, and the drive stores it before anything that is written later (`F_BARRIERFSYNC`). Only if the Mac loses power can the last moments be missing, also what a program has synced. Nothing older is missing then, so databases and the file system recover as after any crash. With `--sync full`, an `fsync` waits until the drive has stored the data for good, which takes about ten times as long.
- **After the Mac itself slept,** the clock in the virtual machine is set again within a few seconds.
- **When macOS runs out of memory for sockets,** nothing gets into the virtual machine or out of it for up to half a minute, not even `docker` commands. Clients of published ports cannot cause this, however slowly they read. Other programs on the Mac can, if they leave more than about 80 MB unread in connections among themselves.

#### The kernel of the virtual machine

The virtual machine has a kernel of its own: Linux 7.3.10 with two small patches and only what containers and Apple's virtual devices need. It is 23 MB, starts without modules, and is part of the [releases](https://github.com/lucaspiritogit/capillary/releases) of this repository. `vm/guest/build.sh` downloads it and compares it with the hash in `vm/kernel/release.sha256`. The programs next to it come from Alpine Linux. Their packages are in a release too, because Alpine deletes old versions.

- **What the patches do:** one is for `fsync`, as described above. The other is for processors: one without work goes to sleep, and waking up a virtual one takes a detour through macOS. That is longer than a database needs for a small answer. So it first waits up to 50 microseconds for more work, but only while its last pauses were about that short. An idle container does not cause this. A database under load does, and then takes more of the Mac's processors but answers more requests: on an M2 Pro, Postgres went from 53,000 to 154,000 reads per second with four clients, and from about 165,000 to 230,000 with sixteen. `vm/kernel/idle-spin.patch` explains why this is safe.
- **Build it yourself:** `vm/kernel/build.sh` on ARM64 Linux, which takes a few minutes. It checks the source from kernel.org, applies all patches in that folder, and refuses lines of `config` that have no effect. Copy `vm/kernel/out/kernel-*.gz` to `vm/guest/out/apk`, and its `.sha256` over `vm/kernel/release.sha256`. The same versions of the compiler and the other tools give the same file.
- **What is not in it:** modules, processors of 32 bits, KVM, and file systems other than ext4, overlay, tmpfs, FUSE and virtiofs. AppArmor is built in but not active, because the guest has nothing that loads its rules.

### Networking

Each container gets its own address on a private network, internet access, and the ports you publish with `-p`:

| Option | What it opens |
|---|---|
| `-p 8080:80` | TCP port 8080 of this computer, on all its IPv4 and IPv6 addresses. As in Docker, other computers can reach it too |
| `-p 127.0.0.1:8080:80`, `-p '[::1]:8080:80'` | The same, but only for this computer |
| `-p 5353:53/udp` | A UDP port |
| `-p 8000-8010:8000-8010` | Eleven ports |
| `-p 8000-8010:80` | The first of these ports that is free |
| `-P` | A free port for each one that the image names with `EXPOSE`, also UDP and ranges |

- **The container sees who connects:** the kernel passes the packets on, so the client's address stays. There are two exceptions. Connections from this computer come from the network's gateway address, as in Docker. So do IPv6 clients of a container that has only an IPv4 address, because the engine has to translate for them.
- **A port that is taken** gives an error, and the container does not start.
- **Your firewall may not apply.** As in Docker, published ports are open to other computers even if `ufw` or `firewalld` blocks them. Use `127.0.0.1` for what should stay on this computer.
- **The engine's own firewall rules** are in chains called `CAPILLARY`. They go away when the engine stops, and are cleaned up at the next start if it was killed. If another program takes them away, for example with `nft flush ruleset` or `iptables -F`, the engine writes them again within a second. With the older `iptables-legacy`, whose changes the kernel does not report, that happens when the next container starts.
- **Next to Docker,** both engines keep their containers apart. A container of one reaches the published ports of the other, and nothing else there.

On a network that you make, containers find each other by name:

```sh
capillary network create shop
capillary run -d --name db --network shop redis:alpine
capillary run --rm --network shop redis:alpine redis-cli -h db ping
```

- **Names:** the container's name, its short ID and any `--network-alias` work, also as `db.shop`. Several containers can share an alias. On the default network there are only IP addresses, as in Docker.
- **Isolation:** networks cannot reach each other. With `--internal`, a network has no way out either, and outside names do not resolve on it. As in Docker, its containers can still reach this computer at the network's gateway address, and ports of a container that is only on internal networks are not published. The CLI prints a warning then. If you connect it to another network later, restart it to open them.
- **Several networks:** give `--network` more than once, or use `network connect` and `network disconnect`, also while the container runs. `--network container:NAME` shares the network of another container.
- **Another Wi-Fi or VPN:** when the name servers of this computer change, running containers use the new ones about half a second later. Those with `--dns`, or whose `/etc/resolv.conf` was changed inside of the container, keep theirs.
- **IPv6:** `network create --ipv6` gives containers an IPv6 address too, from a private range or from an IPv6 `--subnet` that you name. Names then have both addresses. If this computer has no IPv6, this is refused.
- **The host's network:** `--network host` uses it directly. Compose files can name it as an external network.
- **Addresses:** networks get a /24 from `10.214.0.0/16`, or from `192.168.0.0/16` if this computer already has routes there, unless you give a `--subnet`. `--ip`, `--add-host` with `host-gateway`, and `--dns` work too. On a Mac, `host-gateway` is the Mac. It reaches programs there that listen on all addresses, not only on `127.0.0.1`. Every container on a Mac also knows it as `host.docker.internal` and `gateway.docker.internal`, unless you give these names another address with `--add-host`. The names are in `/etc/hosts`. Programs that only ask a DNS server find them on networks that you made, but not on the default one.

SCTP ports are refused, and so are network drivers such as `macvlan` and `overlay`. The default network is IPv4 only, as in Docker. A container on a network of your own cannot run a DNS server on port 53 of all its addresses, because the engine answers names at `127.0.0.11:53` there.

### Names in the browser

Write `"domains": 8000` into the [settings](#settings) and restart the engine with `sudo systemctl restart capillary`. If you start it by hand, `sudo capillary --domains 8000` does the same. Then every container has an address of its own, without publishing a port:

| Address | What it leads to |
|---|---|
| `http://web.capillary.localhost:8000` | The container `web` |
| `http://api.shop.capillary.localhost:8000` | The service `api` of the Compose project `shop` |

- **Nothing to set up:** browsers, curl and most systems know that names below `localhost` are this computer. With port 80, the address needs no port.
- **The port in the container** is the one that the label `capillary.port` names, or else the only TCP port that the image or container exposes, or else 80. It must speak plain HTTP. WebSockets work too.
- **It is off by default,** because it reaches ports that nobody published. It only answers on `127.0.0.1`, and never leads to this computer itself. Every program on this computer can use it.
- **Web pages:** a website can link to such an address or show a picture from it, as with any address, but it cannot read anything there, send data or open a WebSocket. Pages on `localhost` can. The page of a container can do so with containers that share a network with it.
- **Left out:** containers that are only on internal networks, and those with `--network host`, `none` or `container:NAME`.
- **A new connection for each request:** the answer always says `Connection: close`, so that a kept connection never leads to another container.

The dashboard shows the address in the details of a container. On a Mac, this option is not there yet.

### Compose

The normal Compose plugin works, also on macOS. It was tested with version 5.6.0:

```sh
capillary compose up -d --wait
capillary compose logs -f
capillary compose down        # volumes stay, unless you add -v
```

- **Commands:** `up` with and without `-d`, `ps`, `logs`, `exec`, `run`, `build`, `stop`, `start`, `restart`, `pause`, `kill`, `cp` and `down`, also with `--scale`, `--profile` and several projects at once. A second `up` only replaces the services that changed.
- **Services:** `build`, `depends_on` with all its conditions, health checks, restart policies, `logging` with a size limit, `env_file`, `configs` and `secrets` from files, networks, volumes, `tmpfs`, `init`, `ulimits`, `shm_size`, `sysctls`, `cap_add`, `cap_drop`, `extra_hosts`, `post_start`, and limits for processors, memory and processes.
- **Refused by name:** what is on [the list below](#what-is-missing). What only a Dockerfile needs, BuildKit can do.
- **Dropped by Compose:** with Capillary's own builder, Compose ignores `shm_size`, `ulimits`, `platforms`, `cache_from` and `dockerfile_inline` below `build`. Capillary never sees them, so it cannot refuse them. With `dockerfile_inline`, Compose builds the `Dockerfile` in the folder instead. With `secrets` there, it stops and says that BuildKit is needed. If your file has one of these, use BuildKit:

```sh
DOCKER_BUILDKIT=1 capillary compose up -d --build
```

**With plain `docker compose`** and the buildx plugin, Compose builds with BuildKit unless `DOCKER_BUILDKIT=0` is set. `capillary compose` sets it. It has no effect in the project's `.env` file. Without buildx, Compose prints a warning and uses Capillary's builder.

### Build an image

```sh
capillary build -t my-app .
capillary run --rm my-app
```

There are two builders:

- **Capillary's own** is the default of `capillary build`. It needs no download and no memory between builds. It supports several stages, `ARG`, `ONBUILD`, heredocs, `# escape=`, `.dockerignore`, `COPY` and `ADD` with `--from`, `--chown`, `--chmod`, `--exclude` and `--parents`, patterns such as `[a-c]*` and, with `--parents`, `**`, `ADD` with archives and `https` addresses, and `RUN --mount` of the types `cache`, `bind` and `tmpfs`. The options `--add-host`, `--ulimit`, `--shm-size`, `--memory`, those for processors, and `--network` with a network of yours hold for each `RUN` step. `--cache-from` takes names of images, but only layers on this computer are used again. Stages that the target does not need are skipped, and mistakes such as an unknown target or a wrong tag are reported before the first step. The Docker CLI prints a deprecation note each time, which you can ignore.
- **BuildKit,** Docker's builder, does everything else, such as secrets, SSH keys, a cache from another image, or an image for several platforms. You need the buildx plugin. If the own builder cannot do something, its error says so, and you run the same command again like this:

```sh
DOCKER_BUILDKIT=1 capillary build -t my-app .
capillary build -t my-app --secret id=token,src=token.txt .   # an option that only BuildKit has is enough
```

`capillary build` also takes BuildKit if there is a file such as `app.Dockerfile.dockerignore` next to the Dockerfile, or if that asks for another syntax. The own builder refuses such a file by name, so nothing that it should keep out gets into an image. With `docker build` or Compose, it can only see that if your `.dockerignore` does not leave out the file itself. `--progress`, `--provenance=false` and `--sbom=false` mean nothing to the own builder, so they are left out, with a note.

The first such build downloads BuildKit (114 MB) and starts it as the container `buildx_buildkit_capillary`. Nothing of it is there before. Idle it takes about 80 MB of memory, so the engine stops it after five minutes without a build. The next build starts it again, which takes about a second, and finds its cache in a volume. BuildKit's container is privileged, as with Docker. To remove it with its cache, run `capillary buildx rm capillary`.

On Linux, this BuildKit gets the certificates that your computer trusts, read-only, and the proxy settings that Capillary itself was started with, such as `https_proxy`. So it also works behind a company's proxy that signs connections again. Both are read again each time BuildKit starts, and no other container gets them. Your `RUN` steps do not get them either: use `--build-arg https_proxy=...` for those, and a secret for the certificates. A proxy at `localhost` or `127.0.0.1` cannot be reached from a container, so BuildKit does without it. Give Capillary an address that containers can reach.

With both builders, unchanged steps are reused. After `--no-cache`, the new results are the ones that count. `capillary builder prune -a` clears those of the own builder that no image uses, and its caches from `RUN --mount=type=cache`. `capillary buildx prune -a` does it for BuildKit.

**With plain `docker build`** and the buildx plugin, BuildKit runs in the same way, but it keeps the image to itself unless you add `--load`. To avoid that, make a builder with the name of your Docker context, before you make the context. On a Mac, Capillary does this when it creates its context:

```sh
docker buildx create --name capillary --node capillary --driver docker-container --driver-opt default-load=true unix:///run/capillary.sock
docker context create capillary --docker host=unix:///run/capillary.sock
```

If there is a context of that name already, use `docker build --load`, or remove the context first.

### Private images and push

```sh
capillary login registry.example.com
capillary pull registry.example.com/team/app
capillary tag my-app registry.example.com/team/my-app
capillary push registry.example.com/team/my-app
```

Registries with a user name and password work, and those that hand out tokens, such as Docker Hub and ghcr.io. Builds and Compose use the same logins.

- **Your password** is kept by the Docker CLI, as always, in `~/.docker/config.json` or in your system's password store. It sends the password along with each request. Capillary never writes it to disk, to a log or to a command line, and does not pass it on when a registry sends a download to another server.
- **What `push` sends:** layers of a pulled image arrive with the same content, so the image keeps its ID. They are compressed again, so their digests in the registry can differ from where you pulled them. Layers that the registry has are skipped.
- **Images pulled by an older version** of Capillary must be pulled again before you can push them, or an image built from them.
- **Registries without TLS:** plain `http` is only used for `localhost` and `127.0.0.1`. For another one, start Capillary with `capillary --insecure-registry registry.lan:5000`, once for each, or name it in the [settings](#settings). This also accepts a certificate that cannot be checked. Anyone on the network between can then read your password and change your images.

A download that breaks off goes on where it stopped, and is tried again a few times. Layers can be compressed with gzip or zstd.

On a Mac, `localhost` is the virtual machine. So `localhost:5000` is a registry that runs in Capillary, and not one that runs on the Mac.

### Keep a container running

```sh
capillary run -d --name web --restart unless-stopped --health-cmd 'wget -qO- localhost' nginx:alpine
capillary ps       # Up 40 seconds (healthy)
capillary events   # what happens, as it happens
```

Restart policies work as in Docker: a program that keeps failing is started again after 100 ms, then after twice as long each time, up to a minute. They also start containers again when Capillary itself starts. `docker update` changes the policy, and the limits for memory, processors and processes, also while the container runs.

A health check comes from the image or from the `--health-` options. One that takes too long is ended. The engine keeps the latest few thousand events, which `docker events --since` shows.

`docker pause` needs cgroup v2.

### Save, load and import images

To take an image from an existing Docker, or bring one there:

```sh
docker save my-app | capillary load
capillary save my-app | docker load
```

`save` writes the layout of the OCI together with the file list of older versions, so Docker, Podman and buildx can read it. `load` reads both forms, also compressed with gzip or zstd. `import` makes an image from an archive of files or from its `https` address, with `--change` and `--message`.

- **Little memory:** archives are unpacked while they arrive. Loading an image of 1 GB takes about 3 MB of memory.
- **`load` trusts nothing.** It checks every digest, and that each layer has the contents its image names. An image gets its name only when all of it is there. Files or links that lead out of the archive are refused.
- **The same image** keeps the digests of its layers and its settings. Docker's newer image store names an image by the digest of its manifest and Capillary by that of its config, as older versions of Docker do, so the ID that the two show can differ. An image built here gets its lasting ID when it is loaded somewhere.
- **Images pulled by an older version** of Capillary must be pulled again first, as for `push`.

### Images for another processor

`--platform` works for `pull`, `create`, `run`, `build` and `import`, and as `platform:` in a Compose file:

```sh
capillary run --rm --platform linux/arm64 alpine uname -m
```

An image for another processor is kept next to your computer's own. Neither replaces the other, and without `--platform` you get your own. `rmi`, `tag` and `save` take all platforms of a name, and `push` uploads them as one image for several. If an image does not exist for your processor, `pull` says so and names those that it has.

To run such an image, Linux needs an emulator that is registered for containers, with the flag `F`. Capillary uses the one that is there and never installs one by itself. If there is none, the error says how to get it:

- **Until the next restart:** `capillary run --privileged --rm tonistiigi/binfmt --install arm64`
- **For good, on Debian or Ubuntu:** `sudo apt install qemu-user-static`

Emulated programs are several times slower. Without any emulator, x86-64 computers run `linux/386`, and ARM64 ones run `linux/arm/v7` if their processor still can. In a Dockerfile, `FROM --platform=$BUILDPLATFORM` and arguments such as `TARGETARCH` work, so a build for another processor can do the hard work without an emulator.

**On a Mac,** Capillary uses Apple's Rosetta for images for Intel processors. Install it once with `softwareupdate --install-rosetta`, then quit Capillary and start it again. This part has [not been tried on a Mac yet](#to-try-on-a-mac).

### Look into a container, and make an image of it

```sh
capillary top web
capillary diff web                       # what it changed in its files
capillary commit -m "with my settings" web my-web
capillary history my-web
capillary export web >web.tar
capillary ps -as                         # with the size of what each one wrote
capillary system prune -a --filter until=24h
```

These work as in Docker, with its filters: `docker ps -f before=web -f exited=1 -f 'name=^web-[0-9]+$'`, or `docker images 'my-*:1.*'`. A filter that does not exist is refused, because scripts often remove what they get back. `prune` refuses to remove images and build layers while a build or a download runs.

- **Images that lose their name** to a new build, pull or `load` stay as `<none>`, as in Docker, until `capillary image prune` or `rmi` with their ID. A running container keeps its image in any case.
- `commit` leaves out device files, as `pull` does.
- `top` uses this computer's own `ps`, so it takes the same options. In the VM on a Mac there is none, so there it only gives the usual list.

### Logs

```sh
capillary logs -t --since 10m web
capillary run -d --log-opt max-size=10m --log-opt max-file=3 nginx:alpine
```

`docker logs` works as in Docker, with `-f`, `-t`, `--since`, `--until`, `--tail` and `--details`.

- **Size:** a container keeps at most 100 MB, in 5 files of 20 MB. Then the oldest file is deleted. Docker's default has no limit. Set your own with `max-size` and `max-file`. As in Docker, `max-size` alone keeps one file with the driver `json-file`. The [settings](#settings) can have others for all new containers.
- **Drivers:** `json-file`, `local` and `none`. The first two store the same thing here, in a format of Capillary's own, which `docker logs` reads. `none` shows output to whoever is attached and never writes it to disk. Other drivers and options are refused by name.
- **Nothing is lost for `docker run` and `attach`.** If such a client reads slowly, its container waits, as in Docker. `docker logs -f` does not hold up a container. It skips ahead if it falls behind by more than the limit.
- **On a full disk,** containers go on, and what they print is not kept. `stop`, `kill`, `rm -f`, `wait` and `system prune` still work, because the engine keeps 4 MB for that in `/var/lib/capillary/ballast`. `pull` and `build` fail with a clear message and leave nothing behind.
- **Limits for watching files:** the engine raises `fs.inotify.max_user_instances` to 1024 and `fs.inotify.max_user_watches` to 524288 if they are lower. Programs in containers that wait for edits count towards them. If they are used up all the same, `run`, `wait`, `stop`, `logs -f` and `events` still work, but look for news ten times a second.

Logs from an older version of Capillary, which had no times, are converted when the engine starts. Their lines get the time of the last one. If one is larger than 100 MB, the newest part stays.

### Volumes and files

```sh
capillary run -d --name db -e MYSQL_ROOT_PASSWORD=secret -v dbdata:/var/lib/mysql mysql:8.4
capillary volume ls
capillary cp db:/etc/my.cnf .
```

Volumes work as in Docker. A new, empty volume starts with what the image has in that folder. Folders that an image declares with `VOLUME` get an unnamed volume, which `rm -v` and `run --rm` delete with the container. Images pulled before the engine had this must be pulled again for it. Volumes use the local disk. With the driver options `type=none`, `o=bind` and `device=FOLDER`, a volume stands for a folder that exists, and removing the volume leaves that folder alone. With `type=tmpfs`, its files are in memory, and gone when the last container that uses it stops. Other drivers and options, such as those for NFS, are refused.

`docker cp` works in both directions, also with a stopped container.

### Security

A container is confined as in Docker's default:

- **System calls:** Docker's own filter, for 64-bit and 32-bit programs. It follows the container's capabilities, so `--cap-add SYS_ADMIN` allows `mount`, for example. `--security-opt seccomp=profile.json` uses a profile of your own.
- **Rights:** the same 14 capabilities, `--cap-add` and `--cap-drop`. `sudo`, `su` and `ping` work. `--security-opt no-new-privileges` stops programs from gaining rights.
- **AppArmor:** where the computer has it, Docker's profile, or an equal one that the engine loads by itself. `--security-opt apparmor=NAME` picks another.
- **Files of the kernel:** the same ones are hidden or read-only.
- **Devices:** the kernel lets each container open only the usual devices, such as `/dev/null`, and those named with `--device` or `--device-cgroup-rule`. This also holds for device files that a program makes itself or finds in a volume, whatever other rights it has.

- **Limits:** as many open files, processes and as large core files as in Docker's own service. `--ulimit`, `--pids-limit` and `--memory` set others.
- **When memory runs out,** the kernel ends a program in a container before the engine or its log collector. `--oom-score-adj` sets how likely that is for one container.
- **A new container starts clean:** connections of an earlier container with the same address are forgotten before it can get them.

Seccomp and AppArmor can each be turned off with `unconfined`. `--privileged` turns all of this off, and gives the container every device of this computer. Docker itself runs in such a container (`docker run --privileged docker:dind`), with containers and BuildKit builds of its own.

**Root in a container is root on this computer.** As in Docker's default, there is no user namespace. The rules above are what holds it back, so a mistake in them or in the kernel can give a container the whole computer. Run programs as another user where you can, with `--user` or `USER`.

Where the kernel cannot enforce rules for devices, which needs BPF for cgroup v2, all that a container can write to is mounted so that device files do not work. Options that need the rules, such as `--device` and `--cap-add SYS_ADMIN`, are then refused.

Only root can open the engine's socket. Whoever can use it controls the computer. If you want to use the engine without `sudo`, for example from an IDE or with Testcontainers, name a group:

```sh
./install.sh --group capillary    # makes the group, adds you to it, and writes it to the settings
```

Log out and in again. If the engine was running already, restart it too. **Every member of that group is as powerful as root,** because a container can mount all of this computer's files. So only add people whom you would also give the root password. Without a group, only root gets in. `capillary --group NAME` does the same for a group that exists.

A container that gets the socket is as powerful too, for example with `-v /var/run/docker.sock:/var/run/docker.sock`, as Traefik and Portainer want it. If there is no Docker on this computer, that path means Capillary's own socket, and on a Mac it always does. So does the socket's path on the Mac, `~/.capillary/capillary.sock`, which tools such as Testcontainers and `act` pass on. With Docker installed, it is Docker's: write `-v /run/capillary.sock:/var/run/docker.sock` instead.

This version was reviewed for ways out of a container, for hostile images, registries and web pages, and for other users and computers. No way from a default container to the host was found. That was a review by the same kind of tool that wrote most of the code, not by an independent expert.

### The service

Where systemd runs, `install.sh` sets up `capillary.service`:

```sh
systemctl status capillary
journalctl -u capillary             # its log
sudo systemctl restart capillary    # stops all containers. Those with a restart policy start again
sudo systemctl disable --now capillary
```

- **After a crash** of the engine, systemd starts it again. Containers with a restart policy come back, also after the computer has restarted.
- **An update:** `git pull` and `./install.sh`. That never stops an engine that is running. It says that you have to restart it, and which containers that stops.
- **To remove Capillary:** `./uninstall.sh` stops the engine and removes the program and the service. Your images, containers, volumes and settings stay. `./uninstall.sh --data` deletes them too, after it has said how much that is and you have typed `yes`.
- **Behind a proxy,** write lines such as `HTTPS_PROXY=http://proxy.lan:3128` into `/etc/capillary/environment`, and restart it.
- **Without the service,** the engine ends with its terminal, and with it all containers.

`capillary --help` lists the engine's options. The service takes them from the [settings](#settings).

### Settings

On Linux, the engine reads `/etc/capillary/config.json`, if it is there. The names are those of Docker's `daemon.json`:

```json
{
    "registry-mirrors": ["https://mirror.gcr.io"],
    "dns": ["192.168.1.1"],
    "log-opts": { "max-size": "10m", "max-file": "3" }
}
```

| Setting | What it does |
|---|---|
| `registry-mirrors` | Addresses that are asked first for images of Docker Hub, in this order. See below |
| `insecure-registries` | Registries that may do without TLS, like the option `--insecure-registry` |
| `dns`, `dns-search`, `dns-opts` | Name servers, search domains and options for containers that have none of their own |
| `log-driver`, `log-opts` | The logging driver and its options, for new containers that have none of their own |
| `dashboard` | The dashboard's port, or `"off"` |
| `domains` | The port for [names in the browser](#names-in-the-browser), like the option `--domains`, or `"off"` |
| `group` | A group whose members may use the engine without `sudo`, like the option `--group`. See [Security](#security) |

- **Mistakes:** an unknown name or a wrong value stops the start, and the error says which one. `capillary --check-config` only checks the settings. `--config FILE` reads another file. An option such as `--dashboard` wins over the file.
- **Changes** work at once, except for `dashboard`, `domains` and `group`, which need a restart. Name servers reach a container when it starts. If the file has a mistake by then, `run`, `create` and `pull` fail and name it.
- **Mirrors** help against Docker Hub's limit for pulls. If a mirror cannot be reached or does not have an image or a layer, the next one is asked, and in the end Docker Hub. `pull` says so. Your login for Docker Hub is never sent to a mirror. Digests are checked as always, but which image a tag stands for is the mirror's decision, so only name one that you trust. One with plain `http` has to be in `insecure-registries` too. BuildKit downloads by itself and does not use these mirrors.

On a Mac there is no such file yet.

### ARM64 Linux

```sh
./build-arm64.sh    # writes ./capillary-arm64
```

On x86-64 Debian or Ubuntu this cross-compiles. The result needs glibc 2.34 or newer and a processor of the Raspberry Pi 5 or Graviton2 generation or later.

An earlier version has passed the full end-to-end tests on Debian 13 in an emulated ARM64 machine (QEMU). The system call filter was checked there too, except for 32-bit programs. It has not been run on real ARM64 hardware yet.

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

**Published ports.** `8080:80` opens port 8080 on the Mac, but only for the Mac itself. This differs from Docker, where other computers can reach it too. Only TCP over IPv4 works, and the rest is refused. If a port cannot be opened, for example because another program uses it or because it is below 1024, the window says which one and why.

**Your data.** Images and containers are in `~/Library/Application Support/Capillary`, and logs in `~/Library/Logs/Capillary`. Installing a newer version keeps them.

**Remove it.** Quit Capillary and move it from Applications to the Trash. To also delete all its images and containers:

```sh
rm -r ~/Library/"Application Support"/Capillary ~/Library/Logs/Capillary
```

### AI agents

[`.claude/skills/capillary/SKILL.md`](.claude/skills/capillary/SKILL.md) teaches coding agents to use Capillary. Claude Code finds it by itself in this repository, and other agents are pointed to it by `AGENTS.md`. To use it in another project, copy the `capillary` folder into that project's `.claude/skills/`, or into `~/.claude/skills/` for all of them.

### Dashboard

`sudo capillary --link` prints a link such as `http://127.0.0.1:7117/#token=...`. An engine that you start in a terminal prints it there too, but never into a log. Open it to run and look after containers in the browser:

- **Containers:** CPU and memory with a line for the last 2 minutes, health, search, sorting, and buttons to start, stop, pause, restart and remove.
- **Compose projects:** their containers stand together below the project's name, with buttons for the whole project. Starting and stopping keeps the order of `depends_on` and waits for health checks, as Compose does. Removing a project keeps its volumes, unless you tick them.
- **Details:** click a container for its settings, networks and addresses, mounts, restart policy, the last health checks, larger charts and its live log. Published ports link to the page they serve, and so does its [name](#names-in-the-browser) with `--domains`. The log has colours, times, search and download. Environment values stay hidden until you ask for them.
- **Shell:** a terminal in a running container, next to its log. `vi`, `less` and `top` work in it. It uses `bash` if the image has it, or else `sh`, and ends when you close the details or the page. Shift and Tab leaves it for keyboard users.
- **Images:** pull with progress for each layer, see which containers use an image, and clean up untagged ones.
- **Volumes and networks:** see which containers use them, create, remove, and clean up unused ones. Before a volume goes, the page says that its data is lost. When it cleans up, it only takes volumes with a name if you pick them.
- **Disk:** how much room images, containers, volumes and the build cache take, as `docker system df` counts it, and what can go. Each kind has a button of its own, which first lists what it would remove. The page also warns when less than a tenth of the disk is free.
- **Run a container:** a form for networks, TCP and UDP ports, variables, volumes, limits and the restart policy. It also shows the same run as a `capillary` command to copy.
- **Private images:** sign in to a registry from the form or after a failed pull. The page keeps the password in memory until you close or reload it. It is not saved, and not part of the command that the form shows.

It works on a phone-sized window, in light and dark, and with the keyboard alone. Press `?` for the shortcuts. The lines start when you open the page, because the engine keeps no history.

The page only answers on this computer, and only with the token from the link. Treat that link like a root password. A shell also needs the token, and only opens for the page itself, not for other websites. Change the port with `sudo capillary --dashboard 8000` or in the [settings](#settings), or turn the page off with `off` instead of the port.

It can run next to Docker. It has its own socket, and keeps its files in `/var/lib/capillary`.

## How it compares

Measured on 24 December 2026 on one x86-64 Linux machine with 4.9 GB of memory, with networking and all protections on. Docker was version 29.9.1. It ran in the same place, with its own empty data folder, one engine after the other. Times include about 25 ms for the `docker` command itself. They are medians of 20 runs, or 5 for builds and pulls.

| | Capillary | Docker Engine |
|---|---|---|
| Engine memory, just started | 3.1 MB | 121 MB |
| Engine memory, 10 containers | 4.0 MB | 226 MB |
| Engine memory, 10 containers with a published port | 4.0 MB | 281 MB |
| `docker run --rm alpine true` | 51 ms | 667 ms |
| The same with a published port | 66 ms | 844 ms |
| The same without networking | 39 ms | 490 ms |
| `docker exec` | 30 ms | 71 ms |
| Build of 4 steps with 20 MB of files, own builder | 1.0 s | 6.1 s |
| The same with BuildKit | 2.6 s | 5.2 s |
| Pull of `python:3.12-slim` from a registry on this computer | 0.9 s | 2.3 s |
| From this computer to a published port, `iperf3` | 21.3 Gbit/s | 20.8 Gbit/s |
| From another network namespace | 18.7 Gbit/s | 19.4 Gbit/s |

The memory is that of all processes of the engine (PSS), without the containers' own. For Docker, those are `dockerd`, `containerd` and a helper or two for each container. Docker's times vary more than this from one system to the next: an earlier measurement with version 29.10.1 gave 175 ms for a run without networking, so expect other ratios on yours. BuildKit is not part of these numbers. It runs in a container of its own, and only while something is built with it.

On a Mac with an M-series processor, `docker run --rm` took about 27 ms with networking in an earlier version, and about 53 ms with a volume. The dashboard adds 0.6 MB while it is open, and 1 MB with a log on screen.

### What has been run

[`tests/RESULTS.md`](tests/RESULTS.md) lists 66 popular images and 18 projects from [docker/awesome-compose](https://github.com/docker/awesome-compose) with their results. Each image had to do its work: databases answered a query, web servers a request, and languages ran a program. The Compose files were not changed. `tests/images.sh` and `tests/projects.sh` repeat this.

These tools were tried with the engine's socket too:

- **[Testcontainers](https://testcontainers.com) for Node 12:** Postgres, Redis, networks, copying files, building an image, and its own cleanup.
- **The [devcontainer](https://github.com/devcontainers/cli) command:** a dev container with a Dockerfile, a feature and a command after creation, with `DOCKER_BUILDKIT=0 devcontainer up --buildkit never`. With BuildKit it fails, for the reason [below](#known-problems).

Point such programs to the engine with `DOCKER_HOST=unix:///run/capillary.sock`. On Linux they need `sudo`, because only root can open that socket, unless you name a [group](#security) for it.

## How it works

- **No memory of its own.** Everything the engine knows is a file in `/var/lib/capillary`. The daemon only waits for connections, for finished containers, and for the next restart or health check that is due.
- **One process per request.** Each connection gets a short-lived process. A crash there cannot stop the engine.
- **No helper per container.** The daemon adopts each container directly. Published ports need none either.
- **The kernel forwards published ports.** The engine writes a firewall rule for each, or one for a whole range such as `-p 10000-12000:10000-12000/udp`. The daemon also holds a socket for each, so that no other program can take the port. What the rules cannot pass on arrives at that socket: connections to `::1`, and IPv6 clients of a container without IPv6. For those, the daemon starts a small process that copies the data and ends ten seconds after the last one.
- **A group for each container,** at `/sys/fs/cgroup/capillary/ID`. It has the limits and the rules for devices. A program starts right inside of its group, because moving it there later would take up to 30 ms.
- **One process for all logs.** It reads the output of every container, also from terminals, and adds the time to it. It runs only while there are containers. The daemon holds a copy of every pipe, and of what is just being written. So if this process dies, the next one goes on where it stopped, and no container notices. Only a terminal can lose the few bytes read in that very moment.
- **One small DNS server for all names.** It runs only while a container is on a network that you made, and listens inside each of them at `127.0.0.11`, as Docker's does. It reads every answer from the files on disk, so names follow containers at once. If it dies, the daemon starts another one. Hosts files would have been simpler, but tools that only ask DNS, such as nginx's `resolver`, ignore them, and they would have to be changed inside running containers.
- **No waiting for the disk where nothing has to last.** Containers with `--rm` and the steps of a build are deleted after a crash of the computer anyway. So `fsync` does nothing in their files, and their end does not write out the disk. Containers with a volume or a mounted folder are left out of this, because what they write there stays. Linux before 5.10 cannot do this, so there they are slower.
- **Images are checked.** curl does the HTTPS, and Blood verifies every SHA-256 digest while it unpacks. That happens in a process of its own, locked into the new layer's folder and limited to 1 GB of memory.
- **Layers are downloaded side by side,** up to 8 at a time, and one that two pulls need only once. If you stop a pull, its downloads end at once. Layers that are whole by then stay for the next time.
- **Layers are not kept twice.** `push` needs the exact archive that a layer came from. The engine only keeps what the unpacked files don't tell, such as their order and the headers, compressed in `recipes`. For five common images with 525 MB of files, that took 0.7 MB.

| File | What it does |
|---|---|
| `main.blood` | The daemon loop |
| `config.blood` | The options of the engine, and its file with settings |
| `api.blood` | The Docker API calls |
| `http.blood` | A small HTTP server |
| `build.blood` | Building images from a Dockerfile |
| `caches.blood` | `RUN --mount` in it, and the caches that stay |
| `socket.blood` | WebSockets, for the shell of the dashboard and for `attach/ws` |
| `web.blood`, `web/index.html` | The dashboard. Run `web/embed.sh` after editing the page |
| `settings.blood` | Limits, capabilities and other options of a container, and refusing the rest |
| `run.blood` | Namespaces, overlayfs, devices, starting and stopping |
| `cgroups.blood` | Control groups: limits, rules for devices, and what a container uses |
| `seccomp.blood` | The system call filter |
| `profile.blood`, `seccomp/` | Docker's rules for it. `seccomp/update.py` writes `profile.blood` |
| `apparmor.blood` | The AppArmor profile |
| `life.blood` | Restart policies, `stop`, `wait`, `pause`, `rename` and `update` |
| `health.blood` | Health checks |
| `logs.blood` | Logs, `docker logs` and `attach` |
| `events.blood` | `docker events` |
| `volumes.blood` | Volumes |
| `copy.blood` | `docker cp` |
| `changes.blood` | `docker diff`, `export`, `commit` and `history` |
| `prune.blood` | Filters, and the `prune` commands |
| `inspect.blood` | `docker inspect`, `info` and `top` |
| `usage.blood` | `docker stats` and `docker system df` |
| `networks.blood` | Networks, and which containers are on them |
| `net.blood` | Bridges and firewall rules |
| `ports.blood` | Published ports: reading `-p`, holding the ports, and what the firewall rules cannot pass on |
| `domains.blood` | Containers by name in the browser, for `--domains` |
| `address.blood` | IPv4 and IPv6 addresses |
| `dns.blood` | Container names |
| `registry.blood` | Downloading and unpacking images |
| `remote.blood` | Talking to a registry: logins, tokens, and trying again |
| `push.blood` | `docker push` |
| `layers.blood` | Turning a layer's folder back into an archive |
| `archive.blood` | `docker save`, `load` and `import` |
| `platform.blood` | Images for another processor, and finding an emulator |
| `store.blood` | The files on disk |
| `install.sh`, `uninstall.sh` | Installing on Linux and macOS, and removing on Linux |
| `sys.blood` | System calls, and telling systemd that the engine is ready |
| `capillary.service` | The service for systemd |
| `vm/` | Capillary on macOS: starts the virtual machine and opens published ports. A separate Blood package |
| `vm/decide.blood` | Its options |
| `vm/order.blood` | The guest's syncs, in order. `vm/kernel/20-disk-flush.patch` is the guest's side of it |
| `vm/wire.blood` | Carries connections to the engine and to published ports into the virtual machine, over a network card of its own |
| `vm/guest` | The Linux system in that virtual machine |
| `vm/kernel` | Its kernel: two patches, the configuration, and `build.sh`, which makes it on ARM64 Linux |
| `vm/package.sh` | Builds the Mac app and its DMG |
| `mac/` | The window on macOS, a separate Blood package |
| `macos/guest` | The small Linux virtual machine for the older Mac app |
| `macos/app` | The older Mac app, in Swift |
| `macos/package.sh` | Builds the app and `Capillary.dmg`, on a Mac |

## What is missing

- **SCTP ports, and network drivers other than `bridge`, `host` and `none`.**
- **Logging drivers other than `json-file`, `local` and `none`,** and the logging options `compress`, `tag`, `labels`, `env` and `mode=non-blocking`.
- **`docker search`,** and `rm --link`.
- **`--platform` for `save`, `load`, `push` and `image inspect`.** The Docker CLI wants a newer version of the API for those. They work on all platforms of an image.
- **These options of `docker run`:** `--gpus`, `--cgroup-parent`, `--userns` other than `host`, `--runtime` other than `runc`, `--storage-opt`, `--cpu-rt-period`, `--cpu-rt-runtime`, `--oom-kill-disable`, `--link-local-ip`, `--isolation`, `--umask`, `--volume-driver` other than `local`, and `--link` on the default network. `--memory-swappiness` only works with cgroup v1, and `--blkio-weight-device` depends on the disk's scheduler.
- **Mounts of an image** (`--mount type=image`), which came with a later version of Docker's API, and mount propagation other than `rprivate`.
- **In Capillary's own builder:** the options `--security-opt`, `--cgroup-parent` and `--squash`, a cache from another image or a registry, `RUN --mount` with a secret or SSH key, `ADD` from Git or with an archive in xz or bzip2 format, `ADD --chmod` with an archive, exceptions such as `--exclude=!name`, heredocs behind `ONBUILD`, and another `# syntax`. [BuildKit](#build-an-image) does all of these but `--squash`.
- **Limits for processors, and most others, with cgroup v1.** Only `--memory` and `--pids-limit` work there.
- **User namespaces, running without root, and SELinux.** See [Security](#security).
- **On macOS:** a file with [settings](#settings), Macs with an Intel processor, ports on IPv6 addresses, and [names in the browser](#names-in-the-browser).
- **A Windows app.**

Options it does not support are refused with an error, not ignored. `tests/options.sh` tries every option that `docker run --help` lists.

### Compared with Docker's API

Capillary speaks version 1.44 of the [Docker Engine API](https://docs.docker.com/reference/api/engine/version/v1.44/). These calls are missing:

| Calls | Used by |
|---|---|
| `GET /images/search` | `docker search` |
| `GET /distribution/{name}/json` | Swarm, and some tools that look at an image before they pull it |
| `POST /session`, `POST /grpc` | A BuildKit inside of the engine. buildx sees that there is none, and starts one in a container |
| `PUT /volumes/{name}` | Cluster volumes |
| `/plugins` | `docker plugin` |
| `/swarm`, `/nodes`, `/services`, `/tasks`, `/secrets`, `/configs` | Swarm |

In the calls that are there, these settings are refused by name:

| Call | Settings |
|---|---|
| `POST /containers/create` | The options above, `NetworkDisabled`, `KernelMemoryTCP`, lists of your own for `MaskedPaths` and `ReadonlyPaths`, `BindOptions` other than `CreateMountpoint`, `Mounts` of the types `npipe` and `cluster`, `GwPriority` and `DriverOpts` of a network |
| `POST /containers/{id}/update` | Everything but the restart policy and the limits for memory, processors and processes |
| `POST /commit` | A config in the body. `changes` works |
| `POST /build` | `remote`, `cachefrom` other than plain names, `networkmode=container:ID`, `squash`, `outputs`, and `version=2`, which is a BuildKit inside of the engine |
| `POST /build/prune` | `keep-storage`, and filters other than `until` and labels |
| `POST /volumes/create` | `Driver` other than `local`, `DriverOpts`, `ClusterVolumeSpec` |
| `POST /networks/create` | See [Networking](#networking) |
| `PUT /containers/{id}/archive` | `copyUIDGID` for a container with its own user |

### Known problems

- **BuildKit does not see images that are only in Capillary.** It runs in a container of its own, so a `FROM my-base` that you built or loaded fails there with `pull access denied`. Capillary's own builder uses them: `DOCKER_BUILDKIT=0`, which `capillary build` sets. With Docker, both work.
- Rebuilding an image does not notice that a file downloaded by a `RUN` step has changed. Use `--no-cache`.
- A container that is only on `--internal` networks cannot reach the published ports of other containers.
- On a Mac, a container does not see the address of a client, but the one of its network's gateway.
- Restarting the daemon stops running containers, which get up to 10 seconds to finish. Those with a restart policy start again.
- Device files in an image are left out, and `pull` says so. So are the few file attributes that only mean something to another system, such as SELinux labels.
- With cgroup v1, only limits for processes and the rules for devices have been tested in this version. `docker stats` shows no block I/O there. Nothing has been tested in WSL2 yet since each container has a group.

## Tests

```sh
sudo ./tests/e2e.sh      # Linux, with the daemon running
sudo ./tests/options.sh  # Linux, with the daemon running. Every option of docker run, compared with Docker if that runs too
sudo ./tests/security.sh # Linux, with the daemon running. One check or more for each protection
sudo ./tests/registry.sh # Linux, with the daemon running. Logins, push, and downloads that go wrong
sudo ./tests/archive.sh  # Linux, with the daemon running. save, load, import, hostile archives, and images for another processor
sudo ./tests/network.sh  # Linux, with the daemon running. Published ports, IPv6 and firewall rules. Restarts the daemon
sudo ./tests/build.sh    # Linux, with the daemon running. Both builders, compared with each other, and BuildKit's idle stop
sudo ./tests/logs.sh     # Linux, with the daemon running. Logs, their limits, and the process that writes them
sudo -E ./tests/dashboard.sh # Linux, with the daemon running. The dashboard in a real browser: CHROME=/path/to/chrome names it
sudo ./tests/restart.sh  # Linux, with the daemon running. Restarts it, which stops all containers. Settings, the group and the service too
sudo ./tests/install.sh  # Linux, with the daemon running and ./capillary built. install.sh and uninstall.sh in four distributions
./tests/mac.sh           # macOS, after vm/package.sh app. Starts its own virtual machine
sudo ./tests/images.sh   # Linux, with the daemon running. 66 popular images, about 12 GB of downloads. Goes on after a stop
sudo ./tests/projects.sh # Linux, with the daemon running. 18 real Compose projects, about 5 GB. Goes on after a stop
sudo ./tests/guest.sh    # Linux, after vm/guest/build.sh. The Mac's virtual machine in QEMU: its connections, clock and disk
sudo ./tests/fakemac.sh  # Linux, after vm/guest/build.sh. The Mac's program, with a stand-in for macOS
```

`restart.sh` and `network.sh` want an engine that you started by hand, because systemd would start its own one again. So run `sudo systemctl stop capillary` first if you have the service.

`e2e.sh` and `mac.sh` include Compose, with a Postgres, Redis and web app stack, if its plugin is installed, on Linux for root. Otherwise they say that they skip it. On a slow or busy machine, `sudo SLOW=5 ./tests/e2e.sh` makes the time limits and pauses 5 times longer.

`registry.sh` uses a `registry:2` container and a small registry in Python that misbehaves on purpose. With `REAL=1` it also starts a second, private Docker engine, if `dockerd` is installed, and runs the pushed images there. It needs the ports 5017 to 5019.

`archive.sh` loads an image of 1 GB and measures the engine's memory meanwhile. If an emulator is registered, it runs an image for the other processor, and otherwise it checks what the error says. With `REAL=1`, images also go from a second, private Docker engine to Capillary and back.

`network.sh` plays another computer with a second network namespace. It compares all firewall rules before and after, so no other program should change them meanwhile.

`dashboard.sh` needs Compose, Node 22 or newer, and a Chromium. It clicks through every view next to a Compose project, and compares what the run form starts with what its command starts. It also looks for errors in the console, for parts that stick out at five window widths, and for controls without a name for screen readers. `SHOTS=DIR` saves pictures.

`build.sh` needs the buildx and Compose plugins. It builds each file in `tests/build` with both builders, and compares every file in the images. If BuildKit was not there before, it downloads it and removes it at the end.

`logs.sh` compares `docker logs` with what Docker shows. With `REAL=1` it asks a second, private Docker engine too.

`e2e.sh` runs four of its parts at a time and takes about a minute. `sudo ./tests/e2e.sh life build` runs only the parts you name, and `JOBS=1` runs one after another. Checks that look at the whole engine are in the part `last`, which runs alone at the end.

`guest.sh` and `fakemac.sh` need `qemu-system-aarch64` and vhost-vsock, and take about a minute and a half each. On Linux, `vm/guest/build.sh` fails at its last step, which needs macOS, but what these tests use is there by then. `fakemac.sh` ports the program in `vm/` to Linux, and `fakemac/fake.c` answers in the place of Apple's Virtualization framework. It stops with an error if the program asks for something that macOS would refuse, such as starting twice. It cannot show whether macOS really does what it is asked. `blood test` in `vm` and `mac` checks what needs neither: the options, the numbers in packets for the guest, and how the window reads answers.

### To try on a Mac

Nobody has run these parts on a Mac yet. The Linux guest was booted in QEMU, with an emulator in the place of Rosetta. After `vm/package.sh app`, `tests/mac.sh` checks step 1, step 9, and step 2 or 3, depending on whether the Mac has Rosetta.

1. **It still starts.** `capillary version` answers within a few seconds. If not, look into `~/.capillary/vm/console.log`.
2. **With Rosetta:** `capillary run --rm --platform linux/amd64 alpine uname -m` prints `x86_64`.
3. **Without Rosetta,** the same command fails with an error that names `softwareupdate --install-rosetta`.
4. **After installing it,** quit Capillary and start it again. The command from step 2 works.
5. **A larger program:** `capillary run --rm --platform linux/amd64 python:3.12-slim python -c 'import ssl, sqlite3; print(42)'` prints 42.
6. **A build:** `capillary build --platform linux/amd64 .` works with a `RUN` step.
7. **BuildKit:** `DOCKER_BUILDKIT=1 capillary build -t t .` works, and `capillary run --rm t` runs the image. This has never run in the Mac's virtual machine.
8. **An image of an existing Docker:** `docker save IMAGE | capillary load`, then run it.
9. **Memory and sleep:** `tests/mac.sh` checks that the virtual machine stops when nothing needs it, that it starts again for the next command with the right clock, working ports and everything that was there, and that wrong sizes are refused. It prints the numbers.
10. **The Mac's own sleep:** `NAP=1 tests/mac.sh` also sends the Mac to sleep once. Wake it up after a minute or more. The clock and a published port must then be right.
11. **The window** says that the engine is asleep about a minute after the last container stopped. Running a container from there wakes it up. A Compose project has a line of its own, with **Stop all** and **Start all**.
12. **The engine's socket in a container:** `capillary run --rm -v /var/run/docker.sock:/var/run/docker.sock docker:cli ps` lists that container.
13. **Real projects:** `capillary compose up -d --build` works in `nginx-golang-postgres` and `react-express-mongodb` of [docker/awesome-compose](https://github.com/docker/awesome-compose), and their pages open in Safari.
14. **Closed to others:** with two virtual machines or another computer on the Mac's network, a container without published ports cannot be reached, and a port published on `127.0.0.1` neither.
15. **The app over a night:** the next morning, `capillary run --rm alpine date` answers at once with the right time, and Activity Monitor shows no processor time for the virtual machine while it sleeps.
