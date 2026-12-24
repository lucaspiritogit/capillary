# What has been run

Results of `tests/images.sh` and `tests/projects.sh` on 24 December 2026, on x86-64 Linux with 4.9 GB of memory and other work going on. 66 of 66 images and 18 of 18 projects passed.

The first run found one fault of the engine: images that were removed while others were pulled could take a layer along that those needed. `php` and `docker:dind` failed because of it, and pass since it is fixed. What else failed at first was a mistake in a check, an image that is no longer published, or a time limit while the computer was busy.

## Images

Sizes are those of the download.

| Image | Size | What it did | Result |
|---|---|---|---|
| `postgres:17` | 167 MB | makes a table and reads it over TCP | ok |
| `mariadb:11` | 104 MB | the same | ok |
| `redis:7` | 43 MB | counts, with its log file on | ok |
| `valkey/valkey:8` | 43 MB | counts | ok |
| `memcached:1-alpine` | 6 MB | stores and reads a value | ok |
| `mongo:7` | 301 MB | stores a document and finds it | ok |
| `rabbitmq:4-management` | 138 MB | queues a message and gets it back | ok |
| `influxdb:2-alpine` | 89 MB | writes a point and queries it | ok |
| `couchdb:3` | 111 MB | stores a document and reads it | ok |
| `quay.io/coreos/etcd:v3.5.17` | 21 MB | stores and reads a key | ok |
| `nats:2-alpine` | 11 MB | answers with its state, JetStream on | ok |
| `eclipse-mosquitto:2` | 13 MB | delivers a kept message | ok |
| `nginx:1.27` | 72 MB | serves a page, also after a reload | ok |
| `httpd:2.4` | 45 MB | serves a page | ok |
| `caddy:2` | 24 MB | answers with its own configuration | ok |
| `traefik:v3.2` | 52 MB | answers a ping | ok |
| `haproxy:3.0` | 41 MB | answers from a mounted configuration | ok |
| `traefik/whoami:v1.10` | 2 MB | an image with only an entrypoint, made from scratch: says its host name | ok |
| `node:22` | 408 MB | installs a package with npm and calls a web address | ok |
| `python:3.12` | 412 MB | installs a package with pip and uses four processes | ok |
| `golang:1.23` | 303 MB | compiles and runs a program | ok |
| `rust:1-slim` | 329 MB | compiles and runs a program with a thread | ok |
| `eclipse-temurin:21-jdk` | 224 MB | compiles and runs a program with a virtual thread, limited to 512 MB | ok |
| `php:8.3-apache` | 176 MB | Apache serves a PHP page | ok |
| `ruby:3.3-slim` | 69 MB | installs a gem and runs a program | ok |
| `perl:5.40-slim` | 61 MB | runs a program | ok |
| `elixir:1.17-slim` | 132 MB | runs a program | ok |
| `oven/bun:1` | 137 MB | runs a program | ok |
| `denoland/deno:2.1.4` | 79 MB | runs a program | ok |
| `debian:12` | 48 MB | installs packages, adds a user, `sudo` and `ping` | ok |
| `ubuntu:24.04` | 29 MB | installs a package | ok |
| `fedora:41` | 59 MB | installs a package | ok |
| `archlinux:latest` | 133 MB | installs a package | ok |
| `alpine:3.21` | 3 MB | installs a package | ok |
| `busybox:1.37` | 2 MB | serves a page with its web server | ok |
| `rockylinux/rockylinux:9` | 69 MB | installs a package | ok |
| `opensuse/leap:15.6` | 44 MB | installs a package | ok |
| `public.ecr.aws/amazonlinux/amazonlinux:2023` | 54 MB | installs a package | ok |
| `gcr.io/distroless/python3-debian12` | 19 MB | runs Python without a shell, as another user | ok |
| `hello-world:latest` | 0 MB | made from scratch: prints its text | ok |
| `mikefarah/yq:4` | 10 MB | an image with only an entrypoint: calculates | ok |
| `registry.access.redhat.com/ubi9-init` | 84 MB | boots systemd, with `--privileged` | ok |
| `gitea/gitea:1.22` | 71 MB | makes a user and a repository | ok |
| `grafana/grafana:11.4.0` | 132 MB | its database is ready and the login works | ok |
| `prom/prometheus:v3.0.1` | 115 MB | collects from itself and answers a query | ok |
| `hashicorp/vault:1.18` | 173 MB | stores a secret and reads it | ok |
| `cgr.dev/chainguard/minio:latest` | 64 MB | makes a bucket, stores a file and reads it. MinIO's own image is no longer published | ok |
| `registry:2` | 10 MB | takes an image that is pushed to it | ok |
| `adminer:5` | 44 MB | shows its login page | ok |
| `louislam/uptime-kuma:1` | 156 MB | shows its page | ok |
| `ghcr.io/astral-sh/uv:python3.12-bookworm-slim` | 68 MB | installs a package and runs a program | ok |
| `mcr.microsoft.com/powershell:latest` | 134 MB | runs a command | ok |
| `nodered/node-red:4.0` | 197 MB | answers with its version | ok |
| `mysql:8.4` | 231 MB | the same | ok |
| `elasticsearch:8.17.0` | 677 MB | indexes a document and finds it | ok |
| `clickhouse/clickhouse-server:24.8-alpine` | 148 MB | fills a table and queries it | ok |
| `mcr.microsoft.com/dotnet/sdk:8.0` | 341 MB | makes, compiles and runs a project | ok |
| `gcc:14` | 542 MB | compiles C++ and runs it | ok |
| `almalinux/9-init` | 68 MB | boots systemd without `--privileged` | ok |
| `lscr.io/linuxserver/nginx:latest` | 56 MB | s6 starts nginx, which serves a page | ok |
| `wordpress:6-apache` | 266 MB | installs itself in a MariaDB container | ok |
| `nextcloud:30-apache` | 444 MB | installs itself | ok |
| `docker:27-dind` | 136 MB | Docker inside of a container pulls and runs an image | ok |
| `jenkins/jenkins:lts-alpine` | 159 MB | shows its first page | ok |
| `quay.io/keycloak/keycloak:26.0` | 237 MB | gives out an access token | ok |
| `selenium/standalone-chrome:131.0` | 820 MB | Chrome draws a page | ok |

## Compose projects

From [docker/awesome-compose](https://github.com/docker/awesome-compose) at commit `2fee7d3`, with unchanged files, plain `docker compose up -d --build` and BuildKit. The time includes all downloads and builds.

| Project | Containers | What it did | Ready after | Result |
|---|---|---|---|---|
| flask-redis | 2 | counts visits in Redis | 163 s | ok |
| nginx-golang-postgres | 3 | reads five posts from Postgres, with a secret and a health check | 139 s | ok |
| nginx-golang | 2 | shows its page through nginx | 85 s | ok |
| traefik-golang | 2 | Traefik finds the service through the engine's socket | 116 s | ok |
| apache-php | 1 | serves a PHP page | 53 s | ok |
| fastapi | 1 | answers with JSON | 32 s | ok |
| django | 1 | shows its page | 31 s | ok |
| nginx-flask-mongo | 3 | answers through nginx, next to MongoDB | 118 s | ok |
| nginx-flask-mysql | 3 | reads posts from MariaDB, on two networks | 83 s | ok |
| nginx-nodejs-redis | 4 | nginx shares requests between two services | 53 s | ok |
| nginx-wsgi-flask | 2 | answers through nginx, with health checks | 41 s | ok |
| react-express-mongodb | 3 | serves the page of its development server | 211 s | ok |
| wordpress-mysql | 2 | shows its first page | 51 s | ok |
| prometheus-grafana | 2 | Grafana's database is ready | 227 s | ok |
| gitea-postgres | 2 | shows its page | 43 s | ok |
| postgresql-pgadmin | 2 | shows its login page | 110 s | ok |
| sparkjava-mysql | 2 | reads five posts from MariaDB | 220 s | ok |
| spring-postgres | 2 | shows its page, with a name from Postgres, after a second `up` (see below) | 189 s | ok |

`spring-postgres` starts its backend together with the database and does not wait for it. The backend gave up after 4.5 seconds, and the database was ready one second later. With Docker 29.9.1 on the same machine it failed in the same way. A second `docker compose up -d` starts the backend again, and then it works.
