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
/// * `Block` is an expression that evaluates a sequence of statements in a new
///   environment and returns the value of its last expression. `name = value;`
///   is a statement that extends the current environment for the rest of the
///   block. There is no assignment node because variables are immutable.
/// * `FnLit` is the internal representation of function values, produced by
///   `f(a) = ...` definitions and `{ x -> ... }` lambdas. Its name is only for
///   diagnostics; the name is not part of the function's meaning because Frost
///   uses dynamic scope.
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
  Block(Array[Stmt])
  Unary(UnOp, Node)
  Binary(BinOp, Node, Node)
  And(Node, Node)
  Or(Node, Node)
}

///|
/// A program or block statement.
///
/// At the top level, `Bind` extends the interpreter's global environment for
/// later items and later `eval` calls. Inside a block, `Bind` extends the
/// block's local environment for the rest of that block.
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
