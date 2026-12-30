///|
/// Generate one arithmetic expression over small integers, rendered with
/// explicit parentheses, together with the value MoonBit computes for it.
fn prop_arithmetic(rng : @random.Rand, depth : Int32) -> (String, Double) {
  if depth <= 0 || rng.int(limit=4) == 0 {
    let number = rng.int(limit=41) - 20
    (number.to_string(), number.to_double())
  } else {
    let (left_source, left_value) = prop_arithmetic(rng, depth - 1)
    let (right_source, right_value) = prop_arithmetic(rng, depth - 1)
    match rng.int(limit=3) {
      0 => ("(\{left_source} + \{right_source})", left_value + right_value)
      1 => ("(\{left_source} - \{right_source})", left_value - right_value)
      _ => ("(\{left_source} * \{right_source})", left_value * right_value)
    }
  }
}

///|
/// Render an integer vector as a Frost vector literal.
fn prop_vector_source(items : Array[Int32]) -> String {
  let parts : Array[String] = []
  for item in items {
    parts.push(item.to_string())
  }
  "@{\{parts.join(", ")}}"
}

///|
/// Check that a Frost value is a vector of numbers equal to `expected`.
fn prop_assert_numbers(
  value : @frost.Value,
  expected : Array[Int32],
  context : String,
) -> Unit raise {
  guard value.as_vector() is Some(items) else {
    fail("\{context}: expected a vector, got \{value.display()}")
  }
  if items.length() != expected.length() {
    fail(
      "\{context}: expected \{expected.length()} item(s), got \{items.length()} (\{value.display()})",
    )
  }
  for index in 0..<items.length() {
    let matches = match items[index].as_number() {
      Some(number) => number == expected[index].to_double()
      None => false
    }
    if !matches {
      fail(
        "\{context}: item \{index} mismatch in \{value.display()} (wanted \{expected[index]})",
      )
    }
  }
}

///|
async test "random arithmetic expressions match MoonBit evaluation" {
  let rng = @random.Rand::pcg(0x41524954UL, 0x484d4554UL)
  let interpreter = @frost.Interpreter::new()
  for round in 0..<80 {
    let (source, expected) = prop_arithmetic(rng, 3)
    let value = interpreter.eval_async(source) catch {
      error => fail("round \{round}: `\{source}`: \{error.message()}")
    }
    guard value.as_number() is Some(actual) else {
      fail("round \{round}: `\{source}` answered \{value.display()}")
    }
    if actual != expected {
      fail(
        "round \{round}: `\{source}` answered \{actual}, expected \{expected}",
      )
    }
  }
}

///|
async test "random vector slicing and reversal properties hold" {
  let rng = @random.Rand::pcg(0x56454354UL, 0x4f525345UL)
  let interpreter = @frost.Interpreter::new()
  for round in 0..<60 {
    let length = rng.int(limit=9)
    let items : Array[Int32] = Array::makei(length, _ => rng.int(limit=21) - 10)
    let literal = prop_vector_source(items)
    let cut = rng.int(limit=13)
    let source = "\{literal}.take(\{cut}).concat(\{literal}.drop(\{cut}))"
    let value = interpreter.eval_async(source) catch {
      error => fail("round \{round}: `\{source}`: \{error.message()}")
    }
    prop_assert_numbers(value, items, "round \{round} take/drop `\{source}`")
    let reversed_source = "\{literal}.rev.rev"
    let reversed = interpreter.eval_async(reversed_source) catch {
      error => fail("round \{round}: `\{reversed_source}`: \{error.message()}")
    }
    prop_assert_numbers(
      reversed,
      items,
      "round \{round} rev `\{reversed_source}`",
    )
  }
}

///|
async test "random vector updates preserve the original" {
  let rng = @random.Rand::pcg(0x56454355UL, 0x50444154UL)
  let interpreter = @frost.Interpreter::new()
  for round in 0..<40 {
    let length = rng.int(limit=8) + 1
    let items : Array[Int32] = Array::makei(length, _ => rng.int(limit=21) - 10)
    let index = rng.int(limit=length)
    let replacement = rng.int(limit=41) - 20
    let updated : Array[Int32] = Array::makei(length, i => {
      if i == index {
        replacement
      } else {
        items[i]
      }
    })
    let literal = prop_vector_source(items)
    let source = "$xs = \{literal}; $ys = $xs.set(\{index}, \{replacement}); @{$xs, $ys}"
    let value = interpreter.eval_async(source) catch {
      error => fail("round \{round}: `\{source}`: \{error.message()}")
    }
    guard value.as_vector() is Some(pair) else {
      fail("round \{round}: expected two vectors, got \{value.display()}")
    }
    if pair.length() != 2 {
      fail("round \{round}: expected two vectors, got \{value.display()}")
    }
    prop_assert_numbers(pair[0], items, "round \{round} original `\{source}`")
    prop_assert_numbers(pair[1], updated, "round \{round} updated `\{source}`")
    let missing = length + 1
    let lookup = interpreter.eval_async("\{literal}.get(\{missing})") catch {
      error => fail("round \{round}: out-of-range get: \{error.message()}")
    }
    if !lookup.is_nil() {
      fail("round \{round}: out-of-range get answered \{lookup.display()}")
    }
  }
}

///|
/// Pick a string that exercises JSON and Frost string escaping.
fn prop_json_string(rng : @random.Rand) -> String {
  let samples : Array[String] = [
    "", "a", "frost", "a b", "quote\"slash\\", "line\nbreak", "tab\tend",
  ]
  samples[rng.int(limit=samples.length())]
}

///|
/// Generate a random JSON-compatible data value with bounded nesting.
fn prop_json_value(rng : @random.Rand, depth : Int32) -> @frost.Value {
  if depth <= 0 {
    match rng.int(limit=4) {
      0 => @frost.Value::nil()
      1 => @frost.Value::boolean(rng.boolean())
      2 => @frost.Value::number((rng.int(limit=201) - 100).to_double())
      _ => @frost.Value::string(prop_json_string(rng))
    }
  } else {
    match rng.int(limit=8) {
      0 => @frost.Value::nil()
      1 => @frost.Value::boolean(rng.boolean())
      2 => @frost.Value::number((rng.int(limit=201) - 100).to_double())
      3 => @frost.Value::string(prop_json_string(rng))
      4 | 5 => {
        let length = rng.int(limit=4)
        let items : Array[@frost.Value] = Array::makei(length, _ => {
          prop_json_value(rng, depth - 1)
        })
        @frost.Value::from_array(items)
      }
      _ => {
        let keys : Array[String] = ["a", "b", "c", "k1"]
        let entries : Array[(String, @frost.Value)] = []
        for key in keys {
          if rng.int(limit=2) == 0 {
            entries.push((key, prop_json_value(rng, depth - 1)))
          }
        }
        @frost.Value::from_map(entries)
      }
    }
  }
}

///|
/// Render `text` as a Frost string literal, escaping the characters Frost's
/// string syntax recognizes.
fn prop_frost_literal(text : String) -> String {
  let escaped = text
    .replace_all(old="\\", new="\\\\")
    .replace_all(old="\"", new="\\\"")
    .replace_all(old="\n", new="\\n")
    .replace_all(old="\r", new="\\r")
    .replace_all(old="\t", new="\\t")
  "\"\{escaped}\""
}

///|
async test "JSON round trip preserves random data values" {
  let rng = @random.Rand::pcg(0x4a534f4eUL, 0x52544e50UL)
  let interpreter = @frost.Interpreter::new()
  for round in 0..<60 {
    let expected = prop_json_value(rng, 3)
    guard expected.to_json_string() is Some(text) else {
      fail("round \{round}: generated non-JSON value \{expected.display()}")
    }
    let source = "json_parse(\{prop_frost_literal(text)})"
    let actual = interpreter.eval_async(source) catch {
      error => fail("round \{round}: `\{source}` failed: \{error.message()}")
    }
    guard actual.to_json_string() is Some(round_trip) else {
      fail("round \{round}: parsed value is not JSON data")
    }
    if round_trip != text {
      fail("round \{round}: expected JSON \{text}, got \{round_trip}")
    }
    let actual_display = interpreter.display(actual) catch {
      error => fail("round \{round}: display failed: \{error.message()}")
    }
    if actual_display != expected.display() {
      fail(
        "round \{round}: expected display \{expected.display()}, got \{actual_display}",
      )
    }
  }
}
