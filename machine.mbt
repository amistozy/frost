///|
/// The continuation of one resumable evaluation step. A continuation receives
/// the value produced by the step it follows and answers the next machine
/// state. Closures stored here make the evaluator stack explicit, so a host
/// async call can suspend and resume without coloring Frost source in CPS.
#unsafe_cycle_free
priv struct MachineCont {
  run : (Value) -> MachineState raise FrostError
}

///|
/// The next step of the resumable evaluator.
#unsafe_cycle_free
priv enum MachineState {
  Done(Value)
  Eval(Env, CoreNode, MachineCont)
  Deliver(Value, MachineCont)
  Call(CallRequest, MachineCont)
  Suspend(
    String,
    AsyncHostMode,
    AsyncHostFn,
    Array[Value],
    Position,
    MachineCont,
  )
}

///|
/// One pending call in the machine, including the optional receiver a dot or a
/// hook supplied.
#unsafe_cycle_free
priv struct CallRequest {
  env : Env
  receiver : Value?
  callee : Value
  arguments : Array[Value]
  names : ArgumentNames?
  pos : Position
}

///|
#unsafe_cycle_free
priv struct ArgsFinish {
  run : (Array[Value], ArgumentNames?) -> MachineState raise FrostError
}

///|
#unsafe_cycle_free
priv struct MissCont {
  run : () -> MachineState raise FrostError
}

///|
fn machine_cont(run : (Value) -> MachineState raise FrostError) -> MachineCont {
  { run, }
}

///|
fn machine_done_cont() -> MachineCont {
  machine_cont(value => MachineState::Done(value))
}

///|
fn machine_miss_cont(run : () -> MachineState raise FrostError) -> MissCont {
  { run, }
}

///|
/// Evaluate a program synchronously with the resumable machine. Reaching a
/// host async call raises a runtime error telling the caller to use
/// `eval_async`.
fn machine_eval_program_sync(
  interp : Interpreter,
  program : CoreNode,
) -> Value raise FrostError {
  drive_machine_sync(
    interp,
    MachineState::Eval(interp.global, program, machine_done_cont()),
  )
}

///|
/// Evaluate a program on MoonBit's async runtime. Host async calls suspend the
/// current Frost coroutine and are awaited directly.
async fn machine_eval_program_async(
  interp : Interpreter,
  program : CoreNode,
) -> Value raise FrostError {
  drive_machine_async(
    interp,
    MachineState::Eval(interp.global, program, machine_done_cont()),
  )
}

///|
fn drive_machine_sync(
  interp : Interpreter,
  state : MachineState,
) -> Value raise FrostError {
  let mut current = state
  for ;; {
    match current {
      Done(value) => return value
      Deliver(value, k) => current = (k.run)(value)
      Eval(env, node, k) => current = machine_eval_step(interp, env, node, k)
      Call(request, k) => current = machine_call_step(interp, request, k)
      Suspend(name, _, _, _, pos, _) =>
        raise eval_error(
          pos,
          "`\{name}` is a host async function; call Interpreter::eval_async",
        )
    }
  }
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
async fn drive_machine_async(
  interp : Interpreter,
  state : MachineState,
) -> Value raise FrostError {
  let mut current = state
  for ;; {
    match current {
      Done(value) => return value
      Deliver(value, k) => current = (k.run)(value)
      Eval(env, node, k) => current = machine_eval_step(interp, env, node, k)
      Call(request, k) => current = machine_call_step(interp, request, k)
      Suspend(_, mode, f, arguments, _, k) => {
        let result = run_async_host(interp, mode, f, arguments)
        let value = match result {
          AsyncOk(value) => value
          AsyncFailed(reason) => {
            interp.last_error = Some(reason)
            Value::nil()
          }
        }
        current = (k.run)(value)
      }
    }
  }
}

///|
/// Evaluate a whole program asynchronously, driving spawned Frost tasks in the
/// same structured-concurrency group and limiting pooled host async calls to
/// the configured fixed coroutine pool size.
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
    ignore(machine_eval_program_async(self, program)) catch {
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
/// Make an independent interpreter context for one spawned Frost task. Shared
/// tables and the output buffer are shared, while scratch slots and the error
/// slot belong to the task.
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
async fn machine_run_task(
  interp : Interpreter,
  caller : Env,
  body : Value,
  pos : Position,
) -> Value raise FrostError {
  drive_machine_async(
    interp,
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: body,
        arguments: empty_arguments,
        names: None,
        pos,
      },
      machine_done_cont(),
    ),
  )
}

///|
fn machine_call_step(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  match request.callee.payload {
    PFunction(Plain(params, body)) => {
      let call_env = if request.names is Some(names) {
        bind_named_arguments(
          interp,
          request.env,
          request.receiver,
          params,
          request.arguments,
          names,
          request.pos,
        )
      } else {
        bind_positional_arguments(
          interp,
          request.env,
          request.receiver,
          params,
          request.arguments,
        )
      }
      MachineState::Eval(call_env, body, k)
    }
    PFunction(Builtin(name, _, builtin)) => {
      if request.names is Some(names) {
        for argument_name in names {
          if argument_name is Some(argument_name) {
            raise eval_error(
              request.pos,
              "builtin `\{name}` does not take the named argument `\{argument_name}`",
            )
          }
        }
      }
      match name {
        "map" => machine_builtin_map(interp, request, k)
        "filter" => machine_builtin_filter(interp, request, k)
        "fold" => machine_builtin_fold(interp, request, k)
        "each" => machine_builtin_each(interp, request, k)
        "makei" => machine_builtin_makei(interp, request, k)
        "sort_by" => machine_builtin_sort_by(interp, request, k)
        _ => {
          let arguments = BuiltinArguments::from_array(request.arguments)
          let value = call_builtin(
            builtin,
            interp,
            request.env,
            request.receiver,
            arguments,
            request.pos,
          )
          MachineState::Deliver(value, k)
        }
      }
    }
    PFunction(AsyncHost(name, mode, f)) => {
      if request.names is Some(names) {
        for argument_name in names {
          if argument_name is Some(argument_name) {
            raise eval_error(
              request.pos,
              "builtin `\{name}` does not take the named argument `\{argument_name}`",
            )
          }
        }
      }
      MachineState::Suspend(name, mode, f, request.arguments, request.pos, k)
    }
    _ => {
      let table = subject_environment(request.callee)
      guard table.get("&call") is Some(call_value) else {
        raise cannot_call_error(request.callee, request.pos)
      }
      guard is_callable(call_value) else {
        raise hook_callable_error("&call", call_value, request.pos)
      }
      MachineState::Call(
        {
          env: with_env(request.env, request.callee),
          receiver: None,
          callee: call_value,
          arguments: request.arguments,
          names: request.names,
          pos: request.pos,
        },
        k,
      )
    }
  }
}

///|
fn machine_eval_args(
  interp : Interpreter,
  env : Env,
  nodes : CoreArguments,
  index : Int32,
  values : Array[Value],
  names : ArgumentNames,
  any_named : Bool,
  finish : ArgsFinish,
) -> MachineState raise FrostError {
  if index >= nodes.length() {
    let names_opt : ArgumentNames? = if any_named { Some(names) } else { None }
    (finish.run)(values, names_opt)
  } else {
    let argument = nodes[index]
    let next_index = index + 1
    let next_named = any_named || argument.name is Some(_)
    let next = machine_cont(value => {
      values.push(value)
      names.push(argument.name)
      machine_eval_args(
        interp, env, nodes, next_index, values, names, next_named, finish,
      )
    })
    MachineState::Eval(env, argument.value, next)
  }
}

///|
fn machine_eval_vector_items(
  interp : Interpreter,
  env : Env,
  items : Array[CoreVectorItem],
  index : Int32,
  values : Array[Value],
  k : MachineCont,
) -> MachineState {
  if index >= items.length() {
    MachineState::Deliver(Value::vector(@vector.from_array(values)), k)
  } else {
    let item = items[index]
    let next_index = index + 1
    let node = match item {
      CVectorValue(node) => node
      CVectorSpread(node) => node
    }
    let next = machine_cont(value => {
      match item {
        CVectorValue(_) => values.push(value)
        CVectorSpread(_) =>
          match value.payload {
            PVector(VectorValue(elements)) => values.push_iter(elements.iter())
            PNil => ()
            _ =>
              raise eval_error(
                node.pos,
                "`..` expects a vector or nil, got \{value.type_name()}",
              )
          }
      }
      machine_eval_vector_items(interp, env, items, next_index, values, k)
    })
    MachineState::Eval(env, node, next)
  }
}

///|
fn machine_eval_map_entries(
  interp : Interpreter,
  env : Env,
  entries : Array[(CoreNode, CoreNode)],
  index : Int32,
  pairs : Array[(String, Value)],
  k : MachineCont,
) -> MachineState {
  if index >= entries.length() {
    MachineState::Deliver(Value::map(@sorted_map.SortedMap(pairs)), k)
  } else {
    let (key_node, value_node) = entries[index]
    let next_index = index + 1
    let next_key = machine_cont(key_value => {
      let key = map_key_of(interp, env, key_value, key_node.pos)
      let next_value = machine_cont(value => {
        pairs.push((key, value))
        machine_eval_map_entries(interp, env, entries, next_index, pairs, k)
      })
      MachineState::Eval(env, value_node, next_value)
    })
    MachineState::Eval(env, key_node, next_key)
  }
}

///|
fn machine_eval_pieces(
  interp : Interpreter,
  env : Env,
  pieces : Array[CorePiece],
  start : Int32,
  builder : StringBuilder,
  k : MachineCont,
) -> MachineState {
  let mut index = start
  while index < pieces.length() {
    match pieces[index] {
      CText(text) => {
        builder.write_string(text)
        index += 1
      }
      CHole(hole) => {
        let next_index = index + 1
        let next = machine_cont(value => {
          interp.write_text(env, value, builder, hole.pos)
          machine_eval_pieces(interp, env, pieces, next_index, builder, k)
        })
        return MachineState::Eval(env, hole, next)
      }
    }
  }
  MachineState::Deliver(Value::string(builder.to_string()), k)
}

///|
fn machine_eval_prepare(
  interp : Interpreter,
  env : Env,
  inputs : Array[CoreNode],
  index : Int32,
  slots : Array[Value],
  body : CoreNode,
  k : MachineCont,
) -> MachineState {
  if index >= inputs.length() {
    MachineState::Eval(env, body, k)
  } else {
    let next_index = index + 1
    let next = machine_cont(value => {
      slots.push(value)
      machine_eval_prepare(interp, env, inputs, next_index, slots, body, k)
    })
    MachineState::Eval(env, inputs[index], next)
  }
}

///|
fn machine_eval_with_values(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  value_nodes : Array[CoreNode],
  index : Int32,
  values : Array[Value],
  body : CoreNode,
  k : MachineCont,
) -> MachineState {
  if index < value_nodes.length() {
    let next_index = index + 1
    let next = machine_cont(value => {
      values.push(value)
      machine_eval_with_values(
        interp, env, receiver, value_nodes, next_index, values, body, k,
      )
    })
    MachineState::Eval(env, value_nodes[index], next)
  } else if body.core is CVarRef(name) {
    MachineState::Deliver(dot_name(interp, receiver, name), k)
  } else if value_nodes.is_empty() {
    MachineState::Eval(with_env(env, receiver), body, k)
  } else {
    let frame = with_env(env, receiver)
    let saved = interp.prepared
    interp.prepared = values
    let restore = machine_cont(value => {
      interp.prepared = saved
      MachineState::Deliver(value, k)
    })
    MachineState::Eval(frame, body, restore)
  }
}

///|
fn machine_eval_ucs(
  interp : Interpreter,
  env : Env,
  ucs : CoreUcs,
  k : MachineCont,
  miss : MissCont,
) -> MachineState raise FrostError {
  match ucs {
    CTermSplit(split) =>
      machine_eval_ucs_split(interp, env, split, None, 0, k, miss)
    CPatternSplit(scrutinee, split) => {
      let next = machine_cont(value => {
        machine_eval_ucs_split(interp, env, split, Some(value), 0, k, miss)
      })
      MachineState::Eval(env, scrutinee, next)
    }
  }
}

///|
fn machine_eval_ucs_split(
  interp : Interpreter,
  env : Env,
  split : CoreSplit,
  scrutinee : Value?,
  index : Int32,
  k : MachineCont,
  miss : MissCont,
) -> MachineState raise FrostError {
  if index >= split.branches.length() {
    if split.else_branch is Some(node) {
      MachineState::Eval(env, node, k)
    } else {
      (miss.run)()
    }
  } else {
    let next_index = index + 1
    let next_miss = machine_miss_cont(() => {
      machine_eval_ucs_split(interp, env, split, scrutinee, next_index, k, miss)
    })
    let branch = split.branches[index]
    match branch.kind {
      CTermBranch(atoms, tail) =>
        machine_eval_ucs_atoms(interp, env, atoms, 0, tail, k, next_miss)
      CPatternBranch(pattern, atoms, tail) => {
        guard scrutinee is Some(value) else {
          abort("a pattern branch belongs to a pattern split")
        }
        let bindings : PatternBindings = []
        if match_pattern(interp, env, pattern, value, bindings) {
          let branch_env = bind_pattern_bindings(env, bindings)
          machine_eval_ucs_atoms(
            interp, branch_env, atoms, 0, tail, k, next_miss,
          )
        } else {
          (next_miss.run)()
        }
      }
    }
  }
}

///|
fn machine_eval_ucs_atoms(
  interp : Interpreter,
  env : Env,
  atoms : Array[CoreCond],
  index : Int32,
  tail : CoreTail,
  k : MachineCont,
  miss : MissCont,
) -> MachineState raise FrostError {
  if index >= atoms.length() {
    match tail {
      CTailResult(node) => MachineState::Eval(env, node, k)
      CTailNested(inner) => machine_eval_ucs(interp, env, inner, k, miss)
    }
  } else {
    let next_index = index + 1
    match atoms[index] {
      CCondTerm(node) => {
        let next = machine_cont(value => {
          if value.is_truthy() {
            machine_eval_ucs_atoms(
              interp, env, atoms, next_index, tail, k, miss,
            )
          } else {
            (miss.run)()
          }
        })
        MachineState::Eval(env, node, next)
      }
      CCondIs(expression, pattern) => {
        let next = machine_cont(value => {
          let bindings : PatternBindings = []
          if match_pattern(interp, env, pattern, value, bindings) {
            let next_env = bind_pattern_bindings(env, bindings)
            machine_eval_ucs_atoms(
              interp, next_env, atoms, next_index, tail, k, miss,
            )
          } else {
            (miss.run)()
          }
        })
        MachineState::Eval(env, expression, next)
      }
    }
  }
}

///|
fn machine_eval_step(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
  k : MachineCont,
) -> MachineState raise FrostError {
  match node.core {
    CNilLit => MachineState::Deliver(Value::nil(), k)
    CBoolLit(value) => MachineState::Deliver(Value::boolean(value), k)
    CNumberLit(value) | CStringLit(value) => MachineState::Deliver(value, k)
    CModulePath(path) =>
      MachineState::Deliver(interp.load_module(path, node.pos), k)
    CInterpolated(pieces) =>
      machine_eval_pieces(interp, env, pieces, 0, StringBuilder(), k)
    CVarRef(name) => MachineState::Deliver(value_of(interp, env, name), k)
    CAmbientRef(name) => MachineState::Deliver(ambient_value_of(env, name), k)
    CAmbientCall(name, argument_nodes) => {
      let callee = env.lookup_ambient(name).unwrap_or(Value::nil())
      let finish : ArgsFinish = {
        run: (arguments, names) => {
          MachineState::Call(
            { env, receiver: None, callee, arguments, names, pos: node.pos, },
            k,
          )
        },
      }
      machine_eval_args(interp, env, argument_nodes, 0, [], [], false, finish)
    }
    CSelfRef => MachineState::Deliver(env.subject_value(), k)
    CPrepared(index) =>
      MachineState::Deliver(prepared_value(interp, env, index), k)
    CVectorLit(items) => machine_eval_vector_items(interp, env, items, 0, [], k)
    CMapLit(entries) => machine_eval_map_entries(interp, env, entries, 0, [], k)
    CFnLit(params, body) =>
      MachineState::Deliver(Value::function(Plain(params, body)), k)
    CCall(name, argument_nodes) => {
      let callee = lookup_name(interp, env, name)
      let finish : ArgsFinish = {
        run: (arguments, names) => {
          if !is_callable(callee) && hook_slot_name(name) {
            raise hook_callable_error(name, callee, node.pos)
          }
          MachineState::Call(
            { env, receiver: None, callee, arguments, names, pos: node.pos, },
            k,
          )
        },
      }
      machine_eval_args(interp, env, argument_nodes, 0, [], [], false, finish)
    }
    CWith(receiver_node, value_nodes, body) => {
      let next = machine_cont(raw_receiver => {
        let receiver = if raw_receiver.payload is PNil {
          env.subject_value()
        } else {
          raw_receiver
        }
        let values : Array[Value] = Array(capacity=value_nodes.length())
        machine_eval_with_values(
          interp, env, receiver, value_nodes, 0, values, body, k,
        )
      })
      MachineState::Eval(env, receiver_node, next)
    }
    CUcs(ucs) => {
      let miss = machine_miss_cont(() => MachineState::Deliver(Value::nil(), k))
      machine_eval_ucs(interp, env, ucs, k, miss)
    }
    CLet(name, value_node, body) => {
      let next = machine_cont(value => {
        if name is Some(name) {
          MachineState::Eval(env.bind(name, value), body, k)
        } else {
          MachineState::Eval(env, body, k)
        }
      })
      MachineState::Eval(env, value_node, next)
    }
    CPrepare(inputs, body) => {
      let slots : Array[Value] = Array(capacity=inputs.length())
      let prepared_env = env.with_prepare(slots)
      machine_eval_prepare(interp, prepared_env, inputs, 0, slots, body, k)
    }
    CEnvValue => {
      interp.captured_env = Some(env)
      MachineState::Deliver(env.subject_value(), k)
    }
    CIf(condition, then_node, else_node) => {
      let next = machine_cont(value => {
        if value.is_truthy() {
          MachineState::Eval(env, then_node, k)
        } else {
          MachineState::Eval(env, else_node, k)
        }
      })
      MachineState::Eval(env, condition, next)
    }
    CUnary(op, operand) => {
      let next = machine_cont(value => {
        let result = match op {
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
        MachineState::Deliver(result, k)
      })
      MachineState::Eval(env, operand, next)
    }
    CBin(op, left_node, right_node) => {
      let next_left = machine_cont(left => {
        let next_right = machine_cont(right => {
          let result = eval_binary(interp, env, op, left, right, node.pos)
          MachineState::Deliver(result, k)
        })
        MachineState::Eval(env, right_node, next_right)
      })
      MachineState::Eval(env, left_node, next_left)
    }
    CAnd(left_node, right_node) => {
      let next = machine_cont(left => {
        if left.is_truthy() {
          MachineState::Eval(env, right_node, k)
        } else {
          MachineState::Deliver(left, k)
        }
      })
      MachineState::Eval(env, left_node, next)
    }
    COr(left_node, right_node) => {
      let next = machine_cont(left => {
        if left.is_truthy() {
          MachineState::Deliver(left, k)
        } else {
          MachineState::Eval(env, right_node, k)
        }
      })
      MachineState::Eval(env, left_node, next)
    }
  }
}

///|
fn request_builtin_call(
  interp : Interpreter,
  request : CallRequest,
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
fn machine_builtin_map(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "map", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      expect_function(arguments[0], "map", request.pos)
      machine_map_vector(
        request.env,
        arguments[0],
        items,
        0,
        [],
        request.pos,
        k,
      )
    }
    PMap(MapValue(entries)) => {
      expect_function(arguments[0], "map", request.pos)
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      machine_map_entries(
        request.env,
        arguments[0],
        pairs,
        0,
        [],
        request.pos,
        k,
      )
    }
    _ => raise type_error("map", "a vector or map", receiver, request.pos)
  }
}

///|
fn machine_map_vector(
  caller : Env,
  function : Value,
  items : @vector.Vector[Value],
  index : Int32,
  results : Array[Value],
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= items.length() {
    MachineState::Deliver(Value::vector(@vector.from_array(results)), k)
  } else {
    let next_index = index + 1
    let item = items[index]
    let next = machine_cont(value => {
      results.push(value)
      machine_map_vector(caller, function, items, next_index, results, pos, k)
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [item],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_map_entries(
  caller : Env,
  function : Value,
  entries : Array[(String, Value)],
  index : Int32,
  results : Array[(String, Value)],
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= entries.length() {
    MachineState::Deliver(Value::map(@sorted_map.SortedMap(results)), k)
  } else {
    let next_index = index + 1
    let (key, value) = entries[index]
    let next = machine_cont(result => {
      results.push((key, result))
      machine_map_entries(
        caller, function, entries, next_index, results, pos, k,
      )
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [Value::string(key), value],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_builtin_filter(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "filter", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      expect_function(arguments[0], "filter", request.pos)
      machine_filter_vector(
        request.env,
        arguments[0],
        items,
        0,
        [],
        request.pos,
        k,
      )
    }
    PMap(MapValue(entries)) => {
      expect_function(arguments[0], "filter", request.pos)
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      machine_filter_entries(
        request.env,
        arguments[0],
        pairs,
        0,
        [],
        request.pos,
        k,
      )
    }
    _ => raise type_error("filter", "a vector or map", receiver, request.pos)
  }
}

///|
fn machine_filter_vector(
  caller : Env,
  function : Value,
  items : @vector.Vector[Value],
  index : Int32,
  results : Array[Value],
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= items.length() {
    MachineState::Deliver(Value::vector(@vector.from_array(results)), k)
  } else {
    let next_index = index + 1
    let item = items[index]
    let next = machine_cont(value => {
      if value.is_truthy() {
        results.push(item)
      }
      machine_filter_vector(
        caller, function, items, next_index, results, pos, k,
      )
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [item],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_filter_entries(
  caller : Env,
  function : Value,
  entries : Array[(String, Value)],
  index : Int32,
  results : Array[(String, Value)],
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= entries.length() {
    MachineState::Deliver(Value::map(@sorted_map.SortedMap(results)), k)
  } else {
    let next_index = index + 1
    let (key, value) = entries[index]
    let next = machine_cont(result => {
      if result.is_truthy() {
        results.push((key, value))
      }
      machine_filter_entries(
        caller, function, entries, next_index, results, pos, k,
      )
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [Value::string(key), value],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_builtin_fold(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "fold", 2)
  let initial = arguments[0]
  expect_function(arguments[1], "fold", request.pos)
  let function = arguments[1]
  match receiver.payload {
    PVector(VectorValue(items)) =>
      machine_fold_vector(
        request.env,
        function,
        items,
        0,
        initial,
        request.pos,
        k,
      )
    PMap(MapValue(entries)) => {
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      machine_fold_entries(
        request.env,
        function,
        pairs,
        0,
        initial,
        request.pos,
        k,
      )
    }
    _ => raise type_error("fold", "a vector or map", receiver, request.pos)
  }
}

///|
fn machine_fold_vector(
  caller : Env,
  function : Value,
  items : @vector.Vector[Value],
  index : Int32,
  accumulator : Value,
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= items.length() {
    MachineState::Deliver(accumulator, k)
  } else {
    let next_index = index + 1
    let item = items[index]
    let next = machine_cont(value => {
      machine_fold_vector(caller, function, items, next_index, value, pos, k)
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [accumulator, item],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_fold_entries(
  caller : Env,
  function : Value,
  entries : Array[(String, Value)],
  index : Int32,
  accumulator : Value,
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= entries.length() {
    MachineState::Deliver(accumulator, k)
  } else {
    let next_index = index + 1
    let (key, value) = entries[index]
    let next = machine_cont(result => {
      machine_fold_entries(
        caller, function, entries, next_index, result, pos, k,
      )
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [accumulator, Value::string(key), value],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_builtin_each(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "each", 1)
  expect_function(arguments[0], "each", request.pos)
  let function = arguments[0]
  match receiver.payload {
    PVector(VectorValue(items)) =>
      machine_each_vector(request.env, function, items, 0, request.pos, k)
    PMap(MapValue(entries)) => {
      let pairs : Array[(String, Value)] = []
      entries.each((key, value) => pairs.push((key, value)))
      machine_each_entries(request.env, function, pairs, 0, request.pos, k)
    }
    _ => raise type_error("each", "a vector or map", receiver, request.pos)
  }
}

///|
fn machine_each_vector(
  caller : Env,
  function : Value,
  items : @vector.Vector[Value],
  index : Int32,
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= items.length() {
    MachineState::Deliver(Value::nil(), k)
  } else {
    let next_index = index + 1
    let item = items[index]
    let next = machine_cont(_ => {
      machine_each_vector(caller, function, items, next_index, pos, k)
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [item],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_each_entries(
  caller : Env,
  function : Value,
  entries : Array[(String, Value)],
  index : Int32,
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= entries.length() {
    MachineState::Deliver(Value::nil(), k)
  } else {
    let next_index = index + 1
    let (key, value) = entries[index]
    let next = machine_cont(_ => {
      machine_each_entries(caller, function, entries, next_index, pos, k)
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [Value::string(key), value],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_builtin_makei(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  let call = request_builtin_call(interp, request)
  let arguments = expect_arguments(call, "makei", 2)
  let count = expect_index(arguments[0], "makei", request.pos)
  expect_function(arguments[1], "makei", request.pos)
  check_item_limit("makei", count.to_int64(), request.pos)
  machine_makei(request.env, arguments[1], count, 0, [], request.pos, k)
}

///|
fn machine_makei(
  caller : Env,
  function : Value,
  count : Int32,
  index : Int32,
  results : Array[Value],
  pos : Position,
  k : MachineCont,
) -> MachineState {
  if index >= count {
    MachineState::Deliver(Value::vector(@vector.from_array(results)), k)
  } else {
    let next_index = index + 1
    let next = machine_cont(value => {
      results.push(value)
      machine_makei(caller, function, count, next_index, results, pos, k)
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [Value::number(index.to_double())],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_builtin_sort_by(
  interp : Interpreter,
  request : CallRequest,
  k : MachineCont,
) -> MachineState raise FrostError {
  let call = request_builtin_call(interp, request)
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "sort_by", 1)
  let items = expect_vector(receiver, "sort_by", request.pos)
  expect_function(arguments[0], "sort_by", request.pos)
  let source : Array[Value] = items.to_array()
  machine_sort_by_keys(
    interp,
    request.env,
    arguments[0],
    source,
    0,
    [],
    true,
    request.pos,
    k,
  )
}

///|
fn machine_sort_by_keys(
  interp : Interpreter,
  caller : Env,
  function : Value,
  items : Array[Value],
  index : Int32,
  entries : Array[(Value, Value)],
  numeric : Bool,
  pos : Position,
  k : MachineCont,
) -> MachineState raise FrostError {
  if index >= items.length() {
    machine_finish_sort_by(interp, caller, entries, numeric, pos, k)
  } else {
    let next_index = index + 1
    let item = items[index]
    let next = machine_cont(key => {
      let next_numeric = numeric && is_ordered_number(key)
      entries.push((key, item))
      machine_sort_by_keys(
        interp, caller, function, items, next_index, entries, next_numeric, pos,
        k,
      )
    })
    MachineState::Call(
      {
        env: caller,
        receiver: None,
        callee: function,
        arguments: [item],
        names: None,
        pos,
      },
      next,
    )
  }
}

///|
fn machine_finish_sort_by(
  interp : Interpreter,
  caller : Env,
  entries : Array[(Value, Value)],
  numeric : Bool,
  pos : Position,
  k : MachineCont,
) -> MachineState raise FrostError {
  if numeric {
    let view = entries.mut_view()
    view.stable_sort_by(compare_ordered_entries)
  } else {
    let compare : ((Value, Value), (Value, Value)) -> Int32 raise FrostError = (
      left,
      right,
    ) => compare_values(interp, caller, left.0, right.0, "sort_by", pos, 0)
    sort_values(entries, compare)
  }
  let ordered : Array[Value] = []
  for (_, item) in entries {
    ordered.push(item)
  }
  MachineState::Deliver(Value::vector(@vector.from_array(ordered)), k)
}
