///|
/// A private box around a task, so the payload enum can hold it as one concrete
/// field while the task's state stays mutable behind the opaque value.
#unsafe_cycle_free
priv enum TaskValue {
  TaskValue(Task)
}

///|
/// One cooperative task. Everything the scheduler needs lives here, beside its
/// own error slot: a failure recorded by `fail` inside this task is visible to
/// `why` in the same task and is transferred to a waiting parent when the task
/// fails.
#unsafe_cycle_free
priv struct Task {
  id : Int32
  mut completed : Bool
  mut cancelled : Bool
  mut failed : Bool
  mut result : Value
  mut error : String?
  waiters : Array[WaitEntry]
}

///|
/// One pending `join` or `await`. The waiter carries the continuation and the
/// frame it was written in, because a plain Frost function has dynamic scope
/// and a deferred continuation must run in the caller's frame rather than in
/// the scheduler's. `active` lets a cancellation win exactly once.
#unsafe_cycle_free
priv struct WaitEntry {
  mut active : Bool
  function : Value
  env : Env
  task : Task?
  pos : Position
}

///|
/// One callback the scheduler can run: a continuation value, the frame it runs
/// in, the task whose error slot it uses, the single argument it receives, and
/// an optional failure reason recorded there just before it runs.
priv struct ScheduledCall {
  function : Value
  env : Env
  task : Task?
  argument : Value
  failure : String?
  pos : Position
}

///|
/// A timer entry in the scheduler's virtual clock, in milliseconds.
priv struct TimerEntry {
  at : Double
  call : ScheduledCall
}

///|
/// The cooperative scheduler. It owns a FIFO ready queue and a small timer
/// queue; time is virtual, so `sleep(100)` is deterministic and the interpreter
/// never blocks the host. Moving the clock to the earliest timer only happens
/// when no ready callback remains.
priv struct Scheduler {
  mut now : Double
  mut next_task_id : Int32
  ready : Array[ScheduledCall]
  mut ready_head : Int32
  mut timers : Array[TimerEntry]
}

///|
fn Scheduler::new() -> Scheduler {
  { now: 0.0, next_task_id: 1, ready: [], ready_head: 0, timers: [], }
}

///|
fn Scheduler::enqueue(self : Scheduler, call : ScheduledCall) -> Unit {
  self.ready.push(call)
}

///|
/// Move every timer due at the earliest deadline into the ready queue, in
/// insertion order, advancing the virtual clock when needed.
fn Scheduler::wake_earliest_timers(self : Scheduler) -> Unit {
  let count = self.timers.length()
  if count == 0 {
    return
  }
  let mut earliest = self.timers[0].at
  for index in 1..<count {
    let at = self.timers[index].at
    if at < earliest {
      earliest = at
    }
  }
  if earliest > self.now {
    self.now = earliest
  }
  let remaining : Array[TimerEntry] = []
  let due : Array[TimerEntry] = []
  for timer in self.timers {
    if timer.at <= self.now {
      due.push(timer)
    } else {
      remaining.push(timer)
    }
  }
  self.timers = remaining
  for timer in due {
    self.ready.push(timer.call)
  }
}

///|
/// The next callback to run, or `None` when neither a ready callback nor a
/// timer remains.
fn Scheduler::next_call(self : Scheduler) -> ScheduledCall? {
  if self.ready_head >= self.ready.length() {
    self.ready.truncate(0)
    self.ready_head = 0
    if !self.timers.is_empty() {
      self.wake_earliest_timers()
    }
  }
  if self.ready_head < self.ready.length() {
    let call = self.ready[self.ready_head]
    self.ready_head += 1
    Some(call)
  } else {
    None
  }
}

///|
/// The result a host asynchronous operation delivers to its continuation.
pub(all) enum AsyncResult {
  /// The operation succeeded with this Frost value.
  AsyncOk(Value)
  /// The operation failed with this reason; the continuation receives `nil`
  /// and the reason is recorded in the current task's error slot.
  AsyncFailed(String)
}

///|
/// A host operation registered with `register_async_op`. It receives the
/// operation arguments (everything before the trailing continuation) and a
/// completion function that may be called once, immediately or later from the
/// host's single-threaded loop.
pub type AsyncOp = (Array[Value], (AsyncResult) -> Unit) -> Unit

///|
/// The state one invocation of a host operation needs to resume its
/// continuation.
priv struct HostAwait {
  mut completed : Bool
  interp : Interpreter
  continuation : Value
  env : Env
  task : Task?
  pos : Position
}

///|
/// Register a host asynchronous operation under the bare Frost name `name`.
/// A program calls it as a CPS function whose last argument is the
/// continuation, usually through `<-`:
///
/// ```frost
/// $v <- host_get("https://example.test");
/// ```
///
/// The handler receives the operation arguments without that continuation.
/// It may call the completion function synchronously or later; completion is
/// always delivered by the scheduler as a ready callback, never reentrantly.
pub fn Interpreter::register_async_op(
  self : Interpreter,
  name : String,
  op : AsyncOp,
) -> Unit {
  let display_name = if name.has_prefix("&") {
    name[1:].to_owned()
  } else {
    name
  }
  let key = if name.has_prefix("&") { name } else { "&\{name}" }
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
    let pending : HostAwait = {
      completed: false,
      interp,
      continuation,
      env: caller,
      task: interp.current_task,
      pos,
    }
    op(op_arguments, result => {
      if pending.completed {
        return
      }
      pending.completed = true
      match result {
        AsyncOk(value) =>
          pending.interp.scheduler.enqueue({
            function: pending.continuation,
            env: pending.env,
            task: pending.task,
            argument: value,
            failure: None,
            pos: pending.pos,
          })
        AsyncFailed(message) =>
          pending.interp.scheduler.enqueue({
            function: pending.continuation,
            env: pending.env,
            task: pending.task,
            argument: Value::nil(),
            failure: Some(message),
            pos: pending.pos,
          })
      }
    })
    Value::nil()
  }
  let value = Value::function(Builtin(display_name, Callback, builtin))
  self.host_builtins = self.host_builtins.insert(key, value)
}

///|
/// Run one queued callback or wake the earliest timer. Answers `true` when a
/// step ran and `false` when the scheduler is idle. A canceled task's queued
/// callbacks are discarded without running as steps.
pub fn Interpreter::step(self : Interpreter) -> Bool raise FrostError {
  self.run_scheduled_step()
}

///|
/// Run callbacks and timers until no ready callback and no timer remains.
/// Pending tasks waiting for a host operation are left waiting for the host to
/// deliver their completion and step again.
pub fn Interpreter::run_until_idle(self : Interpreter) -> Unit raise FrostError {
  while self.run_scheduled_step() {
    ()
  }
}

///|
fn Interpreter::run_scheduled_step(self : Interpreter) -> Bool raise FrostError {
  for ;; {
    guard self.scheduler.next_call() is Some(call) else { return false }
    if call.task is Some(task) && task.cancelled {
      continue
    }
    let previous = self.current_task
    self.current_task = call.task
    errdefer {
      self.current_task = previous
    }
    if call.failure is Some(text) {
      self.record_task_failure(text)
    }
    ignore(
      call_function(self, call.env, call.function, [call.argument], call.pos),
    )
    self.current_task = previous
    return true
  }
  false
}

///|
/// Make a fresh pending task with its own empty error slot.
fn Interpreter::new_task(self : Interpreter) -> Task {
  let id = self.scheduler.next_task_id
  self.scheduler.next_task_id += 1
  {
    id,
    completed: false,
    cancelled: false,
    failed: false,
    result: Value::nil(),
    error: None,
    waiters: [],
  }
}

///|
/// Record a recoverable failure reason in the current task's slot, or in the
/// interpreter's root slot when no task callback is running.
fn Interpreter::record_task_failure(self : Interpreter, text : String) -> Unit {
  if self.current_task is Some(task) {
    task.error = Some(text)
  } else {
    self.last_error = Some(text)
  }
}

///|
/// The reason `why` reads: the current task's slot, or the root slot.
fn Interpreter::current_task_error(self : Interpreter) -> String? {
  if self.current_task is Some(task) {
    task.error
  } else {
    self.last_error
  }
}

///|
/// Finish a task with its answer. A nil answer after `fail` has recorded a
/// reason is a failed task; waiters receive that failure in their own task
/// context. The first completion wins, so a late `done` after cancellation is
/// ignored.
fn Interpreter::complete_task(
  self : Interpreter,
  task : Task,
  value : Value,
) -> Unit {
  if task.completed {
    return
  }
  task.completed = true
  task.result = value
  task.failed = value.is_nil() && task.error is Some(_)
  self.wake_task_waiters(task)
}

///|
/// Cancel a pending task: complete it as failed with the reason `cancelled`,
/// and wake its waiters. A task already completed is left unchanged.
fn Interpreter::cancel_task(self : Interpreter, task : Task) -> Unit {
  if task.completed {
    return
  }
  task.completed = true
  task.cancelled = true
  task.failed = true
  task.result = Value::nil()
  task.error = Some("cancelled")
  self.wake_task_waiters(task)
}

///|
/// Resume every active waiter of a completed task exactly once. A failed task
/// passes `nil` and its error text; the failure is recorded in the waiter's
/// task context when the continuation runs.
fn Interpreter::wake_task_waiters(self : Interpreter, task : Task) -> Unit {
  for waiter in task.waiters {
    if waiter.active {
      waiter.active = false
      let failure = if task.failed {
        Some(task.error.unwrap_or("task failed"))
      } else {
        None
      }
      let argument = if task.failed { Value::nil() } else { task.result }
      self.scheduler.enqueue({
        function: waiter.function,
        env: waiter.env,
        task: waiter.task,
        argument,
        failure,
        pos: waiter.pos,
      })
    }
  }
  task.waiters.truncate(0)
}

///|
/// The task handle itself is opaque and not callable. Adding the `&call` hook
/// makes the same task value usable as the `done` continuation handed to a
/// `spawn` body; the hook calls `builtin_task_done`, which reads the task back
/// from its receiver payload.
fn Value::task(task : Task) -> Value {
  { payload: PTask(TaskValue(task)), scope: None, }
}

///|
fn Value::task_done(task : Task) -> Value {
  let table : EnvTable = @sorted_map.SortedMap([
    ("&call", Value::function(Builtin("done", Callback, builtin_task_done))),
  ])
  { payload: PTask(TaskValue(task)), scope: Some(table), }
}

///|
fn builtin_task_done(call : BuiltinCall) -> Value raise FrostError {
  let { interp, pos, .. } = call
  let receiver = receiver_of(call)
  guard receiver.payload is PTask(TaskValue(task)) else {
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
fn expect_task(
  value : Value,
  name : StringView,
  pos : Position,
) -> Task raise FrostError {
  guard value.payload is PTask(TaskValue(task)) else {
    raise type_error(name, "a task", value, pos)
  }
  task
}

///|
/// `spawn($body)` queues a child task running `body` with a `done` callback as
/// its sole argument, and answers the task handle immediately. The body runs
/// later as a ready callback; the task stays pending until `done` is called.
fn builtin_spawn(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "spawn", 1)
  let body = arguments[0]
  expect_function(body, "spawn", pos)
  let task = interp.new_task()
  let done = Value::task_done(task)
  interp.scheduler.enqueue({
    function: body,
    env: caller,
    task: Some(task),
    argument: done,
    failure: None,
    pos,
  })
  Value::task(task)
}

///|
/// Wait for `task` and continue with its result in the current task context.
/// A failed child passes `nil` and records its reason in the waiter's error
/// slot just before the continuation runs.
fn async_join(call : BuiltinCall, name : StringView) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, name, 2)
  let task = expect_task(arguments[0], name, pos)
  let continuation = arguments[1]
  expect_function(continuation, name, pos)
  if interp.current_task is Some(current) && current.id == task.id {
    raise eval_error(pos, "`\{name}` cannot wait on the current task")
  }
  let waiter : WaitEntry = {
    active: true,
    function: continuation,
    env: caller,
    task: interp.current_task,
    pos,
  }
  self_enqueue_or_wait(interp, task, waiter)
  Value::nil()
}

///|
fn self_enqueue_or_wait(
  interp : Interpreter,
  task : Task,
  waiter : WaitEntry,
) -> Unit {
  if task.completed {
    waiter.active = false
    let failure = if task.failed {
      Some(task.error.unwrap_or("task failed"))
    } else {
      None
    }
    let argument = if task.failed { Value::nil() } else { task.result }
    interp.scheduler.enqueue({
      function: waiter.function,
      env: waiter.env,
      task: waiter.task,
      argument,
      failure,
      pos: waiter.pos,
    })
  } else {
    task.waiters.push(waiter)
  }
}

///|
fn builtin_await(call : BuiltinCall) -> Value raise FrostError {
  async_join(call, "await")
}

///|
/// `sleep($ms, &k)` schedules its continuation after virtual time advances by
/// `$ms` milliseconds and answers `nil` immediately.
fn builtin_sleep(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "sleep", 2)
  let millis = expect_number(arguments[0], "sleep", pos)
  if millis.is_nan() || millis.is_inf() || millis < 0.0 {
    raise eval_error(
      pos,
      "`sleep` expects a non-negative finite number of milliseconds, got \{millis.to_string()}",
    )
  }
  let continuation = arguments[1]
  expect_function(continuation, "sleep", pos)
  let at = interp.scheduler.now + millis
  interp.scheduler.timers.push({
    at,
    call: {
      function: continuation,
      env: caller,
      task: interp.current_task,
      argument: Value::nil(),
      failure: None,
      pos,
    },
  })
  Value::nil()
}

///|
/// `yield(&k)` puts its continuation at the back of the ready queue without
/// advancing the clock.
fn builtin_yield(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "yield", 1)
  let continuation = arguments[0]
  expect_function(continuation, "yield", pos)
  interp.scheduler.enqueue({
    function: continuation,
    env: caller,
    task: interp.current_task,
    argument: Value::nil(),
    failure: None,
    pos,
  })
  Value::nil()
}

///|
/// Cancel a task. A pending task becomes failed with reason `cancelled`; its
/// queued callbacks are skipped and its waiters are resumed with `nil`.
fn builtin_cancel(call : BuiltinCall) -> Value raise FrostError {
  let { interp, pos, .. } = call
  let arguments = expect_arguments(call, "cancel", 1)
  let task = expect_task(arguments[0], "cancel", pos)
  interp.cancel_task(task)
  Value::nil()
}
