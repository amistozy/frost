///|
/// Replay `golden/cli.jsonl` the way `frost -e` runs a program: a success case
/// must produce the captured output and then the value's repr unless it is
/// `nil`; an error case must raise with the expected message. Exits with status
/// 1 when a case fails, so the battery can gate a change.
fn main {
  let path = "golden/cli.jsonl"
  let text = @fs.read_text(path) catch {
    _ => {
      println("frost golden: cannot read \{path}")
      @env.exit(1)
    }
  }
  let mut cases = 0
  let mut failures = 0
  for raw in text.split("\n") {
    if raw.is_blank() {
      continue
    }
    let line = raw.trim().to_owned()
    let case = @json.parse(line) catch {
      _ => {
        failures += 1
        println("frost golden: not JSON: \{line}")
        continue
      }
    }
    guard case is { "src": String(source), .. } && !source.is_empty() else {
      failures += 1
      println("frost golden: no `src` in: \{line}")
      continue
    }
    cases += 1
    let (output, message) = run_case(source)
    match case {
      { "out": String(want), .. } =>
        if !message.is_empty() || output != want {
          failures += 1
          println("FAIL \{source}")
          println("  want \{want.escape()}")
          println("  got  \{output.escape()}")
          if !message.is_empty() {
            println("  err  \{message.escape()}")
          }
        }
      { "err": String(want), .. } =>
        if !message.contains(want) {
          failures += 1
          println("FAIL \{source}")
          println("  want an error containing \{want}")
          println("  got  \{message.escape()}")
        }
      _ => {
        failures += 1
        println("frost golden: a case has neither `out` nor `err`: \{line}")
      }
    }
  }
  println("\{cases} case(s), \{failures} failure(s)")
  if failures > 0 {
    @env.exit(1)
  }
}

///|
/// Run one case and return what the CLI would print, plus the error message it
/// would report (empty when the program succeeded).
async fn run_case(source : String) -> (String, String) {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    error => return (interpreter.take_output(), error.message())
  }
  let output = interpreter.take_output()
  guard !value.is_nil() else { return (output, "") }
  let text = interpreter.display(value) catch {
    error => return (output, error.message())
  }
  ("\{output}\{text}\n", "")
}
