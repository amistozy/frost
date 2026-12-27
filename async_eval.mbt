///|
/// One call in the async evaluator.
#unsafe_cycle_free
priv struct AsyncCallRequest {
  env : Env
  receiver : Value?
  callee : Value
  arguments : Array[Value]
  names : ArgumentNames?
  pos : Position
}

///|
/// A tail-position step of the async evaluator: either a value or a call the
/// trampoline loop in `apply_request_async` must perform next.
priv enum AsyncTail {
  AsyncDone(Value)
  AsyncCall(AsyncCallRequest)
}

///|
async fn run_async_host(
  interp : Interpreter,
  mode : AsyncHostMode,
  f : AsyncHostFn,
  arguments : Array[Value],
) -> AsyncResult noraise {
  if mode is Pooled && interp.runtime.semaphore is Some(semaphore) {
    semaphore.acquire()
    defer semaphore.release()
    f(arguments) catch {
      Failure(message) => AsyncFailed(message)
      error => AsyncFailed(error.to_string())
    }
  } else {
    f(arguments) catch {
      Failure(message) => AsyncFailed(message)
      error => AsyncFailed(error.to_string())
    }
  }
}

///|
fn Interpreter::clone_for_task(self : Interpreter) -> Interpreter {
  {
    global: self.global,
    initial: self.initial,
    output: self.output,
    last_error: None,
    call: CallRecord::new(),
    prepared: [],
    captured_env: None,
    render_depth: 0,
    single_buffers: [],
    single_depth: 0,
    pair_buffers: [],
    pair_depth: 0,
    loader: self.loader,
    module_base: self.module_base,
    modules: self.modules,
    module_stack: [],
    sources: self.sources,
    next_source: self.next_source,
    host_builtins: self.host_builtins,
    runtime: self.runtime,
  }
}

///|
async fn async_run_task(
  interp : Interpreter,
  caller : Env,
  body : Value,
  pos : Position,
) -> Value raise FrostError {
  apply_request_async(interp, {
    env: caller,
    receiver: None,
    callee: body,
    arguments: empty_arguments,
    names: None,
    pos,
  })
}

///|
/// Evaluate a whole program asynchronously with direct-style suspension. The
/// evaluator functions themselves are MoonBit async functions; no explicit
/// continuation frames are stored in Frost values.
pub async fn Interpreter::eval_async(
  self : Interpreter,
  source : String,
) -> Value raise FrostError {
  self.captured_env = None
  defer {
    self.captured_env = None
  }
  let program = lower_program(parse_program(source))
  let failure : Array[FrostError?] = [None]
  @async.with_task_group(async fn(group) {
    self.runtime.group = Some(group)
    self.runtime.semaphore = Some(@semaphore.Semaphore(self.runtime.pool_size))
    group.add_defer(fn() nocancel {
      self.runtime.group = None
      self.runtime.semaphore = None
    })
    ignore(eval_core_async(self, self.global, program)) catch {
      SyntaxError(position, message) =>
        failure[0] = Some(SyntaxError(position, message))
      RuntimeError(position, message) =>
        failure[0] = Some(RuntimeError(position, message))
      IncompleteInput(message) => failure[0] = Some(IncompleteInput(message))
    }
  }) catch {
    Failure(message) =>
      failure[0] = Some(RuntimeError(Position::new(1, 1), message))
    error =>
      failure[0] = Some(RuntimeError(Position::new(1, 1), error.to_string()))
  }
  guard failure[0] is Some(error) else {
    guard self.captured_env is Some(captured) else {
      abort("a program did not record its final frame")
    }
    guard captured.prepare.length() == 1 else {
      abort("a program did not record its answer")
    }
    let value = captured.prepare[0]
    self.global = captured.with_prepare([])
    return value
  }
  raise error
}

///|
async fn eval_operand_async(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  match node.core {
    CNilLit => Value::nil()
    CBoolLit(value) => Value::boolean(value)
    CNumberLit(value) | CStringLit(value) => value
    CModulePath(path) => interp.load_module(path, node.pos)
    CVarRef(name) => value_of(interp, env, name)
    CSelfRef => env.subject_value()
    CPrepared(index) => prepared_value(interp, env, index)
    CAmbientRef(name) => ambient_value_of(env, name)
    _ => eval_core_async(interp, env, node)
  }
}

///|
async fn eval_arguments_async(
  interp : Interpreter,
  env : Env,
  argument_nodes : CoreArguments,
) -> (Array[Value], ArgumentNames?) raise FrostError {
  let count = argument_nodes.length()
  if count == 0 {
    return (empty_arguments, None)
  }
  let values : Array[Value] = Array(capacity=count)
  let names : ArgumentNames = Array(capacity=count)
  let mut any_named = false
  for argument in argument_nodes {
    if argument.name is Some(_) {
      any_named = true
    }
    values.push(eval_operand_async(interp, env, argument.value))
    names.push(argument.name)
  }
  let names_opt : ArgumentNames? = if any_named { Some(names) } else { None }
  (values, names_opt)
}

///|
async fn eval_call_async(
  interp : Interpreter,
  env : Env,
  name : String,
  argument_nodes : CoreArguments,
  position : Position,
) -> Value raise FrostError {
  let callee = lookup_name(interp, env, name)
  let (arguments, names) = eval_arguments_async(interp, env, argument_nodes)
  if !is_callable(callee) && hook_slot_name(name) {
    raise hook_callable_error(name, callee, position)
  }
  apply_request_async(interp, {
    env,
    receiver: None,
    callee,
    arguments,
    names,
    pos: position,
  })
}

///|
async fn eval_ambient_call_async(
  interp : Interpreter,
  env : Env,
  name : String,
  argument_nodes : CoreArguments,
  position : Position,
) -> Value raise FrostError {
  let callee = env.lookup_ambient(name).unwrap_or(Value::nil())
  let (arguments, names) = eval_arguments_async(interp, env, argument_nodes)
  apply_request_async(interp, {
    env,
    receiver: None,
    callee,
    arguments,
    names,
    pos: position,
  })
}

///|
async fn eval_with_async(
  interp : Interpreter,
  env : Env,
  receiver_node : CoreNode,
  value_nodes : Array[CoreNode],
  body : CoreNode,
) -> Value raise FrostError {
  let raw_receiver = eval_operand_async(interp, env, receiver_node)
  let receiver = if raw_receiver.payload is PNil {
    env.subject_value()
  } else {
    raw_receiver
  }
  let values : Array[Value] = Array(capacity=value_nodes.length())
  for value_node in value_nodes {
    values.push(eval_operand_async(interp, env, value_node))
  }
  if body.core is CVarRef(name) {
    return dot_name(interp, receiver, name)
  }
  let frame = with_env(env, receiver)
  if values.is_empty() {
    return eval_core_async(interp, frame, body)
  }
  let saved = interp.prepared
  interp.prepared = values
  errdefer {
    interp.prepared = saved
  }
  let result = eval_core_async(interp, frame, body)
  interp.prepared = saved
  result
}

///|
async fn eval_with_tail_async(
  interp : Interpreter,
  env : Env,
  receiver_node : CoreNode,
  value_nodes : Array[CoreNode],
  body : CoreNode,
) -> AsyncTail raise FrostError {
  let raw_receiver = eval_operand_async(interp, env, receiver_node)
  let receiver = if raw_receiver.payload is PNil {
    env.subject_value()
  } else {
    raw_receiver
  }
  let values : Array[Value] = Array(capacity=value_nodes.length())
  for value_node in value_nodes {
    values.push(eval_operand_async(interp, env, value_node))
  }
  if body.core is CVarRef(name) {
    return AsyncDone(dot_name(interp, receiver, name))
  }
  let frame = with_env(env, receiver)
  if values.is_empty() {
    return eval_tail_async(interp, frame, body)
  }
  let saved = interp.prepared
  interp.prepared = values
  errdefer {
    interp.prepared = saved
  }
  let outcome = eval_tail_async(interp, frame, body)
  interp.prepared = saved
  outcome
}

///|
async fn eval_ucs_atoms_async(
  interp : Interpreter,
  env : Env,
  atoms : Array[CoreCond],
) -> Env? raise FrostError {
  let mut current = env
  for atom in atoms {
    match atom {
      CCondTerm(node) => {
        let value = eval_core_async(interp, current, node)
        if !value.is_truthy() {
          return None
        }
      }
      CCondIs(expression, pattern) => {
        let value = eval_operand_async(interp, current, expression)
        let bindings : PatternBindings = []
        if !match_pattern(interp, current, pattern, value, bindings) {
          return None
        }
        current = bind_pattern_bindings(current, bindings)
      }
    }
  }
  Some(current)
}

///|
async fn eval_ucs_split_async(
  interp : Interpreter,
  env : Env,
  split : CoreSplit,
  scrutinee : Value?,
) -> Value? raise FrostError {
  for branch in split.branches {
    let matched : (Env, CoreTail)? = match branch.kind {
      CTermBranch(atoms, tail) =>
        if eval_ucs_atoms_async(interp, env, atoms) is Some(branch_env) {
          Some((branch_env, tail))
        } else {
          None
        }
      CPatternBranch(pattern, atoms, tail) =>
        if scrutinee is Some(value) {
          let bindings : PatternBindings = []
          if match_pattern(interp, env, pattern, value, bindings) {
            let branch_env = bind_pattern_bindings(env, bindings)
            if eval_ucs_atoms_async(interp, branch_env, atoms)
              is Some(atoms_env) {
              Some((atoms_env, tail))
            } else {
              None
            }
          } else {
            None
          }
        } else {
          abort("a pattern branch belongs to a pattern split")
        }
    }
    if matched is Some((branch_env, tail)) {
      match tail {
        CTailResult(node) =>
          return Some(eval_core_async(interp, branch_env, node))
        CTailNested(inner) =>
          if eval_ucs_async(interp, branch_env, inner) is Some(value) {
            return Some(value)
          }
      }
    }
  }
  if split.else_branch is Some(node) {
    Some(eval_core_async(interp, env, node))
  } else {
    None
  }
}

///|
async fn eval_ucs_async(
  interp : Interpreter,
  env : Env,
  ucs : CoreUcs,
) -> Value? raise FrostError {
  match ucs {
    CTermSplit(split) => eval_ucs_split_async(interp, env, split, None)
    CPatternSplit(scrutinee, split) => {
      let value = eval_operand_async(interp, env, scrutinee)
      eval_ucs_split_async(interp, env, split, Some(value))
    }
  }
}

///|
async fn eval_core_async(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  match node.core {
    CNilLit => Value::nil()
    CBoolLit(value) => Value::boolean(value)
    CNumberLit(value) | CStringLit(value) => value
    CModulePath(path) => interp.load_module(path, node.pos)
    CInterpolated(pieces) => {
      let builder = StringBuilder()
      for piece in pieces {
        match piece {
          CText(text) => builder.write_string(text)
          CHole(hole) => {
            let value = eval_core_async(interp, env, hole)
            interp.write_text(env, value, builder, hole.pos)
          }
        }
      }
      Value::string(builder.to_string())
    }
    CVarRef(name) => value_of(interp, env, name)
    CAmbientRef(name) => ambient_value_of(env, name)
    CAmbientCall(name, argument_nodes) =>
      eval_ambient_call_async(interp, env, name, argument_nodes, node.pos)
    CSelfRef => env.subject_value()
    CPrepared(index) => prepared_value(interp, env, index)
    CVectorLit(items) => {
      let values : Array[Value] = []
      for item in items {
        match item {
          CVectorValue(item_node) =>
            values.push(eval_core_async(interp, env, item_node))
          CVectorSpread(spread_node) => {
            let spread = eval_core_async(interp, env, spread_node)
            match spread.payload {
              PVector(VectorValue(elements)) =>
                values.push_iter(elements.iter())
              PNil => ()
              _ =>
                raise eval_error(
                  spread_node.pos,
                  "`..` expects a vector or nil, got \{spread.type_name()}",
                )
            }
          }
        }
      }
      Value::vector(@vector.from_array(values))
    }
    CMapLit(entries) => {
      let pairs : Array[(String, Value)] = Array(capacity=entries.length())
      for entry in entries {
        let (key_node, value_node) = entry
        let key_value = eval_core_async(interp, env, key_node)
        let key = map_key_of(interp, env, key_value, key_node.pos)
        let value = eval_core_async(interp, env, value_node)
        pairs.push((key, value))
      }
      Value::map(@sorted_map.SortedMap(pairs))
    }
    CFnLit(params, body) => Value::function(Plain(params, body))
    CCall(name, argument_nodes) =>
      eval_call_async(interp, env, name, argument_nodes, node.pos)
    CWith(receiver_node, value_nodes, body) =>
      eval_with_async(interp, env, receiver_node, value_nodes, body)
    CUcs(ucs) =>
      if eval_ucs_async(interp, env, ucs) is Some(value) {
        value
      } else {
        Value::nil()
      }
    CLet(name, value_node, body) => {
      let value = eval_operand_async(interp, env, value_node)
      let next_env = if name is Some(name) {
        env.bind(name, value)
      } else {
        env
      }
      eval_core_async(interp, next_env, body)
    }
    CPrepare(inputs, body) => {
      let slots : Array[Value] = Array(capacity=inputs.length())
      let prepared_env = env.with_prepare(slots)
      for input in inputs {
        let value = eval_core_async(interp, prepared_env, input)
        slots.push(value)
      }
      eval_core_async(interp, prepared_env, body)
    }
    CEnvValue => {
      interp.captured_env = Some(env)
      env.subject_value()
    }
    CIf(condition, then_node, else_node) => {
      let value = eval_core_async(interp, env, condition)
      if value.is_truthy() {
        eval_core_async(interp, env, then_node)
      } else {
        eval_core_async(interp, env, else_node)
      }
    }
    CUnary(op, operand) => {
      let value = eval_operand_async(interp, env, operand)
      match op {
        Neg =>
          match value.payload {
            PNumber(number) => Value::number(-number)
            _ => {
              guard eval_env_hook(
                  interp,
                  env,
                  "&neg",
                  value,
                  empty_arguments,
                  node.pos,
                )
                is Some(result) else {
                raise eval_error(
                  node.pos,
                  "`-` expects a number or a `&neg` hook, got \{value.type_name()}",
                )
              }
              result
            }
          }
        Not => Value::boolean(!value.is_truthy())
      }
    }
    CBin(op, left_node, right_node) => {
      let left = eval_operand_async(interp, env, left_node)
      let right = eval_operand_async(interp, env, right_node)
      eval_binary(interp, env, op, left, right, node.pos)
    }
    CAnd(left_node, right_node) => {
      let left = eval_operand_async(interp, env, left_node)
      if left.is_truthy() {
        eval_core_async(interp, env, right_node)
      } else {
        left
      }
    }
    COr(left_node, right_node) => {
      let left = eval_operand_async(interp, env, left_node)
      if left.is_truthy() {
        left
      } else {
        eval_core_async(interp, env, right_node)
      }
    }
  }
}

///|
async fn eval_tail_async(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> AsyncTail raise FrostError {
  match node.core {
    CLet(name, value_node, body) => {
      let value = eval_operand_async(interp, env, value_node)
      let next_env = if name is Some(name) {
        env.bind(name, value)
      } else {
        env
      }
      eval_tail_async(interp, next_env, body)
    }
    CPrepare(inputs, body) => {
      let slots : Array[Value] = Array(capacity=inputs.length())
      let prepared_env = env.with_prepare(slots)
      for input in inputs {
        let value = eval_core_async(interp, prepared_env, input)
        slots.push(value)
      }
      eval_tail_async(interp, prepared_env, body)
    }
    CIf(condition, then_node, else_node) => {
      let value = eval_core_async(interp, env, condition)
      if value.is_truthy() {
        eval_tail_async(interp, env, then_node)
      } else {
        eval_tail_async(interp, env, else_node)
      }
    }
    CAnd(left_node, right_node) => {
      let left = eval_operand_async(interp, env, left_node)
      if left.is_truthy() {
        eval_tail_async(interp, env, right_node)
      } else {
        AsyncDone(left)
      }
    }
    COr(left_node, right_node) => {
      let left = eval_operand_async(interp, env, left_node)
      if left.is_truthy() {
        AsyncDone(left)
      } else {
        eval_tail_async(interp, env, right_node)
      }
    }
    CWith(receiver_node, value_nodes, body) =>
      eval_with_tail_async(interp, env, receiver_node, value_nodes, body)
    CCall(name, argument_nodes) => {
      let callee = lookup_name(interp, env, name)
      let (arguments, names) = eval_arguments_async(interp, env, argument_nodes)
      if !is_callable(callee) && hook_slot_name(name) {
        raise hook_callable_error(name, callee, node.pos)
      }
      AsyncCall({
        env,
        receiver: None,
        callee,
        arguments,
        names,
        pos: node.pos,
      })
    }
    CAmbientCall(name, argument_nodes) => {
      let callee = env.lookup_ambient(name).unwrap_or(Value::nil())
      let (arguments, names) = eval_arguments_async(interp, env, argument_nodes)
      AsyncCall({
        env,
        receiver: None,
        callee,
        arguments,
        names,
        pos: node.pos,
      })
    }
    _ => AsyncDone(eval_core_async(interp, env, node))
  }
}

///|
fn request_builtin_call(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> BuiltinCall {
  {
    interp,
    caller: request.env,
    receiver: request.receiver,
    arguments: BuiltinArguments::from_array(request.arguments),
    pos: request.pos,
  }
}

///|
async fn call_callback_async(
  interp : Interpreter,
  caller : Env,
  function : Value,
  arguments : Array[Value],
  pos : Position,
) -> Value raise FrostError {
  apply_request_async(interp, {
    env: caller,
    receiver: None,
    callee: function,
    arguments,
    names: None,
    pos,
  })
}

///|
async fn builtin_map_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "map", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      expect_function(arguments[0], "map", request.pos)
      let results : Array[Value] = Array(capacity=items.length())
      let mut index = 0
      while index < items.length() {
        results.push(
          call_callback_async(
            interp,
            request.env,
            arguments[0],
            [items[index]],
            request.pos,
          ),
        )
        index += 1
      }
      Value::vector(@vector.from_array(results))
    }
    PMap(MapValue(entries)) => {
      expect_function(arguments[0], "map", request.pos)
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      let results : Array[(String, Value)] = []
      for (key, value) in pairs {
        let result = call_callback_async(
          interp,
          request.env,
          arguments[0],
          [Value::string(key), value],
          request.pos,
        )
        results.push((key, result))
      }
      Value::map(@sorted_map.SortedMap(results))
    }
    _ => raise type_error("map", "a vector or map", receiver, request.pos)
  }
}

///|
async fn builtin_filter_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "filter", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      expect_function(arguments[0], "filter", request.pos)
      let results : Array[Value] = []
      let mut index = 0
      while index < items.length() {
        let item = items[index]
        let keep = call_callback_async(
          interp,
          request.env,
          arguments[0],
          [item],
          request.pos,
        )
        if keep.is_truthy() {
          results.push(item)
        }
        index += 1
      }
      Value::vector(@vector.from_array(results))
    }
    PMap(MapValue(entries)) => {
      expect_function(arguments[0], "filter", request.pos)
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      let results : Array[(String, Value)] = []
      for (key, value) in pairs {
        let keep = call_callback_async(
          interp,
          request.env,
          arguments[0],
          [Value::string(key), value],
          request.pos,
        )
        if keep.is_truthy() {
          results.push((key, value))
        }
      }
      Value::map(@sorted_map.SortedMap(results))
    }
    _ => raise type_error("filter", "a vector or map", receiver, request.pos)
  }
}

///|
async fn builtin_fold_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "fold", 2)
  let function = arguments[1]
  expect_function(function, "fold", request.pos)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let mut accumulator = arguments[0]
      let mut index = 0
      while index < items.length() {
        accumulator = call_callback_async(
          interp,
          request.env,
          function,
          [accumulator, items[index]],
          request.pos,
        )
        index += 1
      }
      accumulator
    }
    PMap(MapValue(entries)) => {
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      let mut accumulator = arguments[0]
      for (key, value) in pairs {
        accumulator = call_callback_async(
          interp,
          request.env,
          function,
          [accumulator, Value::string(key), value],
          request.pos,
        )
      }
      accumulator
    }
    _ => raise type_error("fold", "a vector or map", receiver, request.pos)
  }
}

///|
async fn builtin_each_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "each", 1)
  let function = arguments[0]
  expect_function(function, "each", request.pos)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let mut index = 0
      while index < items.length() {
        ignore(
          call_callback_async(
            interp,
            request.env,
            function,
            [items[index]],
            request.pos,
          ),
        )
        index += 1
      }
    }
    PMap(MapValue(entries)) => {
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      for (key, value) in pairs {
        ignore(
          call_callback_async(
            interp,
            request.env,
            function,
            [Value::string(key), value],
            request.pos,
          ),
        )
      }
    }
    _ => raise type_error("each", "a vector or map", receiver, request.pos)
  }
  Value::nil()
}

///|
async fn builtin_makei_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let call = request_builtin_call(interp, request)
  let arguments = expect_arguments(call, "makei", 2)
  let count = expect_index(arguments[0], "makei", request.pos)
  expect_function(arguments[1], "makei", request.pos)
  check_item_limit("makei", count.to_int64(), request.pos)
  let results : Array[Value] = Array(capacity=count)
  let mut index = 0
  while index < count {
    results.push(
      call_callback_async(
        interp,
        request.env,
        arguments[1],
        [Value::number(index.to_double())],
        request.pos,
      ),
    )
    index += 1
  }
  Value::vector(@vector.from_array(results))
}

///|
async fn builtin_sort_by_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "sort_by", 1)
  let items = expect_vector(receiver, "sort_by", request.pos)
  let function = arguments[0]
  expect_function(function, "sort_by", request.pos)
  let entries : Array[(Value, Value)] = Array(capacity=items.length())
  let mut numeric = true
  let mut index = 0
  while index < items.length() {
    let item = items[index]
    let key = call_callback_async(
      interp,
      request.env,
      function,
      [item],
      request.pos,
    )
    if numeric && !is_ordered_number(key) {
      numeric = false
    }
    entries.push((key, item))
    index += 1
  }
  if numeric {
    let view = entries.mut_view()
    view.stable_sort_by(compare_ordered_entries)
  } else {
    let compare : ((Value, Value), (Value, Value)) -> Int32 raise FrostError = (
      left,
      right,
    ) => {
      compare_values(
        interp,
        request.env,
        left.0,
        right.0,
        "sort_by",
        request.pos,
        0,
      )
    }
    sort_values(entries, compare)
  }
  let ordered : Array[Value] = Array(capacity=entries.length())
  for (_, item) in entries {
    ordered.push(item)
  }
  Value::vector(@vector.from_array(ordered))
}

///|
async fn apply_request_async(
  interp : Interpreter,
  request : AsyncCallRequest,
) -> Value raise FrostError {
  let mut current = request
  for ;; {
    match current.callee.payload {
      PFunction(Plain(params, body)) => {
        let call_env = if current.names is Some(names) {
          bind_named_arguments(
            interp,
            current.env,
            current.receiver,
            params,
            current.arguments,
            names,
            current.pos,
          )
        } else {
          bind_positional_arguments(
            interp,
            current.env,
            current.receiver,
            params,
            current.arguments,
          )
        }
        match eval_tail_async(interp, call_env, body) {
          AsyncDone(value) => return value
          AsyncCall(next) => current = next
        }
      }
      PFunction(Builtin(name, _, builtin)) => {
        if current.names is Some(names) {
          for argument_name in names {
            if argument_name is Some(argument_name) {
              raise eval_error(
                current.pos,
                "builtin `\{name}` does not take the named argument `\{argument_name}`",
              )
            }
          }
        }
        match name {
          "map" => return builtin_map_async(interp, current)
          "filter" => return builtin_filter_async(interp, current)
          "fold" => return builtin_fold_async(interp, current)
          "each" => return builtin_each_async(interp, current)
          "makei" => return builtin_makei_async(interp, current)
          "sort_by" => return builtin_sort_by_async(interp, current)
          _ => {
            let arguments = BuiltinArguments::from_array(current.arguments)
            return call_builtin(
              builtin,
              interp,
              current.env,
              current.receiver,
              arguments,
              current.pos,
            )
          }
        }
      }
      PFunction(AsyncHost(name, mode, f)) => {
        if current.names is Some(names) {
          for argument_name in names {
            if argument_name is Some(argument_name) {
              raise eval_error(
                current.pos,
                "builtin `\{name}` does not take the named argument `\{argument_name}`",
              )
            }
          }
        }
        let result = run_async_host(interp, mode, f, current.arguments)
        match result {
          AsyncOk(value) => return value
          AsyncFailed(reason) => {
            interp.last_error = Some(reason)
            return Value::nil()
          }
        }
      }
      _ => {
        let table = subject_environment(current.callee)
        guard table.get("&call") is Some(call_value) else {
          raise cannot_call_error(current.callee, current.pos)
        }
        guard is_callable(call_value) else {
          raise hook_callable_error("&call", call_value, current.pos)
        }
        current = {
          env: with_env(current.env, current.callee),
          receiver: None,
          callee: call_value,
          arguments: current.arguments,
          names: current.names,
          pos: current.pos,
        }
      }
    }
  }
}
