///|
/// The result a host asynchronous function returns to the evaluator.
pub(all) enum AsyncResult {
  /// The operation succeeded with this Frost value.
  AsyncOk(Value)
  /// The operation failed with this reason; the continuation receives `nil`
  /// and the reason is recorded in the current task's error slot.
  AsyncFailed(String)
}

///|
/// A MoonBit async function exposed to Frost through an explicit continuation.
/// It receives the ordinary operation arguments (without the continuation) and
/// answers an `AsyncResult`.
pub type AsyncHostFn = async (Array[Value]) -> AsyncResult

///|
/// A private box around a task, breaking the recursive value cycle.
#unsafe_cycle_free
priv enum TaskHandleValue {
  TaskHandleValue(FrostTask)
}

///|
/// One pending wait continuation on a spawned task.
#unsafe_cycle_free
priv struct TaskWaiter {
  mut active : Bool
  function : Value
  env : Env
  task : FrostTask?
  pos : Position
}

///|
/// One spawned Frost task. The task is completed explicitly by its `done`
/// callback; its error field belongs to the task itself and is transferred to
/// waiting tasks when `done(nil)` finishes after a failure.
#unsafe_cycle_free
priv struct FrostTask {
  id : Int32
  mut completed : Bool
  mut failed : Bool
  mut result : Value
  mut error : String?
  waiters : Array[TaskWaiter]
}

///|
/// State shared by an interpreter during one async evaluation: the structured
/// concurrency group, the fixed-size host-operation pool, the current task's
/// error slot, and the root task whose continuation value `eval_async` returns.
#unsafe_cycle_free
priv struct AsyncRuntime {
  mut group : @async.TaskGroup?
  mut semaphore : @semaphore.Semaphore?
  mut pool_size : Int32
  mut current_task : FrostTask?
  mut root_value : Value
  mut failure : FrostError?
  mut next_task_id : Int32
}

///|
fn AsyncRuntime::new() -> AsyncRuntime {
  {
    group: None,
    semaphore: None,
    pool_size: 8,
    current_task: None,
    root_value: Value::nil(),
    failure: None,
    next_task_id: 1,
  }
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
/// Record a recoverable failure reason in the current task's slot, or in the
/// interpreter's root error slot when running in the root context.
fn Interpreter::record_failure(self : Interpreter, reason : String) -> Unit {
  if self.runtime.current_task is Some(task) && task.id != 0 {
    task.error = Some(reason)
  } else {
    self.last_error = Some(reason)
  }
}

///|
/// The reason `why` reads from the current task, or from the root slot.
fn Interpreter::failure_reason(self : Interpreter) -> String? {
  if self.runtime.current_task is Some(task) && task.id != 0 {
    task.error
  } else {
    self.last_error
  }
}

///|
fn Interpreter::next_task_id(self : Interpreter) -> Int32 {
  let id = self.runtime.next_task_id
  self.runtime.next_task_id += 1
  id
}

///|
fn Interpreter::new_task(self : Interpreter) -> FrostTask {
  {
    id: self.next_task_id(),
    completed: false,
    failed: false,
    result: Value::nil(),
    error: None,
    waiters: [],
  }
}

///|
/// Resume one continuation in the task context it belongs to. A failure reason
/// is recorded in that context just before the continuation runs, and a
/// continuation running in the root task updates the value `eval_async` returns.
fn Interpreter::resume_continuation(
  self : Interpreter,
  function : Value,
  env : Env,
  task : FrostTask?,
  argument : Value,
  failure : String?,
  pos : Position,
) -> Unit {
  let previous = self.runtime.current_task
  self.runtime.current_task = task
  if failure is Some(reason) {
    self.record_failure(reason)
  }
  let value = call_function(self, env, function, [argument], pos) catch {
    error => {
      match task {
        Some(current) if current.id != 0 =>
          if !current.completed {
            current.error = Some(error.message())
            self.complete_task(current, Value::nil())
          }
        _ =>
          if self.runtime.failure is None {
            self.runtime.failure = Some(error)
          }
      }
      Value::nil()
    }
  }
  match task {
    Some(current) if current.id == 0 => self.runtime.root_value = value
    _ => ()
  }
  self.runtime.current_task = previous
}

///|
/// Wake every active waiter of a completed task. A failed task passes `nil` and
/// its failure text to each waiter.
fn Interpreter::complete_task(
  self : Interpreter,
  task : FrostTask,
  value : Value,
) -> Unit {
  if task.completed {
    return
  }
  task.completed = true
  task.result = value
  task.failed = value.is_nil() && task.error is Some(_)
  let waiters : Array[TaskWaiter] = []
  for waiter in task.waiters {
    waiters.push(waiter)
  }
  task.waiters.truncate(0)
  for waiter in waiters {
    if waiter.active {
      waiter.active = false
      let failure = if task.failed {
        Some(task.error.unwrap_or("task failed"))
      } else {
        None
      }
      let argument = if task.failed { Value::nil() } else { task.result }
      self.resume_continuation(
        waiter.function,
        waiter.env,
        waiter.task,
        argument,
        failure,
        waiter.pos,
      )
    }
  }
}

///|
/// Run one MoonBit async host operation inside the configured coroutine pool.
async fn run_async_host(
  interp : Interpreter,
  f : AsyncHostFn,
  arguments : Array[Value],
) -> AsyncResult noraise {
  if interp.runtime.semaphore is Some(semaphore) {
    semaphore.acquire()
    defer semaphore.release()
    f(arguments) catch {
      Failure(message) => AsyncFailed(message)
      error => AsyncFailed(error.to_string())
    }
  } else {
    f(arguments) catch {
      Failure(message) => AsyncFailed(message)
      error => AsyncFailed(error.to_string())
    }
  }
}

///|
/// Wrap a MoonBit async host function as a callback-style Frost builtin. The
/// last Frost argument is the continuation; the preceding arguments are passed
/// to the MoonBit function. The continuation always runs with the task context
/// that called the operation.
fn async_builtin_value(display_name : String, f : AsyncHostFn) -> Value {
  let builtin : BuiltinFn = call => {
    let { interp, caller, pos, .. } = call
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
    guard interp.runtime.group is Some(group) else {
      raise eval_error(
        pos,
        "`\{display_name}` is an async operation; use `<-` under Interpreter::eval_async",
      )
    }
    let task = interp.runtime.current_task
    ignore(
      group.spawn(async fn() {
        let result = run_async_host(interp, f, op_arguments)
        match result {
          AsyncOk(value) =>
            interp.resume_continuation(
              continuation,
              caller,
              task,
              value,
              None,
              pos,
            )
          AsyncFailed(reason) =>
            interp.resume_continuation(
              continuation,
              caller,
              task,
              Value::nil(),
              Some(reason),
              pos,
            )
        }
      }),
    )
    Value::nil()
  }
  Value::function(Builtin(display_name, Callback, builtin))
}

///|
/// Register a MoonBit async function as the callback-style Frost builtin
/// `name`. Call it through `<-`, for example:
///
/// ```frost
/// $body <- host_fetch($url);
/// ```
///
/// The final Frost argument is the continuation and the earlier arguments are
/// passed to `f`. `AsyncOk(value)` resumes the continuation with `value`;
/// `AsyncFailed(reason)` records `reason` in the caller's error slot and
/// resumes it with `nil`.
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
/// The real-time `sleep($ms, &k)` operation: waits for non-negative integer
/// milliseconds on MoonBit's async runtime before resuming its continuation.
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
/// The `pause(&k)` operation: yields once to MoonBit's async runtime.
async fn builtin_async_pause(args : Array[Value]) -> AsyncResult {
  if !args.is_empty() {
    return AsyncFailed("`pause` takes no arguments")
  }
  @async.pause()
  AsyncOk(Value::nil())
}

///|
/// The callable `done` value passed to a `spawn` body. Calling it completes
/// the task; `done()` and `done(x)` send `nil` and `x` respectively.
fn builtin_task_done(call : BuiltinCall) -> Value raise FrostError {
  let { interp, pos, .. } = call
  let receiver = receiver_of(call)
  guard receiver.payload is PTask(TaskHandleValue(task)) else {
    raise eval_error(pos, "`done` must be called through its task callback")
  }
  let count = call.arguments.length()
  let value = if count == 0 {
    Value::nil()
  } else if count == 1 {
    call.arguments[0]
  } else {
    raise eval_error(pos, "`done` expects 0 or 1 argument(s), got \{count}")
  }
  interp.complete_task(task, value)
  Value::nil()
}

///|
fn Value::task(task : FrostTask) -> Value {
  { payload: PTask(TaskHandleValue(task)), scope: None, }
}

///|
fn Value::task_done(task : FrostTask) -> Value {
  let table : EnvTable = @sorted_map.SortedMap([
    ("&call", Value::function(Builtin("done", Callback, builtin_task_done))),
  ])
  { payload: PTask(TaskHandleValue(task)), scope: Some(table), }
}

///|
fn expect_task(
  value : Value,
  name : StringView,
  pos : Position,
) -> FrostTask raise FrostError {
  guard value.payload is PTask(TaskHandleValue(task)) else {
    raise type_error(name, "a task", value, pos)
  }
  task
}

///|
/// `spawn($body)` starts a structured-concurrency Frost task and answers an
/// opaque task handle. The body receives a `done` callback as its parameter;
/// it completes the task by calling `done(value)`. The body runs in its own
/// task context, so `fail` inside it is isolated until a waiter receives it.
fn builtin_spawn(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "spawn", 1)
  let body = arguments[0]
  expect_function(body, "spawn", pos)
  guard interp.runtime.group is Some(group) else {
    raise eval_error(pos, "`spawn` requires Interpreter::eval_async")
  }
  let task = interp.new_task()
  let done = Value::task_done(task)
  ignore(
    group.spawn(fn() {
      let previous = interp.runtime.current_task
      interp.runtime.current_task = Some(task)
      ignore(call_function(interp, caller, body, [done], pos)) catch {
        error =>
          if !task.completed {
            task.error = Some(error.message())
            interp.complete_task(task, Value::nil())
          }
      }
      interp.runtime.current_task = previous
    }),
  )
  Value::task(task)
}

///|
/// `wait($task, &k)` registers a continuation to run when the task completes.
/// A failed task passes `nil` and transfers its reason to the waiting task's
/// error slot.
fn builtin_wait(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "wait", 2)
  let task = expect_task(arguments[0], "wait", pos)
  let continuation = arguments[1]
  expect_function(continuation, "wait", pos)
  let waiter : TaskWaiter = {
    active: true,
    function: continuation,
    env: caller,
    task: interp.runtime.current_task,
    pos,
  }
  if task.completed {
    waiter.active = false
    let failure = if task.failed {
      Some(task.error.unwrap_or("task failed"))
    } else {
      None
    }
    let argument = if task.failed { Value::nil() } else { task.result }
    interp.resume_continuation(
      continuation,
      caller,
      waiter.task,
      argument,
      failure,
      pos,
    )
  } else {
    task.waiters.push(waiter)
  }
  Value::nil()
}

///|
/// The builtin async operations available on every supported target. `wait` is
/// a callback builtin of its own rather than a pooled host operation.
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
  pairs.push(
    ("&wait", Value::function(Builtin("wait", Callback, builtin_wait))),
  )
  @sorted_map.SortedMap(pairs)
}

///|
/// The built-in host async table every interpreter starts with. It is shared
/// like the synchronous builtin table because every entry is immutable.
let default_async_builtins : EnvTable = build_async_builtin_table()

///|
/// Evaluate a program with callback-driven host async operations. The Frost
/// evaluator stays synchronous; host operations spawn MoonBit tasks and resume
/// their continuations later. The returned value is the root task's final
/// continuation value (or the initial program value when nothing suspended).
pub async fn Interpreter::eval_async(
  self : Interpreter,
  source : String,
) -> Value raise FrostError {
  self.captured_env = None
  defer {
    self.captured_env = None
  }
  let program = lower_program(parse_program(source))
  let failure : Array[FrostError?] = [None]
  @async.with_task_group(fn(group) {
    let root : FrostTask = {
      id: 0,
      completed: false,
      failed: false,
      result: Value::nil(),
      error: None,
      waiters: [],
    }
    self.runtime.group = Some(group)
    self.runtime.semaphore = Some(@semaphore.Semaphore(self.runtime.pool_size))
    self.runtime.current_task = None
    self.runtime.root_value = Value::nil()
    self.runtime.failure = None
    self.runtime.next_task_id = 1
    group.add_defer(fn() nocancel {
      self.runtime.group = None
      self.runtime.semaphore = None
      self.runtime.current_task = None
    })
    self.runtime.current_task = Some(root)
    let _initial = eval_core(self, self.global, program) catch {
      error => {
        failure[0] = Some(
          match error {
            SyntaxError(position, message) => SyntaxError(position, message)
            RuntimeError(position, message) => RuntimeError(position, message)
            IncompleteInput(message) => IncompleteInput(message)
          },
        )
        Value::nil()
      }
    }
    self.runtime.current_task = None
    if failure[0] is None {
      guard self.captured_env is Some(captured) else {
        abort("a program did not record its final frame")
      }
      guard captured.prepare.length() == 1 else {
        abort("a program did not record its answer")
      }
      let value = captured.prepare[0]
      self.global = captured.with_prepare([])
      self.runtime.root_value = value
    }
  }) catch {
    Failure(message) =>
      failure[0] = Some(RuntimeError(Position::new(1, 1), message))
    error =>
      failure[0] = Some(RuntimeError(Position::new(1, 1), error.to_string()))
  }
  guard failure[0] is Some(error) else {
    guard self.runtime.failure is Some(error) else {
      return self.runtime.root_value
    }
    raise error
  }
  raise error
}
