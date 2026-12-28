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

version = "0.2.0"

readme = "README.mbt.md"

repository = "https://github.com/amistozy/frost"

license = "Apache-2.0"

keywords = [
  "language",
  "interpreter",
  "dynamic-typing",
  "first-class-environments",
  "persistent-data",
  "pattern-matching",
  "async",
  "embedding",
]

preferred_target = "wasm"

supported_targets = "+native+wasm"

description = "Frost is a small dynamically typed language with first-class environments, persistent immutable data, UCS-style pattern conditionals, explicit-continuation async, and a MoonBit host embedding API"

import {
  "moonbitlang/x@0.5.10",
}
