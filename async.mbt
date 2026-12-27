///|
/// The result a host asynchronous function returns to the evaluator.
pub(all) enum AsyncResult {
  /// The operation succeeded with this Frost value.
  AsyncOk(Value)
  /// The operation failed with this reason; the call evaluates to `nil` and
  /// the reason is recorded in the interpreter's error slot.
  AsyncFailed(String)
}

///|
/// A MoonBit async function exposed to Frost as a direct-style builtin. It
/// receives the ordinary Frost arguments and answers an `AsyncResult`. Calling
/// it from Frost suspends the current Frost coroutine until the result is
/// available; no continuation parameter is passed.
pub type AsyncHostFn = async (Array[Value]) -> AsyncResult

///|
/// A private box around a spawned task, breaking the recursive value cycle.
#unsafe_cycle_free
priv enum TaskHandleValue {
  TaskHandleValue(FrostTask)
}

///|
/// One spawned Frost task. The MoonBit task stores its result; `error` keeps a
/// recoverable failure reason recorded in the task's own interpreter slot.
#unsafe_cycle_free
priv struct FrostTask {
  mut task : @async.Task[Value]?
  mut error : String?
}

///|
/// State shared by an interpreter and its spawned task interpreters during one
/// async evaluation: the structured-concurrency group and the fixed-size
/// coroutine concurrency pool.
priv struct AsyncRuntime {
  mut group : @async.TaskGroup?
  mut semaphore : @semaphore.Semaphore?
  mut pool_size : Int32
}

///|
fn AsyncRuntime::new() -> AsyncRuntime {
  { group: None, semaphore: None, pool_size: 8, }
}

///|
/// Set the fixed number of host asynchronous calls that may be in flight at
/// once during `eval_async`. Values below one are ignored. The setting takes
/// effect at the next `eval_async` call.
pub fn Interpreter::set_async_pool_size(
  self : Interpreter,
  size : Int32,
) -> Unit {
  if size > 0 {
    self.runtime.pool_size = size
  }
}

///|
fn async_builtin_value(
  display_name : String,
  mode : AsyncHostMode,
  f : AsyncHostFn,
) -> Value {
  Value::function(AsyncHost(display_name, mode, f))
}

///|
/// Register a MoonBit async function as the Frost builtin `name`. Frost calls
/// it as an ordinary direct-style function, for example `$body = host_fetch($url)`.
/// The call suspends the current Frost coroutine while the MoonBit function
/// runs; `eval_async` drives the coroutine to completion. `AsyncOk(value)`
/// answers `value`, while `AsyncFailed(reason)` records `reason` in the
/// interpreter's error slot and answers `nil`.
pub fn Interpreter::register_async_fn(
  self : Interpreter,
  name : String,
  f : AsyncHostFn,
) -> Unit {
  let display_name = if name.has_prefix("&") {
    name[1:].to_owned()
  } else {
    name
  }
  let key = if name.has_prefix("&") { name } else { "&\{name}" }
  let value = async_builtin_value(display_name, Pooled, f)
  self.host_builtins = self.host_builtins.insert(key, value)
}

///|
/// The real-time `sleep($ms)` builtin: waits for non-negative integer
/// milliseconds on MoonBit's async runtime.
async fn builtin_async_sleep(args : Array[Value]) -> AsyncResult {
  if args.length() != 1 {
    return AsyncFailed("`sleep` expects 1 argument, got \{args.length()}")
  }
  guard args[0].as_number() is Some(ms) else {
    return AsyncFailed(
      "`sleep` expects a non-negative integer number of milliseconds",
    )
  }
  if ms.is_nan() ||
    ms.is_inf() ||
    ms < 0.0 ||
    ms != ms.floor() ||
    ms > 2147483647.0 {
    return AsyncFailed(
      "`sleep` expects a non-negative integer number of milliseconds",
    )
  }
  @async.sleep(ms.to_int())
  AsyncOk(Value::nil())
}

///|
/// The `pause` builtin: yields once to MoonBit's async runtime.
async fn builtin_async_pause(args : Array[Value]) -> AsyncResult {
  if !args.is_empty() {
    return AsyncFailed("`pause` takes no arguments")
  }
  @async.pause()
  AsyncOk(Value::nil())
}

///|
/// `wait($task)` waits for a spawned Frost task and answers its result. A
/// failed task transfers its failure reason to the waiting task.
async fn builtin_async_wait(args : Array[Value]) -> AsyncResult {
  if args.length() != 1 {
    return AsyncFailed("`wait` expects 1 argument, got \{args.length()}")
  }
  guard args[0].payload is PTask(TaskHandleValue(task)) else {
    return AsyncFailed("`wait` expects a task")
  }
  guard task.task is Some(mbtask) else {
    return AsyncFailed("`wait` expects a task")
  }
  let value = mbtask.wait() catch {
    Failure(message) => return AsyncFailed(message)
    error => return AsyncFailed(error.to_string())
  }
  if value.is_nil() && task.error is Some(reason) {
    AsyncFailed(reason)
  } else {
    AsyncOk(value)
  }
}

///|
/// The `spawn($body)` builtin: starts a new Frost task in the current async
/// evaluation's structured-concurrency group and answers its opaque handle.
/// `$body` is called with no arguments in the caller's frame; its result is the
/// task result returned by `wait`.
fn builtin_spawn(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "spawn", 1)
  let body = arguments[0]
  expect_function(body, "spawn", pos)
  guard interp.runtime.group is Some(group) else {
    raise eval_error(pos, "`spawn` requires Interpreter::eval_async")
  }
  let task_state : FrostTask = { task: None, error: None, }
  let task_interp = interp.clone_for_task()
  let task = group.spawn(async fn() {
    let value = machine_run_task(task_interp, caller, body, pos) catch {
      error => {
        task_state.error = Some(error.message())
        Value::nil()
      }
    }
    if value.is_nil() && task_interp.last_error is Some(reason) {
      task_state.error = Some(reason)
    }
    value
  })
  task_state.task = Some(task)
  { payload: PTask(TaskHandleValue(task_state)), scope: None, }
}

///|
/// The builtin async functions available on every supported target.
fn builtin_async_entries() -> Array[(String, AsyncHostMode, AsyncHostFn)] {
  let entries : Array[(String, AsyncHostMode, AsyncHostFn)] = [
    ("sleep", Pooled, builtin_async_sleep),
    ("pause", Pooled, builtin_async_pause),
    ("wait", Unpooled, builtin_async_wait),
  ]
  for entry in platform_async_builtins() {
    entries.push(entry)
  }
  entries
}

///|
fn build_async_builtin_table() -> EnvTable {
  let pairs : ValueEntries = []
  for (name, mode, f) in builtin_async_entries() {
    pairs.push(("&\{name}", async_builtin_value(name, mode, f)))
  }
  @sorted_map.SortedMap(pairs)
}

///|
/// The built-in host async table every interpreter starts with. It is shared
/// like the synchronous builtin table because every entry is immutable.
let default_async_builtins : EnvTable = build_async_builtin_table()
