///|
/// A private box around a task, breaking the recursive value cycle.
#unsafe_cycle_free
priv enum TaskHandleValue {
  TaskHandleValue(FrostTask)
}

///|
/// Shared activation state for one wait registration. The waiters registered
/// together share one token: `wait_any` deactivates it on the first completion,
/// while `wait_all` keeps it active until every slot has completed.
#unsafe_cycle_free
priv struct WaitToken {
  mut active : Bool
}

///|
/// Create an active wait token.
fn WaitToken::new() -> WaitToken {
  { active: true, }
}

///|
/// Shared completion state for one `wait_all` call: each completed slot
/// decrements `remaining`, records its value, and the last completion resumes
/// the waiting continuation once.
#unsafe_cycle_free
priv struct WaitAllState {
  mut remaining : Int32
  results : Array[Value]
  mut failure : FailureRecord?
  mut failed_slot : Int32
}

///|
/// Build a wait-all state for `count` task slots.
fn WaitAllState::new(count : Int32) -> WaitAllState {
  let results : Array[Value] = Array::makei(count, _ => Value::nil())
  { remaining: count, results, failure: None, failed_slot: 0, }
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
  all : WaitAllState?
  slot : Int32
  mut timeout_task : @async.Task[Unit]?
}

///|
/// Build a waiter whose timeout task starts empty. A `wait_all` waiter carries
/// its shared state and input slot; other waits pass `None` and `0`.
fn TaskWaiter::new(
  token : WaitToken,
  function : Value,
  env : Env,
  task : FrostTask?,
  pos : Position,
  all : WaitAllState?,
  slot : Int32,
) -> TaskWaiter {
  { token, function, env, task, pos, all, slot, timeout_task: None, }
}

///|
/// Cancel the waiter's timeout task, if any.
fn TaskWaiter::cancel_timeout(self : TaskWaiter) -> Unit {
  guard self.timeout_task is Some(timeout) else { return }
  self.timeout_task = None
  timeout.cancel()
}

///|
/// Lifecycle state of a spawned Frost task.
#unsafe_cycle_free
priv enum TaskState {
  Running
  Finished(Value)
  Failed(FailureRecord)
}

///|
/// One spawned Frost task. A task records its body result with its completion
/// callback and completes only after all of its children complete; its error
/// field belongs to the task itself and is transferred to waiting tasks when
/// the callback finishes with `nil` after a failure.
#unsafe_cycle_free
priv struct FrostTask {
  id : Int32
  mut state : TaskState
  mut failure : FailureRecord?
  waiters : Array[TaskWaiter]
  children : Array[FrostTask]
  mut parent : FrostTask?
  mut body_done : Bool
  mut body_value : Value
  mut cancelled : Bool
  mut pending_op : @async.Task[Unit]?
  pending_waiters : Array[TaskWaiter]
  /// This task's active call frames.
  frames : FrameStack
}

///|
/// Whether the task has completed or been cancelled.
fn FrostTask::is_finished(self : FrostTask) -> Bool {
  !(self.state is Running)
}

///|
/// Build a fresh, unfinished task with the given id.
fn FrostTask::new(id : Int32) -> FrostTask {
  {
    id,
    state: Running,
    failure: None,
    waiters: [],
    children: [],
    parent: None,
    body_done: false,
    body_value: Value::nil(),
    cancelled: false,
    pending_op: None,
    pending_waiters: [],
    frames: FrameStack::new(),
  }
}

///|
/// Whether the task still has a direct child that has not completed.
fn FrostTask::has_unfinished_children(self : FrostTask) -> Bool {
  for child in self.children {
    if !child.is_finished() {
      return true
    }
  }
  false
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
/// Build an empty runtime state.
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
/// The spawned task currently running, or `None` in the root context.
fn Interpreter::current_non_root_task(self : Interpreter) -> FrostTask? {
  self.runtime.current_task.filter(task => task.id != 0)
}

///|
/// Record the node the root task is evaluating or suspended on, so a
/// wall-clock timeout raised outside an evaluation step anchors at the root's
/// pending operation rather than at a spawned task.
fn Interpreter::note_position(self : Interpreter, pos : Position) -> Unit {
  match self.runtime.current_task {
    Some(task) if task.id != 0 => ()
    _ => self.last_pos = pos
  }
}

///|
/// Record a recoverable failure reason in the current task's slot, or in the
/// interpreter's root error slot when running in the root context, capturing
/// the active call trace alongside it.
fn Interpreter::record_failure(self : Interpreter, reason : String) -> Unit {
  let trace = self.snapshot_call_trace()
  self.record_failure_record({ reason, trace, })
}

///|
/// Record a failure whose call trace has already been captured.
fn Interpreter::record_failure_record(
  self : Interpreter,
  failure : FailureRecord,
) -> Unit {
  if self.current_non_root_task() is Some(task) {
    task.failure = Some(failure)
  } else {
    self.last_failure = Some(failure)
  }
  self.last_trace_snapshot = Some(failure.trace)
}

///|
/// The reason `why` reads from the current task, or from the root slot.
fn Interpreter::failure_reason(self : Interpreter) -> String? {
  let failure = match self.current_non_root_task() {
    Some(task) => task.failure
    None => self.last_failure
  }
  failure.map(record => record.reason)
}

///|
/// Allocate the next task id.
fn Interpreter::next_task_id(self : Interpreter) -> Int32 {
  let id = self.runtime.next_task_id
  self.runtime.next_task_id += 1
  id
}

///|
/// Create a fresh task with the next id.
fn Interpreter::new_task(self : Interpreter) -> FrostTask {
  FrostTask::new(self.next_task_id())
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
  failure : FailureRecord?,
  pos : Position,
) -> Value {
  let previous = self.runtime.current_task
  self.runtime.current_task = task
  defer {
    self.runtime.current_task = previous
  }
  if failure is Some(failure) {
    self.record_failure_record(failure)
  }
  let value = call_function(
    self,
    env,
    function,
    [argument],
    pos,
    name="continuation",
  ) catch {
    error => {
      let error = self.attach_call_trace(error)
      if task is Some(current) && current.id != 0 {
        if !current.is_finished() {
          let failure : FailureRecord = {
            reason: error.message(),
            trace: error.call_trace(),
          }
          self.abort_task(current, failure)
        }
      } else if self.runtime.failure is None {
        self.runtime.failure = Some(error)
      }
      Value::nil()
    }
  }
  if task is Some(current) && current.id == 0 {
    self.runtime.root_value = value
    self.runtime.root_continued = true
  }
  value
}

///|
/// Whether the current non-root task has finished.
fn Interpreter::current_task_finished(self : Interpreter) -> Bool {
  self.current_non_root_task() is Some(task) &&
  (task.is_finished() || task.body_done)
}

///|
/// Wake one waiter with a result or failure in the waiting task's context.
fn Interpreter::resume_waiter(
  self : Interpreter,
  waiter : TaskWaiter,
  argument : Value,
  failure : FailureRecord?,
) -> Value {
  waiter.token.active = false
  waiter.cancel_timeout()
  if waiter.task is Some(waiting) {
    waiting.pending_waiters.clear()
    if waiting.is_finished() || waiting.body_done {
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
  let (argument, failure) = match completed.state {
    Running => abort("cannot deliver a running task")
    Failed(failure) => (Value::nil(), Some(failure))
    Finished(value) => (value, None)
  }
  match waiter.all {
    Some(state) =>
      self.deliver_wait_all_waiter(waiter, state, argument, failure)
    None => self.resume_waiter(waiter, argument, failure)
  }
}

///|
/// Record one completed slot of a `wait_all` wait. The last slot resumes the
/// continuation with every value in input order, or with the earliest failed
/// slot's reason when any slot failed.
fn Interpreter::deliver_wait_all_waiter(
  self : Interpreter,
  waiter : TaskWaiter,
  state : WaitAllState,
  argument : Value,
  failure : FailureRecord?,
) -> Value {
  state.results[waiter.slot] = argument
  match failure {
    Some(record) => {
      let earlier = match state.failure {
        None => true
        Some(_) => waiter.slot < state.failed_slot
      }
      if earlier {
        state.failure = Some(record)
        state.failed_slot = waiter.slot
      }
    }
    None => ()
  }
  state.remaining -= 1
  if state.remaining > 0 {
    return Value::nil()
  }
  match state.failure {
    Some(record) => self.resume_waiter(waiter, Value::nil(), Some(record))
    None => self.resume_waiter(waiter, Value::from_array(state.results), None)
  }
}

///|
/// Deliver a terminal task's result to its active waiters.
fn Interpreter::deliver_task_waiters(
  self : Interpreter,
  task : FrostTask,
) -> Unit {
  let waiters = task.waiters.copy()
  task.waiters.clear()
  for waiter in waiters {
    if waiter.token.active {
      ignore(self.deliver_completed_waiter(task, waiter))
    }
  }
}

///|
/// Mark a task terminal, notify its waiters, and let its parent observe the
/// completion.
fn Interpreter::finalize_task(
  self : Interpreter,
  task : FrostTask,
  state : TaskState,
) -> Unit {
  guard !task.is_finished() else { return }
  task.state = state
  self.deliver_task_waiters(task)
  self.child_completed(task)
}

///|
/// Fail a task immediately: mark it failed, cancel its pending operation and
/// waiters, cancel its children, and notify its waiters and parent.
fn Interpreter::abort_task(
  self : Interpreter,
  task : FrostTask,
  failure : FailureRecord,
) -> Unit {
  guard !task.is_finished() else { return }
  task.failure = Some(failure)
  task.state = Failed(failure)
  if task.pending_op is Some(operation) {
    task.pending_op = None
    operation.cancel()
  }
  let pending = task.pending_waiters.copy()
  task.pending_waiters.clear()
  for waiter in pending {
    waiter.token.active = false
    waiter.cancel_timeout()
  }
  let children = task.children.copy()
  for child in children {
    self.cancel_task(child)
  }
  self.deliver_task_waiters(task)
  self.child_completed(task)
}

///|
/// Let a task's parent observe that one child reached a terminal state. A
/// failed child aborts the parent and its siblings; a cancelled child counts
/// as an ordinary completion.
fn Interpreter::child_completed(self : Interpreter, child : FrostTask) -> Unit {
  guard child.parent is Some(parent) else { return }
  if parent.id == 0 || parent.is_finished() {
    return
  }
  match child.state {
    Failed(failure) if !child.cancelled => self.abort_task(parent, failure)
    _ =>
      if parent.body_done && !parent.has_unfinished_children() {
        self.finalize_task(parent, Finished(parent.body_value))
      }
  }
}

///|
/// Complete a task body when its completion callback runs. With unfinished
/// children the result is held until they finish; a body failure aborts the
/// task and its children at once.
fn Interpreter::complete_task_body(
  self : Interpreter,
  task : FrostTask,
  value : Value,
) -> Unit {
  guard !task.is_finished() && !task.body_done else { return }
  match task.failure {
    Some(failure) if value.is_nil() => self.abort_task(task, failure)
    _ => {
      task.body_done = true
      task.body_value = value
      if !task.has_unfinished_children() {
        self.finalize_task(task, Finished(value))
      }
    }
  }
}

///|
/// Cancel one task: fail it with `task cancelled`, cancel its pending operation
/// and waiters, and propagate cancellation to child tasks.
fn Interpreter::cancel_task(self : Interpreter, task : FrostTask) -> Unit {
  guard !task.is_finished() else { return }
  task.cancelled = true
  let failure : FailureRecord = {
    reason: "task cancelled",
    trace: CallTrace::empty(),
  }
  self.abort_task(task, failure)
}

///|
/// Run one MoonBit async host operation and convert any raised error into an
/// `Err` result.
async fn run_async_host(
  f : HostAsyncContextFunction,
  context : HostCall,
) -> Result[Value, String] noraise {
  f(context) catch {
    Failure(message) => Err(message)
    error => Err(error.to_string())
  }
}

///|
/// Wrap a MoonBit async host function as a callback-style Frost builtin. The
/// last Frost argument is the continuation; the preceding arguments are passed
/// to the MoonBit function. The continuation always runs with the task context
/// that called the operation.
fn async_host_builtin_fn(
  display_name : String,
  f : HostAsyncFunction,
) -> BuiltinFn {
  let adapted : HostAsyncContextFunction = async fn(context) {
    f(context.arguments)
  }
  async_host_context_builtin_fn(display_name, adapted)
}

///|
/// Prepend the async operation's call frame to a snapshot of the caller's
/// active calls, so a later operation failure names the call site.
fn call_trace_with_frame(trace : CallTrace, frame : CallFrame) -> CallTrace {
  let total = 1 + trace.frames.length() + trace.omitted
  let frames : Array[CallFrame] = [frame]
  for existing in trace.frames {
    if frames.length() < MAX_TRACE_FRAMES {
      frames.push(existing)
    }
  }
  { ..trace, frames, omitted: total - frames.length(), }
}

///|
/// Wrap a MoonBit async host function that receives the call context as a
/// callback-style Frost builtin. The last Frost argument is the continuation;
/// the call context holds the effective receiver and the preceding arguments.
/// The continuation always runs with the task context that called the
/// operation.
fn async_host_context_builtin_fn(
  display_name : String,
  f : HostAsyncContextFunction,
) -> BuiltinFn {
  call => {
    let { interp, caller, pos, .. } = call
    interp.note_position(pos)
    let operation_trace = call_trace_with_frame(interp.snapshot_call_trace(), {
      name: display_name,
      position: pos,
      module_id: interp.module_id_at(pos),
    })
    let count = call.arguments.length()
    if count < 1 {
      raise eval_error(pos, "`\{display_name}` expects a continuation argument")
    }
    let op_arguments = Array::makei(count - 1, index => call.arguments[index])
    let continuation = call.arguments[count - 1]
    expect_function(continuation, display_name.to_string_view(), pos)
    guard interp.runtime.group is Some(group) else {
      raise eval_error(
        pos,
        "`\{display_name}` is an async operation; use `<-` under Interpreter::eval_async",
      )
    }
    let task = interp.runtime.current_task
    let context : HostCall = {
      receiver: receiver_of(call),
      arguments: op_arguments,
    }
    let operation = group.spawn(async fn() {
      let result = run_async_host(f, context)
      let stopped = if task is Some(current) {
        current.pending_op = None
        current.is_finished() || current.body_done
      } else {
        false
      }
      if !stopped {
        match result {
          Ok(value) =>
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
          Err(reason) =>
            ignore(
              interp.resume_continuation(
                continuation,
                caller,
                task,
                Value::nil(),
                Some({ reason, trace: operation_trace, }),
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
/// Whether `ms` is a non-negative integer number of milliseconds representable
/// as a 32-bit signed integer.
fn is_millisecond_count(ms : Double) -> Bool {
  ms.is_finite() && ms >= 0.0 && ms == ms.floor() && ms <= 2147483647.0
}

///|
/// The real-time `sleep($ms, &k)` operation: waits for non-negative integer
/// milliseconds on MoonBit's async runtime before resuming its continuation.
async fn builtin_async_sleep(args : Array[Value]) -> Result[Value, String] {
  guard args.length() == 1 else {
    return Err("`sleep` expects 1 argument, got \{args.length()}")
  }
  guard args[0].as_number() is Some(ms) else {
    return Err("`sleep` expects a non-negative integer number of milliseconds")
  }
  guard is_millisecond_count(ms) else {
    return Err("`sleep` expects a non-negative integer number of milliseconds")
  }
  @async.sleep(ms.to_int())
  Ok(Value::nil())
}

///|
/// The `yield(&k)` operation: yields once to MoonBit's async runtime.
async fn builtin_async_yield(args : Array[Value]) -> Result[Value, String] {
  guard args.is_empty() else { return Err("`yield` takes no arguments") }
  @async.pause()
  Ok(Value::nil())
}

///|
/// The callable completion callback passed to a `spawn` body. Calling it
/// records the body result; the task completes after its children complete.
/// `k()` and `k(x)` send `nil` and `x` respectively.
fn builtin_task_done(call : BuiltinCall) -> Value raise FrostError {
  let { interp, pos, .. } = call
  let receiver = receiver_of(call)
  guard receiver.payload is PTask(TaskHandleValue(task)) else {
    raise eval_error(pos, "`k` must be called through its task callback")
  }
  let count = call.arguments.length()
  let value = match count {
    0 => Value::nil()
    1 => call.arguments[0]
    _ => raise eval_error(pos, "`k` expects 0 or 1 argument(s), got \{count}")
  }
  interp.complete_task_body(task, value)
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
/// opaque task handle. The body receives a completion callback parameter; it
/// records the task's result by calling it, and the task completes after all of
/// its child tasks complete. Failure of a child cancels siblings and fails the
/// task and its ancestors. The body runs in its own task context, so `fail`
/// inside it is isolated until a waiter receives it.
fn builtin_spawn(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "spawn", 1)
  let body = arguments[0]
  expect_function(body, "spawn", pos)
  guard interp.runtime.group is Some(group) else {
    raise eval_error(pos, "`spawn` requires Interpreter::eval_async")
  }
  let task = interp.new_task()
  match interp.runtime.current_task {
    Some(parent) => {
      if parent.is_finished() || parent.body_done {
        raise eval_error(
          pos, "`spawn` cannot add a child after its task stopped accepting them",
        )
      }
      task.parent = Some(parent)
      parent.children.push(task)
    }
    None => ()
  }
  let callback = Value::task_done(task)
  ignore(
    group.spawn(() => {
      if !task.is_finished() {
        let previous = interp.runtime.current_task
        interp.runtime.current_task = Some(task)
        defer {
          interp.runtime.current_task = previous
        }
        ignore(
          call_function(
            interp,
            caller,
            body,
            [callback],
            pos,
            name="spawn body",
          ),
        ) catch {
          error =>
            if !task.is_finished() {
              let error = interp.attach_call_trace(error)
              let failure : FailureRecord = {
                reason: error.message(),
                trace: error.call_trace(),
              }
              interp.abort_task(task, failure)
            }
        }
      }
    }),
  )
  Value::task(task)
}

///|
/// Register a waiter on one task and on the current task's pending list, so
/// cancelling the waiting task cancels the wait too.
fn Interpreter::add_waiter(
  self : Interpreter,
  task : FrostTask,
  waiter : TaskWaiter,
) -> Unit {
  task.waiters.push(waiter)
  if self.runtime.current_task is Some(waiting) {
    waiting.pending_waiters.push(waiter)
  }
}

///|
/// `$task.wait` registers a continuation to run when the task completes. A
/// failed task passes `nil` and transfers its reason to the waiting task's
/// error slot.
fn builtin_wait(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  interp.note_position(pos)
  let receiver = receiver_of(call)
  let task = expect_task(receiver, "wait", pos)
  let arguments = expect_arguments(call, "wait", 1)
  let continuation = arguments[0]
  expect_function(continuation, "wait", pos)
  guard !interp.current_task_finished() else { return Value::nil() }
  let token = WaitToken::new()
  let waiter = TaskWaiter::new(
    token,
    continuation,
    caller,
    interp.runtime.current_task,
    pos,
    None,
    0,
  )
  if task.is_finished() {
    return interp.deliver_completed_waiter(task, waiter)
  }
  interp.add_waiter(task, waiter)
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
fn expect_timeout_ms(value : Value, pos : Position) -> Int32 raise FrostError {
  let ms = expect_number(value, "wait_timeout", pos)
  guard is_millisecond_count(ms) else {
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
  interp.note_position(pos)
  let receiver = receiver_of(call)
  let task = expect_task(receiver, "wait_timeout", pos)
  let arguments = expect_arguments(call, "wait_timeout", 2)
  let ms = expect_timeout_ms(arguments[0], pos)
  let continuation = arguments[1]
  expect_function(continuation, "wait_timeout", pos)
  guard !interp.current_task_finished() else { return Value::nil() }
  let token = WaitToken::new()
  let waiter = TaskWaiter::new(
    token,
    continuation,
    caller,
    interp.runtime.current_task,
    pos,
    None,
    0,
  )
  if task.is_finished() {
    return interp.deliver_completed_waiter(task, waiter)
  }
  guard interp.runtime.group is Some(group) else {
    raise eval_error(pos, "`wait_timeout` requires Interpreter::eval_async")
  }
  interp.add_waiter(task, waiter)
  let timeout_task = group.spawn(async fn() {
    @async.sleep(ms)
    if waiter.token.active {
      waiter.timeout_task = None
      ignore(
        interp.resume_waiter(
          waiter,
          Value::nil(),
          Some({ reason: "wait timed out", trace: CallTrace::empty(), }),
        ),
      )
    }
  })
  if waiter.token.active {
    waiter.timeout_task = Some(timeout_task)
  }
  Value::nil()
}

///|
/// `wait_any($tasks)` resumes with the value of the first completed task. A
/// failed winner resumes with `nil` and transfers its failure reason.
fn builtin_wait_any(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  interp.note_position(pos)
  let arguments = expect_arguments(call, "wait_any", 2)
  guard arguments[0].payload is PVector(VectorValue(items)) else {
    raise type_error("wait_any", "a vector of tasks", arguments[0], pos)
  }
  let continuation = arguments[1]
  expect_function(continuation, "wait_any", pos)
  guard !interp.current_task_finished() else { return Value::nil() }
  let tasks = items.map(item => expect_task(item, "wait_any", pos))
  if tasks.is_empty() {
    raise eval_error(pos, "`wait_any` expects at least one task")
  }
  let token = WaitToken::new()
  let waiting = interp.runtime.current_task
  for task in tasks {
    if task.is_finished() {
      let waiter = TaskWaiter::new(
        token,
        continuation,
        caller,
        waiting,
        pos,
        None,
        0,
      )
      return interp.deliver_completed_waiter(task, waiter)
    }
  }
  for task in tasks {
    let waiter = TaskWaiter::new(
      token,
      continuation,
      caller,
      waiting,
      pos,
      None,
      0,
    )
    interp.add_waiter(task, waiter)
  }
  Value::nil()
}

///|
/// `wait_all($tasks)` waits until every task completes and resumes with their
/// values in input order. An empty vector resumes immediately with `@{}`; if
/// any task failed, the wait resumes with `nil` and transfers the earliest
/// failed input slot's reason.
fn builtin_wait_all(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  interp.note_position(pos)
  let arguments = expect_arguments(call, "wait_all", 2)
  guard arguments[0].payload is PVector(VectorValue(items)) else {
    raise type_error("wait_all", "a vector of tasks", arguments[0], pos)
  }
  let continuation = arguments[1]
  expect_function(continuation, "wait_all", pos)
  guard !interp.current_task_finished() else { return Value::nil() }
  let tasks = items.map(item => expect_task(item, "wait_all", pos))
  let waiting = interp.runtime.current_task
  let token = WaitToken::new()
  let state = WaitAllState::new(tasks.length())
  if tasks.is_empty() {
    let waiter = TaskWaiter::new(
      token,
      continuation,
      caller,
      waiting,
      pos,
      None,
      0,
    )
    let empty : Array[Value] = []
    return interp.resume_waiter(waiter, Value::from_array(empty), None)
  }
  let mut result = Value::nil()
  let pending : Array[(Int32, FrostTask)] = []
  for index in 0..<tasks.length() {
    let task = tasks[index]
    if task.is_finished() {
      let waiter = TaskWaiter::new(
        token,
        continuation,
        caller,
        waiting,
        pos,
        Some(state),
        index,
      )
      result = interp.deliver_completed_waiter(task, waiter)
    } else {
      pending.push((index, task))
    }
  }
  if state.remaining > 0 {
    for (slot, task) in pending {
      let waiter = TaskWaiter::new(
        token,
        continuation,
        caller,
        waiting,
        pos,
        Some(state),
        slot,
      )
      interp.add_waiter(task, waiter)
    }
    Value::nil()
  } else {
    result
  }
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
/// Run one evaluation inside a MoonBit task group, recording any failure at
/// `failure[0]` instead of letting it escape as a host error.
async fn Interpreter::run_eval_group(
  self : Interpreter,
  program : CoreNode,
  failure : Array[FrostError?],
) -> Unit noraise {
  @async.with_task_group(group => {
    let root = FrostTask::new(0)
    self.runtime.group = Some(group)
    self.runtime.current_task = None
    self.runtime.root_value = Value::nil()
    self.runtime.root_continued = false
    self.runtime.failure = None
    self.runtime.next_task_id = 1
    group.add_defer(() => {
      self.runtime.group = None
      self.runtime.current_task = None
    })
    self.runtime.current_task = Some(root)
    ignore(
      eval_core(self, self.global, program) catch {
        error => {
          failure[0] = Some(self.attach_call_trace(error))
          Value::nil()
        }
      },
    )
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
    Failure(message) => {
      let error = self.attach_call_trace(
        RuntimeError(self.last_pos, message, CallTrace::empty()),
      )
      failure[0] = Some(error)
    }
    error => {
      let error = self.attach_call_trace(
        RuntimeError(self.last_pos, error.to_string(), CallTrace::empty()),
      )
      failure[0] = Some(error)
    }
  }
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
  self.steps_left = match self.step_limit {
    Some(steps) => steps
    None => -1
  }
  self.cancelled = false
  self.last_pos = Position::new(1, 1)
  self.last_trace_snapshot = None
  self.frames.clear()
  self.deadline = match self.timeout_ms {
    Some(ms) => @env.now() + ms.to_uint64()
    None => 0
  }
  self.clock_countdown = 0
  self.guarded = self.steps_left >= 0 || self.deadline != 0
  self.captured_env = None
  defer {
    self.captured_env = None
  }
  let program = lower_program(parse_program(source))
  let failure : Array[FrostError?] = [None]
  if self.timeout_ms is Some(ms) {
    let completed : Unit? = @async.with_timeout_opt(ms, async fn() {
      self.run_eval_group(program, failure)
    }) catch {
      _ => None
    }
    if completed is None && failure[0] is None {
      let error = self.attach_call_trace(
        RuntimeError(self.last_pos, timeout_message(ms), CallTrace::empty()),
      )
      failure[0] = Some(error)
    }
  } else {
    self.run_eval_group(program, failure)
  }
  guard failure[0] is Some(error) else {
    guard self.runtime.failure is Some(error) else {
      return self.runtime.root_value
    }
    raise error
  }
  raise error
}
