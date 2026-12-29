# Blood on FreeBSD

`freebsd-x64` and `freebsd-arm64` are experimental targets for FreeBSD **14.5 or
later**. `x86_64-unknown-freebsd` and `aarch64-unknown-freebsd`, plus versioned
triples at or above the floor, normalize to 14.5. Don't pass the unversioned
triple directly to Clang: it can select much older FreeBSD header defaults. The
native linker uses the host CRT and compiler runtime; building on a newer host
does not make a 14.5 binary. Arm64 native execution still needs testing on arm64.

## Packages

Base Clang and lld suffice for native binaries. For WebAssembly, the LLVM judges,
compiler-rt and libLLVM, install the full versioned package:

```sh
pkg install llvm23
/usr/bin/clang --print-targets
/usr/local/llvm23/bin/clang --print-targets
```

The base Clang 19 build lacks the WebAssembly backends. Blood accepts Clang 16
or newer for native compilation, but CI and the IR judges use LLVM 23. `llvm` is
a moving default, and `llvm23-lite` lacks compiler-rt. The full package provides
`clang23`, `wasm-ld23` and `ld.lld23` in `/usr/local/bin` and unversioned tools
in `/usr/local/llvm23/bin`. Leave `BLOOD_CC` unset for automatic discovery.

### bterm and UI

For the shared Wayland/X11 backend, text, Vulkan, a basic font and the test probes:

```sh
pkg install wayland libxkbcommon libxcb fontconfig freetype2 harfbuzz vulkan-loader mesa-dri dejavu pkgconf
pkg install wgpu-native
```

Use a consistent **latest** package set with `wgpu-native` v29 (29.0.1.1).
If quarterly lacks it, build the matching `graphics/wgpu-native` port instead.
The port installs `include/wgpu-native/{webgpu,wgpu}.h` and `lib/libwgpu_native.so`
under `/usr/local`; no `webgpu` symlink or custom pkg-config file is needed.
`libxcb` includes RandR. `mesa-dri` supplies lavapipe for software Vulkan; a GPU
may need its vendor's ICD instead. Add fonts for scripts not covered by DejaVu.
`pkgconf` is for probes. Neither procfs nor a display server is needed for PNGs.
A window needs a running Wayland compositor or X server.

```sh
blood build --dev ui.smoke.main -o /tmp/ui-smoke
/tmp/ui-smoke --headless-render /tmp/ui.png --frames 10
blood build --dev bterm.main -o /tmp/bterm
/tmp/bterm --demo --screenshot /tmp/demo.png
/tmp/bterm --cmd 'uname -sr' --screenshot /tmp/pty.png
```

## Native self-host

Start with a compiler that understands the five-variant `std.os.Os`, `@target`
FreeBSD masks and `freebsd:` manifest entries. The Linux v0.0.25 seed cannot load
this tree directly. See the seed bridge below if no port-aware compiler is available.
Run from the checkout root. Set `BLOOD_CPU=generic` for a portable CPU baseline.

```sh
work=$(mktemp -d)
export BLOOD_STD_STORE=0 BLOOD_DB="$work/db"
blood load --stage-only .
blood build --dev blood.drive.main -o "$work/blood"
"$work/blood" --version
"$work/blood" build --dev bdev.main -o "$work/blood-dev"
"$work/blood" build --dev bgrep.main -o "$work/bgrep"
BLOOD_OBJ_CACHE=0 BLOOD_CPU=generic "$work/blood" build --std-store "$work/std-store"
```

## Bootstrap binaries and native packages

A bootstrap archive needs only the target compiler and license files. For
example, cross-build an arm64 seed with a FreeBSD 14.5 sysroot wrapper as
[described below](#checking-the-abi-floor):

```sh
BLOOD_CC=/path/to/cc145-arm64/clang BLOOD_DIRECT_LD=0 BLOOD_CPU=generic \
  "$work/blood" build blood.drive.main --target freebsd-arm64 -o "$work/blood-arm64"
```

Run the seed on the target machine with `BLOOD_STD_STORE=0` and build from
source as above. For a release package, omit `--dev` and strip the final compiler
before running it to seal `std-store`. The seal is bound to the compiler image,
so a store made by the cross-compiler cannot ship with the target compiler.
Install the store beside the compiler that sealed it. Unset `BLOOD_STD_STORE`
before testing the installed compiler outside the checkout.

## Linux seed bridge

Use a Linux amd64 build host with Clang and Linux development files, or a Linux
compatibility environment with a Linux-targeting Clang wrapper and matching
sysroot. The intermediate compilers run on Linux only. Make the following edits
**only in disposable copies**, not the checkout or a release compiler:

1. Extract the four-OS upstream revision `4aaeec5b29b5e0c8311b5a31bd2881c6c7b21461`
   into a scratch directory. In `compiler/check/sig/node/ty.blood` append `"FreeBsd"`
   to the `STD_OS_ORIGIN` variant list. In `compiler/prove/bir/op_types.blood`
   change the corresponding `e.variants.len() != 4` check to `!= 5`. This compiler
   still uses its four-OS stdlib but can check the next stage's intrinsic signature.
2. In another directory copy this checkout's `package.blood`, `std`, `compiler`,
   and `pkg/{binfmt,core,diff,verify}`. Write `workspace.blood` containing
   `Workspace { members: ["std", "compiler", "pkg/binfmt", "pkg/core", "pkg/diff", "pkg/verify"] }`.
   In `std` and `compiler` restrict only `@target` attributes to the seed vocabulary:
   remove `, os: "freebsd"` and `, os = "freebsd"`; for FreeBSD-only attributes
   substitute `macos` to keep those declarations outside Linux and within their
   enclosing service masks. Keep inline declarations and the compiler's target tables.
   Never use this scratch tree for a macOS build.
3. In each directory in turn run the following, first with the v0.0.25 seed as
   `CC_BLOOD`, then with the first output as `CC_BLOOD`. Use distinct absolute
   `OUT` paths and a fresh store per stage.

```sh
export BLOOD_STD_STORE=0 BLOOD_DB=$(mktemp -d)
"$CC_BLOOD" load --stage-only .
"$CC_BLOOD" build --dev blood.drive.main -o "$OUT"
```

Return to the **unmodified** checkout. Use the second output with a FreeBSD
cross-linker/sysroot to build `blood.drive.main --target freebsd-x64`, then run
the native self-host above on FreeBSD amd64 or arm64. Do not ship either intermediate compiler.

## Checking the ABI floor

Use a complete 14.5 base sysroot for the target CPU (headers, libraries, startup
objects and loader). Set `BLOOD_CC` to an executable named `clang` that runs Clang
with the matching `--target` (for example `x86_64-unknown-freebsd14.5` or
`aarch64-unknown-freebsd14.5`) and `--sysroot=/path/to/sysroot`, forwarding
`"$@"`. Set `BLOOD_DIRECT_LD=0` so links go through that driver. On FreeBSD
amd64 or arm64:

```sh
BLOOD_CPU=generic blood build --dev blood.drive.main --target freebsd-x64 -o /tmp/blood145
readelf -n /tmp/blood145
LD_LIBRARY_PATH="$root/lib:$root/usr/lib" "$root/libexec/ld-elf.so.1" /tmp/blood145 --version
```

Here `root` names the same sysroot. Expect ABI note `1405000`. Check imported
symbols against the actual 14.5 libraries: some have version `FBSD_1.8`.
The loader checks userland compatibility, not behavior on a booted 14.5 kernel.

## Platform limits

`renameat2` is resolved at runtime. FreeBSD 15.1 adds no-replace rename and
15.2 adds exchange. File and socket publication can fall back to hard links;
`std.os.exchange` never substitutes a non-atomic sequence. Filesystem support
varies even on the same kernel.

`pkg/watch` uses native inotify and poll. Range locks coordinate process-scoped
`fcntl` locks and park descriptors to preserve sibling locks. `sendfile` uses the
FreeBSD ABI. `posix_fallocate` can report unsupported on ZFS. Detached
`posix_spawn` returns `ENOTSUP`; a separate process group works. Hardware
performance counters are not implemented. For TLS, the default search includes
`/etc/ssl/certs` and `/usr/share/certs/trusted` when no bundle is installed.
