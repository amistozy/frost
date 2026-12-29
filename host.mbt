///|
/// A synchronous host function callable from Frost as `&name`. Arguments are
/// the positional values the call wrote. `Err(reason)` becomes a runtime error
/// at the call site by default, or a recoverable failure under
/// `HostErrorMode::Recoverable`.
pub type HostFunction = (Array[Value]) -> Result[Value, String]

///|
/// An asynchronous host function callable from Frost through the explicit
/// continuation protocol. It receives the positional arguments without the
/// continuation; `Err(reason)` records the reason in the calling task's error
/// slot and resumes the continuation with `nil`.
pub type HostAsyncFunction = async (Array[Value]) -> Result[Value, String]

///|
/// What a host function registered with a call context sees: the effective
/// receiver (`self`) of the call and its positional arguments.
pub struct HostCall {
  /// The receiver a dot called with, or the calling frame's current subject
  /// for a plain call, following the same rule builtins use.
  receiver : Value
  /// The positional arguments the call wrote. For an asynchronous host
  /// function this excludes the trailing continuation argument.
  arguments : Array[Value]
}

///|
/// A synchronous host function that also receives its `HostCall` context.
pub type HostContextFunction = (HostCall) -> Result[Value, String]

///|
/// An asynchronous host function that also receives its `HostCall` context.
pub type HostAsyncContextFunction = async (HostCall) -> Result[Value, String]

///|
/// How a synchronous host function's `Err(reason)` reaches Frost.
pub(all) enum HostErrorMode {
  /// Raise a runtime error at the call site (the default).
  Raise
  /// Record `reason` in the calling task's error slot, readable through `why`,
  /// and answer `nil` instead of raising.
  Recoverable
}

///|
/// Copy the call's positional arguments and resolve its effective receiver.
fn host_call_context(call : BuiltinCall) -> HostCall {
  let count = call.arguments.length()
  let arguments = Array::makei(count, index => call.arguments[index])
  { receiver: receiver_of(call), arguments, }
}

///|
/// Deliver a host function's `Err(reason)` according to `mode`.
fn deliver_host_error(
  call : BuiltinCall,
  reason : String,
  mode : HostErrorMode,
) -> Value raise FrostError {
  match mode {
    Raise => raise eval_error(call.pos, reason)
    Recoverable => {
      call.interp.record_failure(reason)
      Value::nil()
    }
  }
}

///|
/// Deliver one host function's result according to `mode`.
fn deliver_host_result(
  call : BuiltinCall,
  result : Result[Value, String],
  mode : HostErrorMode,
) -> Value raise FrostError {
  match result {
    Ok(value) => value
    Err(reason) => deliver_host_error(call, reason, mode)
  }
}

///|
/// Wrap one synchronous host function as an internal builtin.
fn host_builtin_fn(function : HostFunction, mode : HostErrorMode) -> BuiltinFn {
  call => {
    let context = host_call_context(call)
    deliver_host_result(call, function(context.arguments), mode)
  }
}

///|
/// Wrap one synchronous host function that reads its call context as an
/// internal builtin.
fn host_context_builtin_fn(
  function : HostContextFunction,
  mode : HostErrorMode,
) -> BuiltinFn {
  call => {
    let context = host_call_context(call)
    deliver_host_result(call, function(context), mode)
  }
}

///|
/// Builder for an interpreter with explicit host capabilities, custom builtins
/// and resource budgets. It starts with the pure language builtins only;
/// filesystem, process and HTTP access must be granted explicitly.
struct InterpreterBuilder {
  mut loader : ModuleLoader
  mut base_dir : String
  mut allow_filesystem : Bool
  mut filesystem_root : String?
  mut allow_process : Bool
  mut process_commands : Array[String]?
  mut allow_http : Bool
  mut http_hosts : Array[String]?
  functions : Array[(String, HostFunction)]
  async_functions : Array[(String, HostAsyncFunction)]
  context_functions : Array[(String, HostContextFunction)]
  async_context_functions : Array[(String, HostAsyncContextFunction)]
  mut error_mode : HostErrorMode
  mut step_limit : Int64?
  mut timeout_ms : Int32?
  mut output_limit : Int32?
}

///|
/// Start a builder for an interpreter. By default it installs the pure builtins
/// only: use `allow_filesystem`, `allow_filesystem_in`, `allow_process`,
/// `allow_process_commands`, `allow_http`, `allow_http_hosts` or `allow_all` to
/// grant host capabilities.
pub fn Interpreter::builder() -> InterpreterBuilder {
  {
    loader: no_module_loader,
    base_dir: ".",
    allow_filesystem: false,
    filesystem_root: None,
    allow_process: false,
    process_commands: None,
    allow_http: false,
    http_hosts: None,
    functions: [],
    async_functions: [],
    context_functions: [],
    async_context_functions: [],
    error_mode: Raise,
    step_limit: None,
    timeout_ms: None,
    output_limit: None,
  }
}

///|
/// Resolve relative module paths through `loader`.
pub fn InterpreterBuilder::with_loader(
  self : InterpreterBuilder,
  loader : ModuleLoader,
) -> InterpreterBuilder {
  self.loader = loader
  self
}

///|
/// Set the directory relative module paths resolve against.
pub fn InterpreterBuilder::with_base_dir(
  self : InterpreterBuilder,
  base_dir : String,
) -> InterpreterBuilder {
  self.base_dir = base_dir
  self
}

///|
/// Allow the synchronous filesystem builtins (`read_text`, `write_text`,
/// `exists`, `read_dir`) without a path restriction.
pub fn InterpreterBuilder::allow_filesystem(
  self : InterpreterBuilder,
) -> InterpreterBuilder {
  self.allow_filesystem = true
  self.filesystem_root = None
  self
}

///|
/// Allow the filesystem builtins, restricting paths to `root`. Paths are
/// normalized and checked lexically, and existing symbolic links below `root`
/// are refused so a link cannot escape the root. The root path itself is
/// trusted and not inspected.
pub fn InterpreterBuilder::allow_filesystem_in(
  self : InterpreterBuilder,
  root : String,
) -> InterpreterBuilder {
  self.allow_filesystem = true
  self.filesystem_root = Some(root)
  self
}

///|
/// Allow the synchronous process builtin (`run_process`).
pub fn InterpreterBuilder::allow_process(
  self : InterpreterBuilder,
) -> InterpreterBuilder {
  self.allow_process = true
  self.process_commands = None
  self
}

///|
/// Allow the synchronous process builtin only for the listed command names.
/// Command matching is exact against the command string passed to
/// `run_process`; no path or basename normalization is performed.
pub fn InterpreterBuilder::allow_process_commands(
  self : InterpreterBuilder,
  commands : Array[String],
) -> InterpreterBuilder {
  self.allow_process = true
  self.process_commands = Some(commands.copy())
  self
}

///|
/// Allow the HTTP builtin (`http_get`).
pub fn InterpreterBuilder::allow_http(
  self : InterpreterBuilder,
) -> InterpreterBuilder {
  self.allow_http = true
  self.http_hosts = None
  self
}

///|
/// Allow the HTTP builtin only for `http://` and `https://` URLs whose host is
/// in `hosts`. Host matching is case-insensitive and ignores the port.
pub fn InterpreterBuilder::allow_http_hosts(
  self : InterpreterBuilder,
  hosts : Array[String],
) -> InterpreterBuilder {
  self.allow_http = true
  self.http_hosts = Some(hosts.map(host => host.to_lower()))
  self
}

///|
/// Grant every standard capability: filesystem (unrestricted), process and HTTP.
pub fn InterpreterBuilder::allow_all(
  self : InterpreterBuilder,
) -> InterpreterBuilder {
  self.allow_filesystem = true
  self.filesystem_root = None
  self.allow_process = true
  self.process_commands = None
  self.allow_http = true
  self.http_hosts = None
  self
}

///|
/// Register a synchronous host function under `&name`. The name is written
/// without the `&` sigil; it may replace a builtin of the same name.
pub fn InterpreterBuilder::add_function(
  self : InterpreterBuilder,
  name : String,
  function : HostFunction,
) -> InterpreterBuilder {
  self.functions.push((name, function))
  self
}

///|
/// Register an asynchronous host function under `&name`. The name is written
/// without the `&` sigil; it may replace a builtin of the same name.
pub fn InterpreterBuilder::add_async_function(
  self : InterpreterBuilder,
  name : String,
  function : HostAsyncFunction,
) -> InterpreterBuilder {
  self.async_functions.push((name, function))
  self
}

///|
/// Register a synchronous host function under `&name` that receives its
/// `HostCall` context (effective receiver and arguments). The name is written
/// without the `&` sigil; it may replace a builtin of the same name.
pub fn InterpreterBuilder::add_context_function(
  self : InterpreterBuilder,
  name : String,
  function : HostContextFunction,
) -> InterpreterBuilder {
  self.context_functions.push((name, function))
  self
}

///|
/// Register an asynchronous host function under `&name` that receives its
/// `HostCall` context (effective receiver and arguments). The name is written
/// without the `&` sigil; it may replace a builtin of the same name.
pub fn InterpreterBuilder::add_async_context_function(
  self : InterpreterBuilder,
  name : String,
  function : HostAsyncContextFunction,
) -> InterpreterBuilder {
  self.async_context_functions.push((name, function))
  self
}

///|
/// Choose how a synchronous host function's `Err(reason)` reaches Frost. The
/// default `HostErrorMode::Raise` raises a runtime error at the call site;
/// `HostErrorMode::Recoverable` records `reason` in the calling task's error
/// slot and answers `nil`. Asynchronous host functions always record the
/// reason and resume their continuation with `nil`.
pub fn InterpreterBuilder::host_error_mode(
  self : InterpreterBuilder,
  mode : HostErrorMode,
) -> InterpreterBuilder {
  self.error_mode = mode
  self
}

///|
/// Limit one evaluation to `steps` evaluation steps. A negative value removes
/// the limit.
pub fn InterpreterBuilder::step_limit(
  self : InterpreterBuilder,
  steps : Int64,
) -> InterpreterBuilder {
  self.step_limit = if steps >= 0 { Some(steps) } else { None }
  self
}

///|
/// Limit one evaluation to `ms` milliseconds of wall-clock time, covering both
/// evaluator steps and pending asynchronous host operations. A negative value
/// removes the limit.
pub fn InterpreterBuilder::timeout_ms(
  self : InterpreterBuilder,
  ms : Int32,
) -> InterpreterBuilder {
  self.timeout_ms = if ms >= 0 { Some(ms) } else { None }
  self
}

///|
/// Limit buffered `print`/`println` output to `characters` characters. A
/// negative value removes the limit.
pub fn InterpreterBuilder::output_limit(
  self : InterpreterBuilder,
  characters : Int32,
) -> InterpreterBuilder {
  self.output_limit = if characters >= 0 { Some(characters) } else { None }
  self
}

///|
/// Insert one internal host builtin into a builtin table.
fn insert_host_builtin(
  table : EnvTable,
  name : String,
  function : BuiltinFn,
) -> EnvTable {
  table.insert("&\{name}", Value::function(Builtin(name, Pure, function)))
}

///|
/// Whether the builder can share the default builtin table unchanged.
fn InterpreterBuilder::uses_default_table(self : InterpreterBuilder) -> Bool {
  self.allow_filesystem &&
  self.filesystem_root is None &&
  self.allow_process &&
  self.process_commands is None &&
  self.allow_http &&
  self.http_hosts is None &&
  self.functions.is_empty() &&
  self.async_functions.is_empty() &&
  self.context_functions.is_empty() &&
  self.async_context_functions.is_empty()
}

///|
/// Build the configured interpreter.
pub fn InterpreterBuilder::build(self : InterpreterBuilder) -> Interpreter {
  let fs_root = if self.allow_filesystem { self.filesystem_root } else { None }
  let mut table = if self.uses_default_table() {
    builtin_table
  } else {
    builtin_environment_with(
      self.allow_filesystem,
      self.allow_process,
      self.allow_http,
    )
  }
  if self.allow_process && self.process_commands is Some(commands) {
    table = insert_host_builtin(
      table,
      "run_process",
      restricted_run_process_builtin(commands),
    )
  }
  if self.allow_http && self.http_hosts is Some(hosts) {
    table = insert_host_builtin(
      table,
      "http_get",
      restricted_http_get_builtin(hosts),
    )
  }
  for (name, function) in self.functions {
    table = insert_host_builtin(
      table,
      name,
      host_builtin_fn(function, self.error_mode),
    )
  }
  for (name, function) in self.context_functions {
    table = insert_host_builtin(
      table,
      name,
      host_context_builtin_fn(function, self.error_mode),
    )
  }
  for (name, function) in self.async_functions {
    table = insert_host_builtin(
      table,
      name,
      async_host_builtin_fn(name, function),
    )
  }
  for (name, function) in self.async_context_functions {
    table = insert_host_builtin(
      table,
      name,
      async_host_context_builtin_fn(name, function),
    )
  }
  Interpreter::make_with(
    self.loader,
    self.base_dir,
    table,
    fs_root,
    self.step_limit,
    self.timeout_ms,
    self.output_limit,
  )
}
