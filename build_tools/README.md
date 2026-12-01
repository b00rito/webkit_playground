# build_tools

Build WebKit or only JavaScriptCore on macOS, also on a Mac older than the
SDK and for release tags that the public SDK can't build as-is.

| File | What it is |
|---|---|
| `webkit_setup_build.sh` | Checks the setup, then builds JSC or WebKit |
| `compat_patches/WebKit-7621.2.5.11.8/` | Patches to build the Safari 18.5 tag with the public SDK |

The script:

- checks the setup for Apple silicon, Xcode, SDK, Metal toolchain, disk and
  checkout;
- retargets the build to the running macOS when it is older than the SDK;
- applies the libpas build fix and, if asked, the compatibility patches;
- runs `build-jsc` or `build-webkit`.

The compatibility patches are guarded, so builds with Apple's internal
SDK are unchanged.

Run it from the top of a WebKit checkout. Start with a dry run, which runs
every check and prints the build command, but builds and changes nothing:

```sh
$ cd ~/WebKit/
$ ~/webkit_playground/build_tools/webkit_setup_build.sh jsc  --dry-run      # checks only
$ ~/webkit_playground/build_tools/webkit_setup_build.sh jsc  --run          # Debug JavaScriptCore + smoke test
$ ~/webkit_playground/build_tools/webkit_setup_build.sh full --run          # Debug WebKit, then MiniBrowser
$ ~/webkit_playground/build_tools/webkit_setup_build.sh full --jobs 6 --compat-patches ~/webkit_playground/build_tools/compat_patches/WebKit-7621.2.5.11.8
```

`--help` lists every option:
`--release`, `--ref`, `--arch arm64e`, `--asan`, `--deployment-target`,
`--jobs N`, `--compat-patches`, `--run`, `--dry-run`, `--force` and
`--no-availability-downgrade`.

The terminal shows only errors and the end of the build. The full output
goes to `WebKitBuild/setup-build-<target>-<config>-<arch>.log`.

Note: the libpas fix and the compatibility patches change files in the
WebKit checkout. `--ref` needs a clean tree, so revert them with `git
checkout -- .` before switching to another ref.

EOF
