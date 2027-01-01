// Whitebox tests for the lexer, parser, persistent map and immutable environment.

///|
/// The name an element writes, empty for the subject and index forms: the parser
/// tests read it back to say what a statement bound. A write under a dot names its
/// base, the way a name binding does.
fn bound_name(binding : Binding) -> String {
  match binding {
    BindName(name, _) => name
    BindPath(base, _, _) =>
      match base.expr {
        VarRef(name) => name
        _ => ""
      }
    BindSelf(_) | BindIndex(_, _) => ""
  }
}

///|
/// The value node of an element that writes one, a name or the subject. An index
/// entry writes an index and a value, and a write under a dot writes what the path
/// ends at, which its own tests read.
fn bound_value(binding : Binding) -> Node raise {
  match binding {
    BindName(_, value) | BindSelf(value) => value
    BindPath(_, _, PathWrite(value)) => value
    BindPath(_, _, _) => fail("this write under a dot writes more than a value")
    BindIndex(_, _) => fail("an index entry writes an index and a value")
  }
}

///|
/// The parameters of a lambda literal's desugared block, checking that the
/// literal became `{ call(params) = body }`.
fn lambda_params(node : Node) -> Array[Param] raise {
  guard node.expr is Block([Bind(BindName(name, function))]) else {
    fail("expected a desugared lambda block")
  }
  assert_eq(name, "&call")
  guard function.expr is FnLit(params, _) else {
    fail("expected the lambda's function")
  }
  params
}

///|
/// The three parts of a dot form, which is what every dot spelling that reads or
/// calls parses to.
fn form_parts(node : Node) -> (Node, Array[Node], Node) raise {
  guard node.expr is With(receiver, values, body) else {
    fail("expected a dot form")
  }
  (receiver, values, body)
}

///|
fn tokenize_error(source : String) -> String raise {
  let tokens = tokenize(source) catch {
    SyntaxError(_, _) as error => return error.message()
    RuntimeError(_, message, _) =>
      fail("expected a syntax error, got \{message}")
    ModuleError(_) => fail("expected a syntax error, got a module error")
  }
  fail("expected a lexer error, got \{tokens.length()} tokens")
}

///|
test "lexer positions and keywords" {
  let tokens = tokenize("x = 42;\n// comment\nx") catch {
    error => fail(error.message())
  }
  assert_eq(tokens.length(), 6)
  match tokens[0].kind {
    Ident(name) => assert_eq(name, "x")
    _ => fail("expected an identifier")
  }
  match tokens[1].kind {
    Eq => ()
    _ => fail("expected `=`")
  }
  match tokens[2].kind {
    Number(value) => assert_eq(value, 42.0)
    _ => fail("expected a number")
  }
  assert_eq(tokens[4].line, 3)
  match tokens[5].kind {
    Eof => ()
    _ => fail("expected end of input")
  }
  for word in ["let", "fn", "in", "while"] {
    let keyword = tokenize(word) catch { error => fail(error.message()) }
    match keyword[0].kind {
      Ident(name) => assert_eq(name, word)
      _ => fail("expected an ordinary identifier")
    }
  }
  let arrow = tokenize("x -> x") catch { error => fail(error.message()) }
  match arrow[1].kind {
    Arrow => ()
    _ => fail("expected `->`")
  }
}

///|
test "lexer string escapes" {
  let tokens = tokenize("\"a\\nb\\t\\\\\\\"\"") catch {
    error => fail(error.message())
  }
  match tokens[0].kind {
    Str(text) => assert_eq(text, "a\nb\t\\\"")
    _ => fail("expected a string")
  }
}

///|
test "lexer rejects unknown escapes" {
  let message = tokenize_error("\"\\q\"")
  assert_true(message.contains("unknown escape sequence"))
  assert_true(message.contains("column 2"))
}

///|
test "parser precedence shape" {
  let program = parse_program("1 + 2 * 3") catch {
    error => fail(error.message())
  }
  match program[0] {
    Eval(node) =>
      match node.expr {
        Binary(BinOp::Add, _, right) =>
          match right.expr {
            Binary(BinOp::Mul, _, _) => ()
            _ => fail("expected multiplication on the right")
          }
        _ => fail("expected addition at the root")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
}

///|
test "function definitions become bindings" {
  let program = parse_program("add($a, $b) = $a + $b") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(binding) => {
      assert_eq(bound_name(binding), "&add")
      match bound_value(binding).expr {
        FnLit(params, _) =>
          assert_eq(params.map(param => param.name), ["$a", "$b"])
        _ => fail("expected a function literal")
      }
    }
    BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
    Eval(_) => fail("expected a binding")
  }
}

///|
test "a call statement is not a function definition" {
  let program = parse_program("f($a)") catch { error => fail(error.message()) }
  match program[0] {
    Eval(node) =>
      match node.expr {
        Call(_, _) => ()
        _ => fail("expected a call expression")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a call expression statement")
  }
}

///|
test "a block argument is a value while a trailing block is a lambda" {
  let block_argument = parse_program("f({ 1 })") catch {
    error => fail(error.message())
  }
  match block_argument[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 1)
          match arguments[0].value.expr {
            Block(_) => ()
            _ => fail("expected an ordinary block value")
          }
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a call")
  }
  let trailing = parse_program("f(1) { 2 }") catch {
    error => fail(error.message())
  }
  match trailing[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 2)
          assert_eq(lambda_params(arguments[1].value).length(), 0)
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a call")
  }
  let no_parens = parse_program("f { 2 }") catch {
    error => fail(error.message())
  }
  match no_parens[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 1)
          assert_eq(lambda_params(arguments[0].value).length(), 0)
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a call")
  }
  let block_value = parse_program("x = { 1 }") catch {
    error => fail(error.message())
  }
  match block_value[0] {
    Bind(binding) =>
      match bound_value(binding).expr {
        FnLit(params, body) => {
          assert_eq(params.length(), 0)
          assert_true(body.expr is Block(_))
        }
        _ => fail("expected a definition whose body is a block")
      }
    BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
    Eval(_) => fail("expected a binding")
  }
}

///|
test "parameterized lambdas and multiple trailing lambdas parse" {
  let lambda_value = parse_program("&inc = { $x -> $x + 1 }") catch {
    error => fail(error.message())
  }
  match lambda_value[0] {
    Bind(binding) =>
      assert_eq(lambda_params(bound_value(binding)).map(param => param.name), [
        "$x",
      ])
    BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
    Eval(_) => fail("expected a binding")
  }
  let multiple = parse_program("f { 1 } { 2 }") catch {
    error => fail(error.message())
  }
  match multiple[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 2)
          assert_eq(lambda_params(arguments[0].value).length(), 0)
          assert_eq(lambda_params(arguments[1].value).length(), 0)
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a call")
  }
  let parameterized = parse_program("f { $x -> $x } { $y, $z -> $y }") catch {
    error => fail(error.message())
  }
  match parameterized[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 2)
          assert_eq(
            lambda_params(arguments[0].value).map(param => param.name),
            ["$x"],
          )
          assert_eq(
            lambda_params(arguments[1].value).map(param => param.name),
            ["$y", "$z"],
          )
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a call")
  }
  let zero_params = parse_program("&thunk = { -> 1 }") catch {
    error => fail(error.message())
  }
  match zero_params[0] {
    Bind(binding) => assert_eq(lambda_params(bound_value(binding)).length(), 0)
    BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
    Eval(_) => fail("expected a binding")
  }
}

///|
test "a block holds binding and expression statements" {
  let program = parse_program("{ $x = 1; $x + 1 }") catch {
    error => fail(error.message())
  }
  match program[0] {
    Eval(node) =>
      match node.expr {
        Block(statements) => {
          assert_eq(statements.length(), 2)
          match statements[0] {
            Bind(binding) => assert_eq(bound_name(binding), "$x")
            BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
              fail("expected a single binding")
            Eval(_) => fail("expected a binding statement")
          }
          match statements[1] {
            Eval(expression) =>
              match expression.expr {
                Binary(BinOp::Add, _, _) => ()
                _ => fail("expected the block result expression")
              }
            Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
              fail("expected an expression statement")
          }
        }
        _ => fail("expected a block")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
}

///|
test "top level $x = 1; $x + 1 is a binding then an expression" {
  let program = parse_program("$x = 1; $x + 1") catch {
    error => fail(error.message())
  }
  assert_eq(program.length(), 2)
  match program[0] {
    Bind(binding) => assert_eq(bound_name(binding), "$x")
    BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
    Eval(_) => fail("expected a top level binding")
  }
  match program[1] {
    Eval(_) => ()
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression")
  }
}

///|
/// The syntax error message for input that ends before a construct is complete.
fn incomplete_message(source : String) -> String raise {
  let program = parse_program(source) catch {
    SyntaxError(_, message) => return message
    error => fail("expected a syntax error, got \{error.message()}")
  }
  fail("expected a syntax error, got \{program.length()} statements")
}

///|
test "top level statements are separated by semicolons" {
  let program = parse_program("f = 1; f") catch {
    error => fail(error.message())
  }
  assert_eq(program.length(), 2)
}

///|
test "parser reports unfinished input as a syntax error" {
  let message = incomplete_message("(1 + 2")
  assert_true(message.contains("end of input"))
}

///|
test "persistent vector operations" {
  let empty : @vector.Vector[Value] = @vector.empty()
  let items = @vector.from_array([
    Value::number(1.0),
    Value::number(2.0),
    Value::number(3.0),
  ])
  assert_eq(items.length(), 3)
  assert_eq(Value::vector(items).display(), "@{1, 2, 3}")
  assert_true(items.get(1) is Some(value) && value.display() == "2")
  assert_true(items.get(3) is None)
  let appended = items.concat(@vector.from_array([Value::number(4.0)]))
  assert_eq(Value::vector(appended).display(), "@{1, 2, 3, 4}")
  assert_eq(Value::vector(items.rev()).display(), "@{3, 2, 1}")
  assert_eq(Value::vector(empty).display(), "@{}")
  // Persistence: extending a vector leaves the receiver alone.
  let pushed = items.push(Value::number(4.0))
  assert_eq(items.length(), 3)
  assert_eq(pushed.length(), 4)
}

///|
test "persistent map stress" {
  let mut map = @sorted_map.SortedMap::empty()
  let mut index = 0
  while index < 1000 {
    let key = index * 37 % 1000
    map = map.insert(
      key_text(Value::number(key.to_double())),
      Value::number(key.to_double()),
    )
    index += 1
  }
  assert_eq(map.length(), 1000)
  // A map is persistent: binding into it leaves the receiver alone.
  let extended = map.insert(
    key_text(Value::number(1000.0)),
    Value::number(1000.0),
  )
  assert_eq(map.length(), 1000)
  assert_eq(extended.length(), 1001)
  index = 0
  while index < 1000 {
    if map.get(key_text(Value::number(index.to_double()))) is Some(value) {
      assert_eq(value.display(), index.to_string())
    } else {
      fail("missing key \{index}")
    }
    index += 1
  }
  index = 0
  while index < 1000 {
    if index % 2 == 0 {
      map = map.remove(key_text(Value::number(index.to_double())))
    }
    index += 1
  }
  assert_eq(map.length(), 500)
  let entries = map.to_array()
  assert_eq(entries[0].0, "1")
  assert_eq(entries[499].0, "999")
  if map.get("2") is Some(_) {
    fail("key 2 should have been removed")
  }
}

///|
test "map keys are strings" {
  // A key of another type is rendered the way `str` renders it, so a number
  // and its text form name one entry, and so do two collections that print
  // alike.
  let mut map : @sorted_map.SortedMap[String, Value] = @sorted_map.SortedMap::empty()
  map = map.insert(key_text(Value::number(1.0)), Value::string("number"))
  map = map.insert(key_text(Value::string("1")), Value::string("text"))
  map = map.insert(key_text(Value::boolean(true)), Value::string("yes"))
  map = map.insert(key_text(Value::nil()), Value::string("nothing"))
  assert_eq(map.length(), 3)
  if map.get("1") is Some(value) {
    assert_eq(value.display(), "text")
  } else {
    fail("1 and \"1\" must name the same entry")
  }
  // Keys use the standard library's string order — shorter strings first,
  // then code unit — so "1" and "2" precede "10".
  let mut ordered : @sorted_map.SortedMap[String, Value] = @sorted_map.SortedMap::empty()
  ordered = ordered.insert("2", Value::number(2.0))
  ordered = ordered.insert("10", Value::number(10.0))
  ordered = ordered.insert("1", Value::number(1.0))
  assert_eq(ordered.keys().collect(), ["1", "2", "10"])
  // A key is written as it is, so a key with a space keeps it.
  let spaced : @sorted_map.SortedMap[String, Value] = @sorted_map.SortedMap::empty()
  assert_eq(
    Value::map(spaced.insert("a b", Value::number(1.0))).display(),
    "#{a b: 1}",
  )
}

///|
test "environment is an immutable persistent map" {
  let empty = Env::new(@sorted_map.SortedMap::empty(), Value::nil())
  let one = empty.bind("x", Value::number(1.0))
  if empty.lookup("x") is Some(_) {
    fail("binding into a new environment must not change the old one")
  }
  if one.lookup("x") is Some(value) {
    assert_eq(value.display(), "1")
  } else {
    fail("expected x in the extended environment")
  }
  let two = one.bind("x", Value::number(2.0))
  if one.lookup("x") is Some(value) {
    assert_eq(value.display(), "1")
  } else {
    fail("shadowing must leave the previous environment intact")
  }
  if two.lookup("x") is Some(value) {
    assert_eq(value.display(), "2")
  } else {
    fail("expected the shadowing binding")
  }
  let both = two.bind("y", Value::number(3.0))
  if both.lookup("x") is Some(value) {
    assert_eq(value.display(), "2")
  } else {
    fail("expected x to remain")
  }
  if both.lookup("y") is Some(value) {
    assert_eq(value.display(), "3")
  } else {
    fail("expected y")
  }
  if empty.lookup("missing") is Some(_) {
    fail("unexpected binding")
  }
  // `root` takes a whole table, which one build turns into an environment.
  let built = Env::new(
    @sorted_map.from_iter(
      [("b", Value::number(2.0)), ("a", Value::number(1.0))].iter(),
    ),
    Value::nil(),
  )
  if built.lookup("a") is Some(value) {
    assert_eq(value.display(), "1")
  } else {
    fail("expected a")
  }
  if built.lookup("b") is Some(value) {
    assert_eq(value.display(), "2")
  } else {
    fail("expected b")
  }
}

///|
test "a binding list parses into one statement" {
  let program = parse_program("$a = 1, $b = 2") catch {
    error => fail(error.message())
  }
  assert_eq(program.length(), 1)
  match program[0] {
    BindMany(bindings) => {
      assert_eq(bindings.length(), 2)
      assert_eq(bound_name(bindings[0]), "$a")
      assert_eq(bound_name(bindings[1]), "$b")
    }
    Bind(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding list")
  }
  let single = parse_program("$a = 1") catch { error => fail(error.message()) }
  match single[0] {
    Bind(binding) => assert_eq(bound_name(binding), "$a")
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
  }
}

///|
test "a binding list may hold function definitions" {
  let program = parse_program("f($x) = $x * 2, $y = 1") catch {
    error => fail(error.message())
  }
  match program[0] {
    BindMany(bindings) => {
      assert_eq(bindings.length(), 2)
      assert_eq(bound_name(bindings[0]), "&f")
      match bound_value(bindings[0]).expr {
        FnLit(params, _) => assert_eq(params.map(param => param.name), ["$x"])
        _ => fail("expected a function value")
      }
      assert_eq(bound_name(bindings[1]), "$y")
    }
    Bind(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding list")
  }
  // A single function definition stays a plain Bind statement.
  let single = parse_program("f = 1") catch { error => fail(error.message()) }
  match single[0] {
    Bind(binding) => assert_eq(bound_name(binding), "&f")
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a single binding")
  }
}

///|
test "a dot call parses as a form with its arguments hoisted" {
  let program = parse_program("@{1}.map($f)") catch {
    error => fail(error.message())
  }
  match program[0] {
    Eval(node) => {
      let (receiver, values, body) = form_parts(node)
      assert_eq(values.length(), 1)
      match receiver.expr {
        VectorLit(_) => ()
        _ => fail("expected a vector receiver")
      }
      match body.expr {
        Call(name, arguments) => {
          assert_eq(name, "&map")
          assert_eq(arguments.length(), 1)
          assert_true(arguments[0].value.expr is Prepared(0))
        }
        _ => fail("expected a call body")
      }
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // `1.` is an unfinished dot form, so it reports a syntax error.
  assert_true(incomplete_message("1.").contains("after `.`"))
}

///|
test "vector iteration yields elements in order" {
  let items = @vector.from_array([
    Value::number(1.0),
    Value::number(2.0),
    Value::number(3.0),
  ])
  assert_eq(items.iter().count(), 3)
  assert_eq(items.iter().collect().map(value => value.display()), [
    "1", "2", "3",
  ])
  assert_true(items.contains(Value::number(2.0)))
  assert_false(items.contains(Value::number(4.0)))
  let empty : @vector.Vector[Value] = @vector.empty()
  assert_eq(empty.iter().count(), 0)
}

///|
test "a definition with defaults parses into a parameter list" {
  let program = parse_program("f($a, $b = 1) = $a + $b") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(binding) =>
      match bound_value(binding).expr {
        FnLit(params, _) => {
          assert_eq(params.length(), 2)
          assert_eq(params[0].name, "$a")
          assert_true(params[0].default is None)
          assert_eq(params[1].name, "$b")
          assert_true(params[1].default is Some(_))
        }
        _ => fail("expected a function value")
      }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
}

///|
test "the dollar operator desugars to a call" {
  let program = parse_program("f $ x + 1") catch {
    error => fail(error.message())
  }
  match program[0] {
    Eval(node) =>
      match node.expr {
        Call(name, arguments) => {
          assert_eq(name, "&f")
          assert_eq(arguments.length(), 1)
          assert_true(arguments[0].value.expr is Binary(BinOp::Add, _, _))
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
}

///|
/// Lower `source` as a whole program.
fn core_program(source : String) -> CoreNode raise {
  let program = parse_program(source) catch { error => fail(error.message()) }
  lower_program(program)
}

///|
/// Lower `source` and return its final expression.
fn core_expression(source : String) -> CoreNode raise {
  guard core_program(source).core is CPrepare(inputs, { core: CEnvValue, .. }) else {
    fail("expected an expression statement in \{source}")
  }
  guard inputs.length() == 1 else {
    fail("expected one program answer in \{source}")
  }
  inputs[0]
}

///|
/// Lower the first statement of `source` and return its call, failing when it
/// is anything else.
fn lowered_call(source : String) -> (String, Array[Arg[CoreNode]]) raise {
  let node = core_expression(source)
  match node.core {
    CCall(name, arguments) => (name, arguments)
    _ => fail("expected a call in \{source}")
  }
}

///|
test "the three call spellings lower to one core call" {
  let (plain_name, plain_arguments) = lowered_call("f($a)")
  let (dollar_name, dollar_arguments) = lowered_call("f $ $a")
  assert_eq(plain_name, "&f")
  assert_eq(dollar_name, "&f")
  assert_eq(plain_arguments.map(argument => argument.name), [None])
  assert_eq(dollar_arguments.map(argument => argument.name), [None])
  // The two name spellings agree on their argument values.
  for arguments in [plain_arguments, dollar_arguments] {
    match arguments[0].value.core {
      CVarRef(argument) => assert_eq(argument, "$a")
      _ => fail("expected the argument to lower to a variable reference")
    }
  }
  // A dot call is a form: the name is read inside the frame the receiver opens,
  // and the argument travels as one of the values the form evaluated first.
  let dotted = core_expression("$x.f($a)")
  guard dotted.core is CWith(receiver, values, body) else {
    fail("expected a dot form")
  }
  assert_eq(values.length(), 1)
  match values[0].core {
    CVarRef(argument) => assert_eq(argument, "$a")
    _ => fail("expected the argument to lower to a variable reference")
  }
  match receiver.core {
    CVarRef(name) => assert_eq(name, "$x")
    _ => fail("expected the receiver to lower to a variable reference")
  }
  guard body.core is CCall(name, arguments) else {
    fail("expected a call body")
  }
  assert_eq(name, "&f")
  assert_eq(arguments.length(), 1)
  assert_true(arguments[0].value.core is CPrepared(0))
}

///|
test "lowering keeps argument names, order and source lines" {
  let (_, named) = lowered_call("f($b = 1, $a)")
  assert_eq(named.map(argument => argument.name), [Some("$b"), None])
  // A dot call keeps the names it wrote, on the values the form hoisted.
  let dotted = core_expression("$x.f($y = 1)")
  guard dotted.core is CWith(_, values, body) else {
    fail("expected a dot form")
  }
  assert_eq(values.length(), 1)
  guard body.core is CCall(_, arguments) else { fail("expected a call body") }
  assert_eq(arguments.map(argument => argument.name), [Some("$y")])
  // `foo($a) $ $b` appends one more positional argument to the same call.
  let (_, appended) = lowered_call("foo($a) $ $b")
  assert_eq(appended.map(argument => argument.name), [None, None])
  match appended[1].value.core {
    CVarRef(name) => assert_eq(name, "$b")
    _ => fail("expected the appended argument")
  }
  // A call keeps the line it started on.
  let node = core_expression("\n\nf(1)")
  assert_eq(node.pos.line(), 3)
}

///|
test "a binding list lowers into one core statement" {
  let program = parse_program("$a = 1, f($x) = $x + 1") catch {
    error => fail(error.message())
  }
  guard lower_program(program).core is CPrepare(inputs, applied) else {
    fail("expected one lowered binding list")
  }
  assert_eq(inputs.length(), 2)
  match inputs[0].core {
    CNumberLit(value) =>
      match value.payload {
        PNumber(number) => assert_eq(number, 1.0)
        _ => fail("expected a number")
      }
    _ => fail("expected a number")
  }
  match inputs[1].core {
    CFnLit(params, _) => assert_eq(params.map(param => param.name), ["$x"])
    _ => fail("expected a function literal")
  }
  guard applied.core is CLet(Some(first), first_read, rest) else {
    fail("expected the first binding")
  }
  assert_eq(first, "$a")
  assert_true(first_read.core is CPrepared(-2))
  guard rest.core is CLet(Some(second), second_read, answer) else {
    fail("expected the second binding")
  }
  assert_eq(second, "&f")
  assert_true(second_read.core is CPrepared(-1))
  guard answer.core is CPrepare(answer_inputs, marked) else {
    fail("expected the program answer")
  }
  assert_eq(answer_inputs.length(), 1)
  assert_true(answer_inputs[0].core is CNilLit)
  assert_true(marked.core is CEnvValue)
}

///|
test "an expression statement lowers to a nameless let" {
  let program = parse_program("1; 2") catch { error => fail(error.message()) }
  guard lower_program(program).core is CLet(None, first, answer) else {
    fail("expected a discarded expression before the answer")
  }
  assert_true(first.core is CNumberLit(_))
  guard answer.core is CPrepare(inputs, { core: CEnvValue, .. }) else {
    fail("expected the program answer")
  }
  assert_eq(inputs.length(), 1)
  assert_true(inputs[0].core is CNumberLit(_))
}

///|
test "a node keeps the line and column it starts at" {
  let program = parse_program("  42") catch { error => fail(error.message()) }
  match program[0] {
    Eval(node) => assert_eq(node.pos.column(), 3)
    _ => fail("expected an expression statement")
  }
  // A binary expression is anchored at its operator, which is what an operator
  // error points at.
  let sum = parse_program("1 + 2 * 3") catch { error => fail(error.message()) }
  match sum[0] {
    Eval(node) =>
      match node.expr {
        Binary(BinOp::Add, _, _) => assert_eq(node.pos.column(), 3)
        _ => fail("expected addition at the root")
      }
    _ => fail("expected an expression statement")
  }
}

///|
fn syntax_message(source : String) -> String raise {
  let program = parse_program(source) catch {
    SyntaxError(_, message) => return message
    RuntimeError(_, message, _) =>
      fail("expected a syntax error, got \{message}")
    ModuleError(_) => fail("expected a syntax error, got a module error")
  }
  fail("expected a syntax error, got \{program.length()} statements")
}

///|
test "a dot block switches the subject" {
  let inner_table = @sorted_map.from_iter([("x", Value::number(1.0))].iter())
  let inner = Env::new(inner_table, Value::env(inner_table))
  let outer = Env::new(@sorted_map.SortedMap::empty(), Value::nil())
    .bind("x", Value::number(2.0))
    .bind("y", Value::number(3.0))
  let frame = {
    own: @sorted_map.SortedMap::empty(),
    bindings: inner.bindings,
    ambient: outer.bound_table(),
    subject: inner.subject,
    prepare: inner.prepare,
  }
  // The subject wins; the ambient is only reached explicitly.
  assert_eq(frame.lookup("x").unwrap().display(), "1")
  assert_true(frame.lookup("y") is None)
  assert_eq(frame.lookup_ambient("y").unwrap().display(), "3")
  // Binding keeps the ambient out of normal lookup too.
  let extended = frame.bind("z", Value::number(4.0))
  assert_true(extended.lookup("y") is None)
  assert_eq(extended.lookup_ambient("y").unwrap().display(), "3")
  assert_eq(extended.lookup("z").unwrap().display(), "4")
  assert_eq(extended.own.get("z").unwrap().display(), "4")
  // The value form keeps the contents out of sight.
  let value = Value::env(frame.bindings)
  assert_eq(value.display(), "<env>")
  assert_eq(value.type_name(), "env")
  assert_eq(key_text(value), "<env>")
  // Reading the subject answers a frame's own environment when the subject is an
  // env, and the value itself otherwise.
  let env_subject = frame.bind("z", Value::number(4.0)).subject_value()
  match env_subject.payload {
    PScope =>
      if env_subject.scope is Some(table) {
        assert_eq(table.get("z").unwrap().display(), "4")
      } else {
        fail("an env subject should read the frame's environment")
      }
    _ => fail("an env subject should read the frame's environment")
  }
  let value_subject = Env::new(
    @sorted_map.SortedMap::empty(),
    Value::number(7.0),
  )
  match value_subject.subject_value().payload {
    PNumber(number) => assert_eq(number, 7.0)
    _ => fail("a value subject should read the value")
  }
}

///|
test "every dot spelling parses as the same form" {
  // `$xs.rev` is a call with no arguments; the name is read in the frame.
  let call = parse_program("$xs.rev") catch { error => fail(error.message()) }
  match call[0] {
    Eval(node) => {
      let (receiver, values, body) = form_parts(node)
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is VarRef("$xs"))
      match body.expr {
        Call(name, arguments) => {
          assert_eq(name, "&rev")
          assert_eq(arguments.length(), 0)
        }
        _ => fail("expected a call body")
      }
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // `$e.$x` reads the name in the frame the receiver opens.
  let field = parse_program("$e.$x") catch { error => fail(error.message()) }
  match field[0] {
    Eval(node) => {
      let (_, values, body) = form_parts(node)
      assert_eq(values.length(), 0)
      assert_true(body.expr is VarRef("$x"))
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // A trailing block becomes the last argument of a call.
  let trailing = parse_program("$xs.map { $x -> $x }") catch {
    error => fail(error.message())
  }
  match trailing[0] {
    Eval(node) => {
      let (_, values, body) = form_parts(node)
      assert_eq(values.length(), 1)
      match body.expr {
        Call(name, arguments) => {
          assert_eq(name, "&map")
          assert_eq(arguments.length(), 1)
          assert_true(arguments[0].value.expr is Prepared(0))
        }
        _ => fail("expected a call body")
      }
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  let dot_block = parse_program("$e.{ $x }") catch {
    error => fail(error.message())
  }
  match dot_block[0] {
    Eval(node) => {
      let (receiver, values, body) = form_parts(node)
      assert_eq(values.length(), 0)
      match receiver.expr {
        VarRef(name) => assert_eq(name, "$e")
        _ => fail("expected the receiver")
      }
      match body.expr {
        Block(statements) => assert_eq(statements.length(), 1)
        _ => fail("expected a block body")
      }
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  let dot_lambda = parse_program("$e.{ $x -> $x }") catch {
    error => fail(error.message())
  }
  match dot_lambda[0] {
    Eval(node) => {
      let (receiver, values, body) = form_parts(node)
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is VarRef("$e"))
      assert_eq(lambda_params(body).map(param => param.name), ["$x"])
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
}

///|
test "a dot binding parses as the name rebound by one dot form" {
  let parsed = parse_program("$xs .= push(42)") catch {
    error => fail(error.message())
  }
  match parsed[0] {
    Bind(binding) => {
      assert_eq(bound_name(binding), "$xs")
      let (receiver, values, body) = form_parts(bound_value(binding))
      assert_true(receiver.expr is VarRef("$xs"))
      assert_eq(values.length(), 1)
      match body.expr {
        Call(name, arguments) => {
          assert_eq(name, "&push")
          assert_eq(arguments.length(), 1)
          assert_true(arguments[0].value.expr is Prepared(0))
        }
        _ => fail("expected a call body")
      }
    }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
  // The tail continues like any postfix chain, one form per dot.
  let chained = parse_program("$xs .= take(2).rev") catch {
    error => fail(error.message())
  }
  match chained[0] {
    Bind(binding) => {
      let (receiver, values, body) = form_parts(bound_value(binding))
      assert_eq(values.length(), 0)
      match body.expr {
        Call(name, _) => assert_eq(name, "&rev")
        _ => fail("expected the outer call")
      }
      let (receiver, values, inner) = form_parts(receiver)
      assert_true(receiver.expr is VarRef("$xs"))
      assert_eq(values.length(), 1)
      match inner.expr {
        Call(name, _) => assert_eq(name, "&take")
        _ => fail("expected the inner call")
      }
    }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
  // A block tail is the dot block form, and a name tail a name read.
  let block = parse_program("$e .= { $y = 2 }") catch {
    error => fail(error.message())
  }
  match block[0] {
    Bind(binding) => {
      let (receiver, values, body) = form_parts(bound_value(binding))
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is VarRef("$e"))
      assert_true(body.expr is Block(_))
    }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
  let field = parse_program("$e .= $x") catch { error => fail(error.message()) }
  match field[0] {
    Bind(binding) => {
      let (_, _, body) = form_parts(bound_value(binding))
      assert_true(body.expr is VarRef("$x"))
    }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
  // A dot binding is a statement form: the left side has to be a name, `self`
  // or a path.
  assert_true(syntax_message("x .= rev").contains("takes a name"))
  assert_true(syntax_message("$x .= 1").contains("expected a name after `.=`"))
}

///|
/// The operator an augmented binding desugars to, read back from `$x op= 1`.
fn augmented_op(source : String) -> String raise {
  let program = parse_program(source) catch { error => fail(error.message()) }
  match program[0] {
    Bind(binding) =>
      match bound_value(binding).expr {
        Binary(op, _, _) => op.symbol()
        _ => fail("expected the sugar to become a binary expression")
      }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
}

///|
test "an augmented binding desugars to `$x = $x op value`" {
  assert_eq(augmented_op("&x += 1"), "+")
  assert_eq(augmented_op("$x += 1"), "+")
  assert_eq(augmented_op("$x -= 1"), "-")
  assert_eq(augmented_op("$x *= 1"), "*")
  assert_eq(augmented_op("$x /= 1"), "/")
  assert_eq(augmented_op("$x %= 1"), "%")
  let program = parse_program("$x += 1 + 2") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(binding) => {
      assert_eq(bound_name(binding), "$x")
      // The binary node carries the `op=` position, so a failing operation
      // points at the operator the way `$x + (1 + 2)` would.
      assert_eq(bound_value(binding).pos.column(), 4)
      match bound_value(binding).expr {
        Binary(BinOp::Add, target, value) => {
          match target.expr {
            VarRef(name) => assert_eq(name, "$x")
            _ => fail("expected the target to be the name `$x`")
          }
          // The value is one expression: `$x + (1 + 2)`, not `($x + 1) + 2`.
          assert_true(value.expr is Binary(BinOp::Add, _, _))
        }
        _ => fail("expected an addition")
      }
    }
    BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding")
  }
  assert_true(syntax_message("1.$x += 1").contains("takes a name"))
  assert_true(syntax_message("1 += 2").contains("takes a name"))
  assert_true(syntax_message("f($a) = $a; f(1) += 1").contains("takes a name"))
  // `+=` is one token: a spaced `+ =` stays the old error.
  assert_true(syntax_message("$x + = 1").contains("expected an expression"))
}

///|
test "UCS and pattern words are reserved tokens" {
  let tokens = tokenize("is and then as with") catch {
    error => fail(error.message())
  }
  let expected : Array[TokenKind] = [
    TokenKind::Is,
    TokenKind::And,
    TokenKind::Then,
    TokenKind::As,
    TokenKind::With,
  ]
  assert_eq(tokens.length(), expected.length() + 1)
  for index in 0..<expected.length() {
    assert_true(tokens[index].kind.is_same(expected[index]))
  }
  // Names with a sigil are still ordinary names.
  let named = tokenize("$is &is") catch { error => fail(error.message()) }
  assert_true(named[0].kind is DollarName("is"))
  assert_true(named[1].kind is AmpName("is"))
}

///|
test "the lexer reads exponent notation" {
  let tokens = tokenize("1e3 1E3 1e+3 1e-3 2.5e2 0.5") catch {
    error => fail(error.message())
  }
  let numbers : Array[Double] = []
  for token in tokens {
    match token.kind {
      Number(value) => numbers.push(value)
      Eof => ()
      _ => fail("expected a number")
    }
  }
  assert_eq(numbers, [1000.0, 1000.0, 1000.0, 0.001, 250.0, 0.5])
}

///|
test "the lexer reads a carriage return and an escaped quote" {
  let tokens = tokenize("\"\\r\\'\"") catch { error => fail(error.message()) }
  match tokens[0].kind {
    Str(text) => assert_eq(text, "\r'")
    _ => fail("expected a string")
  }
}

///|
test "a string literal cannot hold a raw newline" {
  assert_true(syntax_message("\"a\nb\"").contains("use `\\n` for a newline"))
  // A backslash that ends the input leaves the literal unfinished.
  assert_true(
    incomplete_message("\"abc\\").contains("unterminated string literal"),
  )
}

///|
test "the lexer rejects punctuation that starts nothing" {
  assert_true(
    tokenize_error("#").contains("expected `#{` to start a map literal"),
  )
  assert_true(
    tokenize_error("1 @ 2").contains("expected `@{` to start a vector literal"),
  )
}

///|
test "punctuation tokens match themselves and nothing else" {
  let kinds : Array[TokenKind] = [
    TokenKind::If,
    TokenKind::Else,
    TokenKind::Is,
    TokenKind::And,
    TokenKind::Then,
    TokenKind::As,
    TokenKind::With,
    TokenKind::True,
    TokenKind::False,
    TokenKind::Nil,
    TokenKind::LParen,
    TokenKind::RParen,
    TokenKind::LBrace,
    TokenKind::RBrace,
    TokenKind::LBracket,
    TokenKind::RBracket,
    TokenKind::HashBrace,
    TokenKind::Comma,
    TokenKind::Semicolon,
    TokenKind::Colon,
    TokenKind::Dot,
    TokenKind::Plus,
    TokenKind::Minus,
    TokenKind::Star,
    TokenKind::Slash,
    TokenKind::Percent,
    TokenKind::Eq,
    TokenKind::EqEq,
    TokenKind::NotEq,
    TokenKind::Lt,
    TokenKind::Le,
    TokenKind::Gt,
    TokenKind::Ge,
    TokenKind::AndAnd,
    TokenKind::OrOr,
    TokenKind::Pipe,
    TokenKind::Bang,
    TokenKind::Arrow,
    TokenKind::Dollar,
    TokenKind::Eof,
  ]
  for kind in kinds {
    assert_true(kind.is_same(kind))
  }
  assert_false(TokenKind::If.is_same(TokenKind::Else))
  assert_false(TokenKind::Eq.is_same(TokenKind::EqEq))
  assert_false(TokenKind::True.is_same(TokenKind::False))
  // A token that carries a payload never matches, and `op=` has no case at
  // all: a caller inspects those by pattern matching instead.
  assert_false(TokenKind::Number(1.0).is_same(TokenKind::Number(1.0)))
  assert_false(TokenKind::AugOp(Add).is_same(TokenKind::AugOp(Add)))
}

///|
test "the parser says what it expected and what it found" {
  let cases : Array[(String, String)] = [
    ("(1 2)", "expected `)`, found a number"),
    ("(1: 2)", "expected `)`, found `:`"),
    ("1 + /", "expected an expression, found `/`"),
    ("1 + ==", "expected an expression, found `==`"),
    ("1 2", "expected `;` between statements"),
    ("{ 1 2 }", "expected `;` or `}` after statement"),
    ("1 { 2 }", "expected `;` between statements"),
    ("1 = 2", "a definition is `f(params) = expr` with a simple name"),
    ("$a = 1, $b 2", "a value name is bound with `$x = expr`"),
    ("$a = 1, &f 2", "an `&` name is bound with `&x = expr`"),
    (
      "{ 1 -> 2 }", "expected a lambda parameter like `$x` or `&g`, found a number",
    ),
    ("$x.1", "expected a name after `.`, found a number"),
    ("f(1 = 2)", "`=` in an argument list takes a `$` or `&` name"),
    (
      "f()", "`()` is not allowed: write `f` to call with no arguments, or `f = expr` to define one",
    ),
    ("f(1 2)", "expected `,` or `)` in argument list"),
    ("@{1 2}", "expected `,` or `}` in vector literal"),
    ("#{\"a\": 1 \"b\": 2}", "expected `,` or `}` in map literal"),
  ]
  for (source, message) in cases {
    assert_eq(syntax_message(source), message)
  }
}

///|
test "an unfinished literal or call is a syntax error" {
  let cases : Array[(String, String)] = [
    ("f(", "unclosed argument list; expected `)`"),
    ("f(1", "unclosed argument list; expected `)`"),
    ("@{", "unclosed vector literal; expected `}`"),
    ("@{1", "unclosed vector literal; expected `}`"),
    ("#{", "unclosed map literal; expected `}`"),
    ("#{\"a\": 1", "unclosed map literal; expected `}`"),
  ]
  for (source, message) in cases {
    let text = incomplete_message(source)
    assert_true(text.has_suffix(message))
  }
}

///|
test "every binary operator spells itself" {
  // `symbol` writes the operator in a diagnostic, so every one of them needs a
  // spelling even where only some can appear.
  let cases : Array[(BinOp, String)] = [
    (BinOp::Add, "+"),
    (BinOp::Sub, "-"),
    (BinOp::Mul, "*"),
    (BinOp::Div, "/"),
    (BinOp::Mod, "%"),
    (BinOp::Eq, "=="),
    (BinOp::Ne, "!="),
    (BinOp::Lt, "<"),
    (BinOp::Le, "<="),
    (BinOp::Gt, ">"),
    (BinOp::Ge, ">="),
  ]
  for (op, text) in cases {
    assert_eq(op.symbol(), text)
  }
}

///|
test "every kind of token can be the one an error found" {
  let cases : Array[(String, String)] = [
    ("(1 \"a\")", "expected `)`, found a string"),
    ("(1 x)", "expected `)`, found identifier `x`"),
    ("1 + .", "expected an expression, found `.`"),
    ("1 + %", "expected an expression, found `%`"),
    ("1 + !=", "expected an expression, found `!=`"),
    ("1 + +", "expected an expression, found `+`"),
    ("1 + <", "expected an expression, found `<`"),
    ("1 + += 2", "expected an expression, found `+=`"),
    ("(1 $x)", "expected `)`, found value name `$x`"),
    ("$x.-", "expected a name after `.`, found `-`"),
    ("$x.<=", "expected a name after `.`, found `<=`"),
    ("$x.>", "expected a name after `.`, found `>`"),
    ("(1 &g)", "expected `)`, found `&` name `&g`"),
  ]
  for (source, message) in cases {
    assert_eq(syntax_message(source), message)
  }
  // A number the standard library cannot read is reported while scanning.
  assert_true(tokenize_error("1e999").contains("malformed number `1e999`"))
}

///|
/// One piece of an interpolated literal in the shape a test can compare.
fn piece_summary(piece : StrPiece) -> String {
  match piece {
    StrText(text) => "text:" + text
    StrHole(node) =>
      match node.expr {
        NumberLit(_) => "number"
        Interpolated(_) => "interpolated"
        Call(name, _) => "call:" + name
        _ => "other"
      }
  }
}

///|
test "an interpolated literal keeps its text and holes in order" {
  let program = parse_program("\"a\"(1 + 2)\"b\"(c)\"d\"") catch {
    error => fail(error.message())
  }
  match program[0] {
    Eval(node) =>
      match node.expr {
        Interpolated(pieces) =>
          assert_eq(pieces.map(piece_summary), [
            "text:a", "other", "text:b", "call:&c", "text:d",
          ])
        _ => fail("expected an interpolated literal")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // A hole can hold another interpolated literal.
  let nested = parse_program("\"a\"(\"b\"(1)\"c\")\"d\"") catch {
    error => fail(error.message())
  }
  match nested[0] {
    Eval(node) =>
      match node.expr {
        Interpolated(pieces) =>
          assert_eq(pieces.map(piece_summary), [
            "text:a", "interpolated", "text:d",
          ])
        _ => fail("expected an interpolated literal")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // Adjacent literals and holes combine left to right, with text runs merged.
  let joined = parse_program("\"a\" \"b\"(1)(2)\"c\"") catch {
    error => fail(error.message())
  }
  match joined[0] {
    Eval(node) =>
      match node.expr {
        Interpolated(pieces) =>
          assert_eq(pieces.map(piece_summary), [
            "text:ab", "number", "number", "text:c",
          ])
        _ => fail("expected an interpolated literal")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  let concatenated = parse_program("\"a\" \"b\"") catch {
    error => fail(error.message())
  }
  match concatenated[0] {
    Eval(node) => assert_true(node.expr is StringLit("ab"))
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // A literal with no hole keeps the plain form.
  let plain = parse_program("\"a\"") catch { error => fail(error.message()) }
  match plain[0] {
    Eval(node) => assert_true(node.expr is StringLit("a"))
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
}

///|
test "a bracket parses as an index, which lowers to a get call" {
  let bare = parse_program("[1]") catch { error => fail(error.message()) }
  match bare[0] {
    Eval(node) =>
      match node.expr {
        Index(index) => assert_true(index.expr is NumberLit(1.0))
        _ => fail("expected an index")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  guard lower_program(bare).core is CPrepare(inputs, { core: CEnvValue, .. }) else {
    fail("expected an expression statement")
  }
  assert_eq(inputs.length(), 1)
  match inputs[0].core {
    CCall(name, arguments) => {
      assert_eq(name, "&get")
      assert_eq(arguments.length(), 1)
    }
    _ => fail("expected a call")
  }
  let dotted = parse_program("$xs.[1]") catch { error => fail(error.message()) }
  match dotted[0] {
    Eval(node) => {
      let (receiver, values, body) = form_parts(node)
      assert_true(receiver.expr is VarRef("$xs"))
      assert_eq(values.length(), 1)
      match body.expr {
        Index(index) => assert_true(index.expr is Prepared(0))
        _ => fail("expected an index body")
      }
    }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // A vector literal is `@{...}`, and an index cannot follow a value.
  assert_true(syntax_message("[1, 2]").contains("expected `]` after an index"))
  assert_true(
    syntax_message("$xs[0]").contains("expected `;` between statements"),
  )
}

///|
test "an index entry parses as a binding of its own" {
  let program = parse_program("[0] = 1, [1] = 2") catch {
    error => fail(error.message())
  }
  assert_eq(program.length(), 1)
  match program[0] {
    BindMany(bindings) => {
      assert_eq(bindings.length(), 2)
      for binding in bindings {
        match binding {
          BindIndex(index, value) => {
            assert_true(index.expr is NumberLit(_))
            assert_true(value.expr is NumberLit(_))
          }
          BindName(_, _) | BindSelf(_) | BindPath(_, _, _) =>
            fail("expected an index entry")
        }
      }
    }
    Bind(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding list")
  }
  // A single entry is a plain binding statement.
  let single = parse_program("[0] = 1") catch { error => fail(error.message()) }
  match single[0] {
    Bind(BindIndex(_, _)) => ()
    Bind(_) | BindMany(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected one index entry")
  }
  // Entries, names and the subject share one list.
  let mixed = parse_program("[0] = 1, $a = 2, self = 3") catch {
    error => fail(error.message())
  }
  match mixed[0] {
    BindMany(bindings) => {
      assert_eq(bindings.length(), 3)
      assert_true(bindings[0] is BindIndex(_, _))
      assert_eq(bound_name(bindings[1]), "$a")
      assert_true(bindings[2] is BindSelf(_))
    }
    Bind(_) | Eval(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected a binding list")
  }
}

///|
test "a labelled list parses into an interpolated literal" {
  let program = parse_program("?{1 + 1}") catch {
    error => fail(error.message())
  }
  match program[0] {
    Eval(node) =>
      match node.expr {
        Interpolated(pieces) => {
          assert_eq(pieces.length(), 4)
          match pieces[0] {
            StrText(text) => assert_eq(text, "{")
            StrHole(_) => fail("expected the opening brace")
          }
          match pieces[1] {
            StrText(text) => assert_eq(text, "1 + 1 = ")
            StrHole(_) => fail("expected the label text")
          }
          assert_true(pieces[2] is StrHole(_))
          match pieces[3] {
            StrText(text) => assert_eq(text, "}")
            StrHole(_) => fail("expected the closing brace")
          }
        }
        _ => fail("expected an interpolated literal")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // The label is the source text of the expression, whitespace collapsed.
  let labelled = parse_program("?{\n  $x,\n  $y + 1\n}") catch {
    error => fail(error.message())
  }
  match labelled[0] {
    Eval(node) =>
      match node.expr {
        Interpolated(pieces) => {
          assert_eq(pieces.length(), 6)
          match pieces[1] {
            StrText(text) => assert_eq(text, "$x = ")
            StrHole(_) => fail("expected the first label")
          }
          match pieces[3] {
            StrText(text) => assert_eq(text, ", $y + 1 = ")
            StrHole(_) => fail("expected the second label")
          }
          match pieces[5] {
            StrText(text) => assert_eq(text, "}")
            StrHole(_) => fail("expected the closing brace")
          }
        }
        _ => fail("expected an interpolated literal")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  // The empty list is the empty record.
  let empty = parse_program("?{}") catch { error => fail(error.message()) }
  match empty[0] {
    Eval(node) =>
      match node.expr {
        Interpolated(pieces) => {
          assert_eq(pieces.length(), 2)
          match pieces[0] {
            StrText(text) => assert_eq(text, "{")
            StrHole(_) => fail("expected the opening brace")
          }
          match pieces[1] {
            StrText(text) => assert_eq(text, "}")
            StrHole(_) => fail("expected the closing brace")
          }
        }
        _ => fail("expected an interpolated literal")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
}

///|
test "a write under a dot parses as a base, its steps and what it writes" {
  let program = parse_program("$e.$x = 1") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(BindPath(base, steps, value)) => {
      assert_true(base.expr is VarRef("$e"))
      assert_eq(steps.length(), 1)
      guard steps[0] is PathField(name, _) else {
        fail("expected one field step")
      }
      assert_eq(name, "$x")
      guard value is PathWrite(written) else { fail("expected a plain write") }
      assert_true(written.expr is NumberLit(_))
    }
    _ => fail("expected a write under a dot")
  }
  // A field, an index and a field again, in the order they are written.
  let nested = parse_program("$e.$a.[0].$b = 1") catch {
    error => fail(error.message())
  }
  match nested[0] {
    Bind(BindPath(base, steps, _)) => {
      assert_true(base.expr is VarRef("$e"))
      assert_eq(steps.length(), 3)
      guard steps[0] is PathField(name, _) else {
        fail("expected a field step first")
      }
      assert_eq(name, "$a")
      guard steps[1] is PathIndex(index) else { fail("expected an index step") }
      assert_true(index.expr is NumberLit(0.0))
      guard steps[2] is PathField(name, _) else {
        fail("expected a field step last")
      }
      assert_eq(name, "$b")
    }
    _ => fail("expected a write under a dot")
  }
  // `self` is a base too, and a write under a dot joins a binding list.
  let list = parse_program("$e.$x = 1, self.[0] = 2") catch {
    error => fail(error.message())
  }
  match list[0] {
    BindMany(bindings) => {
      assert_eq(bindings.length(), 2)
      assert_eq(bound_name(bindings[0]), "$e")
      assert_eq(bound_name(bindings[1]), "")
      assert_true(bindings[1] is BindPath(_, _, _))
    }
    _ => fail("expected a binding list")
  }
}

///|
test "a write under a dot takes the sugar forms and the definition sugar" {
  // `op=` records the operator and the operand; the read of the level belongs to
  // the write, so it is not written twice.
  let sugar = parse_program("$e.$x += 1") catch {
    error => fail(error.message())
  }
  match sugar[0] {
    Bind(BindPath(_, steps, PathUpdate(op, _, operand))) => {
      assert_true(op is BinOp::Add)
      assert_eq(steps.length(), 1)
      assert_true(operand.expr is NumberLit(_))
    }
    _ => fail("expected an `op=` write")
  }
  // `.=` keeps the tail as written, starting at the place the write targets.
  let dotted = parse_program("$e.$x .= rev") catch {
    error => fail(error.message())
  }
  match dotted[0] {
    Bind(BindPath(_, _, PathDotted(tail))) => {
      let (receiver, values, body) = form_parts(tail)
      assert_true(receiver.expr is PathRef)
      assert_eq(values.length(), 0)
      match body.expr {
        Call(name, _) => assert_eq(name, "&rev")
        _ => fail("expected the tail call")
      }
    }
    _ => fail("expected a `.=` write")
  }
  // A tail argument is a value of the tail form here; lowering is what moves it
  // beside the statement.
  let with_argument = parse_program("$e.$x .= take(f)") catch {
    error => fail(error.message())
  }
  match with_argument[0] {
    Bind(BindPath(_, _, PathDotted(tail))) => {
      let (_, values, body) = form_parts(tail)
      assert_eq(values.length(), 1)
      guard body.expr is Call(name, arguments) else {
        fail("expected the tail call")
      }
      assert_eq(name, "&take")
      assert_true(arguments[0].value.expr is Prepared(0))
    }
    _ => fail("expected a `.=` write")
  }
  // The definition form names the function field and its parameters, and the body
  // is the lambda the definition built.
  let defined = parse_program("$e.f($x) = $x") catch {
    error => fail(error.message())
  }
  match defined[0] {
    Bind(BindPath(_, steps, PathDefine(function))) => {
      guard steps[0] is PathCall(name, _) else {
        fail("expected one function field")
      }
      assert_eq(name, "&f")
      match function.expr {
        FnLit(params, _) => assert_eq(params.length(), 1)
        _ => fail("expected a lambda")
      }
    }
    _ => fail("expected a definition")
  }
  // An `&` field takes the augmented form like any other field, while a call
  // in the middle of a path is not a path at all.
  let amp_field = parse_program("$e.&f += 1") catch {
    error => fail(error.message())
  }
  match amp_field[0] {
    Bind(BindPath(_, steps, PathUpdate(op, _, _))) => {
      guard steps[0] is PathField(field, _) else {
        fail("expected one field step")
      }
      assert_eq(field, "&f")
      assert_true(op is BinOp::Add)
    }
    _ => fail("expected an `&` field update")
  }
  assert_true(
    syntax_message("$e.f($x) .= rev").contains("cannot write a definition"),
  )
  assert_true(syntax_message("$e.f(1).$x = 1").contains("a definition is"))
}

///|
test "a leading index is the base of a write, not a step of it" {
  let program = parse_program("[0].$x = 1") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(BindPath(base, steps, _)) => {
      assert_true(base.expr is Index(_))
      assert_eq(steps.length(), 1)
      guard steps[0] is PathField(name, _) else {
        fail("expected the field to be written")
      }
      assert_eq(name, "$x")
    }
    _ => fail("expected a write at an element")
  }
  // A bare index with no step under it is still an index entry.
  let entry = parse_program("[0] = 1") catch { error => fail(error.message()) }
  match entry[0] {
    Bind(BindIndex(_, _)) => ()
    _ => fail("expected an index entry")
  }
  // `.[i]` above it is a step of the path, not the base.
  let dotted = parse_program("[0].[1] = 2") catch {
    error => fail(error.message())
  }
  match dotted[0] {
    Bind(BindPath(base, steps, _)) => {
      assert_true(base.expr is Index(_))
      assert_eq(steps.length(), 1)
      assert_true(steps[0] is PathIndex(_))
    }
    _ => fail("expected a write at an element")
  }
}

///|
test "a write under a dot lowers to one form per level" {
  // The outermost form carries the values the statement writes; its block writes
  // the field with the value it read.
  let core = core_program("$e.$x = 1")
  guard core.core is CLet(Some(base), form, marked) else {
    fail("expected the base to be rebound")
  }
  assert_eq(base, "$e")
  guard marked.core is CPrepare(inputs, answer) else {
    fail("expected the program answer")
  }
  assert_eq(inputs.length(), 1)
  assert_true(inputs[0].core is CNilLit)
  assert_true(answer.core is CEnvValue)
  guard form.core is CWith(receiver, values, body) else {
    fail("expected the outermost form")
  }
  assert_true(receiver.core is CVarRef("$e"))
  assert_eq(values.length(), 1)
  match values[0].core {
    CNumberLit(number) => assert_true(number == Value::number(1.0))
    _ => fail("expected the written value")
  }
  guard body.core is CLet(Some(field), read, answer) else {
    fail("expected the field to be written")
  }
  assert_eq(field, "$x")
  assert_true(read.core is CPrepared(0))
  assert_true(answer.core is CEnvValue)
  // The index is a value of the statement too, and every level below the first
  // reads the one above it inside its own binding.
  let nested = core_program("$e.$a.[0].$b = 1")
  guard nested.core is CLet(Some(_), form, _) else {
    fail("expected the base to be rebound")
  }
  guard form.core is CWith(_, values, body) else {
    fail("expected the outermost form")
  }
  assert_eq(values.length(), 2)
  guard body.core is CLet(Some(field), inner, _) else {
    fail("expected the first field to be written")
  }
  assert_eq(field, "$a")
  guard inner.core is CWith(_, values, body) else {
    fail("expected the level of `$a`")
  }
  assert_eq(values.length(), 0)
  guard body.core is CPrepare(inputs, applied) else {
    fail("expected the element to be written")
  }
  assert_eq(inputs.length(), 2)
  assert_true(inputs[0].core is CPrepared(0))
  guard applied.core is CWith(set, [], answer) else {
    fail("expected the element update")
  }
  guard set.core is CCall(set_name, set_arguments) else {
    fail("expected a set call")
  }
  assert_eq(set_name, "&set")
  assert_true(set_arguments[0].value.core is CPrepared(-2))
  assert_true(set_arguments[1].value.core is CPrepared(-1))
  assert_true(answer.core is CEnvValue)
  guard inputs[1].core is CWith(receiver, _, body) else {
    fail("expected the level of the element")
  }
  guard receiver.core is CCall(name, arguments) else {
    fail("expected the element to be read")
  }
  assert_eq(name, "&get")
  assert_true(arguments[0].value.core is CPrepared(0))
  guard body.core is CLet(Some(field), read, answer) else {
    fail("expected the last field to be written")
  }
  assert_eq(field, "$b")
  assert_true(read.core is CPrepared(1))
  assert_true(answer.core is CEnvValue)
}

///|
test "a dot tail and a leading element lower to forms too" {
  // The tail's own value moves beside the statement, and the tail's form reads it
  // from the array that form installed.
  let core = core_program("$e.$x .= take(f)")
  guard core.core is CLet(Some(_), form, _) else {
    fail("expected the base to be rebound")
  }
  guard form.core is CWith(_, values, body) else {
    fail("expected the outermost form")
  }
  assert_eq(values.length(), 1)
  guard body.core is CLet(Some(field), tail, _) else {
    fail("expected the field to be written")
  }
  assert_eq(field, "$x")
  guard tail.core is CWith(receiver, tail_values, body) else {
    fail("expected the tail form")
  }
  assert_eq(tail_values.length(), 0)
  assert_true(receiver.core is CVarRef("$x"))
  guard body.core is CCall(name, arguments) else {
    fail("expected the tail call")
  }
  guard arguments[0].value.core is CPrepared(0) else {
    fail("expected the tail argument")
  }
  assert_eq(name, "&take")
  // A leading `[i]` is written the way an index entry is: the statement evaluates
  // the index, and the form below reads the element through it.
  let entry = core_program("[0].$x = 1")
  guard entry.core is CPrepare(inputs, applied) else {
    fail("expected an index entry")
  }
  assert_eq(inputs.length(), 2)
  match inputs[0].core {
    CNumberLit(number) => assert_true(number == Value::number(0.0))
    _ => fail("expected the index")
  }
  guard applied.core is CWith(set, [], marked) else {
    fail("expected the element update")
  }
  guard set.core is CCall(set_name, _) else { fail("expected a set call") }
  assert_eq(set_name, "&set")
  guard marked.core is CPrepare(answers, { core: CEnvValue, .. }) else {
    fail("expected the program answer")
  }
  assert_eq(answers.length(), 1)
  assert_true(answers[0].core is CSelfRef)
  guard inputs[1].core is CWith(receiver, values, _) else {
    fail("expected the element's form")
  }
  guard receiver.core is CCall(name, arguments) else {
    fail("expected the element to be read")
  }
  assert_eq(name, "&get")
  assert_true(arguments[0].value.core is CPrepared(-1))
  assert_eq(values.length(), 1)
}

///|
test "a `>` statement keeps the arrow apart and lowers to a call of println" {
  let program = parse_program("> 1 + 2") catch {
    error => fail(error.message())
  }
  guard program is [Print(position, node), ..] else {
    fail("expected a print statement")
  }
  assert_eq(position.column(), 1)
  assert_true(node.expr is Binary(BinOp::Add, _, _))
  // Lowering is where the call appears, beside the `&get` a bracket stands for.
  let lowered = lower_program(program)
  guard lowered.core is CPrepare(inputs, { core: CEnvValue, .. }) else {
    fail("expected the program answer")
  }
  assert_eq(inputs.length(), 1)
  guard inputs[0] is { core: CCall(name, arguments), pos, } else {
    fail("expected a call")
  }
  assert_eq(name, "&println")
  assert_eq(pos.column(), 1)
  assert_eq(arguments.length(), 1)
  assert_true(arguments[0].name is None)
  assert_true(arguments[0].value.core is CBin(BinOp::Add, _, _))
  // The same token stays the comparison inside an expression.
  let comparison = parse_program("1 > 2") catch {
    error => fail(error.message())
  }
  match comparison[0] {
    Eval(node) => assert_true(node.expr is Binary(BinOp::Gt, _, _))
    _ => fail("expected an expression statement")
  }
  // It heads a statement only: not an argument, not a binding list.
  assert_true(syntax_message("f(> 1)").contains("expected an expression"))
  assert_true(syntax_message("$a = 1, > 2").contains("expected an expression"))
}

///|
test "a continuation keeps the call and the rest apart" {
  let program = parse_program("$x, $y <- f(1); $x + $y") catch {
    error => fail(error.message())
  }
  guard program is [Continuation(params, call, rest), ..] else {
    fail("expected a continuation statement")
  }
  assert_eq(params.map(param => param.name), ["$x", "$y"])
  guard call.expr is Call(name, arguments) else {
    fail("expected the call as written")
  }
  assert_eq(name, "&f")
  assert_eq(arguments.length(), 1)
  guard rest.expr is Block([Eval(_)]) else {
    fail("expected the rest of the block")
  }
}

///|
test "lowering a continuation appends the rest as the last argument" {
  let program = parse_program("$x <- f(1); $x") catch {
    error => fail(error.message())
  }
  let lowered = lower_program(program)
  guard lowered.core is CPrepare(inputs, { core: CEnvValue, .. }) else {
    fail("expected the program answer")
  }
  assert_eq(inputs.length(), 1)
  guard inputs[0].core is CCall(name, arguments) else {
    fail("expected the call")
  }
  assert_eq(name, "&f")
  assert_eq(arguments.length(), 2)
  guard arguments[1].value.core is CLet(Some(field), function, env_node) else {
    fail("expected the rest as a lambda environment")
  }
  assert_eq(field, "&call")
  guard function.core is CFnLit(params, body) else {
    fail("expected the rest as a lambda")
  }
  assert_eq(params.map(param => param.name), ["$x"])
  guard env_node.core is CEnvValue else {
    fail("expected the lambda environment value")
  }
  guard body.core is CVarRef(name) else {
    fail("expected the rest as an expression")
  }
  assert_eq(name, "$x")
}

///|
test "a bare arrow keeps the call and the rest apart too" {
  let program = parse_program("<- f(1); 0") catch {
    error => fail(error.message())
  }
  guard program is [Continuation(params, call, rest), ..] else {
    fail("expected a continuation statement")
  }
  assert_eq(params.length(), 0)
  guard call.expr is Call(_, [_]) else { fail("expected the call as written") }
  guard rest.expr is Block([Eval(_)]) else {
    fail("expected the rest of the block")
  }
}

///|
test "a `=>` loop parses as one form and lowers to a definition and a call" {
  let program = parse_program("f($i = 3, $acc = 0) => $i + $acc") catch {
    error => fail(error.message())
  }
  // The form is one node: nothing has become statements yet.
  guard program is [Eval({ expr: Loop(name, params, values, _), .. }), ..] else {
    fail("expected a loop")
  }
  assert_eq(name, "&f")
  assert_eq(params.map(param => param.name), ["$i", "$acc"])
  // A parameter carries the name it shadows, and the value written beside it is
  // what the loop starts with.
  assert_true(params[0].default is Some({ expr: VarRef("$i"), .. }))
  assert_eq(values.length(), 2)
  match values[1].expr {
    NumberLit(number) => assert_true(number == 0.0)
    _ => fail("expected the written value")
  }
  // Lowering is where the definition and the call appear.
  guard lower_program(program).core is CPrepare(inputs, { core: CEnvValue, .. }) else {
    fail("expected the program answer")
  }
  assert_eq(inputs.length(), 1)
  guard inputs[0].core is CLet(Some(callee), function, answer) else {
    fail("expected a definition and a call")
  }
  assert_eq(callee, "&f")
  guard function.core is CFnLit(_, _) else { fail("expected the function") }
  guard answer.core is CCall(called, arguments) else {
    fail("expected the call")
  }
  assert_eq(called, "&f")
  assert_eq(arguments.length(), 2)
}

///|
test "the caret prefix parses as an ambient read or call" {
  let value = parse_program("^$x") catch { error => fail(error.message()) }
  match value[0] {
    Eval(node) => assert_true(node.expr is AmbientRef("$x"))
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  let amp = parse_program("^&f") catch { error => fail(error.message()) }
  match amp[0] {
    Eval(node) => assert_true(node.expr is AmbientRef("&f"))
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  let call = parse_program("^f(1)") catch { error => fail(error.message()) }
  match call[0] {
    Eval(node) =>
      match node.expr {
        AmbientCall(name, arguments) => {
          assert_eq(name, "&f")
          assert_eq(arguments.length(), 1)
        }
        _ => fail("expected an ambient call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  let bare = parse_program("^f") catch { error => fail(error.message()) }
  match bare[0] {
    Eval(node) =>
      match node.expr {
        AmbientCall(name, arguments) => {
          assert_eq(name, "&f")
          assert_eq(arguments.length(), 0)
        }
        _ => fail("expected an ambient call")
      }
    Bind(_) | BindMany(_) | Continuation(_, _, _) | Print(_, _) =>
      fail("expected an expression statement")
  }
  assert_true(syntax_message("$e.^$x").contains("expected a name after `.`"))
  let lowered = lower_program(
    parse_program("^$x") catch {
      error => fail(error.message())
    },
  )
  guard lowered.core is CPrepare(inputs, _) else {
    fail("expected a program answer")
  }
  assert_true(inputs[0].core is CAmbientRef("$x"))
}

///|
test "parser errors describe remaining tokens" {
  let cases : Array[(String, String)] = [
    ("$x.if", "expected a name after `.`, found `if`"),
    ("$x.false", "expected a name after `.`, found `false`"),
    ("$x.(", "expected a name after `.`, found `(`"),
    ("^{", "expected a name after `^`, found `{`"),
    ("$x.#{", "expected a name after `.`, found `#{`"),
    ("f(.=)", "expected an expression, found `.=`"),
    ("f(>=)", "expected an expression, found `>=`"),
    ("~", "unexpected character `~`"),
    ("$a = 1, self 2", "`self` is bound with `self = expr`"),
    (
      "$a = 1, @{1} .= rev", "`.=` takes a name, a field or an index on the left, like `$x .= rev`",
    ),
    (
      "$e = {}; $e.$x $ 2", "`$` applies a name call, like `f $ x`; give the function a name first",
    ),
  ]
  for (source, message) in cases {
    assert_eq(syntax_message(source), message)
  }
  let incomplete_cases : Array[(String, String)] = [
    ("?{1", "unclosed labelled list; expected `}`"),
    ("\"abc", "unterminated string literal"),
  ]
  for (source, message) in incomplete_cases {
    let text = incomplete_message(source)
    assert_true(text.has_suffix(message))
  }
}

///|
test "every token kind describes itself" {
  let cases : Array[(TokenKind, String)] = [
    (TokenKind::Number(1.0), "a number"),
    (TokenKind::Str("x"), "a string"),
    (TokenKind::Ident("x"), "identifier `x`"),
    (TokenKind::DollarName("x"), "value name `$x`"),
    (TokenKind::AmpName("x"), "`&` name `&x`"),
    (TokenKind::If, "`if`"),
    (TokenKind::Else, "`else`"),
    (TokenKind::Is, "`is`"),
    (TokenKind::And, "`and`"),
    (TokenKind::Then, "`then`"),
    (TokenKind::As, "`as`"),
    (TokenKind::With, "`with`"),
    (TokenKind::True, "`true`"),
    (TokenKind::False, "`false`"),
    (TokenKind::Nil, "`nil`"),
    (TokenKind::Self, "`self`"),
    (TokenKind::LParen, "`(`"),
    (TokenKind::RParen, "`)`"),
    (TokenKind::LBrace, "`{`"),
    (TokenKind::RBrace, "`}`"),
    (TokenKind::LBracket, "`[`"),
    (TokenKind::RBracket, "`]`"),
    (TokenKind::HashBrace, "`#{`"),
    (TokenKind::AtBrace, "`@{`"),
    (TokenKind::Comma, "`,`"),
    (TokenKind::Semicolon, "`;`"),
    (TokenKind::Colon, "`:`"),
    (TokenKind::Dot, "`.`"),
    (TokenKind::DotEq, "`.=`"),
    (TokenKind::Plus, "`+`"),
    (TokenKind::Minus, "`-`"),
    (TokenKind::Star, "`*`"),
    (TokenKind::Slash, "`/`"),
    (TokenKind::Percent, "`%`"),
    (TokenKind::AugOp(Add), "`+=`"),
    (TokenKind::Eq, "`=`"),
    (TokenKind::EqEq, "`==`"),
    (TokenKind::NotEq, "`!=`"),
    (TokenKind::Lt, "`<`"),
    (TokenKind::Le, "`<=`"),
    (TokenKind::Gt, "`>`"),
    (TokenKind::Ge, "`>=`"),
    (TokenKind::AndAnd, "`&&`"),
    (TokenKind::OrOr, "`||`"),
    (TokenKind::Bang, "`!`"),
    (TokenKind::Arrow, "`->`"),
    (TokenKind::FatArrow, "`=>`"),
    (TokenKind::LeftArrow, "`<-`"),
    (TokenKind::Dollar, "`$`"),
    (TokenKind::Caret, "`^`"),
    (TokenKind::Question, "`?`"),
    (TokenKind::Eof, "end of input"),
  ]
  for (kind, text) in cases {
    assert_eq(kind.describe(), text)
  }
}

///|
test "prepared_in_order rejects a shifted prepared argument" {
  let shifted : Arg[CoreNode] = {
    name: None,
    value: { core: CPrepared(1), pos: Position::new(1, 1), },
  }
  assert_false(prepared_in_order([shifted], 1))
  let ordered : Arg[CoreNode] = {
    name: None,
    value: { core: CPrepared(0), pos: Position::new(1, 1), },
  }
  assert_true(prepared_in_order([ordered], 1))
}

///|
test "host value methods cover every payload" {
  let nil = Value::nil()
  let truth = Value::boolean(true)
  let lie = Value::boolean(false)
  let number = Value::number(2.0)
  let text = Value::string("hi")
  let vector = Value::vector(
    @vector.from_array([nil, truth, lie, text, number]),
  )
  assert_eq(vector.display(), "@{nil, true, false, hi, 2}")
  let entries = @sorted_map.from_iter([("a", nil), ("b", lie)].iter())
  assert_eq(Value::map(entries).display(), "#{a: nil, b: false}")
  assert_eq(Value::env(entries).display(), "<env>")
  let builtin = builtin_table.get("&map").unwrap()
  assert_eq(builtin.type_name(), "function")
  assert_eq(builtin.display(), "<builtin map>")
  assert_true(Value::nil() == Value::nil())
  assert_true(Value::string("a") == Value::string("a"))
  assert_false(Value::nil() == Value::string("a"))
  assert_false(Value::boolean(true) == Value::boolean(false))
}

///|
test "rendering handles scoped functions and pure builtin hooks" {
  let interpreter = Interpreter::new()
  let env = Env::new(empty_env_table, Value::nil())
  let pos = Position::new(1, 1)
  let plain_scope = @sorted_map.from_iter([("x", Value::number(1.0))].iter())
  let raw = builtin_table.get("&map").unwrap().with_scope(plain_scope)
  assert_eq(interpreter.display_in(env, raw, pos), "<builtin map>")
  let hook_scope = @sorted_map.from_iter(
    [("&str", builtin_table.get("&type").unwrap())].iter(),
  )
  let value = Value::number(1.0).with_scope(hook_scope)
  assert_eq(interpreter.display_in(env, value, pos), "number")
}

///|
test "binding helpers carry a supplied subject" {
  let interpreter = Interpreter::new()
  let caller = Env::new(empty_env_table, Value::nil())
  let receiver = Value::string("recv")
  let empty = bind_small_arguments(
    interpreter,
    caller,
    Some(receiver),
    [],
    Value::nil(),
    Value::nil(),
    0,
  )
  assert_eq(empty.subject.display(), "recv")
  let params : Array[CoreParam] = [{ name: "$x", default: None, }]
  let one = bind_small_arguments(
    interpreter,
    caller,
    Some(receiver),
    params,
    Value::number(7.0),
    Value::nil(),
    1,
  )
  assert_eq(one.subject.display(), "recv")
  assert_eq(one.lookup("$x").unwrap().display(), "7")
  let named = bind_named_arguments(
    interpreter,
    caller,
    Some(receiver),
    [],
    [],
    [],
    Position::new(1, 1),
  )
  assert_eq(named.subject.display(), "recv")
}

///|
test "comparison rejects a function key" {
  let interpreter = Interpreter::new()
  let env = Env::new(empty_env_table, Value::nil())
  let function = builtin_table.get("&map").unwrap()
  let mut message = ""
  ignore(
    compare_values(
      interpreter,
      env,
      function,
      Value::number(1.0),
      "<",
      Position::new(1, 1),
      0,
    ) catch {
      error => {
        message = error.message()
        0
      }
    },
  )
  assert_true(message.contains("cannot compare a function"))
}

///|
test "compare_values handles boolean payloads directly" {
  let interp = Interpreter::new()
  let env = Env::new(empty_env_table, Value::nil())
  let pos = Position::new(1, 1)
  assert_eq(
    compare_values(
      interp,
      env,
      Value::boolean(false),
      Value::boolean(true),
      "<",
      pos,
      0,
    ),
    -1,
  )
  assert_eq(
    compare_values(
      interp,
      env,
      Value::boolean(true),
      Value::boolean(false),
      "<",
      pos,
      0,
    ),
    1,
  )
  assert_eq(
    compare_values(
      interp,
      env,
      Value::boolean(true),
      Value::boolean(true),
      "<",
      pos,
      0,
    ),
    0,
  )
}

///|
test "lower_prepared keeps a node that was not prepared" {
  let node : Node = { expr: NumberLit(1.0), pos: Position::new(1, 1), }
  let lowered = lower_prepared(node, 3)
  guard lowered.core is CNumberLit(value) else {
    fail("expected a lowered number")
  }
  assert_eq(value.display(), "1")
}

///|
test "nil never carries a scope" {
  let scope = @sorted_map.from_iter([("x", Value::number(1.0))].iter())
  let scoped = Value::nil().with_scope(scope)
  assert_eq(scoped.type_name(), "env")
  assert_eq(scoped.scope.unwrap().get("x").unwrap().display(), "1")
  let callable = Value::nil().with_call(scope, Value::number(2.0))
  assert_eq(callable.type_name(), "env")
  assert_eq(callable.scope.unwrap().get("&call").unwrap().display(), "2")
  // A nil receiver resolves to the current self: the subject with the frame's
  // own names in its scope.
  let outer = Env::new(empty_env_table, Value::number(3.0)).bind(
    "$a",
    Value::number(4.0),
  )
  let kept = with_env(outer, Value::nil())
  assert_eq(kept.subject.display(), "3")
  assert_eq(kept.lookup("$a").unwrap().display(), "4")
  let switched = outer.with_subject(Value::nil())
  assert_eq(switched.subject.display(), "3")
  let bare = Env::new(empty_env_table, Value::nil())
  assert_eq(bare.subject_value().type_name(), "nil")
  let bound = bare.bind("$x", Value::number(1.0)).subject_value()
  assert_eq(bound.type_name(), "env")
  assert_eq(bound.scope.unwrap().get("$x").unwrap().display(), "1")
}

///|
test "async and file builtins live in the shared builtin table" {
  for
    name in [
      "&sleep", "&yield", "&wait", "&cancel", "&wait_timeout", "&wait_any", "&wait_all",
      "&spawn", "&run_process", "&http_get", "&read_text", "&write_text", "&exists",
      "&read_dir",
    ] {
    assert_true(builtin_table.get(name) is Some(_))
  }
}

///|
test "number writing groups digits correctly" {
  let render = (number : Double) => {
    let builder = StringBuilder()
    write_number(builder, number)
    builder.to_string()
  }
  let cases : Array[(Double, String)] = [
    (0.0, "0"),
    (5.0, "5"),
    (10.0, "10"),
    (99.0, "99"),
    (100.0, "100"),
    (999.0, "999"),
    (1000.0, "1000"),
    (9999.0, "9999"),
    (10000.0, "10000"),
    (12345.0, "12345"),
    (99999.0, "99999"),
    (100000.0, "100000"),
    (999999.0, "999999"),
    (1000000.0, "1000000"),
    (10000000.0, "10000000"),
    (100000000.0, "100000000"),
    (999999999.0, "999999999"),
    (1000000000.0, "1000000000"),
    (2000000000.0, "2000000000"),
    (2147483647.0, "2147483647"),
    (-1.0, "-1"),
    (-999.0, "-999"),
    (-9999.0, "-9999"),
    (-10000.0, "-10000"),
    (-100000.0, "-100000"),
    (-2147483648.0, "-2147483648"),
    (1.5, "1.5"),
  ]
  for (number, expected) in cases {
    assert_eq(render(number), expected)
  }
}

///|
test "builtin lookup cache resolves each name" {
  let interpreter = Interpreter::new()
  assert_true(interpreter.initial_lookup("&length") is Some(_))
  assert_true(interpreter.initial_lookup("&get") is Some(_))
  assert_true(interpreter.initial_lookup("&missing") is None)
  assert_true(interpreter.initial_lookup("&missing") is None)
  assert_true(interpreter.initial_lookup("&length") is Some(_))
  assert_true(interpreter.initial_lookup("&range") is Some(_))
}

///|
test "prepared_in_order checks every prepared slot" {
  let ordered : Array[Arg[CoreNode]] = [
    { name: None, value: { core: CPrepared(0), pos: Position::new(1, 1), }, },
    { name: None, value: { core: CPrepared(1), pos: Position::new(1, 1), }, },
    { name: None, value: { core: CPrepared(2), pos: Position::new(1, 1), }, },
  ]
  assert_true(prepared_in_order(ordered, 3))
  let shifted : Array[Arg[CoreNode]] = [
    { name: None, value: { core: CPrepared(0), pos: Position::new(1, 1), }, },
    { name: None, value: { core: CPrepared(2), pos: Position::new(1, 1), }, },
    { name: None, value: { core: CPrepared(1), pos: Position::new(1, 1), }, },
  ]
  assert_false(prepared_in_order(shifted, 3))
}

///|
test "render_error falls back when a module source is unknown" {
  let interpreter = Interpreter::new()
  let error = RuntimeError(
    Position::with_source(1, 1, 99),
    "module boom",
    CallTrace::empty(),
  )
  assert_eq(
    interpreter.render_error(error, "source"),
    "runtime error: line 1: module boom",
  )
}

///|
fn direct_eval_error(source : String) -> String {
  let interpreter = Interpreter::new()
  let program = lower_program(parse_program(source)) catch {
    error => return "lowering failed: \{error.message()}"
  }
  let value = eval_core(interpreter, interpreter.global, program) catch {
    error => return error.message()
  }
  ignore(value)
  "unexpected success"
}

///|
test "async operations report when eval_async is required" {
  assert_true(
    direct_eval_error("<- sleep(1); 1").contains(
      "`sleep` is an async operation; use `<-` under Interpreter::eval_async",
    ),
  )
  assert_true(
    direct_eval_error("spawn { &k -> k(1) }").contains(
      "`spawn` requires Interpreter::eval_async",
    ),
  )
}

///|
test "call traces ignore non-runtime errors and keep existing traces" {
  let syntax = SyntaxError(Position::new(1, 1), "boom")
  assert_true(syntax.call_trace().frames.is_empty())
  assert_true(syntax.with_call_trace(CallTrace::empty()) is SyntaxError(_, _))
  let existing : CallTrace = {
    frames: [{ name: "f", position: Position::new(1, 1), module_id: None, }],
    omitted: 0,
    task: 0,
  }
  let error = RuntimeError(Position::new(2, 1), "boom", existing)
  assert_false(error.needs_trace())
  match error.with_call_trace(CallTrace::empty()) {
    RuntimeError(_, _, trace) => assert_eq(trace.frames.length(), 1)
    _ => fail("expected a runtime error")
  }
}

///|
test "render_error handles unknown module sources in module failures" {
  let interpreter = Interpreter::new()
  let position = Position::with_source(3, 1, 99)
  let cause = RuntimeError(position, "module boom", CallTrace::empty())
  let error = ModuleError({
    spec: "./ghost",
    module_id: "ghost",
    position,
    cause,
  })
  let rendered = interpreter.render_error(error, "source")
  assert_true(
    rendered.contains("cannot load module `./ghost` (`ghost`) at line 3"),
  )
  assert_true(rendered.contains("runtime error: line 3: module boom"))
}

///|
test "UCS if scrutinee is parses as an outer pattern split" {
  let program = parse_program("if $x is { 0 then 1; else 2 } else 3") catch {
    error => fail(error.message())
  }
  assert_eq(program.length(), 1)
  let node = match program[0] {
    Stmt::Eval(node) => node
    _ => fail("expected an expression statement")
  }
  guard node.expr is Ucs(split, fallback) else {
    fail("expected a UCS expression")
  }
  guard split is UcsPatternSplit(_, pattern_split) else {
    fail("expected a pattern split at the root")
  }
  assert_true(fallback is Some(_))
  assert_true(pattern_split.else_branch is Some(_))
}

///|
test "reserved keywords cannot start bare names" {
  for word in ["is", "and", "then", "as", "with"] {
    assert_true(
      syntax_message("\{word} = 1").contains(
        "expected an expression, found `\{word}`",
      ),
    )
    let tokens = tokenize("$" + word + " &" + word) catch {
      error => fail(error.message())
    }
    match tokens[0].kind {
      DollarName(name) => assert_eq(name, word)
      _ => fail("expected a dollar name")
    }
    match tokens[1].kind {
      AmpName(name) => assert_eq(name, word)
      _ => fail("expected an amp name")
    }
  }
  assert_true(
    syntax_message("$e.with(1)").contains(
      "expected a name after `.`, found `with`",
    ),
  )
  assert_true(
    syntax_message("$e.is(1)").contains("expected a name after `.`, found `is`"),
  )
}
