///|
/// The result a MoonBit async operation returns to its callback wrapper.
priv enum AsyncResult {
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
type AsyncHostFn = async (Array[Value]) -> AsyncResult

///|
/// A private box around a task, breaking the recursive value cycle.
#unsafe_cycle_free
priv enum TaskHandleValue {
  TaskHandleValue(FrostTask)
}

///|
/// Shared activation state for one wait registration. All waiters registered by
/// a single `wait_any` share one token so only the first completion resumes.
#unsafe_cycle_free
priv struct WaitToken {
  mut active : Bool
}

///|
/// One pending wait continuation on a spawned task.
#unsafe_cycle_free
priv struct TaskWaiter {
  token : WaitToken
  function : Value
  env : Env
  task : FrostTask?
  pos : Position
  any : Bool
  mut timeout_task : @async.Task[Unit]?
}

///|
/// One spawned Frost task. The task is completed explicitly by its completion
/// callback; its error field belongs to the task itself and is transferred to
/// waiting tasks when the callback finishes with `nil` after a failure.
#unsafe_cycle_free
priv struct FrostTask {
  id : Int32
  mut completed : Bool
  mut failed : Bool
  mut cancelled : Bool
  mut result : Value
  mut error : String?
  waiters : Array[TaskWaiter]
  children : Array[FrostTask]
  mut pending_op : @async.Task[Unit]?
  mut pending_waiters : Array[TaskWaiter]
}

///|
/// State shared by an interpreter during one async evaluation: the structured
/// concurrency group, the current task's error slot, and the root task whose
/// continuation value `eval_async` returns.
#unsafe_cycle_free
priv struct AsyncRuntime {
  mut group : @async.TaskGroup?
  mut current_task : FrostTask?
  mut root_value : Value
  mut root_continued : Bool
  mut failure : FrostError?
  mut next_task_id : Int32
}

///|
fn AsyncRuntime::new() -> AsyncRuntime {
  {
    group: None,
    current_task: None,
    root_value: Value::nil(),
    root_continued: false,
    failure: None,
    next_task_id: 1,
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
    cancelled: false,
    result: Value::nil(),
    error: None,
    waiters: [],
    children: [],
    pending_op: None,
    pending_waiters: [],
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
) -> Value {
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
    Some(current) if current.id == 0 => {
      self.runtime.root_value = value
      self.runtime.root_continued = true
    }
    _ => ()
  }
  self.runtime.current_task = previous
  value
}

///|
fn Interpreter::current_task_finished(self : Interpreter) -> Bool {
  match self.runtime.current_task {
    Some(task) if task.id != 0 => task.completed || task.cancelled
    _ => false
  }
}

///|
/// Wake one waiter with a result or failure in the waiting task's context.
fn Interpreter::resume_waiter(
  self : Interpreter,
  waiter : TaskWaiter,
  argument : Value,
  failure : String?,
) -> Value {
  waiter.token.active = false
  if waiter.timeout_task is Some(timeout) {
    waiter.timeout_task = None
    timeout.cancel()
  }
  if waiter.task is Some(waiting) {
    waiting.pending_waiters = []
    if waiting.completed || waiting.cancelled {
      return Value::nil()
    }
  }
  self.resume_continuation(
    waiter.function,
    waiter.env,
    waiter.task,
    argument,
    failure,
    waiter.pos,
  )
}

///|
/// Deliver one completed task's result to a waiter.
fn Interpreter::deliver_completed_waiter(
  self : Interpreter,
  completed : FrostTask,
  waiter : TaskWaiter,
) -> Value {
  let failure = if completed.failed {
    Some(completed.error.unwrap_or("task failed"))
  } else {
    None
  }
  let argument = if completed.failed {
    Value::nil()
  } else if waiter.any {
    Value::env(
      @sorted_map.SortedMap([
        ("$task", Value::task(completed)),
        ("$value", completed.result),
      ]),
    )
  } else {
    completed.result
  }
  self.resume_waiter(waiter, argument, failure)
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
    if waiter.token.active {
      ignore(self.deliver_completed_waiter(task, waiter))
    }
  }
}

///|
/// Cancel one task: fail it, cancel any pending host operation and waiters, and
/// propagate cancellation to child tasks.
fn Interpreter::cancel_task(self : Interpreter, task : FrostTask) -> Unit {
  if task.completed {
    return
  }
  task.cancelled = true
  task.error = Some("task cancelled")
  if task.pending_op is Some(operation) {
    task.pending_op = None
    operation.cancel()
  }
  let pending : Array[TaskWaiter] = []
  for waiter in task.pending_waiters {
    pending.push(waiter)
  }
  task.pending_waiters.truncate(0)
  for waiter in pending {
    waiter.token.active = false
    if waiter.timeout_task is Some(timeout) {
      waiter.timeout_task = None
      timeout.cancel()
    }
  }
  let children : Array[FrostTask] = []
  for child in task.children {
    children.push(child)
  }
  for child in children {
    self.cancel_task(child)
  }
  self.complete_task(task, Value::nil())
}

///|
/// Run one MoonBit async host operation and convert any raised error into an
/// `AsyncFailed` result.
async fn run_async_host(
  f : AsyncHostFn,
  arguments : Array[Value],
) -> AsyncResult noraise {
  f(arguments) catch {
    Failure(message) => AsyncFailed(message)
    error => AsyncFailed(error.to_string())
  }
}

///|
/// Wrap a MoonBit async host function as a callback-style Frost builtin. The
/// last Frost argument is the continuation; the preceding arguments are passed
/// to the MoonBit function. The continuation always runs with the task context
/// that called the operation.
fn async_host_builtin_fn(display_name : String, f : AsyncHostFn) -> BuiltinFn {
  call => {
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
    let operation = group.spawn(async fn() {
      let result = run_async_host(f, op_arguments)
      let stopped = match task {
        Some(current) => {
          current.pending_op = None
          current.completed || current.cancelled
        }
        None => false
      }
      if !stopped {
        match result {
          AsyncOk(value) =>
            ignore(
              interp.resume_continuation(
                continuation,
                caller,
                task,
                value,
                None,
                pos,
              ),
            )
          AsyncFailed(reason) =>
            ignore(
              interp.resume_continuation(
                continuation,
                caller,
                task,
                Value::nil(),
                Some(reason),
                pos,
              ),
            )
        }
      }
    })
    if task is Some(current) {
      current.pending_op = Some(operation)
    }
    Value::nil()
  }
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
/// The `yield(&k)` operation: yields once to MoonBit's async runtime.
async fn builtin_async_yield(args : Array[Value]) -> AsyncResult {
  if !args.is_empty() {
    return AsyncFailed("`yield` takes no arguments")
  }
  @async.pause()
  AsyncOk(Value::nil())
}

///|
/// The callable completion callback passed to a `spawn` body. Calling it
/// completes the task; `k()` and `k(x)` send `nil` and `x` respectively.
fn builtin_task_done(call : BuiltinCall) -> Value raise FrostError {
  let { interp, pos, .. } = call
  let receiver = receiver_of(call)
  guard receiver.payload is PTask(TaskHandleValue(task)) else {
    raise eval_error(pos, "`k` must be called through its task callback")
  }
  let count = call.arguments.length()
  let value = if count == 0 {
    Value::nil()
  } else if count == 1 {
    call.arguments[0]
  } else {
    raise eval_error(pos, "`k` expects 0 or 1 argument(s), got \{count}")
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
    ("&call", Value::function(Builtin("k", Callback, builtin_task_done))),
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
/// opaque task handle. The body receives a completion callback parameter;
/// it completes the task by calling it with the result. The body runs in its own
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
  if interp.runtime.current_task is Some(parent) {
    parent.children.push(task)
  }
  let callback = Value::task_done(task)
  ignore(
    group.spawn(fn() {
      if !task.completed && !task.cancelled {
        let previous = interp.runtime.current_task
        interp.runtime.current_task = Some(task)
        ignore(call_function(interp, caller, body, [callback], pos)) catch {
          error =>
            if !task.completed {
              task.error = Some(error.message())
              interp.complete_task(task, Value::nil())
            }
        }
        interp.runtime.current_task = previous
      }
    }),
  )
  Value::task(task)
}

///|
/// `$task.wait` registers a continuation to run when the task completes. A
/// failed task passes `nil` and transfers its reason to the waiting task's
/// error slot.
fn builtin_wait(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let task = expect_task(receiver, "wait", pos)
  let arguments = expect_arguments(call, "wait", 1)
  let continuation = arguments[0]
  expect_function(continuation, "wait", pos)
  if interp.current_task_finished() {
    return Value::nil()
  }
  let token : WaitToken = { active: true, }
  let waiter : TaskWaiter = {
    token,
    function: continuation,
    env: caller,
    task: interp.runtime.current_task,
    pos,
    any: false,
    timeout_task: None,
  }
  if task.completed {
    return interp.deliver_completed_waiter(task, waiter)
  }
  task.waiters.push(waiter)
  if interp.runtime.current_task is Some(waiting) {
    waiting.pending_waiters.push(waiter)
  }
  Value::nil()
}

///|
/// `$task.cancel` fails a still-running task with `task cancelled`, cancels its
/// pending operation and waiters, and propagates to child tasks.
fn builtin_cancel(call : BuiltinCall) -> Value raise FrostError {
  let { interp, pos, .. } = call
  let receiver = receiver_of(call)
  let task = expect_task(receiver, "cancel", pos)
  expect_no_arguments(call, "cancel")
  interp.cancel_task(task)
  Value::nil()
}

///|
/// Parse the timeout argument of `wait_timeout`.
fn wait_timeout_ms(value : Value, pos : Position) -> Int32 raise FrostError {
  let ms = expect_number(value, "wait_timeout", pos)
  if ms.is_nan() ||
    ms.is_inf() ||
    ms < 0.0 ||
    ms != ms.floor() ||
    ms > 2147483647.0 {
    raise eval_error(
      pos, "`wait_timeout` expects a non-negative integer number of milliseconds",
    )
  }
  ms.to_int()
}

///|
/// `$task.wait_timeout($ms)` waits for a task or resumes with `nil` and
/// `wait timed out` after `$ms` milliseconds. It does not cancel the task.
fn builtin_wait_timeout(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let task = expect_task(receiver, "wait_timeout", pos)
  let arguments = expect_arguments(call, "wait_timeout", 2)
  let ms = wait_timeout_ms(arguments[0], pos)
  let continuation = arguments[1]
  expect_function(continuation, "wait_timeout", pos)
  if interp.current_task_finished() {
    return Value::nil()
  }
  let token : WaitToken = { active: true, }
  let waiter : TaskWaiter = {
    token,
    function: continuation,
    env: caller,
    task: interp.runtime.current_task,
    pos,
    any: false,
    timeout_task: None,
  }
  if task.completed {
    return interp.deliver_completed_waiter(task, waiter)
  }
  guard interp.runtime.group is Some(group) else {
    raise eval_error(pos, "`wait_timeout` requires Interpreter::eval_async")
  }
  task.waiters.push(waiter)
  if interp.runtime.current_task is Some(waiting) {
    waiting.pending_waiters.push(waiter)
  }
  let timeout_task = group.spawn(async fn() {
    @async.sleep(ms)
    if waiter.token.active {
      waiter.timeout_task = None
      ignore(interp.resume_waiter(waiter, Value::nil(), Some("wait timed out")))
    }
  })
  if waiter.token.active {
    waiter.timeout_task = Some(timeout_task)
  }
  Value::nil()
}

///|
/// `wait_any($tasks)` resumes with an env holding `$task` and `$value` for the
/// first completed task. A failed winner resumes with `nil` and transfers its
/// failure reason.
fn builtin_wait_any(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "wait_any", 2)
  guard arguments[0].payload is PVector(VectorValue(items)) else {
    raise type_error("wait_any", "a vector of tasks", arguments[0], pos)
  }
  let continuation = arguments[1]
  expect_function(continuation, "wait_any", pos)
  if interp.current_task_finished() {
    return Value::nil()
  }
  let tasks : Array[FrostTask] = Array(capacity=items.length())
  for item in items {
    tasks.push(expect_task(item, "wait_any", pos))
  }
  if tasks.is_empty() {
    raise eval_error(pos, "`wait_any` expects at least one task")
  }
  let token : WaitToken = { active: true, }
  let waiting = interp.runtime.current_task
  for task in tasks {
    if task.completed {
      let waiter : TaskWaiter = {
        token,
        function: continuation,
        env: caller,
        task: waiting,
        pos,
        any: true,
        timeout_task: None,
      }
      return interp.deliver_completed_waiter(task, waiter)
    }
  }
  for task in tasks {
    let waiter : TaskWaiter = {
      token,
      function: continuation,
      env: caller,
      task: waiting,
      pos,
      any: true,
      timeout_task: None,
    }
    task.waiters.push(waiter)
    if waiting is Some(waiting_task) {
      waiting_task.pending_waiters.push(waiter)
    }
  }
  Value::nil()
}

///|
/// The plain builtins backed by MoonBit async host functions. They are
/// installed into the same shared builtin table as every other builtin.
fn async_plain_builtin_entries() -> Array[BuiltinEntry] {
  [
    ("sleep", Pure, async_host_builtin_fn("sleep", builtin_async_sleep)),
    ("yield", Pure, async_host_builtin_fn("yield", builtin_async_yield)),
    (
      "run_process",
      Pure,
      async_host_builtin_fn("run_process", builtin_async_run_process),
    ),
    (
      "http_get",
      Pure,
      async_host_builtin_fn("http_get", builtin_async_http_get),
    ),
  ]
}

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
      cancelled: false,
      result: Value::nil(),
      error: None,
      waiters: [],
      children: [],
      pending_op: None,
      pending_waiters: [],
    }
    self.runtime.group = Some(group)
    self.runtime.current_task = None
    self.runtime.root_value = Value::nil()
    self.runtime.root_continued = false
    self.runtime.failure = None
    self.runtime.next_task_id = 1
    group.add_defer(fn() nocancel {
      self.runtime.group = None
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
      if !self.runtime.root_continued {
        self.runtime.root_value = value
      }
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
