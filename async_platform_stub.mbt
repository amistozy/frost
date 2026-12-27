///|
/// No platform file builtins on targets without `moonbitlang/core/async/fs`.
fn platform_async_builtins() -> Array[(String, AsyncHostFn)] {
  []
}
