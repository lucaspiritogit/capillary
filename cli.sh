#!/bin/sh
# `capillary COMMAND` runs this: the normal Docker CLI, pointed at Capillary. On Linux, it uses sudo when this user cannot reach the engine.
PATH=$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.orbstack/bin
command -v docker >/dev/null || { echo "capillary: commands need the Docker CLI, which is not installed. Capillary's README says how to install it alone." >&2; exit 127; }
if [ "$(uname)" = Darwin ]; then
    sock=$HOME/.capillary/capillary.sock sudo=
else
    sock=/run/capillary.sock sudo=
    [ -w $sock ] || sudo=sudo
fi

# Builds use Capillary's own builder. DOCKER_BUILDKIT=1, `buildx`, and the options of `build` that only BuildKit has select BuildKit.
kit=${DOCKER_BUILDKIT:-0}
if [ -z "$DOCKER_BUILDKIT" ]; then
    case $1 in
        buildx) kit=1 ;;
        build) for a; do
            case $a in --secret* | --ssh* | --output* | -o | --push | --load | --cache-to* | --build-context* | --builder* | --allow*) kit=1 ;; esac
        done ;;
    esac
fi
[ "$kit" = 0 ] && exec $sudo env DOCKER_BUILDKIT=0 docker -H "unix://$sock" "$@"

# Without `default-load`, an image would stay inside of BuildKit. This only writes down a name for the builder, and fails if it is
# there already. The first build downloads BuildKit, and starts it as the container buildx_buildkit_capillary.
if [ -z "$BUILDX_BUILDER" ]; then
    BUILDX_BUILDER=capillary
    $sudo docker buildx create --name capillary --node capillary --driver docker-container --driver-opt default-load=true "unix://$sock" >/dev/null 2>&1
fi
exec $sudo env DOCKER_BUILDKIT="$kit" BUILDX_BUILDER="$BUILDX_BUILDER" docker -H "unix://$sock" "$@"
