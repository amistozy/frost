///|
/// The fragments the parser fuzzer weaves into token soup.
let fuzz_fragments : Array[String] = [
  "$x", "&f", "self", "x", "1", "1.5", "1e", "true", "false", "nil", "if", "if?",
  "if!", "then", "else", "is", "with", "as", "=>", "->", "<-", "|", "||", "&&", "==",
  "!=", "<=", ">=", "+", "-", "*", "/", "%", "=", "+=", ".=", "?", "!", "(", ")",
  "{", "}", "[", "]", "@{", "#{", ".", ",", ";", ":", ">", "\"", "\\", "'", "_",
  "^", "#", "@", "//x\n", " ", "\n", "\r\n", "\t", "é", "中",
]

///|
/// Single characters the parser fuzzer sprinkles between fragments.
let fuzz_chars : Array[Char] = [
  'a', 'x', '0', '9', '$', '&', '"', '\\', '(', ')', '{', '}', '[', ']', '+', '-',
  '*', '/', '%', '=', '<', '>', '!', '|', '?', '.', ',', ';', ':', '@', '#', '^',
  ' ', '\n', '\t', '\r', 'é', '中',
]

///|
/// A handful of valid programs the mutation fuzzer starts from.
let fuzz_seed_sources : Array[String] = [
  "sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(10)",
  "$x = 1; $y = @{1, 2, 3}; $z = #{\"a\": $y}; > $x + $z.[\"a\"].[0]", "$p = { $x = 10; $xs = @{1, 2} }; $p.$xs.[0] += 5; $p",
  "$e = { $x = 1 }; $e.{[0] = 2}.$x", "if 1 is true | (nil with $x = 0) then $x else 1",
  "$xs = @{1, 2}; $ys = $xs.{[0] = [1], [1] = [0]}; $ys", "$t = spawn { &k -> <- yield; k(1) }; $v <- $t.wait; $v",
  "$f = { $x -> $x + 1 }; $f(2)", "loop($i = 0) = if $i < 3 then loop($i + 1) else $i; loop(0)",
]

///|
/// Weave a short random string out of language fragments and characters.
fn fuzz_random_soup(rng : @random.Rand) -> String {
  let builder = StringBuilder()
  let count = rng.int(limit=10)
  for _ in 0..<count {
    if rng.int(limit=4) == 0 {
      builder.write_char(fuzz_chars[rng.int(limit=fuzz_chars.length())])
    } else {
      builder.write_string(
        fuzz_fragments[rng.int(limit=fuzz_fragments.length())],
      )
    }
  }
  builder.to_string()
}

///|
/// Mutate a seed source by truncation, deletion, insertion or duplication.
fn fuzz_mutation(rng : @random.Rand, base : String) -> String {
  let length = base.length()
  let at = if length == 0 { 0 } else { rng.int(limit=length + 1) }
  match rng.int(limit=5) {
    0 => base[:at].to_owned()
    1 =>
      if length == 0 {
        base
      } else {
        let start = rng.int(limit=length)
        let end = start + rng.int(limit=length - start + 1)
        "\{base[:start]}\{base[end:]}"
      }
    2 => {
      let fragment = fuzz_fragments[rng.int(limit=fuzz_fragments.length())]
      "\{base[:at]}\{fragment}\{base[at:]}"
    }
    3 => {
      let fragment = fuzz_chars[rng.int(limit=fuzz_chars.length())].to_string()
      "\{base[:at]}\{fragment}\{base[at:]}"
    }
    _ => {
      let start = rng.int(limit=length + 1)
      let end = start + rng.int(limit=length - start + 1)
      "\{base[:end]}\{base[start:end]}"
    }
  }
}

///|
/// Parse one fuzz input and lower it when parsing succeeds; malformed input
/// must produce a syntax or incomplete-input diagnostic instead of failing the
/// host.
fn fuzz_check_source(source : String) -> Unit raise {
  let parsed = parse_program(source[:]) catch {
    SyntaxError(_, message) | IncompleteInput(message) => {
      if message.is_empty() {
        fail("empty diagnostic for `\{source.escape()}`")
      }
      return
    }
    other =>
      fail(
        "unexpected parse error for `\{source.escape()}`: \{other.message()}",
      )
  }
  ignore(lower_program(parsed))
}

///|
test "parser and lowering survive random token soup and mutations" {
  for base in fuzz_seed_sources {
    ignore(
      fuzz_check_source(base) catch {
        error => fail("seed source failed: `\{base}`: \{error.to_string()}")
      },
    )
  }
  let rng = @random.Rand::pcg(0x46524f5354UL, 0x5f50524f50UL)
  for round in 0..<800 {
    let source = if round % 2 == 0 {
      fuzz_random_soup(rng)
    } else {
      let base = fuzz_seed_sources[rng.int(limit=fuzz_seed_sources.length())]
      fuzz_mutation(rng, base)
    }
    ignore(
      fuzz_check_source(source) catch {
        error => fail("fuzz round \{round} failed: \{error.to_string()}")
      },
    )
  }
}
