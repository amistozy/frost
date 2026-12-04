///|
/// One expression together with the source line it starts on. Runtime errors
/// point at the line of the expression that failed, which makes a tree-walking
/// interpreter with no separate debugging format pleasant to use.
priv struct Node {
  expr : Expr
  line : Int32
}

///|
/// Frost's abstract syntax tree.
///
/// Notes on the shape:
///
/// * `BindIn` is the only binding expression: `name = value in body`. It
///   evaluates its value in the current environment, then evaluates its body in
///   an extended immutable environment. There is no assignment node because
///   variables are immutable.
/// * `Block` sequences expressions in the same environment. It does not create
///   a scope; scoping comes from `name = value in body`.
/// * `FnLit` carries a name only for diagnostics; the name is not part of the
///   function's meaning because Frost uses dynamic scope.
/// * `And` / `Or` are separate nodes because they short-circuit and return one
///   of their operands rather than a coerced boolean.
priv enum Expr {
  NilLit
  BoolLit(Bool)
  NumberLit(Double)
  StringLit(String)
  VarRef(String)
  ListLit(Array[Node])
  MapLit(Array[(Node, Node)])
  FnLit(String, Array[String], Node)
  Call(Node, Array[Node])
  If(Node, Node, Node?)
  Block(Array[Node])
  BindIn(String, Node, Node)
  Unary(UnOp, Node)
  Binary(BinOp, Node, Node)
  And(Node, Node)
  Or(Node, Node)
}

///|
/// A top level program item.
///
/// Top level `name = value;` and named `fn` declarations extend the
/// interpreter's global environment for later items and later `eval` calls.
/// Local binding uses `name = value in body` and never touches the global
/// environment.
priv enum Stmt {
  Bind(String, Node)
  Eval(Node)
}

///|
priv enum UnOp {
  Neg
  Not
}

///|
priv enum BinOp {
  Add
  Sub
  Mul
  Div
  Mod
  Eq
  Ne
  Lt
  Le
  Gt
  Ge
}

///|
/// Operator spelled in diagnostics.
fn BinOp::symbol(self : BinOp) -> String {
  match self {
    Add => "+"
    Sub => "-"
    Mul => "*"
    Div => "/"
    Mod => "%"
    Eq => "=="
    Ne => "!="
    Lt => "<"
    Le => "<="
    Gt => ">"
    Ge => ">="
  }
}
