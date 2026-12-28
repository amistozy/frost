///|
/// Convert a data value to JSON. `nil`, booleans, finite numbers, strings,
/// vectors and maps convert recursively; environments, functions, tasks and
/// non-finite numbers answer `None`.
pub fn Value::to_json(self : Value) -> Json? {
  match self.payload {
    PNil => Some(Json::null())
    PBool(value) => Some(Json::boolean(value))
    PNumber(value) =>
      if value.is_nan() || value.is_inf() {
        None
      } else {
        Some(Json::number(value))
      }
    PString(text) => Some(Json::string(text))
    PVector(VectorValue(items)) => {
      let items_json : Array[Json] = []
      for item in items.to_array() {
        guard item.to_json() is Some(json) else { return None }
        items_json.push(json)
      }
      Some(Json::array(items_json))
    }
    PMap(MapValue(entries)) => {
      let object : Map[String, Json] = Map([])
      for (key, value) in entries.to_array() {
        guard value.to_json() is Some(json) else { return None }
        object.set(key, json)
      }
      Some(Json::object(object))
    }
    PScope | PTask(_) | PFunction(_) => None
  }
}

///|
/// Convert a JSON value to Frost data: objects become maps, arrays become
/// vectors, `null` becomes `nil`, and booleans, numbers and strings keep their
/// JSON meaning.
pub fn Value::from_json(json : Json) -> Value {
  match json {
    Json::Null => Value::nil()
    Json::True => Value::boolean(true)
    Json::False => Value::boolean(false)
    Json::Number(number, ..) => Value::number(number)
    Json::String(text) => Value::string(text)
    Json::Array(items) =>
      Value::from_array(items.map(item => Value::from_json(item)))
    Json::Object(object) => {
      let entries : Array[(String, Value)] = []
      for (key, value) in object.to_array() {
        entries.push((key, Value::from_json(value)))
      }
      Value::from_map(entries)
    }
  }
}

///|
/// Render a data value as JSON text, or `None` when the value is not JSON
/// data.
pub fn Value::to_json_string(self : Value) -> String? {
  match self.to_json() {
    Some(json) => Some(json.stringify())
    None => None
  }
}

///|
/// Parse JSON text into a Frost value, or `None` when the text is not valid
/// JSON. Hosts that need parse diagnostics can use `@json.parse` directly and
/// pass the result to `Value::from_json`.
pub fn Value::from_json_string(text : String) -> Value? {
  let json = @json.parse(text) catch { _ => return None }
  Some(Value::from_json(json))
}
