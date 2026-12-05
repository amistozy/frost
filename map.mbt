///|
/// Map keys are restricted to immutable scalar values. That keeps the ordering
/// total (and deterministic) and avoids the question of how two functions or
/// two cyclic structures should compare.
priv enum Key {
  KNil
  KBool(Bool)
  KNumber(Double)
  KString(String)
}

///|
fn Key::rank(self : Key) -> Int32 {
  match self {
    KNil => 0
    KBool(_) => 1
    KNumber(_) => 2
    KString(_) => 3
  }
}

///|
/// Total order over keys: nil < bool < number < string, with a natural order
/// inside each type. Numbers compare numerically, so `1` and `1.0` are the same
/// key. Strings compare lexicographically by code unit.
impl Compare for Key with fn compare(self, other) {
  let difference = self.rank() - other.rank()
  if difference != 0 {
    return difference
  }
  match (self, other) {
    (KNil, KNil) => 0
    (KBool(a), KBool(b)) => if a == b { 0 } else if a { 1 } else { -1 }
    (KNumber(a), KNumber(b)) => a.compare(b)
    (KString(a), KString(b)) => a.lexical_compare(b)
    _ => 0
  }
}

///|
/// Two keys are equal exactly when they compare equal, so `1` and `1.0` are
/// the same key and entries can be compared with `==`.
impl Eq for Key with fn equal(self, other) {
  Compare::compare(self, other) == 0
}

///|
fn Key::to_value(self : Key) -> Value {
  match self {
    KNil => Value::nil()
    KBool(value) => Value::boolean(value)
    KNumber(value) => Value::number(value)
    KString(value) => Value::string(value)
  }
}

///|
fn Key::repr(self : Key) -> String {
  match self {
    KNil => "nil"
    KBool(value) => if value { "true" } else { "false" }
    KNumber(value) => value.to_string()
    KString(value) => value.escape(quote=true)
  }
}

///|
fn key_of(value : Value, pos : Position) -> Key raise FrostError {
  match value.repr {
    VNil => KNil
    VBool(flag) => KBool(flag)
    VNumber(number) =>
      if number.is_nan() {
        raise eval_error(pos, "NaN cannot be used as a map key")
      } else {
        KNumber(number)
      }
    VString(text) => KString(text)
    _ =>
      raise eval_error(
        pos,
        "map keys must be nil, bool, number or string, got \{value.type_name()}",
      )
  }
}

///|
/// Frost map values: the standard library's persistent sorted map, keyed by the
/// total order above. It shares untouched subtrees on insertion and removal and
/// iterates in key order, so Frost only supplies the key type and names the
/// operations after its own value.
type PMap = @sorted_map.SortedMap[Key, Value]

///|
/// The empty map.
fn empty_map() -> PMap {
  @sorted_map.SortedMap::empty()
}

///|
/// Return a map with `key` bound to `value`, reusing all untouched subtrees.
fn pmap_put(self : PMap, key : Key, value : Value) -> PMap {
  self.insert(key, value)
}

///|
fn pmap_get(self : PMap, key : Key) -> Value? {
  self.get(key)
}

///|
fn pmap_remove(self : PMap, key : Key) -> PMap {
  self.remove(key)
}

///|
fn pmap_size(self : PMap) -> Int32 {
  self.length()
}

///|
fn pmap_equal(first : PMap, second : PMap) -> Bool {
  first.equal(second)
}

///|
/// Frost syntax for a map: `#{"a": 1}`. Entries render in key order, straight
/// from the map's own iterator.
fn map_repr(self : PMap) -> String {
  let builder = StringBuilder()
  builder.write_string("#{")
  let mut first = true
  for entry in self {
    if !first {
      builder.write_string(", ")
    }
    first = false
    let (key, value) = entry
    builder.write_string(key.repr())
    builder.write_string(": ")
    builder.write_string(value.repr())
  }
  builder.write_char('}')
  builder.to_string()
}
