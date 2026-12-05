#!/usr/bin/env bash
# learning/demo.sh - build stock PostgreSQL and the modified one side by side,
# then run the same SQL against both so you can compare the output.
#
# Usage (run from the repo root, inside WSL/Linux, NOT under /mnt/c):
#   bash learning/demo.sh check     # check that build tools are installed
#   bash learning/demo.sh before    # build + start stock version  (port 5433)
#   bash learning/demo.sh after     # build + start modified version (port 5434)
#   bash learning/demo.sh compare   # run the same SQL on both servers
#   bash learning/demo.sh all       # check + before + after + compare
#   bash learning/demo.sh stop      # stop both servers
#   bash learning/demo.sh clean     # stop servers and delete ~/pg-before* ~/pg-after*
set -euo pipefail

REPO=$(git rev-parse --show-toplevel)
cd "$REPO"

BEFORE_PREFIX=$HOME/pg-before
AFTER_PREFIX=$HOME/pg-after
BEFORE_SRC=$HOME/pg-before-src      # git worktree of the stock commit
BEFORE_PORT=5433
AFTER_PORT=5434
JOBS=$(nproc)
SQL="SELECT version(); SELECT learning_hello('WSL');"

# The stock ("before") commit is the parent of the commit that added learning_hello.
SAMPLE_COMMIT=$(git log --format=%H -1 --grep='^learning: add learning_hello' || true)
if [ -z "$SAMPLE_COMMIT" ]; then
    echo "cannot find the 'learning: add learning_hello' commit; are you on branch learning?" >&2
    exit 1
fi
STOCK_REF=${STOCK_REF:-$SAMPLE_COMMIT^}

configure_opts() {
    local opts="--enable-debug --without-icu"
    # readline is optional: without it psql still works, just without line editing/history.
    if ! dpkg -s libreadline-dev >/dev/null 2>&1; then
        opts="$opts --without-readline"
    fi
    echo "$opts"
}

check() {
    local missing=""
    for t in gcc make bison flex perl git; do
        command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
    done
    dpkg -s zlib1g-dev >/dev/null 2>&1 || missing="$missing zlib1g-dev"
    if [ -n "$missing" ]; then
        echo "MISSING required tools:$missing"
        echo "install with:  sudo apt update && sudo apt install -y build-essential bison flex pkg-config libreadline-dev zlib1g-dev gdb git"
        exit 1
    fi
    dpkg -s libreadline-dev >/dev/null 2>&1 || echo "note: libreadline-dev not installed -> building --without-readline (psql has no arrow-key history)"
    echo "OK: build tools present"
}

build_and_start() {  # $1=srcdir $2=prefix $3=port
    local src=$1 prefix=$2 port=$3
    echo "=== building $src -> $prefix (takes a few minutes) ==="
    (
        cd "$src"
        # shellcheck disable=SC2046
        ./configure --prefix="$prefix" $(configure_opts) >"$prefix.configure.log" 2>&1 \
            || { echo "configure failed, see $prefix.configure.log"; exit 1; }
        make -j"$JOBS" -s >"$prefix.make.log" 2>&1 \
            || { echo "make failed, see $prefix.make.log"; exit 1; }
        make -s install >>"$prefix.make.log" 2>&1
    )
    if [ ! -d "$prefix-data" ]; then
        "$prefix/bin/initdb" -D "$prefix-data" -U postgres >"$prefix.initdb.log"
    fi
    "$prefix/bin/pg_ctl" -D "$prefix-data" -l "$prefix-data/server.log" \
        -o "-p $port -k /tmp" -w start || true
    echo "=== $prefix is running on port $port ==="
}

before() {
    mkdir -p "$BEFORE_PREFIX"
    if [ ! -d "$BEFORE_SRC" ]; then
        git worktree add --detach "$BEFORE_SRC" "$STOCK_REF"
    fi
    build_and_start "$BEFORE_SRC" "$BEFORE_PREFIX" "$BEFORE_PORT"
}

after() {
    mkdir -p "$AFTER_PREFIX"
    build_and_start "$REPO" "$AFTER_PREFIX" "$AFTER_PORT"
}

compare() {
    echo
    echo "################ BEFORE (stock, port $BEFORE_PORT) ################"
    "$BEFORE_PREFIX/bin/psql" -h /tmp -p "$BEFORE_PORT" -U postgres -d postgres -c "$SQL" 2>&1 || true
    echo
    echo "################ AFTER (modified, port $AFTER_PORT) ################"
    "$AFTER_PREFIX/bin/psql" -h /tmp -p "$AFTER_PORT" -U postgres -d postgres -c "$SQL" 2>&1 || true
    echo
    echo "################ code diff (stock -> modified, source only) ################"
    git --no-pager diff --stat "$STOCK_REF" "$SAMPLE_COMMIT"
}

stop() {
    local p
    for p in "$BEFORE_PREFIX" "$AFTER_PREFIX"; do
        if [ -x "$p/bin/pg_ctl" ] && [ -d "$p-data" ]; then
            "$p/bin/pg_ctl" -D "$p-data" -m fast stop || true
        fi
    done
}

clean() {
    stop
    rm -rf "$BEFORE_PREFIX" "$BEFORE_PREFIX"-data "$BEFORE_PREFIX".*.log \
           "$AFTER_PREFIX" "$AFTER_PREFIX"-data "$AFTER_PREFIX".*.log
    git worktree remove --force "$BEFORE_SRC" 2>/dev/null || rm -rf "$BEFORE_SRC"
    git worktree prune
    # the modified tree was configured in place; reset it
    if [ -f GNUmakefile ]; then make -s distclean >/dev/null 2>&1 || true; fi
}

case "${1:-all}" in
    check) check ;;
    before) check; before ;;
    after) check; after ;;
    compare) compare ;;
    all) check; before; after; compare ;;
    stop) stop ;;
    clean) clean ;;
    *) sed -n '2,13p' "$0"; exit 1 ;;
esac
