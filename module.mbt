///|
/// A module source registered for position resolution: its canonical id and
/// text.
priv struct SourceFile {
  id : String
  source : String
}

///|
/// Module sources registered by an interpreter, keyed by the number a position
/// carries.
type SourceTable = @sorted_map.SortedMap[Int32, SourceFile]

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
  "circular module import: \{stack.join(" -> ")} -> \{id}"
}

///|
/// The failure a module load reports: each crossed module prefixes the message,
/// while a positioned failure keeps its own source position so it is still
/// located in the failing module's source.
fn module_failure(
  pos : Position,
  spec : String,
  info : ModuleSource,
  error : FrostError,
) -> FrostError {
  match error {
    SyntaxError(position, text) =>
      RuntimeError(
        position,
        "cannot load module `\{spec}` (`\{info.id}`): syntax error: line \{position.line}, column \{position.column}: \{text}",
      )
    RuntimeError(position, text) =>
      RuntimeError(
        position,
        "cannot load module `\{spec}` (`\{info.id}`): \{text}",
      )
    IncompleteInput(text) =>
      eval_error(pos, "cannot load module `\{spec}` (`\{info.id}`): \{text}")
  }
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
  let source_id = self.next_source
  self.next_source += 1
  self.sources = self.sources.insert(source_id, {
    id: info.id,
    source: info.source,
  })
  let statements = parse_program_at(info.source, source_id) catch {
    error => raise module_failure(pos, spec, info, error)
  }
  let program = lower_block(statements, Position::with_source(1, 1, source_id))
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
    error => raise module_failure(pos, spec, info, error)
  }
  self.modules = self.modules.insert(info.id, value)
  value
}
