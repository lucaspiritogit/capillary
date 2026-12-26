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

# Builds use Capillary's own builder. DOCKER_BUILDKIT=1, `buildx`, and what only BuildKit can do in a `build` select BuildKit: options,
# a file of its own that says what stays out of the context, and another syntax.
kit=${DOCKER_BUILDKIT:-0} words=0
case "$1 $2" in build\ *) words=1 ;; "image build" | "builder build") words=2 ;; esac
if [ -z "$DOCKER_BUILDKIT" ] && [ "$1" = buildx ]; then kit=1; elif [ -z "$DOCKER_BUILDKIT" ] && [ $words -gt 0 ]; then
    skip=$words file='' from='' before=''
    for a; do
        if [ "$skip" -gt 0 ]; then skip=$((skip - 1)); continue; fi
        # What belongs to the option in front, or the folder behind `--`.
        case $before in
            --) from=$a; continue ;;
            -f | --file) file=$a ;;
            --cache-from) case $a in type=*) kit=1 ;; esac ;;
            --provenance | --sbom) [ "$a" = false ] || kit=1 ;;
        esac
        if [ -n "$before" ]; then before=''; continue; fi
        case $a in
            --) before=-- ;;
            --file=*) file=${a#*=} ;;
            --provenance=false | --sbom=false | --progress=*) ;;
            --provenance=* | --sbom=* | --cache-from=type=* | -o* | --load* | --push* | --check*) kit=1 ;;
            --secret=* | --ssh=* | --output=* | --cache-to=* | --build-context=* | --builder=* | --allow=* | --annotation=* | --attest=* | --call=* | --metadata-file=* | --no-cache-filter=* | --policy=* | --resource=*) kit=1 ;;
            --secret | --ssh | --output | --cache-to | --build-context | --builder | --allow | --annotation | --attest | --call | --metadata-file | --no-cache-filter | --policy | --resource) kit=1 before=$a ;;
            --compress | --debug | --disable-content-trust | --force-rm | --no-cache | --pull | --quiet | --rm | --squash | --help | --*=*) ;;
            --*) before=$a ;;
            -[qDh]*) case $a in -[qDh]f) before=-f ;; -[qDh][tmc]) before=$a ;; esac ;;
            -f?*) file=${a#-f} file=${file#=} ;;
            -?) before=$a ;;
            -?*) ;;
            *) from=$a ;;
        esac
    done
    file=${file:-${from:+$from/Dockerfile}}
    [ -f "$file.dockerignore" ] && kit=1
    [ -f "$file" ] && awk '/^[ \t]*#[ \t]*[A-Za-z0-9]+[ \t]*=/ { if (tolower($0) ~ /^[ \t]*#[ \t]*syntax/) exit other = ($0 !~ /docker\/dockerfile/); next } { exit } END { exit !other }' "$file" 2>/dev/null && kit=1
fi
# These change nothing in the image, so they are no reason to download BuildKit. Docker's old client refuses them without it.
if [ "$kit" = 0 ] && [ $words -gt 0 ]; then
    left='' before=''
    for a; do
        shift
        if [ "$before" = -- ]; then set -- "$@" "$a"; continue; fi
        case $before$a in
            --progress | --provenance | --sbom) before="$a "; continue ;;
            --progress\ * | --provenance\ false | --sbom\ false | --progress=* | --provenance=false | --sbom=false) left="$left $before$a" before=''; continue ;;
            --) before=-- ;;
        esac
        [ -z "$before" ] || [ "$before" = -- ] || set -- "$@" "${before% }"
        [ "$before" = -- ] || before=''
        set -- "$@" "$a"
    done
    # One without a value is a mistake, which Docker explains.
    case $before in --?*) set -- "$@" "${before% }" ;; esac
    [ -z "$left" ] || echo "capillary: left out$left, which only BuildKit has" >&2
fi
[ "$kit" = 0 ] && exec $sudo env DOCKER_BUILDKIT=0 docker -H "unix://$sock" "$@"

# Without `default-load`, an image would stay inside of BuildKit. This only writes down a name for the builder, and fails if it is
# there already. The first build downloads BuildKit, and starts it as the container buildx_buildkit_capillary.
if [ -z "$BUILDX_BUILDER" ]; then
    BUILDX_BUILDER=capillary
    $sudo docker buildx create --name capillary --node capillary --driver docker-container --driver-opt default-load=true "unix://$sock" >/dev/null 2>&1
fi
exec $sudo env DOCKER_BUILDKIT="$kit" BUILDX_BUILDER="$BUILDX_BUILDER" docker -H "unix://$sock" "$@"
