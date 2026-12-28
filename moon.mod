// Learn more about moon.mod configuration:
// https://docs.moonbitlang.com/en/latest/toolchain/moon/module.html
//
// To add a dependency, run this command in your terminal:
//   moon add moonbitlang/x
//
// Or manually declare it in `import`, for example:
// import {
//   "moonbitlang/x@0.4.6",
// }

name = "amistozy/frost"

version = "0.1.0"

readme = "README.mbt.md"

repository = "https://github.com/amistozy/frost"

license = "Apache-2.0"

keywords = [ "interpreter", "language", "dynamic-scoping", "immutable" ]

preferred_target = "wasm"

supported_targets = "+native+wasm"

description = "Frost is a small dynamically typed language with first-class environments, immutable persistent data, UCS-style pattern conditionals and host async bindings"

import {
  "moonbitlang/x@0.5.10",
}
