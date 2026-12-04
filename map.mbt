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
fn Key::compare(self : Key, other : Key) -> Int32 {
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
fn key_of(value : Value, line : Int32) -> Key raise FrostError {
  match value.repr {
    VNil => KNil
    VBool(flag) => KBool(flag)
    VNumber(number) =>
      if number.is_nan() {
        raise eval_error(line, "NaN cannot be used as a map key")
      } else {
        KNumber(number)
      }
    VString(text) => KString(text)
    _ =>
      raise eval_error(
        line,
        "map keys must be nil, bool, number or string, got \{value.type_name()}",
      )
  }
}

///|
/// Persistent AVL tree keyed by `Key`. Nodes are never mutated: insertion and
/// removal copy the path from the root to the changed leaf and share every
/// untouched subtree.
priv enum PMap {
  PMEmpty
  PMNode(Int32, Key, Value, PMap, PMap)
}

///|
fn pmap_height(self : PMap) -> Int32 {
  match self {
    PMEmpty => 0
    PMNode(height, _, _, _, _) => height
  }
}

///|
fn pmap_make(key : Key, value : Value, left : PMap, right : PMap) -> PMap {
  let left_height = pmap_height(left)
  let right_height = pmap_height(right)
  let height = if left_height > right_height {
    left_height + 1
  } else {
    right_height + 1
  }
  PMNode(height, key, value, left, right)
}

///|
fn pmap_balance(key : Key, value : Value, left : PMap, right : PMap) -> PMap {
  let balance = pmap_height(left) - pmap_height(right)
  if balance > 1 {
    match left {
      PMNode(_, left_key, left_value, left_left, left_right) =>
        if pmap_height(left_left) >= pmap_height(left_right) {
          pmap_make(
            left_key,
            left_value,
            left_left,
            pmap_make(key, value, left_right, right),
          )
        } else {
          match left_right {
            PMNode(_, middle_key, middle_value, middle_left, middle_right) =>
              pmap_make(
                middle_key,
                middle_value,
                pmap_make(left_key, left_value, left_left, middle_left),
                pmap_make(key, value, middle_right, right),
              )
            PMEmpty => pmap_make(key, value, left, right)
          }
        }
      PMEmpty => pmap_make(key, value, left, right)
    }
  } else if balance < -1 {
    match right {
      PMNode(_, right_key, right_value, right_left, right_right) =>
        if pmap_height(right_right) >= pmap_height(right_left) {
          pmap_make(
            right_key,
            right_value,
            pmap_make(key, value, left, right_left),
            right_right,
          )
        } else {
          match right_left {
            PMNode(_, middle_key, middle_value, middle_left, middle_right) =>
              pmap_make(
                middle_key,
                middle_value,
                pmap_make(key, value, left, middle_left),
                pmap_make(right_key, right_value, middle_right, right_right),
              )
            PMEmpty => pmap_make(key, value, left, right)
          }
        }
      PMEmpty => pmap_make(key, value, left, right)
    }
  } else {
    pmap_make(key, value, left, right)
  }
}

///|
/// Return a map with `key` bound to `value`, reusing all untouched subtrees.
fn pmap_put(self : PMap, key : Key, value : Value) -> PMap {
  match self {
    PMEmpty => PMNode(1, key, value, PMEmpty, PMEmpty)
    PMNode(_, node_key, node_value, left, right) => {
      let order = key.compare(node_key)
      if order == 0 {
        PMNode(pmap_height(self), node_key, value, left, right)
      } else if order < 0 {
        pmap_balance(node_key, node_value, pmap_put(left, key, value), right)
      } else {
        pmap_balance(node_key, node_value, left, pmap_put(right, key, value))
      }
    }
  }
}

///|
fn pmap_get(self : PMap, key : Key) -> Value? {
  let mut current = self
  while true {
    match current {
      PMEmpty => return None
      PMNode(_, node_key, node_value, left, right) => {
        let order = key.compare(node_key)
        if order == 0 {
          return Some(node_value)
        } else if order < 0 {
          current = left
        } else {
          current = right
        }
      }
    }
  }
  None
}

///|
fn pmap_remove_min(self : PMap) -> (Key, Value, PMap)? {
  match self {
    PMEmpty => None
    PMNode(_, key, value, PMEmpty, right) => Some((key, value, right))
    PMNode(_, key, value, left, right) =>
      match pmap_remove_min(left) {
        Some((min_key, min_value, new_left)) =>
          Some((min_key, min_value, pmap_balance(key, value, new_left, right)))
        None => None
      }
  }
}

///|
fn pmap_remove(self : PMap, key : Key) -> PMap {
  match self {
    PMEmpty => PMEmpty
    PMNode(_, node_key, node_value, left, right) => {
      let order = key.compare(node_key)
      if order < 0 {
        pmap_balance(node_key, node_value, pmap_remove(left, key), right)
      } else if order > 0 {
        pmap_balance(node_key, node_value, left, pmap_remove(right, key))
      } else {
        match left {
          PMEmpty => right
          _ =>
            match right {
              PMEmpty => left
              _ =>
                match pmap_remove_min(right) {
                  Some((min_key, min_value, new_right)) =>
                    pmap_balance(min_key, min_value, left, new_right)
                  None => left
                }
            }
        }
      }
    }
  }
}

///|
fn pmap_size(self : PMap) -> Int32 {
  match self {
    PMEmpty => 0
    PMNode(_, _, _, left, right) => 1 + pmap_size(left) + pmap_size(right)
  }
}

///|
fn pmap_collect(self : PMap, entries : Array[(Key, Value)]) -> Unit {
  match self {
    PMEmpty => ()
    PMNode(_, key, value, left, right) => {
      pmap_collect(left, entries)
      entries.push((key, value))
      pmap_collect(right, entries)
    }
  }
}

///|
/// Entries in key order, which makes map printing deterministic.
fn pmap_entries(self : PMap) -> Array[(Key, Value)] {
  let entries = []
  pmap_collect(self, entries)
  entries
}

///|
fn pmap_equal(first : PMap, second : PMap) -> Bool {
  let left = pmap_entries(first)
  let right = pmap_entries(second)
  if left.length() != right.length() {
    return false
  }
  let mut index = 0
  while index < left.length() {
    let (left_key, left_value) = left[index]
    let (right_key, right_value) = right[index]
    if left_key.compare(right_key) != 0 || !value_equal(left_value, right_value) {
      return false
    }
    index += 1
  }
  true
}

///|
fn PMap::repr(self : PMap) -> String {
  let buffer = StringBuilder()
  buffer.write_string("#{")
  let entries = pmap_entries(self)
  let mut index = 0
  while index < entries.length() {
    if index > 0 {
      buffer.write_string(", ")
    }
    let (key, value) = entries[index]
    buffer.write_string(key.repr())
    buffer.write_string(": ")
    buffer.write_string(value.repr())
    index += 1
  }
  buffer.write_string("}")
  buffer.to_string()
}
