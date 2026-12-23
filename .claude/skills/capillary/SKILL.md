---
name: capillary
description: Run, build, inspect and clean up containers with Capillary, a small Docker-compatible engine. Use when a task needs a container, a Docker image or a Dockerfile build on a machine where Capillary is installed, or when the user mentions Capillary or cap-docker.
---

# Using Capillary

Capillary runs ordinary Docker images. You drive it with `cap-docker`, which is the normal Docker CLI pointed at Capillary's socket. The arguments are the same as for `docker`. On Linux, plain `docker` talks to a different engine, if one is installed at all.

On macOS, the engine runs in a small Linux virtual machine of its own. Plain `docker` talks to a different engine there too. Published ports open on 127.0.0.1, and only folders below `/Users` can be mounted.

## Check that it is ready

```sh
cap-docker version
```

- **Works:** go on.
- **`cap-docker: not found`:** Capillary is not installed. In a clone of its repository, run `./install.sh`. The Docker CLI is also needed: see the README.
- **`docker: not found`:** only the CLI is missing. The README has the command that installs it alone.
- **Cannot connect:** the engine is not running. Start it as below.
- **`sudo` asks for a password:** you cannot type it. Ask the user to run `sudo capillary` in their own terminal.

Start the engine in the background on Linux:

```sh
sudo sh -c 'umask 077; setsid capillary >/var/log/capillary.log 2>&1 </dev/null &'
sleep 1; cap-docker version
```

On macOS, without `sudo` and without opening a window:

```sh
(mkdir -p -m 700 ~/.capillary; nohup capillary --dashboard off >~/.capillary/capillary.log 2>&1 </dev/null &)
sleep 1; cap-docker version
```

The user can open the window with `capillary-dashboard`.

On Linux, do not restart an engine that is already running: that stops every container, and only those with a restart policy start again.

## Run something

```sh
# One command, removed when it ends. The exit code is the command's own.
cap-docker run --rm alpine:3.20 echo hello

# A project folder inside a container
cap-docker run --rm -v "$PWD":/work -w /work python:3.12-slim python script.py

# A service in the background, reachable from this computer only
cap-docker run -d --name web -p 127.0.0.1:8080:80 nginx:alpine
curl --retry 10 --retry-all-errors --retry-delay 1 -fsS http://127.0.0.1:8080/
```

- Leave out `-it`. It needs a terminal, and you probably don't have one.
- Give background containers a `--name`, so you can find and remove them.
- Use `-p 127.0.0.1:PORT:PORT` unless other computers must connect. `-p PORT:PORT` opens the port to the whole network.
- For any free port, use `-p 127.0.0.1::80` and read it with `cap-docker port web 80`.
- `-d` returns as soon as the program starts, not when it is ready. Retry the first connection, as above.
- To start it again when it fails or when the engine restarts, add `--restart unless-stopped`.
- To know when it is ready, add a health check such as `--health-cmd 'redis-cli ping' --health-interval 2s`, and wait until `cap-docker inspect -f '{{.State.Health.Status}}' NAME` says `healthy`.
- Keep data between containers with a named volume, `-v dbdata:/var/lib/data`.
- Files that a container writes into a mounted folder belong to root, unless you add `--user "$(id -u):$(id -g)"`.

## Connect two containers

Put them on a network of their own. There, containers find each other by name:

```sh
cap-docker network create app
cap-docker run -d --name cache --network app redis:alpine
cap-docker run --rm --network app redis:alpine redis-cli -h cache ping
```

Names do not resolve on the default network, only on one made with `network create`. Different networks cannot reach each other. `network create --internal` makes one without internet access.

## Compose

If `cap-docker compose version` works, use Compose files as usual. Use `-d`, because `up` without it does not return:

```sh
cap-docker compose up -d --wait   # returns when the services run and their health checks pass
cap-docker compose ps
cap-docker compose logs --tail 50
cap-docker compose down        # add -v to delete its volumes too
```

Changed a file? Run `up -d` again, with `--build` if an image has to be built again. Only the services that changed are replaced.

With plain `docker compose` instead of `cap-docker`, run `export DOCKER_BUILDKIT=0` first, or builds can fail with a message that says so. It has no effect in a `.env` file.

A file that uses something from the list at the end is refused, with the name of the option. Tell the user before you change their file. `logging` options such as `max-size` can usually be left out. One thing is not refused: Compose itself drops `shm_size`, `ulimits`, `platforms`, `cache_from` and `dockerfile_inline` below `build`.

## Look inside

```sh
cap-docker ps -a
cap-docker logs --tail 50 web
cap-docker exec web cat /etc/nginx/nginx.conf
cap-docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' web
```

If a container exits at once, read its logs first. Exit code 127 means the program was not found, and 137 means it was killed.

Copy files in and out, also when the container is stopped:

```sh
cap-docker cp web:/etc/hostname hostname.txt
cap-docker cp in.txt web:/tmp/in.txt
```

For CPU and memory, name the container and take one reading: `cap-docker stats --no-stream web`.

## Build an image

```sh
cap-docker build -t my-app .
cap-docker run --rm my-app
```

Unchanged steps are reused, and `--no-cache` turns that off. On Linux, ignore the "legacy builder is deprecated" message, and if the Dockerfile uses one of these, change it as shown:

| Not supported | Use instead |
|---|---|
| `RUN <<EOF` | `RUN command && command` |
| `RUN --mount=type=cache ...` | Plain `RUN` |
| `ADD https://...` | `RUN` with `curl` or `wget` |
| `ADD files.tar.gz /x` | `COPY`, then `RUN tar` |

## Clean up

Remove what you started, by name, when you are done:

```sh
cap-docker rm -fv web cache
cap-docker network rm app
```

`-v` also removes the unnamed volumes of those containers. Named volumes stay until `cap-docker volume rm NAME`.

Never remove containers, images, volumes or networks that you did not create, and never remove everything at once, unless the user asks for that.

## What it cannot do

Capillary refuses what it does not support, with a message such as `capillary does not support ... yet`. Do not retry the same command. Work around it, or tell the user.

- **No** registry logins, `push`, `top`, `logs -t`, `logs --until`, `ps -s`, log options, `--gpus`, `--device`, `--group-add`, `--volumes-from`, `--pid host` or `--ipc host`.
- **Only** images for this computer's own processor type, and only TCP ports, without a range of host ports for one container port.
- **Weaker isolation than Docker.** Don't run images or code you don't trust.

The dashboard link in `/var/log/capillary.log` holds a secret token that gives full control. Don't print it, save it or share it unless the user asks for the link.
