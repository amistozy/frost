///|
/// Remove one fixture directory used by a CLI helper test.
async fn clean_cli_fixtures(path : String) -> Unit {
  @fs.remove(path, recursive=true, allow_missing=true) catch {
    _ => ()
  }
}

///|
/// Write one fixture file, creating its parent directories first.
async fn write_cli_fixture(path : String, content : String) -> Unit {
  let parent = path_dir(path)
  if parent != "." {
    @fs.mkdir(parent, recursive=true, allow_existing=true)
  }
  @fs.write_text(path, content)
}

///|
/// Resolve a module that is expected to fail, returning its message.
async fn cli_resolve_failure(base_dir : String, spec : String) -> String {
  match resolve_module(base_dir, spec) {
    ProbeFailed(message) => message
    ProbeFound(_) => fail("expected module `\{spec}` to fail")
  }
}

///|
test "cli path helpers and usage text" {
  assert_eq(version(), "0.5.0")
  let help = usage()
  assert_true(help.contains("Frost 0.5.0"))
  assert_true(help.contains("Usage:"))
  assert_true(help.contains("frost check FILE"))
  assert_true(help.contains("frost check -"))
  assert_eq(path_dir("file.frost"), ".")
  assert_eq(path_dir("dir/file.frost"), "dir")
  assert_eq(path_dir("dir\\file.frost"), "dir")
  assert_eq(path_dir("a/b\\c"), "a/b")
  assert_eq(path_dir("/file.frost"), "/")
  assert_eq(path_dir("C:/file.frost"), "C:/")
  assert_eq(path_last_segment("./lib/math"), "math")
  assert_eq(path_last_segment("math"), "math")
  assert_eq(module_key("base", "./math"), "base\u{0}./math")
  assert_eq(
    join_module_path("C:\\Users\\lenovo\\proj", "./foo.frost"),
    "C:\\Users\\lenovo\\proj\\foo.frost",
  )
  assert_eq(
    join_module_path("/home/user/proj", "../shared/util.frost"),
    "/home/user/shared/util.frost",
  )
  assert_eq(
    join_module_path(".frost_cli_test_resolve", "./nope/./x.frost"),
    ".frost_cli_test_resolve/nope/x.frost",
  )
  assert_eq(join_module_path("/", "./a"), "/a")
  assert_eq(join_module_path(".", "../a"), "../a")
}

///|
async test "cli module candidate kinds and probes" {
  let base = ".frost_cli_test_probe"
  clean_cli_fixtures(base)
  @fs.mkdir("\{base}/nested", recursive=true, allow_existing=true)
  write_cli_fixture("\{base}/ok.frost", "$x = 1")
  assert_true(module_candidate_kind("\{base}/missing.frost") is Missing)
  assert_true(module_candidate_kind("\{base}/ok.frost") is RegularFile)
  assert_true(module_candidate_kind("\{base}/nested") is NotRegular)
  match probe_module_file("./gone", "\{base}/gone.frost") {
    ProbeFailed(message) =>
      assert_true(message.has_prefix("cannot load module `./gone`: "))
    ProbeFound(_) => fail("expected a missing module probe to fail")
  }
  match probe_module_file("./nested", "\{base}/nested") {
    ProbeFailed(message) =>
      assert_true(message.has_prefix("cannot load module `./nested`: "))
    ProbeFound(_) => fail("expected a directory module probe to fail")
  }
  match probe_module_file("./ok", "\{base}/ok.frost") {
    ProbeFound(found) => {
      assert_eq(found.source, "$x = 1")
      assert_eq(found.base_dir, path_dir(found.id))
      assert_true(found.id.contains("ok.frost"))
    }
    ProbeFailed(message) => fail("unexpected probe failure: \{message}")
  }
  clean_cli_fixtures(base)
}

///|
async test "cli resolve_module covers every candidate outcome" {
  let base = ".frost_cli_test_resolve"
  clean_cli_fixtures(base)
  @fs.mkdir("\{base}/odd/odd.frost", recursive=true, allow_existing=true)
  @fs.mkdir("\{base}/empty", recursive=true, allow_existing=true)
  @fs.mkdir("\{base}/bad.frost", recursive=true, allow_existing=true)
  write_cli_fixture("\{base}/math.frost", "$answer = 42")
  write_cli_fixture("\{base}/pkg/pkg.frost", "$value = 1")
  match resolve_module(base, "./math") {
    ProbeFound(found) => assert_eq(found.source, "$answer = 42")
    ProbeFailed(message) => fail("unexpected failure: \{message}")
  }
  match resolve_module(base, "./pkg") {
    ProbeFound(found) => assert_eq(found.source, "$value = 1")
    ProbeFailed(message) => fail("unexpected failure: \{message}")
  }
  let file_not_regular = cli_resolve_failure(base, "./bad")
  assert_true(file_not_regular.contains("is not a regular file"))
  assert_true(file_not_regular.contains("bad.frost"))
  let dir_not_regular = cli_resolve_failure(base, "./odd")
  assert_true(dir_not_regular.contains("is not a regular file"))
  assert_true(dir_not_regular.contains("odd.frost"))
  let empty_dir = cli_resolve_failure(base, "./empty")
  assert_true(empty_dir.contains("has no `empty.frost` entry"))
  assert_true(empty_dir.contains("tried"))
  let missing = cli_resolve_failure(base, "./nope")
  assert_true(missing.has_prefix("cannot find module `./nope`: tried"))
  assert_true(missing.contains("\{base}/nope.frost`"))
  assert_true(missing.contains("\{base}/nope/nope.frost`"))
  assert_false(missing.contains("/./"))
  clean_cli_fixtures(base)
}

///|
async test "cli module preloading, loader and interpreter" {
  let base = ".frost_cli_test_load"
  clean_cli_fixtures(base)
  write_cli_fixture("\{base}/sub.frost", "$value = 8")
  write_cli_fixture("\{base}/mod.frost", "$sub = ./sub; $answer = 42")
  write_cli_fixture("\{base}/entry.frost", "$m = ./mod; $m.$answer")
  let table : ModuleTable = []
  let visited : Array[String] = []
  let source = "$m = ./mod; @{$m.$answer, $m.$sub.$value}"
  preload_source(base, source, table, visited)
  assert_eq(table.length(), 2)
  for entry in table {
    match entry.1 {
      @frost.ModuleLoaded(_) => ()
      @frost.ModuleFailed(message) =>
        fail("unexpected preload failure: \{message}")
    }
  }
  match module_table_get(table, module_key(base, "./mod")) {
    Some(@frost.ModuleLoaded(module_source)) =>
      assert_eq(module_source.source, "$sub = ./sub; $answer = 42")
    Some(@frost.ModuleFailed(message)) =>
      fail("unexpected module failure: \{message}")
    None => fail("expected the entry module to be preloaded")
  }
  assert_true(module_table_get(table, module_key(base, "./other")) is None)
  // A second pass skips already-known requests, and a broken source is
  // ignored rather than failing preloading.
  preload_source(base, source, table, visited)
  assert_eq(table.length(), 2)
  preload_source(base, "$x = ", table, visited)
  assert_eq(table.length(), 2)
  preload_source(base, "$x = ./missing; nil", table, visited)
  assert_eq(table.length(), 3)
  match module_table_get(table, module_key(base, "./missing")) {
    Some(@frost.ModuleFailed(message)) =>
      assert_true(message.has_prefix("cannot find module `./missing`: "))
    Some(@frost.ModuleLoaded(_)) => fail("expected the missing module to fail")
    None => fail("expected the missing module to be recorded")
  }
  let loader = make_module_loader(table)
  match loader(base, "./mod") {
    @frost.ModuleLoaded(module_source) =>
      assert_eq(module_source.source, "$sub = ./sub; $answer = 42")
    @frost.ModuleFailed(message) =>
      fail("unexpected loader failure: \{message}")
  }
  match loader(base, "./not-preloaded") {
    @frost.ModuleLoaded(_) => fail("expected an unloaded module to fail")
    @frost.ModuleFailed(message) =>
      assert_true(message.contains("the module was not preloaded"))
  }
  let interpreter = interpreter_for(base, table)
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{42, 8}")
  // CLI entry points run without printing when the program is silent.
  run_source_at(base, "$m = ./mod; $m.$answer", show_result=false)
  run_source_at(base, "nil", show_result=true)
  run_source("nil", show_result=false)
  run_file("\{base}/entry.frost")
  clean_cli_fixtures(base)
}

///|
async test "cli evaluation, display and output helpers" {
  let interpreter = @frost.Interpreter::new()
  match eval_capture(interpreter, "1 + 2") {
    (Some(value), message) => {
      assert_eq(message, "")
      assert_eq(display_result(interpreter, value), Some("3"))
    }
    (None, message) => fail("unexpected failure: \{message}")
  }
  match eval_capture(interpreter, "1 / 0") {
    (None, message) => assert_true(message.contains("division by zero"))
    (Some(_), _) => fail("expected division by zero")
  }
  flush_output(interpreter)
  assert_true(show_value(interpreter, @frost.Value::nil()))
  write_stdout("")
  write_stderr("")
  let failing = interpreter.eval_async("$bad = { str = 1 / 0 }; $bad") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_true(display_result(interpreter, failing) is None)
  assert_false(show_value(interpreter, failing))
}

///|
async test "cli check parses syntax and reports json and text outcomes" {
  let (report, ok) = check_outcome("1 + 2", json=true)
  assert_true(ok)
  assert_eq(report, "{\"ok\":true}")
  let (bad, ok2) = check_outcome("$x = ", json=true)
  assert_false(ok2)
  assert_true(bad.contains("\"ok\":false"))
  assert_true(bad.contains("\"kind\":\"syntax\""))
  assert_true(bad.contains("\"line\":1"))
  assert_true(bad.contains("\"column\":"))
  assert_true(bad.contains("\"message\":"))
  let (rendered, ok3) = check_outcome("$x = ", json=false)
  assert_false(ok3)
  assert_true(rendered.contains("syntax error: line 1"))
  assert_true(rendered.contains("$x = "))
  // Checking parses only: dividing by zero is a syntax-valid program.
  let (quiet, ok4) = check_outcome("1 / 0", json=false)
  assert_true(ok4)
  assert_eq(quiet, "")
  let json_stdin : Array[String] = ["--json", "-"]
  assert_true(parse_check_args(json_stdin[:]) is Some(("-", true, false)))
  let local_stdin : Array[String] = ["--json", "--no-modules", "-"]
  assert_true(parse_check_args(local_stdin[:]) is Some(("-", true, true)))
  let file_args : Array[String] = ["a.frost", "--no-modules"]
  assert_true(parse_check_args(file_args[:]) is Some(("a.frost", false, true)))
  let empty : Array[String] = []
  assert_true(parse_check_args(empty[:]) is None)
  let two_files : Array[String] = ["a.frost", "b.frost"]
  assert_true(parse_check_args(two_files[:]) is None)
  let help_flag : Array[String] = ["--help"]
  assert_true(parse_check_args(help_flag[:]) is None)
}

///|
async test "cli check follows modules and reports module failures" {
  let base = ".frost_cli_check_modules"
  clean_cli_fixtures(base)
  write_cli_fixture("\{base}/good.frost", "$v = 41;\n")
  write_cli_fixture("\{base}/bad.frost", "$x = ;\n")
  write_cli_fixture("\{base}/nested.frost", "$b = ./bad;\n")
  write_cli_fixture("\{base}/mod/mod.frost", "$v = 2;\n")

  // Valid file and directory modules pass with the regular check reports.
  let (json_ok, ok) = check_with_modules(
    base,
    "$m = ./good; $d = ./mod;",
    json=true,
  )
  assert_true(ok)
  assert_eq(json_ok, "{\"ok\":true}")
  let (quiet, ok2) = check_with_modules(base, "$m = ./good;", json=false)
  assert_true(ok2)
  assert_eq(quiet, "")

  // A syntax error in a nested module names the chain and the entry import
  // position in JSON, and renders module headers plus the module snippet in
  // text mode.
  let (bad_json, ok3) = check_with_modules(base, "$n = ./nested;", json=true)
  assert_false(ok3)
  assert_true(bad_json.contains("\"ok\":false"))
  assert_true(bad_json.contains("\"kind\":\"module\""))
  assert_true(bad_json.contains("\"line\":1"))
  assert_true(bad_json.contains("\"column\":6"))
  assert_true(bad_json.contains("cannot load module `./nested`"))
  assert_true(bad_json.contains("cannot load module `./bad`"))
  assert_true(bad_json.contains("syntax error: line 1, column 6"))
  let (bad_text, ok4) = check_with_modules(base, "$n = ./nested;", json=false)
  assert_false(ok4)
  assert_true(bad_text.contains("cannot load module `./nested`"))
  assert_true(bad_text.contains("in module `"))
  assert_true(bad_text.contains("syntax error: line 1, column 6"))
  assert_true(bad_text.contains("$x = ;"))

  // Missing modules report the loader message at the import expression.
  let (missing_json, ok5) = check_with_modules(
    base,
    "$m = ./missing;",
    json=true,
  )
  assert_false(ok5)
  assert_true(missing_json.contains("\"kind\":\"module\""))
  assert_true(missing_json.contains("cannot find module `./missing`"))
  let (missing_text, ok6) = check_with_modules(
    base,
    "$m = ./missing;",
    json=false,
  )
  assert_false(ok6)
  assert_true(
    missing_text.contains(
      "runtime error: line 1: cannot find module `./missing`",
    ),
  )

  // Circular module imports are reported instead of recursing forever.
  write_cli_fixture("\{base}/a.frost", "$b = ./b;\n")
  write_cli_fixture("\{base}/b.frost", "$a = ./a;\n")
  let (cycle_json, ok7) = check_with_modules(base, "$a = ./a;", json=true)
  assert_false(ok7)
  assert_true(cycle_json.contains("circular module import"))

  clean_cli_fixtures(base)
}

///|
async test "cli preloaded functions keep their module base" {
  let base = ".frost_cli_module_base"
  clean_cli_fixtures(base)
  write_cli_fixture("\{base}/sub/B.frost", "get_c($x) = ./C;\n")
  write_cli_fixture("\{base}/sub/C.frost", "41\n")
  let source = "$b = ./sub/B; $b.get_c(1)"
  let table : ModuleTable = []
  let visited : Array[String] = []
  preload_source(base, source, table, visited)
  let interpreter = interpreter_for(base, table)
  let (value, error_message) = eval_capture(interpreter, source)
  assert_true(error_message.is_empty())
  let displayed = match value {
    Some(result) => interpreter.display(result) catch { _ => "display failed" }
    None => "missing value"
  }
  assert_eq(displayed, "41")

  // A missing C resolves relative to B's directory, not the entry directory;
  // a C next to the entry file must not be picked up.
  write_cli_fixture("\{base}/C.frost", "99\n")
  @fs.remove("\{base}/sub/C.frost", allow_missing=true)
  let table2 : ModuleTable = []
  let visited2 : Array[String] = []
  preload_source(base, source, table2, visited2)
  let interpreter2 = interpreter_for(base, table2)
  let (_, error_message2) = eval_capture(interpreter2, source)
  assert_false(error_message2.is_empty())
  assert_true(error_message2.contains("cannot find module `./C`"))
  assert_true(error_message2.contains("C.frost"))
  assert_false(error_message2.contains("not preloaded"))
  clean_cli_fixtures(base)
}
