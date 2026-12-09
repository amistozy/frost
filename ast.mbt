///|
/// One expression together with the position it starts at. Runtime errors
/// point at the expression that failed, which is what lets a diagnostic quote
/// the line and put a caret under the column.
priv struct Node {
  expr : Expr
  pos : Position
}

///|
/// Frost's abstract syntax tree.
///
/// Notes on the shape:
///
/// * `Block` is an expression that evaluates a sequence of statements in a new
///   environment and returns the value of its last expression. `name = value;`
///   is a statement that extends the current environment for the rest of the
///   block, and `a = 1, b = 2;` binds several names in one statement. There is
///   no assignment node because variables are immutable: `name op= value` is
///   sugar for `name = name op value`, and the parser rewrites it away.
/// * `FnLit` is the internal representation of a reference: a lambda, and the
///   right-hand side of the sugar `f(a) = ...`. The literal is anonymous; the
///   name a method gives it is only the label `&name` puts on the copy it takes.
/// * `Call` is a call of one name: `f(arguments)`. Every spelling that calls a
///   name builds or extends this node, so the callee travels as a name and the
///   evaluator never has to ask what a callee expression evaluated to.
/// * `MethodCall` is `receiver.name(arguments)`. The UFCS form of a call means
///   `name(receiver, arguments)`, with `name` read from the builtin method table
///   before the call site, so it is a distinct node only so a definition can
///   tell it apart from `f(a) = expr`. It carries the position of `name` as
///   well, so a missing method points at the name rather than at the receiver.
///   On an env receiver it means "call `name` inside the receiver's scope", and
///   the receiver is not passed at all.
/// * `Quote` is `&name` or `receiver.&name`: the reference of the method that
///   read names, instead of the call a plain read would make. `&` takes nothing
///   else, so a reference is written where it is needed.
/// * `FieldAccess` is `receiver.name` without parentheses. On an env it reads a
///   field, or calls it when the field holds a function; on anything else it
///   keeps the UFCS meaning of a zero-argument call, `name(receiver)`, which is
///   why it cannot be folded into `MethodCall`.
/// * `With` is `receiver.{ statements }`. On an env the block runs with the
///   receiver's bindings in front of the caller's, so an env can hand its scope
///   to a body without being a closure; on any other value the body runs in a
///   frame that binds the receiver as `self`, over the caller's environment.
/// * `And` / `Or` are separate nodes because they short-circuit and return one
///   of their operands rather than a coerced boolean.
/// * `Apply` is the low-precedence application `f $ x`: one ordinary call with
///   one positional argument, kept apart from `Call` so that `f $ x = value`
///   is not mistaken for a definition of `f`.
/// * `Interpolated` is a string literal with holes: `"n = "(n)"!"`. A `(` that
///   follows the quotes holds one expression, and the text after it continues
///   the same literal. Every hole is therefore ordinary code outside the
///   string, which costs neither the lexer nor an editor grammar anything.
priv enum Expr {
  NilLit
  BoolLit(Bool)
  NumberLit(Double)
  StringLit(String)
  Interpolated(Array[StrPiece])
  VarRef(String)
  VectorLit(Array[Node])
  MapLit(Array[(Node, Node)])
  FnLit(Array[Param], Node)
  Call(String, Array[Arg[Node]])
  MethodCall(Node, String, Position, Array[Arg[Node]])
  FieldAccess(Node, String, Position)
  With(Node, Node)
  If(Node, Node, Node?)
  Block(Array[Stmt])
  Unary(UnOp, Node)
  Binary(BinOp, Node, Node)
  And(Node, Node)
  Or(Node, Node)
}

///|
/// One piece of a string literal: the text between two pairs of quotes, or an
/// expression the literal interpolates. The value of a hole is written the way
/// `str` writes it, so `"n = "(1 + 1)` is `"n = 2"` and `"say "("hi")` is
/// `"say hi"`.
priv enum StrPiece {
  StrText(String)
  StrHole(Node)
}

///|
/// A program or block statement.
///
/// At the top level, `Bind` extends the interpreter's global environment for
/// later items and later `eval` calls. Inside a block, `Bind` extends the
/// block's local environment for the rest of that block. `BindMany` is the
/// `a = 1, b = 2;` form of the same statement.
priv enum Stmt {
  Bind(Binding)
  BindMany(Array[Binding])
  Eval(Node)
}

///|
/// One element of a binding statement. `name = value` binds a value;
/// `&name = reference` binds a method, which a name read calls. `f(a) = expr` is
/// sugar for `&f = { a -> expr }`, and `name op= value` is sugar for
/// `name = name op value`. A `BindMany` statement supplies a list of them, and
/// every value is evaluated before any name is bound, so the values all read the
/// environment the statement started in. That is also why `x = 1, x += 2` is a
/// duplicate binding: the sugar rebinds the same name twice in one statement.
priv struct Binding {
  name : String
  value : Node
}

///|
/// One parameter of a function or lambda. A default expression is evaluated at
/// call time in the environment built so far, so `f(a, b = a + 1)` works.
priv struct Param {
  name : String
  default : Node?
}

///|
/// One argument at a call site: positional when `name` is `None` and named
/// otherwise. `T` is a syntax node in the tree and a value while evaluating.
priv struct Arg[T] {
  name : String?
  value : T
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
