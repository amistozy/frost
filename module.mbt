///|
/// A module source registered for position resolution: its canonical id,
/// text and the directory its relative module paths resolve against.
priv struct SourceFile {
  id : String
  source : String
  base_dir : String
}

///|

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
/// The module path expressions written in `source`, in order of appearance,
/// paired with the position where each path starts. Used by a host that needs
/// to point at a path expression while checking or preloading modules.
pub fn module_path_locations(
  source : String,
) -> Array[(String, Position)] raise FrostError {
  tokenize(source[:])
  .iter()
  .filter_map(token => {
    if token.kind is Path(path) {
      Some((path, token.position()))
    } else {
      None
    }
  })
  .collect()
}

///|
/// The module path expressions written in `source`, in order of appearance.
/// Used by a host to preload every module a source can reach.
pub fn module_paths(source : String) -> Array[String] raise FrostError {
  module_path_locations(source).iter().map(entry => entry.0).collect()
}

///|
/// The diagnostic for a module id already on the evaluation stack.
fn circular_module_message(stack : Array[String], id : String) -> String {
  "circular module import: \{stack.join(" -> ")} -> \{id}"
}

///|
/// Wrap a failure raised while parsing or evaluating a module with the module
/// boundary that loaded it, preserving the cause and its source positions.
fn module_failure(
  pos : Position,
  spec : String,
  info : ModuleSource,
  error : FrostError,
) -> FrostError {
  ModuleError({ spec, module_id: info.id, position: pos, cause: error, })
}

///|
/// The registered source for `source_id`, when it names a module source.
fn Interpreter::source_file(
  self : Interpreter,
  source_id : Int32,
) -> SourceFile? {
  if source_id >= 0 && source_id < self.sources.length() {
    Some(self.sources[source_id])
  } else {
    None
  }
}

///|
/// The module directory of the code at `pos`: the host's entry directory for
/// top-level source, or the base directory registered for that module source.
fn Interpreter::module_base_at(self : Interpreter, pos : Position) -> String {
  if pos.source_id() < 0 {
    self.module_base
  } else {
    match self.source_file(pos.source_id()) {
      Some(entry) => entry.base_dir
      None => self.module_base
    }
  }
}

///|
/// Resolve and evaluate one module path expression relative to the module
/// holding that expression. A module is cached by canonical id after its first
/// successful evaluation; a second request for an id already being evaluated is
/// a circular import.
fn Interpreter::load_module(
  self : Interpreter,
  spec : String,
  pos : Position,
) -> Value raise FrostError {
  let info = match (self.loader)(self.module_base_at(pos), spec) {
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
  let source_id = self.sources.length()
  self.sources.push({
    id: info.id,
    source: info.source,
    base_dir: info.base_dir,
  })
  let statements = parse_program_at(info.source, source_id) catch {
    error => raise module_failure(pos, spec, info, error)
  }
  let program = lower_block(statements, Position::with_source(1, 1, source_id))
  let saved_captured = self.captured_env
  let saved_prepared = self.prepared
  self.module_stack.push(info.id)
  defer {
    ignore(self.module_stack.pop())
    self.captured_env = saved_captured
    self.prepared = saved_prepared
  }
  let frame = Env::new(empty_env_table, Value::env(empty_env_table))
  let value = eval_core(self, frame, program) catch {
    error => raise module_failure(pos, spec, info, error)
  }
  self.modules.set(info.id, value)
  value
}
