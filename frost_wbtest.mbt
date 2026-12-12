// Whitebox tests for the lexer, parser, persistent map and immutable environment.

///|
/// The name an element writes, empty for the subject and index forms: the parser
/// tests read it back to say what a statement bound.
fn bound_name(binding : Binding) -> String {
  match binding {
    BindName(name, _) => name
    BindSelf(_) | BindIndex(_, _) => ""
  }
}

///|
/// The value node of an element that writes one, a name or the subject. An index
/// entry writes an index and a value, which only its own test reads.
fn bound_value(binding : Binding) -> Node raise {
  match binding {
    BindName(_, value) | BindSelf(value) => value
    BindIndex(_, _) => fail("an index entry writes an index and a value")
  }
}

///|
/// The value node of a core element that writes one.
fn core_bound_value(binding : CoreBinding) -> CoreNode raise {
  match binding {
    CBNamed(_, value) | CBSelf(value) => value
    CBIndex(_, _) => fail("an index entry writes an index and a value")
  }
}

///|
/// The name a core element writes, empty for the subject and index forms.
fn core_bound_name(binding : CoreBinding) -> String {
  match binding {
    CBNamed(name, _) => name
    CBSelf(_) | CBIndex(_, _) => ""
  }
}

///|
/// The three parts of a dot form, which is what every dot spelling parses to.
fn form_parts(node : Node) -> (Node, Array[Node], Node) raise {
  guard node.expr is With(receiver, values, body) else {
    fail("expected a dot form")
  }
  (receiver, values, body)
}

///|
/// The one binding a form's block writes: what a write under a dot builds at each
/// level.
fn form_binding(body : Node) -> Binding raise {
  match body.expr {
    Block([Bind(binding)]) => binding
    _ => fail("expected the form to write one binding")
  }
}

///|
fn tokenize_error(source : String) -> String raise {
  let tokens = tokenize(source) catch {
    SyntaxError(_, _) as error => return error.message()
    RuntimeError(_, message) => fail("expected a syntax error, got \{message}")
    IncompleteInput(message) => fail("expected a syntax error, got \{message}")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    BindMany(_) => fail("expected a single binding")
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
    Bind(_) | BindMany(_) => fail("expected a call expression statement")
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
    Bind(_) | BindMany(_) => fail("expected a call")
  }
  let trailing = parse_program("f(1) { 2 }") catch {
    error => fail(error.message())
  }
  match trailing[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 2)
          match arguments[1].value.expr {
            FnLit(params, _) => assert_eq(params.length(), 0)
            _ => fail("expected a trailing lambda")
          }
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) => fail("expected a call")
  }
  let no_parens = parse_program("f { 2 }") catch {
    error => fail(error.message())
  }
  match no_parens[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 1)
          match arguments[0].value.expr {
            FnLit(_, _) => ()
            _ => fail("expected a trailing lambda")
          }
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) => fail("expected a call")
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
    BindMany(_) => fail("expected a single binding")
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
      match bound_value(binding).expr {
        FnLit(params, _) => assert_eq(params.map(param => param.name), ["$x"])
        _ => fail("expected a parameterized lambda")
      }
    BindMany(_) => fail("expected a single binding")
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
          match arguments[0].value.expr {
            FnLit(params, _) => assert_eq(params.length(), 0)
            _ => fail("expected the first trailing lambda")
          }
          match arguments[1].value.expr {
            FnLit(params, _) => assert_eq(params.length(), 0)
            _ => fail("expected the second trailing lambda")
          }
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) => fail("expected a call")
  }
  let parameterized = parse_program("f { $x -> $x } { $y, $z -> $y }") catch {
    error => fail(error.message())
  }
  match parameterized[0] {
    Eval(node) =>
      match node.expr {
        Call(_, arguments) => {
          assert_eq(arguments.length(), 2)
          match arguments[0].value.expr {
            FnLit(params, _) =>
              assert_eq(params.map(param => param.name), ["$x"])
            _ => fail("expected the first parameterized lambda")
          }
          match arguments[1].value.expr {
            FnLit(params, _) =>
              assert_eq(params.map(param => param.name), ["$y", "$z"])
            _ => fail("expected the second parameterized lambda")
          }
        }
        _ => fail("expected a call")
      }
    Bind(_) | BindMany(_) => fail("expected a call")
  }
  let zero_params = parse_program("&thunk = { -> 1 }") catch {
    error => fail(error.message())
  }
  match zero_params[0] {
    Bind(binding) =>
      match bound_value(binding).expr {
        FnLit(params, _) => assert_eq(params.length(), 0)
        _ => fail("expected a zero-parameter lambda")
      }
    BindMany(_) => fail("expected a single binding")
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
            BindMany(_) => fail("expected a single binding")
            Eval(_) => fail("expected a binding statement")
          }
          match statements[1] {
            Eval(expression) =>
              match expression.expr {
                Binary(BinOp::Add, _, _) => ()
                _ => fail("expected the block result expression")
              }
            Bind(_) | BindMany(_) => fail("expected an expression statement")
          }
        }
        _ => fail("expected a block")
      }
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    BindMany(_) => fail("expected a single binding")
    Eval(_) => fail("expected a top level binding")
  }
  match program[1] {
    Eval(_) => ()
    Bind(_) | BindMany(_) => fail("expected an expression")
  }
}

///|
fn incomplete_message(source : String) -> String raise {
  let program = parse_program(source) catch {
    IncompleteInput(message) => return message
    error => fail("expected incomplete input, got \{error.message()}")
  }
  fail("expected incomplete input, got \{program.length()} statements")
}

///|
test "top level statements are separated by semicolons" {
  let program = parse_program("f = 1; f") catch {
    error => fail(error.message())
  }
  assert_eq(program.length(), 2)
}

///|
test "parser reports incomplete input" {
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
      map_key(Value::number(key.to_double())).unwrap(),
      Value::number(key.to_double()),
    )
    index += 1
  }
  assert_eq(map.length(), 1000)
  // A map is persistent: binding into it leaves the receiver alone.
  let extended = map.insert(
    map_key(Value::number(1000.0)).unwrap(),
    Value::number(1000.0),
  )
  assert_eq(map.length(), 1000)
  assert_eq(extended.length(), 1001)
  index = 0
  while index < 1000 {
    if map.get(map_key(Value::number(index.to_double())).unwrap())
      is Some(value) {
      assert_eq(value.display(), index.to_string())
    } else {
      fail("missing key \{index}")
    }
    index += 1
  }
  index = 0
  while index < 1000 {
    if index % 2 == 0 {
      map = map.remove(map_key(Value::number(index.to_double())).unwrap())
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
  map = map.insert(
    map_key(Value::number(1.0)).unwrap(),
    Value::string("number"),
  )
  map = map.insert(map_key(Value::string("1")).unwrap(), Value::string("text"))
  map = map.insert(map_key(Value::boolean(true)).unwrap(), Value::string("yes"))
  map = map.insert(map_key(Value::nil()).unwrap(), Value::string("nothing"))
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
    Bind(_) | Eval(_) => fail("expected a binding list")
  }
  let single = parse_program("$a = 1") catch { error => fail(error.message()) }
  match single[0] {
    Bind(binding) => assert_eq(bound_name(binding), "$a")
    BindMany(_) | Eval(_) => fail("expected a single binding")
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
    Bind(_) | Eval(_) => fail("expected a binding list")
  }
  // A single function definition stays a plain Bind statement.
  let single = parse_program("f = 1") catch { error => fail(error.message()) }
  match single[0] {
    Bind(binding) => assert_eq(bound_name(binding), "&f")
    BindMany(_) | Eval(_) => fail("expected a single binding")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
  // `1.` is an unfinished dot form, so the REPL keeps reading.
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
    BindMany(_) | Eval(_) => fail("expected a binding")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
}

///|
/// Lower the first statement of `source`.
fn core_statement(source : String) -> CoreStmt raise {
  let program = parse_program(source) catch { error => fail(error.message()) }
  lower_program(program)[0]
}

///|
/// Lower the first statement of `source` and return its call, failing when it
/// is anything else.
fn lowered_call(source : String) -> (String, Array[Arg[CoreNode]]) raise {
  let node = match core_statement(source) {
    CEval(node) => node
    _ => fail("expected an expression statement in \{source}")
  }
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
  let dotted = match core_statement("$x.f($a)") {
    CEval(node) => node
    _ => fail("expected an expression statement")
  }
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
  let dotted = match core_statement("$x.f($y = 1)") {
    CEval(node) => node
    _ => fail("expected an expression statement")
  }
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
  let node = match core_statement("\n\nf(1)") {
    CEval(node) => node
    _ => fail("expected an expression statement")
  }
  assert_eq(node.pos.line(), 3)
}

///|
test "a binding list lowers into one core statement" {
  let program = parse_program("$a = 1, f($x) = $x + 1") catch {
    error => fail(error.message())
  }
  match lower_program(program) {
    [CBindMany(bindings)] => {
      assert_eq(bindings.map(binding => core_bound_name(binding)), ["$a", "&f"])
      match core_bound_value(bindings[0]).core {
        CNumberLit(VNumber(number)) => assert_eq(number, 1.0)
        _ => fail("expected a number")
      }
      match core_bound_value(bindings[1]).core {
        CFnLit(params, _) => assert_eq(params.map(param => param.name), ["$x"])
        _ => fail("expected a function literal")
      }
    }
    _ => fail("expected one lowered binding list")
  }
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
    RuntimeError(_, message) => fail("expected a syntax error, got \{message}")
    IncompleteInput(message) => fail("expected a syntax error, got \{message}")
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
  }
  // The subject wins, the ambient fills in what it does not bring.
  assert_eq(frame.lookup("x").unwrap().display(), "1")
  assert_eq(frame.lookup("y").unwrap().display(), "3")
  // Binding goes into both tables, so the name survives the next subject.
  let extended = frame.bind("z", Value::number(4.0))
  assert_eq(extended.lookup("y").unwrap().display(), "3")
  assert_eq(extended.lookup("z").unwrap().display(), "4")
  assert_eq(extended.own.get("z").unwrap().display(), "4")
  // The value form keeps the contents out of sight.
  let value = Value::env(frame.bindings)
  assert_eq(value.display(), "<env>")
  assert_eq(value.type_name(), "env")
  assert_true(map_key(value) is None)
  // Reading the subject answers a frame's own environment when the subject is an
  // env, and the value itself otherwise.
  match frame.bind("z", Value::number(4.0)).subject_value() {
    VEnv(table) => assert_eq(table.get("z").unwrap().display(), "4")
    _ => fail("an env subject should read the frame's environment")
  }
  let value_subject = Env::new(
    @sorted_map.SortedMap::empty(),
    Value::number(7.0),
  )
  match value_subject.subject_value() {
    VNumber(number) => assert_eq(number, 7.0)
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
  // `$e.$x` reads the name in the frame the receiver opens.
  let field = parse_program("$e.$x") catch { error => fail(error.message()) }
  match field[0] {
    Eval(node) => {
      let (_, values, body) = form_parts(node)
      assert_eq(values.length(), 0)
      assert_true(body.expr is VarRef("$x"))
    }
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
  assert_true(syntax_message("$e.{ $x -> $x }").contains("not a lambda"))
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
    BindMany(_) | Eval(_) => fail("expected a binding")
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
    BindMany(_) | Eval(_) => fail("expected a binding")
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
    BindMany(_) | Eval(_) => fail("expected a binding")
  }
  let field = parse_program("$e .= $x") catch { error => fail(error.message()) }
  match field[0] {
    Bind(binding) => {
      let (_, _, body) = form_parts(bound_value(binding))
      assert_true(body.expr is VarRef("$x"))
    }
    BindMany(_) | Eval(_) => fail("expected a binding")
  }
  // A dot binding is a statement form: the name has to be a value name.
  assert_true(syntax_message("x .= rev").contains("takes a value name"))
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
    BindMany(_) | Eval(_) => fail("expected a binding")
  }
}

///|
test "an augmented binding desugars to `$x = $x op value`" {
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
    BindMany(_) | Eval(_) => fail("expected a binding")
  }
  assert_true(syntax_message("1.$x += 1").contains("takes a value name"))
  assert_true(syntax_message("1 += 2").contains("takes a value name"))
  assert_true(
    syntax_message("f($a) = $a; f(1) += 1").contains("takes a value name"),
  )
  // `+=` is one token: a spaced `+ =` stays the old error.
  assert_true(syntax_message("$x + = 1").contains("expected an expression"))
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
  assert_true(tokenize_error("1 | 2").contains("did you mean `||`?"))
  assert_true(
    tokenize_error("1 @ 2").contains("expected `@{` to start a vector literal"),
  )
}

///|
test "punctuation tokens match themselves and nothing else" {
  let kinds : Array[TokenKind] = [
    TokenKind::If,
    TokenKind::Else,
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
    ("$a = 1, &f 2", "a function name is bound with `&f = expr`"),
    (
      "{ 1 -> 2 }", "expected a lambda parameter like `$x` or `&g`, found a number",
    ),
    ("$x.1", "expected a name after `.`, found a number"),
    ("f(1 = 2)", "`=` in an argument list takes a name or `f(x)` on the left"),
    (
      "f()", "`()` is not allowed: write `f` to call with no arguments, or `f = expr` to define one",
    ),
    ("f(1 2)", "expected `,` or `)` in argument list"),
    ("@{1 2}", "expected `,` or `}` in vector literal"),
    ("#{\"a\": 1 \"b\": 2}", "expected `,` or `}` in map literal"),
  ]
  for case in cases {
    let (source, message) = case
    assert_eq(syntax_message(source), message)
  }
}

///|
test "an unfinished literal or call is incomplete" {
  let cases : Array[(String, String)] = [
    ("f(", "unclosed argument list; expected `)`"),
    ("f(1", "unclosed argument list; expected `)`"),
    ("@{", "unclosed vector literal; expected `}`"),
    ("@{1", "unclosed vector literal; expected `}`"),
    ("#{", "unclosed map literal; expected `}`"),
    ("#{\"a\": 1", "unclosed map literal; expected `}`"),
  ]
  for case in cases {
    let (source, message) = case
    let text = incomplete_message(source)
    assert_true(text.has_prefix("line 1, column "))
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
  for case in cases {
    let (op, text) = case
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
    ("(1 &g)", "expected `)`, found function name `&g`"),
  ]
  for case in cases {
    let (source, message) = case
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
  // A literal with no hole keeps the plain form.
  let plain = parse_program("\"a\"") catch { error => fail(error.message()) }
  match plain[0] {
    Eval(node) => assert_true(node.expr is StringLit("a"))
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
  match lower_program(bare)[0] {
    CEval(node) =>
      match node.core {
        CCall(name, arguments) => {
          assert_eq(name, "&get")
          assert_eq(arguments.length(), 1)
        }
        _ => fail("expected a call")
      }
    CBind(_) | CBindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
          BindName(_, _) | BindSelf(_) => fail("expected an index entry")
        }
      }
    }
    Bind(_) | Eval(_) => fail("expected a binding list")
  }
  // A single entry is a plain binding statement.
  let single = parse_program("[0] = 1") catch { error => fail(error.message()) }
  match single[0] {
    Bind(BindIndex(_, _)) => ()
    Bind(_) | BindMany(_) | Eval(_) => fail("expected one index entry")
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
    Bind(_) | Eval(_) => fail("expected a binding list")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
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
    Bind(_) | BindMany(_) => fail("expected an expression statement")
  }
}

///|
test "a write under a dot parses as the base rebound by a form" {
  let program = parse_program("$e.$x = 1") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(binding) => {
      assert_eq(bound_name(binding), "$e")
      let (receiver, values, body) = form_parts(bound_value(binding))
      assert_true(receiver.expr is VarRef("$e"))
      assert_eq(values.length(), 1)
      assert_true(values[0].expr is NumberLit(_))
      guard form_binding(body) is BindName(name, value) else {
        fail("expected the field to be written")
      }
      assert_eq(name, "$x")
      assert_true(value.expr is Prepared(0))
    }
    BindMany(_) | Eval(_) => fail("expected a binding")
  }
  // The values are the index and then the value, and every level below the first
  // reads the one above it inside its own block.
  let nested = parse_program("$e.$a.[0].$b = 1") catch {
    error => fail(error.message())
  }
  match nested[0] {
    Bind(binding) => {
      let (receiver, values, body) = form_parts(bound_value(binding))
      assert_true(receiver.expr is VarRef("$e"))
      assert_eq(values.length(), 2)
      assert_true(values[0].expr is NumberLit(0.0))
      assert_true(values[1].expr is NumberLit(1.0))
      guard form_binding(body) is BindName(name, first) else {
        fail("expected the first field to be written")
      }
      assert_eq(name, "$a")
      let (receiver, values, body) = form_parts(first)
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is VarRef("$a"))
      guard form_binding(body) is BindIndex(index, second) else {
        fail("expected the element to be written")
      }
      assert_true(index.expr is Prepared(0))
      let (receiver, values, body) = form_parts(second)
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is Index(_))
      guard form_binding(body) is BindName(name, value) else {
        fail("expected the last field to be written")
      }
      assert_eq(name, "$b")
      assert_true(value.expr is Prepared(1))
    }
    _ => fail("expected a binding")
  }
  // `self` is a base too, and another kind of element joins the same list.
  let list = parse_program("$e.$x = 1, self.[0] = 2") catch {
    error => fail(error.message())
  }
  match list[0] {
    BindMany(bindings) => {
      assert_eq(bindings.length(), 2)
      assert_eq(bound_name(bindings[0]), "$e")
      assert_eq(bound_name(bindings[1]), "")
      assert_true(bindings[1] is BindSelf(_))
    }
    _ => fail("expected a binding list")
  }
}

///|
test "a write under a dot takes the sugar forms and the definition sugar" {
  // `op=` reads the old value inside the block the dot opens.
  let sugar = parse_program("$e.$x += 1") catch {
    error => fail(error.message())
  }
  match sugar[0] {
    Bind(binding) => {
      let (_, values, body) = form_parts(bound_value(binding))
      assert_eq(values.length(), 1)
      guard form_binding(body) is BindName(name, value) else {
        fail("expected the field to be written")
      }
      assert_eq(name, "$x")
      match value.expr {
        Binary(BinOp::Add, target, _) =>
          assert_true(target.expr is VarRef("$x"))
        _ => fail("expected the sugar to become an addition")
      }
    }
    _ => fail("expected a write under a dot")
  }
  // `.=` applies the tail to the level, inside the block.
  let dotted = parse_program("$e.$x .= rev") catch {
    error => fail(error.message())
  }
  match dotted[0] {
    Bind(binding) => {
      let (_, _, body) = form_parts(bound_value(binding))
      guard form_binding(body) is BindName(name, value) else {
        fail("expected the field to be written")
      }
      assert_eq(name, "$x")
      let (receiver, values, body) = form_parts(value)
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is VarRef("$x"))
      match body.expr {
        Call(name, _) => assert_eq(name, "&rev")
        _ => fail("expected the tail call")
      }
    }
    _ => fail("expected a write under a dot")
  }
  // The tail's values belong to the statement: they are evaluated before the
  // block reads the level they are applied to.
  let with_argument = parse_program("$e.$x .= take(f)") catch {
    error => fail(error.message())
  }
  match with_argument[0] {
    Bind(binding) => {
      let (_, values, body) = form_parts(bound_value(binding))
      assert_eq(values.length(), 1)
      guard form_binding(body) is BindName(_, tail) else {
        fail("expected the field to be written")
      }
      let (receiver, values, body) = form_parts(tail)
      assert_eq(values.length(), 0)
      assert_true(receiver.expr is VarRef("$x"))
      guard body.expr is Call(name, arguments) else {
        fail("expected the tail call")
      }
      assert_eq(name, "&take")
      assert_true(arguments[0].value.expr is Prepared(0))
    }
    _ => fail("expected a write under a dot")
  }
  // The definition form names the function field and builds the lambda.
  let defined = parse_program("$e.f($x) = $x") catch {
    error => fail(error.message())
  }
  match defined[0] {
    Bind(binding) => {
      let (receiver, values, body) = form_parts(bound_value(binding))
      assert_true(receiver.expr is VarRef("$e"))
      assert_eq(values.length(), 0)
      guard form_binding(body) is BindName(name, value) else {
        fail("expected the function field to be written")
      }
      assert_eq(name, "&f")
      match value.expr {
        FnLit(params, _) => assert_eq(params.length(), 1)
        _ => fail("expected a lambda")
      }
    }
    _ => fail("expected a write under a dot")
  }
  // A default is part of the lambda, not a value the statement evaluates.
  let defaulted = parse_program("$e.f($x = 1) = $x") catch {
    error => fail(error.message())
  }
  match defaulted[0] {
    Bind(binding) => {
      let (_, values, _) = form_parts(bound_value(binding))
      assert_eq(values.length(), 0)
    }
    _ => fail("expected a write under a dot")
  }
  // `op=` has no function to combine, and a call in the middle of a path is not
  // a path at all.
  assert_true(
    syntax_message("$e.&f += 1").contains("cannot combine a function field"),
  )
  assert_true(
    syntax_message("$e.f($x) .= rev").contains("cannot write a definition"),
  )
  assert_true(syntax_message("$e.f(1).$x = 1").contains("a definition is"))
}

///|
test "a leading index starts a write at the subject" {
  let program = parse_program("[0].$x = 1") catch {
    error => fail(error.message())
  }
  match program[0] {
    Bind(BindIndex(index, form)) => {
      assert_true(index.expr is NumberLit(0.0))
      let (receiver, values, body) = form_parts(form)
      assert_eq(values.length(), 2)
      assert_true(values[0].expr is IndexRef)
      assert_true(receiver.expr is Index(_))
      guard form_binding(body) is BindName(name, value) else {
        fail("expected the field to be written")
      }
      assert_eq(name, "$x")
      assert_true(value.expr is Prepared(1))
    }
    _ => fail("expected a write at the subject")
  }
  // A bare index with no step under it is still an index entry.
  let entry = parse_program("[0] = 1") catch { error => fail(error.message()) }
  match entry[0] {
    Bind(BindIndex(_, _)) => ()
    _ => fail("expected an index entry")
  }
  // The steps above it are dot forms, so the index of a `.[i]` stays a step of the
  // path, not an element of the subject.
  let dotted = parse_program("[0].[1] = 2") catch {
    error => fail(error.message())
  }
  match dotted[0] {
    Bind(BindIndex(index, form)) => {
      assert_true(index.expr is NumberLit(0.0))
      let (receiver, values, body) = form_parts(form)
      assert_eq(values.length(), 3)
      assert_true(values[0].expr is IndexRef)
      assert_true(receiver.expr is Index(_))
      guard form_binding(body) is BindIndex(write_index, value) else {
        fail("expected the second element to be written")
      }
      assert_true(write_index.expr is Prepared(1))
      assert_true(value.expr is Prepared(2))
    }
    _ => fail("expected a write at the subject")
  }
}
