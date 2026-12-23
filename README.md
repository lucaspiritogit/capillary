# Capillary

A small container engine written in [Blood](https://github.com/anomalyco/blood). It downloads ordinary Docker images, runs them, and works with the Docker command line you already have.

A capillary is the smallest blood vessel. This is the smallest container engine we could make in Blood.

> **Experimental.** Blood is pre-alpha and so is this. Use it on a test machine, and only run images you trust.

## Try it

You need Linux, or Windows with WSL2, on x86-64. Ubuntu 24.04 is the easiest choice. On Windows, `wsl --install -d Ubuntu-24.04` sets that up, and everything below runs inside Ubuntu.

```sh
./install.sh        # installs the Blood compiler, then builds capillary
sudo capillary      # leave this running
```

In a second terminal, use the normal Docker CLI. If you don't have it, this gets the CLI alone:

```sh
curl -fsSL https://download.docker.com/linux/static/stable/x86_64/docker-29.10.1.tgz | sudo tar xz -C /usr/local/bin --strip-components=1 docker/docker
```

```sh
alias cap='sudo docker -H unix:///run/capillary.sock'

cap run --rm alpine echo "hello from Blood"
cap run --rm -it alpine sh
cap run -d --name web --network host nginx:alpine
curl localhost
cap ps
cap logs web
cap exec -it web sh
cap rm -f web
```

It can run next to Docker. It has its own socket, and keeps its files in `/var/lib/capillary`.

## How it compares

Measured on one Linux machine on 23 December 2026 with `alpine true` and networking off. Docker was 29.10.1.

| | Capillary | Docker Engine |
|---|---|---|
| Engine memory, idle | 1.2 MB | 151 MB |
| Engine memory, 10 containers | 1.2 MB | 204 MB |
| `docker run --rm`, median of 20 | 36 ms | 175 ms |

Docker does more in that time, including system call filtering. These numbers will rise as features are added.

## How it works

- **No memory of its own.** Everything the engine knows is a file in `/var/lib/capillary`. The daemon only waits for connections and for finished containers.
- **One process per request.** Each connection gets a short-lived process. A crash there cannot stop the engine.
- **No helper per container.** The daemon adopts each container directly, and containers write straight to their log files. Only containers with a terminal (`-t`) need one extra process.
- **Images are checked.** curl does the HTTPS, and Blood verifies every SHA-256 digest while it unpacks.

| File | What it does |
|---|---|
| `main.blood` | The daemon loop |
| `api.blood` | The Docker API calls |
| `http.blood` | A small HTTP server |
| `run.blood` | Namespaces, overlayfs, limits, starting and stopping |
| `registry.blood` | Downloading and unpacking images |
| `store.blood` | The files on disk |
| `sys.blood` | Linux system calls |

## What is missing

- **Networking.** A container has only its own loopback, or the whole host network with `--network host`. There is no `-p` yet.
- **Compose, `docker build`, restart policies, CPU limits, health checks and registry logins.**
- **A system call filter (seccomp) and user namespaces.** Containers get separate namespaces, fewer privileges and hidden kernel files, but isolation is weaker than Docker's.
- **A dashboard, and macOS and Windows apps.**

Options it does not support are refused with an error, not ignored.

Known problems:

- `sudo` and other set-user-ID programs don't gain privileges inside a container.
- A program that runs `echo x > /dev/stdout` clears its earlier log.
- Restarting the daemon stops running containers.
- Memory and process limits have been tested with cgroup v1 only. WSL2 and most current systems use v2.

## Tests

With the daemon running:

```sh
sudo ./tests/e2e.sh
```
