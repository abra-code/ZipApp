#!/bin/bash
# build.sh - build the archive helper, on macOS or Linux.
#
#   ./build.sh            same as 'release'
#   ./build.sh release    macOS: universal (arm64 + x86_64); Linux: this machine's
#                         architecture. -Os, local symbols stripped
#   ./build.sh debug      native arch only, -O0 -g (macOS: with a .dSYM)
#   ./build.sh sanitize   native arch only, with the address and undefined
#                         behavior sanitizers, for the tests
#
# Output:
#   build/<configuration>/archive
#
# This builds the tool and nothing else. Embedding it into an applet is
# ../update_zip.sh's job; nothing here knows that an app bundle exists.
#
# archive links the system libarchive. Neither the macOS SDK nor a Linux system
# without the development package has its headers, so libarchive's own are
# vendored next to the source; they carry extern "C" guards, so C++ includes them
# unchanged. On Linux the library is linked by its file name for the same reason:
# the libarchive.so name that -larchive looks for is in the development package.

config="${1:-release}"
case "$config" in
    release|debug|sanitize)
        ;;
    -h|--help)
        echo "Usage: $0 [release|debug|sanitize]"
        echo
        echo "  release   -Os, stripped; universal on macOS (default)"
        echo "  debug     native arch only, -O0 -g, unstripped"
        echo "  sanitize  native arch only, address and undefined behavior sanitizers"
        exit 0 ;;
    *)
        echo "Unknown argument: $config (expected 'release', 'debug' or 'sanitize')" >&2
        exit 1 ;;
esac

fail() {
    echo "build.sh: $*" >&2
    exit 1
}

here="$(CDPATH= cd -P -- "$(/usr/bin/dirname "$0")" && pwd)"
[ -n "$here" ] || fail "cannot find the source folder"
sources=("$here/archive.cpp" "$here/zip_container.cpp")
out_dir="$here/build/$config"
out="$out_dir/archive"
system="$(/usr/bin/uname -s)"

/bin/mkdir -p "$out_dir" || fail "cannot create $out_dir"
/bin/rm -f "${out:?}" || fail "cannot remove the previous $out"

flags=(-std=c++17 -Wall -Wextra "-I$here")
case "$config" in
    # -Os rather than -O2: everything expensive - deflate, AES, the zip reader -
    # happens inside the system libarchive, so this is argument handling and
    # copying.
    release) flags+=(-Os -DNDEBUG) ;;
    debug) flags+=(-O0 -g) ;;
    sanitize) flags+=(-O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined) ;;
esac

if [ "$system" = "Darwin" ]; then
    compiler=/usr/bin/clang++
    sdk="$(/usr/bin/xcrun --show-sdk-path)"
    [ -d "$sdk" ] || fail "no macOS SDK: install the Xcode command line tools"
    flags+=(-mmacosx-version-min=14.6 -isysroot "$sdk")
    archs=("$(/usr/bin/uname -m)")
    if [ "$config" = "release" ]; then
        archs=(arm64 x86_64)
    fi
    link=(-larchive)
    # Local symbols are stripped during the LINK: running strip(1) on a signed
    # binary would invalidate its signature.
    if [ "$config" = "release" ]; then
        link+=(-Wl,-x)
    fi
else
    compiler=/usr/bin/g++
    if [ ! -x "$compiler" ]; then
        compiler=/usr/bin/clang++
    fi
    [ -x "$compiler" ] || fail "no C++ compiler: install g++ (Debian, Ubuntu) or gcc-c++ (Fedora)"
    archs=("$(/usr/bin/uname -m)")
    link=(-l:libarchive.so.13)
    # The C++ runtime goes in, so that the helper needs only libarchive and the
    # C library of the system it runs on.
    if [ "$config" = "release" ]; then
        link+=(-s -static-libstdc++ -static-libgcc)
    fi
fi

echo "Compiling archive ($config, ${archs[*]})..."
if [ "$system" = "Darwin" ]; then
    for arch in "${archs[@]}"; do
        flags+=(-arch "$arch")
    done
fi
if [ "$config" = "release" ]; then
    "$compiler" "${flags[@]}" "${sources[@]}" "${link[@]}" -o "$out" || fail "the build failed"
else
    # Compile and link as two steps on purpose: a one-shot build deletes its
    # object files, which leaves the debug information pointing at nothing.
    objects=()
    for source in "${sources[@]}"; do
        object="$out_dir/$(/usr/bin/basename "$source" .cpp).o"
        "$compiler" "${flags[@]}" -c "$source" -o "$object" || fail "compiling $source failed"
        objects+=("$object")
    done
    "$compiler" "${flags[@]}" "${objects[@]}" "${link[@]}" -o "$out" || fail "linking failed"
fi

if [ "$system" = "Darwin" ]; then
    if [ "$config" != "release" ]; then
        /usr/bin/dsymutil "$out" || fail "dsymutil failed"
    fi
    echo "Codesigning (ad-hoc)..."
    /usr/bin/codesign --force --timestamp=none --sign - "$out" || fail "signing failed"
fi

echo "Built: $out"
