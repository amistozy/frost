///|
/// Convert an array of MoonBit strings into a Frost vector of strings.
fn string_vector_value(items : Array[String]) -> Value {
  Value::vector(@vector.from_iter(items.iter().map(Value::string)))
}

///|
/// Turn a synchronous filesystem error into a Frost runtime error.
fn fs_failure(pos : Position, name : StringView, error : Error) -> FrostError {
  let reason = match error {
    @fs.IOError(message) => message
    error => error.to_string()
  }
  eval_error(pos, "`\{name}` failed: \{reason}")
}

///|
fn is_drive_letter(c : Char) -> Bool {
  match c {
    'a'..<='z' | 'A'..<='Z' => true
    _ => false
  }
}

///|
/// The length of a drive prefix like `C:`, or `0` when there is none.
fn drive_prefix_length(path : String) -> Int32 {
  if path.length() >= 2 &&
    path.get_char(1) is Some(':') &&
    path.get_char(0) is Some(first) &&
    is_drive_letter(first) {
    2
  } else {
    0
  }
}

///|
fn is_absolute_fs_path(path : String) -> Bool {
  path.has_prefix("/") || path.has_prefix("\\") || drive_prefix_length(path) > 0
}

///|
/// Normalize a filesystem path lexically: unify separators, resolve `.` and
/// `..`, and keep a root or drive prefix. Symlinks are not resolved.
fn normalize_fs_path(path : String) -> String {
  let slash = path.replace_all(old="\\", new="/")
  let mut prefix = ""
  let mut rest = slash
  if slash.has_prefix("/") {
    prefix = "/"
    rest = slash[1:].to_owned()
  } else if drive_prefix_length(slash) > 0 {
    prefix = "\{slash[:2]}/"
    if slash.length() >= 3 && slash.get_char(2) is Some('/') {
      rest = slash[3:].to_owned()
    } else {
      rest = slash[2:].to_owned()
    }
  }
  let segments : Array[String] = []
  for part in rest.split("/") {
    let segment = part.to_owned()
    if segment.is_empty() || segment == "." {
      continue
    }
    if segment == ".." {
      if segments.last() is Some(last) && last != ".." {
        ignore(segments.pop())
      } else if prefix.is_empty() {
        segments.push("..")
      }
    } else {
      segments.push(segment)
    }
  }
  let tail = segments.join("/")
  if prefix.is_empty() {
    if tail.is_empty() {
      "."
    } else {
      tail
    }
  } else if tail.is_empty() {
    prefix
  } else {
    "\{prefix}\{tail}"
  }
}

///|
fn resolve_fs_path(path : String) -> String {
  if is_absolute_fs_path(path) {
    normalize_fs_path(path)
  } else {
    let cwd = @env.current_dir().unwrap_or(".")
    normalize_fs_path("\{cwd}/\{path}")
  }
}

///|
/// Whether an already normalized `target` lies within an already normalized
/// `root_path`, following the lexical containment rule.
fn fs_normalized_within(root_path : String, target : String) -> Bool {
  if root_path == "/" {
    target.has_prefix("/")
  } else if root_path == "." {
    target == "." ||
    (
      !is_absolute_fs_path(target) &&
      target != ".." &&
      !target.has_prefix("../")
    )
  } else {
    let prefix = if root_path.has_suffix("/") {
      root_path
    } else {
      "\{root_path}/"
    }
    target == root_path || target.has_prefix(prefix)
  }
}

///|
/// Whether any existing component of `target` below `root_path` is a symbolic
/// link. Both paths are normalized and `target` is already within `root_path`.
/// Missing components end the walk because nothing below them can exist; the
/// root itself is trusted and is not inspected.
fn fs_path_traverses_symlink(root_path : String, target : String) -> Bool {
  let relative = if root_path == "/" {
    target[1:].to_owned()
  } else if root_path == "." {
    if target == "." {
      ""
    } else {
      target
    }
  } else if target == root_path {
    ""
  } else {
    let prefix = if root_path.has_suffix("/") {
      root_path
    } else {
      "\{root_path}/"
    }
    if target.has_prefix(prefix) {
      target[prefix.length():].to_owned()
    } else {
      return false
    }
  }
  guard !relative.is_empty() else { return false }
  let mut current = if root_path == "." {
    ""
  } else if root_path == "/" {
    "/"
  } else {
    root_path
  }
  for part in relative.split("/") {
    let segment = part.to_owned()
    if segment.is_empty() {
      continue
    }
    current = if current.is_empty() {
      segment
    } else if current.has_suffix("/") {
      "\{current}\{segment}"
    } else {
      "\{current}/\{segment}"
    }
    let kind = @fs.kind(current, follow_symlink=false) catch {
      _ => return false
    }
    if kind is @fs.SymLink {
      return true
    }
  }
  false
}

///|
fn check_fs_root(
  call : BuiltinCall,
  name : StringView,
  path : String,
) -> Unit raise FrostError {
  guard call.interp.fs_root is Some(root) else { return }
  let root_path = resolve_fs_path(root)
  let target = resolve_fs_path(path)
  guard fs_normalized_within(root_path, target) else {
    raise eval_error(
      call.pos,
      "`\{name}` path `\{path}` is outside the allowed filesystem root `\{root}`",
    )
  }
  guard !fs_path_traverses_symlink(root_path, target) else {
    raise eval_error(
      call.pos,
      "`\{name}` path `\{path}` traverses a symbolic link inside the allowed filesystem root `\{root}`",
    )
  }
}

///|
fn builtin_read_text(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "read_text", 1)
  let path = expect_string(arguments[0], "read_text", pos)
  check_fs_root(call, "read_text", path)
  let text = @fs.read_file_to_string(path) catch {
    error => raise fs_failure(pos, "read_text", error)
  }
  Value::string(text)
}

///|
fn builtin_write_text(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "write_text", 2)
  let path = expect_string(arguments[0], "write_text", pos)
  let text = expect_string(arguments[1], "write_text", pos)
  check_fs_root(call, "write_text", path)
  @fs.write_string_to_file(path, text) catch {
    error => raise fs_failure(pos, "write_text", error)
  }
  Value::nil()
}

///|
fn builtin_exists(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "exists", 1)
  let path = expect_string(arguments[0], "exists", pos)
  check_fs_root(call, "exists", path)
  Value::boolean(@fs.path_exists(path))
}

///|
fn builtin_read_dir(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "read_dir", 1)
  let path = expect_string(arguments[0], "read_dir", pos)
  check_fs_root(call, "read_dir", path)
  let names = @fs.read_dir(path) catch {
    error => raise fs_failure(pos, "read_dir", error)
  }
  string_vector_value(names.to_owned())
}

///|
/// The built-in synchronous file operations shared by the supported native and
/// wasm backends.
fn fs_plain_builtin_entries() -> Array[BuiltinEntry] {
  [
    ("read_text", Pure, builtin_read_text),
    ("write_text", Pure, builtin_write_text),
    ("exists", Pure, builtin_exists),
    ("read_dir", Pure, builtin_read_dir),
  ]
}
