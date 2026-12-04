///|
/// Frost lists are persistent singly linked lists. `cons` creates a new cell
/// and shares the tail with the original list, so no operation ever mutates a
/// list that a program can still reach.
priv enum FList {
  FNil
  FCons(Value, FList)
}

///|
fn flist_from_array(items : Array[Value]) -> FList {
  let mut result = FNil
  let mut index = items.length() - 1
  while index >= 0 {
    result = FCons(items[index], result)
    index -= 1
  }
  result
}

///|
fn flist_length(self : FList) -> Int32 {
  let mut count = 0
  let mut current = self
  while true {
    match current {
      FNil => break
      FCons(_, tail) => {
        count += 1
        current = tail
      }
    }
  }
  count
}

///|
fn flist_to_array(self : FList) -> Array[Value] {
  let items = []
  let mut current = self
  while true {
    match current {
      FNil => break
      FCons(head, tail) => {
        items.push(head)
        current = tail
      }
    }
  }
  items
}

///|
fn flist_rev(self : FList) -> FList {
  let mut result = FNil
  let mut current = self
  while true {
    match current {
      FNil => break
      FCons(head, tail) => {
        result = FCons(head, result)
        current = tail
      }
    }
  }
  result
}

///|
/// `first ++ second`, without modifying either argument.
fn flist_append(first : FList, second : FList) -> FList {
  let mut result = second
  let mut current = flist_rev(first)
  while true {
    match current {
      FNil => break
      FCons(head, tail) => {
        result = FCons(head, result)
        current = tail
      }
    }
  }
  result
}

///|
fn flist_get(self : FList, index : Int32) -> Value? {
  if index < 0 {
    return None
  }
  let mut remaining = index
  let mut current = self
  while true {
    match current {
      FNil => return None
      FCons(head, tail) =>
        if remaining == 0 {
          return Some(head)
        } else {
          remaining -= 1
          current = tail
        }
    }
  }
  None
}

///|
fn flist_equal(first : FList, second : FList) -> Bool {
  let mut left = first
  let mut right = second
  while true {
    match (left, right) {
      (FNil, FNil) => return true
      (FCons(a, left_tail), FCons(b, right_tail)) =>
        if value_equal(a, b) {
          left = left_tail
          right = right_tail
        } else {
          return false
        }
      _ => return false
    }
  }
  false
}

///|
fn flist_contains(self : FList, needle : Value) -> Bool {
  let mut current = self
  while true {
    match current {
      FNil => return false
      FCons(head, tail) =>
        if value_equal(head, needle) {
          return true
        } else {
          current = tail
        }
    }
  }
  false
}

///|
fn FList::repr(self : FList) -> String {
  let buffer = StringBuilder()
  buffer.write_string("[")
  let mut current = self
  let mut first = true
  while true {
    match current {
      FNil => break
      FCons(head, tail) => {
        if !first {
          buffer.write_string(", ")
        }
        buffer.write_string(head.repr())
        first = false
        current = tail
      }
    }
  }
  buffer.write_string("]")
  buffer.to_string()
}
