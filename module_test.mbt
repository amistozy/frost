// Blackbox tests for module path expressions and the host module loader.

///|
async fn module_run(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  let value = interpreter.eval_async(source)
  let output = interpreter.take_output()
  "\{output}=> \{interpreter.display(value)}"
}

///|
async fn module_runtime_error(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  let value = interpreter.eval_async(source) catch {
    @frost.RuntimeError(_, message, _) => return message
    @frost.ModuleError(_) as error => return error.message()
    error => fail("expected a runtime error, got \{error.message()}")
  }
  fail("expected a runtime error, got \{value.display()}")
}

///|
async fn module_render_error(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  let value = interpreter.eval_async(source) catch {
    error => return interpreter.render_error(error, source)
  }
  fail("expected an error, got \{value.display()}")
}

///|
async fn module_syntax_error(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    @frost.SyntaxError(_, _) as error => return error.message()
    @frost.RuntimeError(_, message, _) =>
      fail("expected a syntax error, got runtime: \{message}")
    @frost.ModuleError(_) => fail("expected a syntax error, got a module error")
  }
  fail("expected a syntax error, got \{value.display()}")
}

///|
async test "module path expressions load values and namespaces" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    match spec {
      "./math" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new(
            "math", ".", "$pi = 3; add($a, $b) = $a + $b",
          ),
        )
      "./num" =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("num", ".", "40 + 2"))
      "./vec" =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("vec", ".", "@{1, 2}"))
      "./data" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("data", ".", "@{1, 2}.{ $label = \"v\" }"),
        )
      _ => @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  // An env module is a namespace through ordinary dot access.
  assert_eq(
    module_run(interpreter, "$math = ./math; @{$math.$pi, $math.add(2, 3)}"),
    "=> @{3, 5}",
  )
  // An env pattern brings selected exports into the surrounding block.
  assert_eq(
    module_run(interpreter, "if! ./math is { $pi, &add }; @{$pi, add(1, 2)}"),
    "=> @{3, 3}",
  )
  // Module values are arbitrary values, not only envs.
  assert_eq(module_run(interpreter, "./num + 1"), "=> 43")
  assert_eq(module_run(interpreter, "$v = ./vec; $v.length"), "=> 2")
  assert_eq(module_run(interpreter, "@{1}.concat(./vec).length"), "=> 3")
  // A value module can still carry fields in its scope.
  assert_eq(
    module_run(interpreter, "$d = ./data; @{$d.length, $d.$label}"),
    "=> @{2, v}",
  )
  assert_eq(module_run(interpreter, "if! ./data is { $label }; $label"), "=> v")
  // A module binding persists in the interpreter's global frame across evals.
  assert_eq(module_run(interpreter, "$named = ./math"), "=> nil")
  assert_eq(module_run(interpreter, "$named.$pi"), "=> 3")
}

///|
async test "modules evaluate once and resolve relative to their own directory" {
  let seen : Array[String] = []
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    seen.push("\{base_dir}|\{spec}")
    if spec == "./init" && base_dir == "." {
      @frost.ModuleLoaded(
        @frost.ModuleSource::new("init", ".", "println(\"init\"); 7"),
      )
    } else if spec == "./outer" && base_dir == "." {
      @frost.ModuleLoaded(
        @frost.ModuleSource::new(
          "/mods/outer.frost", "/mods", "$inner = ./inner; $inner + 1",
        ),
      )
    } else if spec == "./inner" && base_dir == "/mods" {
      @frost.ModuleLoaded(
        @frost.ModuleSource::new("/mods/inner.frost", "/mods", "41"),
      )
    } else {
      @frost.ModuleFailed("cannot find module `\{spec}` from `\{base_dir}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  assert_eq(
    module_run(interpreter, "$a = ./init; $b = ./init; @{$a, $b}"),
    "init\n=> @{7, 7}",
  )
  assert_eq(module_run(interpreter, "$outer = ./outer; $outer"), "=> 42")
  assert_true(seen.contains(".|./init"))
  assert_true(seen.contains("/mods|./inner"))
}

///|
async test "module failures are runtime errors with their cause" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    match spec {
      "./bad" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("bad", ".", "$x = 1;\n$x / 0"),
        )
      "./lib" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("lib", ".", "$x = 1;\nfail($n) = $n / 0;"),
        )
      "./broken" =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("broken", ".", "1 + )"))
      "./a" =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("a", ".", "$b = ./b; $b"))
      "./b" =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("b", ".", "$a = ./a; $a"))
      _ => @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  let bad = module_runtime_error(interpreter, "./bad")
  assert_true(bad.contains("cannot load module `./bad`"))
  assert_true(bad.contains("division by zero"))
  let rendered = module_render_error(interpreter, "$m = ./bad;")
  assert_true(rendered.contains("in module `bad`"))
  assert_true(rendered.contains("  2 | $x / 0"))
  let called = module_render_error(interpreter, "$lib = ./lib; $lib.fail(3)")
  assert_true(called.contains("in module `lib`"))
  assert_true(called.contains("  2 | fail($n) = $n / 0;"))
  assert_true(called.contains("division by zero"))
  let broken = module_runtime_error(interpreter, "./broken")
  assert_true(broken.contains("cannot load module `./broken`"))
  assert_true(broken.contains("syntax error"))
  let cycle = module_runtime_error(interpreter, "./a")
  assert_true(cycle.contains("circular module import"))
  assert_true(cycle.contains("a"))
  assert_true(cycle.contains("b"))
  let missing = module_runtime_error(interpreter, "./missing")
  assert_true(missing.contains("cannot find module `./missing`"))
  let bare = @frost.Interpreter::new()
  let no_loader = module_runtime_error(bare, "./anything")
  assert_true(no_loader.contains("no module loader"))
}

///|
async test "a module frame is isolated from the caller" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    if spec == "./probe" {
      @frost.ModuleLoaded(
        @frost.ModuleSource::new("probe", ".", "$inside = 5; $x"),
      )
    } else {
      @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  assert_eq(
    module_run(interpreter, "$x = 99; $v = ./probe; @{$v, $inside, $x}"),
    "=> @{nil, nil, 99}",
  )
}

///|
async test "module path syntax and module_paths" {
  assert_true(
    module_syntax_error("./math.frost").contains("omit the `.frost` extension"),
  )
  assert_true(module_syntax_error("./math/").contains("do not end with `/`"))
  assert_true(module_syntax_error("./").contains("module path"))
  assert_true(module_syntax_error("./..").contains("module path"))
  assert_eq(
    @frost.module_paths("$a = ./one; if! ../two is { $x }; @{./sub/three}"),
    ["./one", "../two", "./sub/three"],
  )
  let locations = @frost.module_path_locations(
    "$a = ./one;\nif! ../two is { $x }; @{./sub/three}",
  )
  assert_eq(locations.length(), 3)
  assert_eq(locations[0].0, "./one")
  assert_eq(locations[0].1.line(), 1)
  assert_eq(locations[0].1.column(), 6)
  assert_eq(locations[1].0, "../two")
  assert_eq(locations[1].1.line(), 2)
  assert_eq(locations[1].1.column(), 5)
  assert_eq(locations[2].0, "./sub/three")
  assert_eq(locations[2].1.line(), 2)
  assert_eq(locations[2].1.column(), 25)
}

///|
async fn raised_module_error(
  interpreter : @frost.Interpreter,
  source : String,
) -> @frost.FrostError {
  let value = interpreter.eval_async(source) catch { error => return error }
  fail("expected an error, got \{value.display()}")
}

///|
async test "set_base_dir sets the entry directory and module paths work in tail position" {
  let seen : Array[String] = []
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    seen.push("\{base_dir}|\{spec}")
    if spec == "./num" {
      @frost.ModuleLoaded(@frost.ModuleSource::new("num", base_dir, "42"))
    } else {
      @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  interpreter.set_base_dir("/entry")
  assert_eq(module_run(interpreter, "./num"), "=> 42")
  assert_eq(seen, ["/entry|./num"])
  assert_eq(
    module_run(
      interpreter, "pick($flag) = if { $flag then ./num; true then 0 }; pick(true)",
    ),
    "=> 42",
  )
}

///|
async test "module incomplete source and rendered module errors" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    match spec {
      "./bad" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("bad", ".", "$x = 1;\n$x / 0"),
        )
      "./incomplete" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("incomplete", ".", "\"abc"),
        )
      _ => @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  let incomplete = module_runtime_error(interpreter, "./incomplete")
  assert_true(incomplete.contains("cannot load module `./incomplete`"))
  assert_true(incomplete.contains("unterminated string literal"))
  let error = raised_module_error(interpreter, "./bad")
  let rendered = error.render("ignored")
  assert_true(rendered.contains("division by zero"))
  assert_false(rendered.contains("ignored"))
}

///|
async test "module errors carry a call trace naming module call sites" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    if spec == "./chain" {
      @frost.ModuleLoaded(
        @frost.ModuleSource::new(
          "chain", ".", "inner($x) = 1 / $x;\nouter($x) = inner($x) + 1;",
        ),
      )
    } else {
      @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  let source = "$m = ./chain;\n$m.outer(0)"
  let value = interpreter.eval_async(source) catch {
    error => {
      let rendered = interpreter.render_error(error, source)
      assert_true(rendered.contains("runtime error: line 1: division by zero"))
      assert_true(rendered.contains("in module `chain`:"))
      assert_true(rendered.contains("call trace:"))
      assert_true(rendered.contains("  in inner (line 2 in module `chain`)"))
      assert_true(rendered.contains("  in outer (line 2)"))
      let attached = error.call_trace()
      assert_eq(attached.frames.map(frame => frame.name), ["inner", "outer"])
      assert_true(attached.frames[0].module_id is Some("chain"))
      assert_true(attached.frames[1].module_id is None)
      let trace = interpreter.last_trace()
      assert_eq(trace.frames.map(frame => frame.name), ["inner", "outer"])
      return
    }
  }
  fail("expected a module runtime error, got \{value.display()}")
}

///|
async test "structured module failures chain causes and preserve traces" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    match spec {
      "./outer" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("outer", ".", "$inner = ./inner; $inner"),
        )
      "./inner" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("inner", ".", "boom($x) = 1 / $x;\nboom(0)"),
        )
      "./syntax" =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("syntax", ".", "1 + )"))
      "./incomplete" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("incomplete", ".", "\"abc"),
        )
      _ => @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  let source = "$m = ./outer;"
  let error = raised_module_error(interpreter, source)
  guard error is @frost.ModuleError(outer_failure) else {
    fail("expected a module error, got \{error.message()}")
  }
  assert_eq(outer_failure.spec, "./outer")
  assert_eq(outer_failure.module_id, "outer")
  assert_eq(outer_failure.position.line(), 1)
  guard outer_failure.cause is @frost.ModuleError(inner_failure) else {
    fail("expected a nested module error")
  }
  assert_eq(inner_failure.spec, "./inner")
  assert_eq(inner_failure.module_id, "inner")
  assert_eq(inner_failure.position.line(), 1)
  assert_true(inner_failure.cause is @frost.RuntimeError(_, _, _))
  assert_true(
    error.message().contains("cannot load module `./outer` (`outer`)"),
  )
  assert_true(
    error.message().contains("cannot load module `./inner` (`inner`)"),
  )
  assert_true(error.message().contains("division by zero"))
  let rendered = interpreter.render_error(error, source)
  assert_true(
    rendered.contains("cannot load module `./outer` (`outer`) at line 1"),
  )
  assert_true(
    rendered.contains(
      "cannot load module `./inner` (`inner`) at line 1 in module `outer`",
    ),
  )
  assert_true(rendered.contains("runtime error: line 1: division by zero"))
  assert_true(rendered.contains("in module `inner`:"))
  assert_true(rendered.contains("  1 | boom($x) = 1 / $x;"))
  assert_true(rendered.contains("call trace:"))
  assert_true(rendered.contains("  in boom (line 2 in module `inner`)"))
  assert_false(
    rendered.contains(
      "cannot load module `./outer` (`outer`): cannot load module",
    ),
  )
  let trace = error.call_trace()
  assert_eq(trace.frames.map(frame => frame.name), ["boom"])
  assert_eq(trace.frames[0].position.line(), 2)
  assert_true(trace.frames[0].module_id is Some("inner"))
  let standalone = error.render(source)
  assert_true(
    standalone.contains("cannot load module `./outer` (`outer`) at line 1"),
  )
  assert_true(
    standalone.contains("cannot load module `./inner` (`inner`) at line 1"),
  )
  assert_true(standalone.contains("division by zero"))
  let syntax = raised_module_error(interpreter, "$s = ./syntax;")
  assert_true(syntax is @frost.ModuleError(_))
  let syntax_rendered = interpreter.render_error(syntax, "$s = ./syntax;")
  assert_true(
    syntax_rendered.contains(
      "cannot load module `./syntax` (`syntax`) at line 1",
    ),
  )
  assert_true(syntax_rendered.contains("syntax error: line 1"))
  assert_true(syntax_rendered.contains("in module `syntax`:"))
  assert_true(syntax_rendered.contains("  1 | 1 + )"))
  let incomplete = raised_module_error(interpreter, "$i = ./incomplete;")
  let incomplete_rendered = interpreter.render_error(
    incomplete, "$i = ./incomplete;",
  )
  assert_true(
    incomplete_rendered.contains(
      "cannot load module `./incomplete` (`incomplete`) at line 1",
    ),
  )
  assert_true(
    incomplete_rendered.contains(
      "syntax error: line 1, column 1: unterminated string literal",
    ),
  )
  assert_true(incomplete_rendered.contains("in module `incomplete`:"))
  assert_true(incomplete_rendered.contains("  1 | \"abc"))
  let missing = raised_module_error(interpreter, "$x = ./missing;")
  assert_true(missing is @frost.RuntimeError(_, _, _))
}

///|
async test "module paths in module functions use the defining module base" {
  let seen : Array[String] = []
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    seen.push("\{base_dir}|\{spec}")
    match (base_dir, spec) {
      ("/entry", "./sub/B") =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new("B", "/entry/sub", "get_c($x) = ./C;"),
        )
      ("/entry/sub", "./C") =>
        @frost.ModuleLoaded(@frost.ModuleSource::new("C", "/entry/sub", "41"))
      _ =>
        @frost.ModuleFailed("cannot find module `\{spec}` from `\{base_dir}`")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  interpreter.set_base_dir("/entry")
  let value = interpreter.eval_async("$b = ./sub/B; $b.get_c(1) + 1") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  let displayed = interpreter.display(value) catch {
    error => fail("unexpected display error: \{error.message()}")
  }
  assert_eq(displayed, "42")
  assert_eq(seen, ["/entry|./sub/B", "/entry/sub|./C"])
}
