# webkit_playground

Supporting repo for the blog series *WebKit, Inside Out*: the tools,
scripts and how-tos the posts use, so that their commands and results can
be reproduced.

The posts:
- https://b00rito.github.io/posts/f1_inside_webkit_the_map/
- https://b00rito.github.io/posts/f2_rce_and_sbx/

The tools work on a WebKit checkout (https://github.com/WebKit/WebKit).
The IPC tools read it with git only, so its working tree is never changed.
The build script is the exception, because it can check out a ref and patch
files. It says so when it does.

For the time being, unless noted otherwise, everything is tested on macOS
against the Safari 18.5 tag, `WebKit-7621.2.5.11.8`.

## Contents

- [`ipc_tools/`](ipc_tools/README.md): generate, find and map WebKit's IPC
  messages
- [`jsc_examples/`](jsc_examples/README.md): small tests that make the
  `jsc` shell show JavaScriptCore's tiers and Structures
- [`build_tools/`](build_tools/README.md): check the setup and build
  JavaScriptCore or WebKit on macOS, also on a Mac older than the SDK

EOF
