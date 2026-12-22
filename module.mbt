///|
/// The module source a loader resolved: its canonical id (the cache and cycle
/// key), the directory nested relative paths resolve against, and the text.
pub struct ModuleSource {
  /// The canonical cache and cycle key.
  id : String
  /// The directory nested relative paths resolve against.
  base_dir : String
  /// The module's source text.
  source : String
}

///|
/// Describe one resolved module.
pub fn ModuleSource::new(
  id : String,
  base_dir : String,
  source : String,
) -> ModuleSource {
  { id, base_dir, source, }
}

///|
/// What a module loader answers: the resolved module, or a message explaining
/// why it could not be resolved.
pub(all) enum ModuleLoad {
  /// The loader resolved the path to a module source.
  ModuleLoaded(ModuleSource)
  /// The loader could not resolve the path; the message is reported as is.
  ModuleFailed(String)
}

///|
/// A host callback that resolves a module path expression. `base_dir` is the
/// directory of the code holding the expression; `spec` is the path as written
/// (`./math` or `../shared/util`), without `.frost` or a trailing slash.
pub type ModuleLoader = (String, String) -> ModuleLoad

///|
/// The loader an interpreter starts with: module paths are unavailable until a
/// host installs a loader.
fn no_module_loader(_base_dir : String, spec : String) -> ModuleLoad {
  ModuleFailed(
    "cannot load module `\{spec}`: this interpreter has no module loader",
  )
}

///|
/// The module path expressions written in `source`, in order of appearance.
/// Used by a host to preload every module a source can reach.
pub fn module_paths(source : String) -> Array[String] raise FrostError {
  let paths : Array[String] = []
  for token in tokenize(source[:]) {
    if token.kind is Path(path) {
      paths.push(path)
    }
  }
  paths
}

///|
/// The diagnostic for a module id already on the evaluation stack.
fn circular_module_message(stack : Array[String], id : String) -> String {
  let chain = StringBuilder()
  for part in stack {
    chain.write_string(part)
    chain.write_string(" -> ")
  }
  chain.write_string(id)
  "circular module import: \{chain}"
}

///|
/// The message a module failure reports: the module and the failure behind it.
fn module_failure(
  pos : Position,
  spec : String,
  id : String,
  error : FrostError,
) -> FrostError {
  eval_error(pos, "cannot load module `\{spec}` (`\{id}`): \{error.message()}")
}

///|
/// Resolve and evaluate one module path expression in the interpreter's current
/// module directory. A module is cached by canonical id after its first
/// successful evaluation; a second request for an id already being evaluated is
/// a circular import.
fn Interpreter::load_module(
  self : Interpreter,
  spec : String,
  pos : Position,
) -> Value raise FrostError {
  let info = match (self.loader)(self.module_base, spec) {
    ModuleLoaded(info) => info
    ModuleFailed(message) => raise eval_error(pos, message)
  }
  if self.modules.get(info.id) is Some(value) {
    return value
  }
  if self.module_stack.contains(info.id) {
    let message = circular_module_message(self.module_stack, info.id)
    raise eval_error(pos, message)
  }
  let statements = parse_program(info.source) catch {
    error => raise module_failure(pos, spec, info.id, error)
  }
  let program = lower_block(statements, Position::new(1, 1))
  let saved_captured = self.captured_env
  let saved_prepared = self.prepared
  let saved_base = self.module_base
  self.module_stack.push(info.id)
  defer {
    ignore(self.module_stack.pop())
    self.captured_env = saved_captured
    self.prepared = saved_prepared
    self.module_base = saved_base
  }
  self.module_base = info.base_dir
  let frame = Env::new(empty_env_table, Value::env(empty_env_table))
  let value = eval_core(self, frame, program) catch {
    error => raise module_failure(pos, spec, info.id, error)
  }
  self.modules = self.modules.insert(info.id, value)
  value
}
