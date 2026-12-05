///|
/// Frost vectors are the standard library's persistent vector: a bitmapped
/// trie with a tail buffer. Reading by index costs O(log32 n), `push` is
/// amortised O(1), and `concat` and `slice` share every untouched subtree, so
/// no operation ever mutates a vector a program can still reach.
type FVector = @vector.Vector[Value]

///|
/// Build a vector from an array, in order.
fn fvector_from_array(items : Array[Value]) -> FVector {
  @vector.from_array(items[:])
}

///|
/// Frost syntax for a vector: `[1, 2]`. The elements render with `repr`, since
/// a vector has to keep a string element distinct from the text it holds.
fn fvector_repr(self : FVector) -> String {
  let builder = StringBuilder()
  builder.write_char('[')
  let mut first = true
  for item in self {
    if !first {
      builder.write_string(", ")
    }
    first = false
    builder.write_string(item.repr())
  }
  builder.write_char(']')
  builder.to_string()
}
