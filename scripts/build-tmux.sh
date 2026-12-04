#!/bin/sh
# Builds the tmux that ships inside Listo.app: one universal binary for Apple silicon and Intel
# that needs nothing but macOS itself. libevent and utf8proc are linked in statically; ncurses is
# the copy every macOS has in /usr/lib. The sources are pinned by checksum and cached, so a build
# is repeatable and only the first one needs the network.
#
# The license notices travel with the binary, as LICENSE-tmux.txt, LICENSE-libevent.txt and
# LICENSE-utf8proc.txt next to it. tmux's own COPYING only points at "the licence at the top of each
# file", so LICENSE-tmux.txt goes on with the notice at the top of every tmux file that was
# compiled (and every header it read), for both architectures, copied from the sources by
# scripts/license-notices.py. A compiled file with no notice fails the build. For libevent and
# utf8proc the upstream license file is the notice, and the build fails if a compiled file names a
# copyright holder that file does not.
#
# Several builds can run at once (scripts/test.sh next to scripts/build.sh, or worktrees that share
# LISTO_VENDOR_CACHE), so nothing a build is still writing has a shared name. Each run downloads,
# compiles and assembles in folders of its own made by mktemp inside the cache, removed when it
# exits. A finished build is published under one name, tmux-$stamp, a symbolic link to the folder
# holding the binary and its notices: the folder is complete before the link exists, and creating a
# link is atomic and fails if the name is taken, so a reader sees either no build or a whole one.
# Two cold builds that race both compile; the first to link wins and the other drops its copy, so
# no lock is needed. A checked download is renamed into place the same way.
#
# Usage: scripts/build-tmux.sh <output-file>
set -eu
cd "$(dirname "$0")/.."
out="${1:?usage: scripts/build-tmux.sh <output-file>}"
cache="${LISTO_VENDOR_CACHE:-$PWD/.build/vendor}"
min=13.0
jobs="$(sysctl -n hw.ncpu)"

# name|version|url|sha256
tmux_src="tmux|3.6a|https://github.com/tmux/tmux/releases/download/3.6a/tmux-3.6a.tar.gz|b6d8d9c76585db8ef5fa00d4931902fa4b8cbe8166f528f44fc403961a3f3759"
libevent_src="libevent|2.1.13-stable|https://github.com/libevent/libevent/releases/download/release-2.1.13-stable/libevent-2.1.13-stable.tar.gz|f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c"
utf8proc_src="utf8proc|2.12.0|https://github.com/JuliaStrings/utf8proc/archive/refs/tags/v2.12.0.tar.gz|f564011d38b2888d583d510b08e69ffa15aa117155db1b9b49ef1dfe1fa25111"

stamp="$(printf '%s\n' "$tmux_src" "$libevent_src" "$utf8proc_src" "min=$min" | shasum -a 256 | cut -c1-16)"
built="$cache/tmux-$stamp"
if [ ! -x "$built/tmux" ] || [ ! -s "$built/LICENSE-tmux.txt" ]; then
    mkdir -p "$cache"
    run="$(mktemp -d "$cache/run.XXXXXX")"
    result="$(mktemp -d "$cache/tmux-$stamp.XXXXXX")"
    published=""
    cleanup() {
        rm -rf "$run"
        [ -n "$published" ] || rm -rf "$result"
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    fetch() {
        name="${1%%|*}" rest="${1#*|}"
        version="${rest%%|*}" rest="${rest#*|}"
        url="${rest%%|*}" sum="${rest#*|}"
        archive="$cache/$name-$version.tar.gz"
        if [ ! -f "$archive" ]; then
            curl -fsSL --retry 3 -o "$run/$name-$version.tar.gz" "$url"
            archive="$run/$name-$version.tar.gz"
        fi
        actual="$(shasum -a 256 "$archive" | cut -d' ' -f1)"
        if [ "$actual" != "$sum" ]; then
            echo "build-tmux: $archive has checksum $actual, expected $sum" >&2
            exit 1
        fi
        mkdir -p "$2"
        tar -xzf "$archive" -C "$2" --strip-components 1
        # Only a checked download is cached. Another run may rename the same bytes in first; either way
        # the name only ever holds a whole file.
        [ "$archive" = "$cache/$name-$version.tar.gz" ] || mv -f "$archive" "$cache/$name-$version.tar.gz"
    }
    for arch in arm64 x86_64; do
        work="$run/work-$arch"
        prefix="$work/prefix"
        flags="-arch $arch -mmacosx-version-min=$min -Os"
        host="$([ "$arch" = arm64 ] && echo aarch64 || echo x86_64)-apple-darwin"

        fetch "$utf8proc_src" "$work/utf8proc"
        make -s -C "$work/utf8proc" -j"$jobs" libutf8proc.a CC=cc CFLAGS="$flags -std=c99 -DUTF8PROC_STATIC -MMD"
        mkdir -p "$prefix/lib" "$prefix/include"
        cp "$work/utf8proc/libutf8proc.a" "$prefix/lib/"
        cp "$work/utf8proc/utf8proc.h" "$prefix/include/"

        fetch "$libevent_src" "$work/libevent"
        (cd "$work/libevent" && ./configure -q --host="$host" --prefix="$prefix" --disable-shared --enable-static \
            --disable-openssl --disable-mbedtls --disable-samples --disable-libevent-regress --disable-debug-mode \
            CFLAGS="$flags" && make -s -j"$jobs" && make -s install) >"$work/libevent.log" 2>&1 \
            || { tail -30 "$work/libevent.log" >&2; exit 1; }

        fetch "$tmux_src" "$work/tmux"
        (cd "$work/tmux" && ./configure -q --host="$host" --enable-utf8proc --disable-sixel \
            CFLAGS="$flags -DUTF8PROC_STATIC -I$prefix/include" LDFLAGS="-arch $arch -mmacosx-version-min=$min" \
            LIBEVENT_CORE_CFLAGS="-I$prefix/include" LIBEVENT_CORE_LIBS="$prefix/lib/libevent_core.a" \
            LIBEVENT_CFLAGS="-I$prefix/include" LIBEVENT_LIBS="$prefix/lib/libevent_core.a" \
            LIBUTF8PROC_CFLAGS="-I$prefix/include" LIBUTF8PROC_LIBS="$prefix/lib/libutf8proc.a" \
            LIBNCURSES_CFLAGS=" " LIBNCURSES_LIBS="-lncurses" \
            && make -s -j"$jobs") >"$work/tmux.log" 2>&1 \
            || { tail -30 "$work/tmux.log" >&2; exit 1; }
        strip -x "$work/tmux/tmux"
    done
    lipo -create -output "$result/tmux" "$run/work-arm64/tmux/tmux" "$run/work-x86_64/tmux/tmux"
    # Only libraries that are part of macOS may remain.
    if otool -L "$result/tmux" | grep -v ':$' | grep -qv '^[[:space:]]*/usr/lib/'; then
        echo "build-tmux: the binary links outside /usr/lib:" >&2
        otool -L "$result/tmux" >&2
        exit 1
    fi
    # The notices travel with the binary. Each arch compiles the same files, but both are read.
    notice() {
        /usr/bin/python3 -B -I scripts/license-notices.py "$@" || { echo "build-tmux: the notices of $name are incomplete" >&2; exit 1; }
    }
    name=tmux
    set --
    for arch in arm64 x86_64; do
        root="$run/work-$arch/tmux"
        set -- "$@" --root "$root" $(cd "$root" && find . -name '*.o' | sed 's|^\./||')
    done
    notice --skip config.h --head "$run/work-arm64/tmux/COPYING" --out "$result/LICENSE-tmux.txt" "$@"
    # libevent_core.a is all of libevent that tmux links, and its license file lists the sub-licensed files.
    name=libevent
    set --
    for arch in arm64 x86_64; do
        root="$run/work-$arch/libevent"
        set -- "$@" --root "$root" $(ar t "$run/work-$arch/prefix/lib/libevent_core.a" | grep '\.o$')
    done
    notice --skip config.h --skip evconfig-private.h --skip include/event2/event-config.h \
        --check "$run/work-arm64/libevent/LICENSE" "$@"
    cp "$run/work-arm64/libevent/LICENSE" "$result/LICENSE-libevent.txt"
    name=utf8proc
    notice --check "$run/work-arm64/utf8proc/LICENSE.md" --root "$run/work-arm64/utf8proc" utf8proc.o
    cp "$run/work-arm64/utf8proc/LICENSE.md" "$result/LICENSE-utf8proc.txt"
    # Publish. ln -s without -f fails if tmux-$stamp exists, and -n keeps it from following an existing
    # link into its folder. A run that loses the race keeps nothing: the winner's copy is the same build.
    chmod 755 "$result"
    if ln -sn "$(basename "$result")" "$built" 2>/dev/null; then
        published=1
    elif [ ! -x "$built/tmux" ] || [ ! -s "$built/LICENSE-tmux.txt" ]; then
        echo "build-tmux: $built exists but holds no complete build; remove it and build again" >&2
        exit 1
    fi
fi
mkdir -p "$(dirname "$out")"
cp "$built/tmux" "$out"
for name in tmux libevent utf8proc; do
    cp "$built/LICENSE-$name.txt" "$(dirname "$out")/"
done
