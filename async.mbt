///|
/// The result a host asynchronous function returns to its Frost continuation.
pub(all) enum AsyncResult {
  /// The operation succeeded with this Frost value.
  AsyncOk(Value)
  /// The operation failed with this reason; the continuation receives `nil`
  /// and the reason is recorded in the interpreter's error slot.
  AsyncFailed(String)
}

///|
/// A MoonBit async function exposed to Frost. It receives the arguments before
/// the trailing Frost continuation and answers an `AsyncResult`. Concurrency
/// and real asynchronous work use MoonBit's own async runtime inside this
/// function; Frost itself only speaks explicit continuations.
pub type AsyncHostFn = async (Array[Value]) -> AsyncResult

///|
/// One call to a registered host async function waiting to be awaited by
/// `eval_async`: the MoonBit function, its arguments and the Frost continuation
/// together with the frame that continuation runs in.
priv struct PendingAsyncCall {
  function : AsyncHostFn
  arguments : Array[Value]
  continuation : Value
  env : Env
  pos : Position
}

///|
/// Build the callable builtin value for one host async function. The wrapper
/// removes the trailing continuation argument, queues the call, and answers
/// `nil` immediately; `eval_async` later awaits the MoonBit function.
fn async_builtin_value(display_name : String, f : AsyncHostFn) -> Value {
  let builtin : BuiltinFn = call => {
    let { interp, caller, pos, .. } = call
    if !interp.async_mode {
      raise eval_error(
        pos,
        "`\{display_name}` is a host async function; call Interpreter::eval_async",
      )
    }
    let count = call.arguments.length()
    if count < 1 {
      raise eval_error(pos, "`\{display_name}` expects a continuation argument")
    }
    let op_arguments : Array[Value] = Array(capacity=count - 1)
    let mut index = 0
    while index < count - 1 {
      op_arguments.push(call.arguments[index])
      index += 1
    }
    let continuation = call.arguments[count - 1]
    expect_function(continuation, display_name, pos)
    interp.pending_async.push({
      function: f,
      arguments: op_arguments,
      continuation,
      env: caller,
      pos,
    })
    Value::nil()
  }
  Value::function(Builtin(display_name, Callback, builtin))
}

///|
/// Register a MoonBit async function as the Frost builtin `name`. Frost calls
/// it as a CPS function whose last argument is the continuation, usually via
/// `<-`:
///
/// ```frost
/// $body <- host_fetch($url); rest
/// ```
///
/// The wrapper removes that last continuation argument and queues the call.
/// `Interpreter::eval_async` awaits the MoonBit function, then invokes the
/// continuation with `AsyncOk`'s value, or records the failure reason and
/// invokes it with `nil`. Calling such a function under the synchronous
/// `Interpreter::eval` raises a runtime error telling the host to use
/// `eval_async`.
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
  let value = async_builtin_value(display_name, f)
  self.host_builtins = self.host_builtins.insert(key, value)
}

///|
/// The real-time `sleep($ms, &k)` builtin: waits for non-negative integer
/// milliseconds on MoonBit's async runtime, then resumes with `nil`.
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
/// The `pause(&k)` builtin: yields once to MoonBit's async runtime, then
/// resumes with `nil`.
async fn builtin_async_pause(args : Array[Value]) -> AsyncResult {
  if !args.is_empty() {
    return AsyncFailed("`pause` takes no arguments")
  }
  @async.pause()
  AsyncOk(Value::nil())
}

///|
/// The builtin async functions available on every target: real async `sleep`
/// and `pause`, plus the platform operations selected for this target.
fn builtin_async_entries() -> Array[(String, AsyncHostFn)] {
  let entries : Array[(String, AsyncHostFn)] = [
    ("sleep", builtin_async_sleep),
    ("pause", builtin_async_pause),
  ]
  for entry in platform_async_builtins() {
    entries.push(entry)
  }
  entries
}

///|
fn build_async_builtin_table() -> EnvTable {
  let pairs : ValueEntries = []
  for (name, f) in builtin_async_entries() {
    pairs.push(("&\{name}", async_builtin_value(name, f)))
  }
  @sorted_map.SortedMap(pairs)
}

///|
/// The built-in host async table every interpreter starts with. It is shared
/// like the synchronous builtin table because every entry is immutable.
let default_async_builtins : EnvTable = build_async_builtin_table()

///|
/// Parse and evaluate a program while awaiting the MoonBit async host
/// functions it calls. The root program runs synchronously first; calls to
/// registered host async functions queue their continuations. Each queued call
/// is then awaited in call order, and its continuation runs immediately when
/// the MoonBit function finishes (and may itself queue further host calls). The
/// answer is the root program's value, as with `eval`.
///
/// A failure result records its reason in the interpreter's error slot before
/// the continuation runs with `nil`, so `why` sees it. A MoonBit error raised
/// by the host function is converted to `AsyncFailed` with its rendered text.
pub async fn Interpreter::eval_async(
  self : Interpreter,
  source : String,
) -> Value raise FrostError {
  let previous_mode = self.async_mode
  self.async_mode = true
  self.pending_async.truncate(0)
  self.pending_async_head = 0
  defer {
    self.async_mode = previous_mode
    self.pending_async.truncate(0)
    self.pending_async_head = 0
  }
  let value = self.evaluate_program(source)
  while self.pending_async_head < self.pending_async.length() {
    let call = self.pending_async[self.pending_async_head]
    self.pending_async_head += 1
    let result = (call.function)(call.arguments) catch {
      Failure(message) => AsyncFailed(message)
      error => AsyncFailed(error.to_string())
    }
    match result {
      AsyncOk(answer) =>
        ignore(
          call_function(self, call.env, call.continuation, [answer], call.pos),
        )
      AsyncFailed(reason) => {
        self.last_error = Some(reason)
        ignore(
          call_function(
            self,
            call.env,
            call.continuation,
            [Value::nil()],
            call.pos,
          ),
        )
      }
    }
  }
  value
}
