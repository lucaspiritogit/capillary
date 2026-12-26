---
name: capillary
description: Run, build, inspect and clean up containers with Capillary, a small Docker-compatible engine. Use when a task needs a container, a Docker image or a Dockerfile build on a machine where Capillary is installed, or when the user mentions Capillary.
---

# Using Capillary

Capillary runs ordinary Docker images. `capillary COMMAND` is the normal Docker CLI pointed at Capillary's socket: write `capillary` where you would write `docker`, with the same arguments, for every command and also for `compose`. On Linux, plain `docker` talks to a different engine, if one is installed at all.

On macOS, the engine runs in a small Linux virtual machine of its own. Plain `docker` talks to a different engine there too. Published ports open on 127.0.0.1 unless you write `-p 0.0.0.0:PORT:PORT`, not on IPv6 addresses, and only folders in `/Users`, `/tmp` and `/var/folders` can be mounted. Containers reach servers of the Mac that listen on all addresses as `host.docker.internal`.

## Check that it is ready

```sh
capillary version
```

- **Works:** go on.
- **`capillary: not found`:** Capillary is not installed. On a Mac, look for `/Applications/Capillary.app/Contents/MacOS/capillary` first, which takes the same commands. If `capillary version` shows a `usage:` line instead, the command is from an old version. In a clone of its repository, run `./install.sh`. The Docker CLI is also needed: see the README.
- **`commands need the Docker CLI`:** only the CLI is missing. The README has the command that installs it alone.
- **Cannot connect:** on Linux, the engine is not running. Start it as below. On macOS, every command starts it if needed.
- **`sudo` asks for a password:** you cannot type it. Ask the user to run `sudo systemctl start capillary`, or `sudo capillary` without the service, in their own terminal.

Start the engine in the background on Linux. Without the service that `install.sh` sets up, the second command does it:

```sh
sudo systemctl start capillary ||
sudo sh -c 'umask 077; setsid capillary >/var/log/capillary.log 2>&1 </dev/null &'
sleep 1; capillary version
```

On macOS there is nothing to start, and `sudo` is not needed. The first command takes about a second. If it says that the engine does not start, read the log it names. The user can open the window with `capillary-dashboard` or the app.

The virtual machine stops after a minute without work, and the next command starts it again, which takes about half a second. Nothing is lost. A connection that stays open, such as `capillary events`, keeps it awake, so end those. If a container is ended for lack of memory, the virtual machine may be too small: `capillary --memory 8g` or a line in `~/.capillary/options` changes that from the next start, which stops all containers, so ask first.

On Linux, do not restart an engine that is already running: that stops every container, and only those with a restart policy start again.

## Run something

```sh
# One command, removed when it ends. The exit code is the command's own.
capillary run --rm alpine:3.20 echo hello

# A project folder inside a container
capillary run --rm -v "$PWD":/work -w /work python:3.12-slim python script.py

# A service in the background, reachable from this computer only
capillary run -d --name web -p 127.0.0.1:8080:80 nginx:alpine
curl --retry 10 --retry-all-errors --retry-delay 1 -fsS http://127.0.0.1:8080/
```

- Leave out `-it`. It needs a terminal, and you probably don't have one.
- Give background containers a `--name`, so you can find and remove them.
- Use `-p 127.0.0.1:PORT:PORT` unless other computers must connect. `-p PORT:PORT` opens the port to the whole network.
- UDP ports (`-p 5353:53/udp`), ranges (`-p 8000-8010:8000-8010`) and IPv6 (`-p '[::1]:8080:80'`) work.
- For any free port, use `-p 127.0.0.1::80` and read it with `capillary port web 80`.
- `-d` returns as soon as the program starts, not when it is ready. Retry the first connection, as above.
- To start it again when it fails or when the engine restarts, add `--restart unless-stopped`.
- To know when it is ready, add a health check such as `--health-cmd 'redis-cli ping' --health-interval 2s`, and wait until `capillary inspect -f '{{.State.Health.Status}}' NAME` says `healthy`.
- Keep data between containers with a named volume, `-v dbdata:/var/lib/data`.
- Files that a container writes into a mounted folder belong to root, unless you add `--user "$(id -u):$(id -g)"`.

## Connect two containers

Put them on a network of their own. There, containers find each other by name:

```sh
capillary network create app
capillary run -d --name cache --network app redis:alpine
capillary run --rm --network app redis:alpine redis-cli -h cache ping
```

Names do not resolve on the default network, only on one made with `network create`. Different networks cannot reach each other. `network create --internal` makes one without internet access.

## Compose

If `capillary compose version` works, use Compose files as usual. Use `-d`, because `up` without it does not return:

```sh
capillary compose up -d --wait   # returns when the services run and their health checks pass
capillary compose ps
capillary compose logs --tail 50
capillary compose down        # add -v to delete its volumes too
```

Changed a file? Run `up -d` again, with `--build` if an image has to be built again. Only the services that changed are replaced.

A file that uses something from the list at the end is refused, with the name of the option. Tell the user before you change their file. One thing is not refused: Compose itself drops `shm_size`, `ulimits`, `platforms`, `cache_from` and `dockerfile_inline` below `build`. If the file has one of these, put `DOCKER_BUILDKIT=1` in front of the command, as explained below.

## Look inside

```sh
capillary ps -a
capillary logs --tail 50 web
capillary logs -t --since 10m web
capillary exec web cat /etc/nginx/nginx.conf
capillary inspect -f '{{.State.Status}} {{.State.ExitCode}}' web
```

If a container exits at once, read its logs first. Exit code 127 means the program was not found, and 137 means it was killed.

Copy files in and out, also when the container is stopped:

```sh
capillary cp web:/etc/hostname hostname.txt
capillary cp in.txt web:/tmp/in.txt
```

To see its processes and what it changed in its files:

```sh
capillary top web
capillary diff web
```

For CPU and memory, name the container and take one reading: `capillary stats --no-stream web`.

## Build an image

```sh
capillary build -t my-app .
capillary run --rm my-app
```

Unchanged steps are reused, and `--no-cache` turns that off. Ignore the "legacy builder is deprecated" message. This uses Capillary's own builder, which knows heredocs, `ADD` with archives and `https` addresses, and `RUN --mount` of the types `cache`, `bind` and `tmpfs`.

If it refuses something, such as a secret, do not change the Dockerfile. Run the same command again with BuildKit, which needs Docker's buildx plugin:

```sh
DOCKER_BUILDKIT=1 capillary build -t my-app --secret id=token,src=token.txt .
```

The first time, this downloads 114 MB and starts the container `buildx_buildkit_capillary`. Leave it there: it stops by itself after five minutes without a build, and the next build starts it. With plain `docker build` instead of `capillary`, add `--load`, or the image stays inside of BuildKit. BuildKit cannot use an image as `FROM` that is only in Capillary, such as one you built before. If a build says `pull access denied` for one of your own images, build it with `capillary build` or `DOCKER_BUILDKIT=0`.

## Private images and push

`capillary login`, `pull`, `push` and builds from private images work as in Docker. Let the user log in by themselves: never ask for a password, and never put one in a command. If a pull says that the image needs a login, tell the user to run `capillary login HOST`. Only push when the user asks for it.

Plain `http` works for `localhost` only. For another registry, the user has to start Capillary with `--insecure-registry HOST:PORT`, or name it below `insecure-registries` in `/etc/capillary/config.json` on Linux.

If Docker Hub allows no more requests, the user can name a mirror in that file, which works at once: `{"registry-mirrors": ["https://mirror.gcr.io"]}`. `capillary --check-config` checks the file.

## Images from another engine or for another processor

```sh
docker save my-app | capillary load      # from an existing Docker
capillary save -o my-app.tar my-app      # Docker and Podman can load this
capillary run --rm --platform linux/arm64 alpine uname -m
```

An image for another processor needs an emulator, or Rosetta on a Mac. If there is none, the error says how to install one. That changes the user's computer, so ask before you do it. If a pull says that an image is only there for other platforms, tell the user, and add one of them with `--platform` if they agree.

## Other programs that use Docker

Testcontainers, `devcontainer` and similar tools work with `DOCKER_HOST=unix:///run/capillary.sock`, on Linux as root, and with `DOCKER_HOST=unix://$HOME/.capillary/capillary.sock` on a Mac. For `devcontainer`, add `DOCKER_BUILDKIT=0` and `--buildkit never`. A container that mounts `/var/run/docker.sock` gets Capillary's socket if this computer has no Docker. That gives it full control over the computer, so ask the user first.

## Clean up

Remove what you started, by name, when you are done:

```sh
capillary rm -fv web cache
capillary network rm app
```

`-v` also removes the unnamed volumes of those containers. Named volumes stay until `capillary volume rm NAME`.

Never remove containers, images, volumes or networks that you did not create, and never remove everything at once, also not with `prune`, unless the user asks for that.

## What it cannot do

Capillary refuses what it does not support, with a message such as `capillary does not support ... yet`. Do not retry the same command. Work around it, or tell the user.

- **No** `search`, logging drivers other than `json-file`, `local` and `none`, `--gpus`, `--userns`, `--cgroup-parent` or `--storage-opt`.
- **Only** TCP and UDP ports.
- **Isolation** is close to Docker's default, but new and less tested, and root in a container is root on the computer. Don't run images or code you don't trust, and don't add `--privileged`, `--device`, `--cap-add`, `--pid host` or `unconfined` unless the user agrees.

The dashboard link in `/var/log/capillary.log` holds a secret token that gives full control. Don't print it, save it or share it unless the user asks for the link.
