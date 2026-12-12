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
/// * `Block` is an expression that evaluates a sequence of statements and
///   returns the value of its last expression, or — when its last statement binds —
///   the environment it built, unless that statement writes the subject (`self =`
///   or `[i] =`), which the block answers instead. `$name = value;` extends the
///   environment for the rest of the block, and `$a = 1, $b = 2;` binds several
///   names in one statement. There is no assignment node because variables are
///   immutable: `$name op= value` is sugar for `$name = $name op value`, and the
///   parser rewrites it away.
/// * `FnLit` is the internal representation of a reference: a lambda, and the
///   right-hand side of the sugar `f(a) = ...`. The literal is anonymous: a
///   `&name` binding labels the slot it is stored in, not the function, so two
///   names can hold the same function.
/// * `Call` is a call of one name: `f(arguments)`. Every spelling that calls a
///   name builds or extends this node, so the callee travels as a name and the
///   evaluator never has to ask what a callee expression evaluated to.
/// * `MethodCall` is `receiver.name(arguments)`, or `receiver.name` with none.
///   A dot switches the subject: the name is read in the frame the receiver
///   opens, the receiver becomes that frame's subject, and the arguments are
///   still evaluated in the caller. It is a separate node so a definition can
///   tell it from `f(a) = expr`, and it carries the position of `name`, so a
///   missing method points at the name rather than at the receiver.
/// * `VarRef` is a name read: `$x` for a value and `&f` for the function itself,
///   which is how `$g = &f` stores a function instead of calling it.
/// * `SelfRef` is the subject: `self` reads the value the frame's dot set. It is
///   a node of its own rather than a name because no table holds it — a frame
///   carries it beside its bindings, and a call inherits the caller's.
/// * `Index` is `[expr]`, one element of the subject: sugar for `get(expr)`,
///   which is what it lowers to. It stays a node of its own so a statement can
///   tell `[i] = value` from a definition of `get`.
/// * `FieldAccess` is `receiver.$x` or `receiver.&f`: one name read out of an
///   env, the only value that has fields. A read binds nothing and looks nowhere
///   else, so it cannot be folded into `MethodCall`, which opens a frame first.
/// * `PathRef` is the value a path binding writes, read back while the statement
///   evaluates its value: `$e.$x op= v` and `$e.[i] op= v` read the field or the
///   element through it. The path itself travels in the binding, so the node only
///   marks where the read goes — the same idea as `IndexRef`, one level up.
/// * `With` is `receiver.{ statements }`. A dot switches the subject: the block
///   runs in a frame over the receiver's own names, with the caller's names as
///   its ambient, so an env can hand its scope to a body without being a
///   closure, and any other value heads a frame whose subject it is.
/// * `And` / `Or` are separate nodes because they short-circuit and return one
///   of their operands rather than a coerced boolean.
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
  SelfRef
  Index(Node)
  /// The index of the entry whose value is being read: the sugar `[i] += v` reads
  /// the element through it, so `i` is written once and evaluated once.
  IndexRef
  /// The value a path binding writes, read back while its value is evaluated:
  /// `$e.$x op= v` and `$e.[i] op= v` read through it. The path itself travels in
  /// the binding, so this node only says where the read is.
  PathRef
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
/// `$a = 1, $b = 2;` form of the same statement.
priv enum Stmt {
  Bind(Binding)
  BindMany(Array[Binding])
  Eval(Node)
}

///|
/// One element of a binding statement.
///
/// `$name = value` binds a value and `&name = reference` binds a function, which
/// the bare name calls and `&name` reads. `self = value` binds no name: it opens a
/// frame on the value the way a dot does, so the value's table answers first and
/// the names the frame had bound become its ambient. `[i] = value` is that same
/// binding one step further — it is `self = set(i, value)` — but it is applied when
/// the element's turn comes, not while the values are read, which is what lets the
/// entries of one statement compose.
///
/// The sugar forms all belong to a name: `f($a) = expr` is `&f = { $a -> expr }`,
/// the augmented `$name op= value` is `$name = $name op value`, and the dotted
/// `$name .= f` is `$name = $name.f`. Both reach an index entry as well: `[i] op= v`
/// is `[i] = [i] op v` and `[i] .= f` is `[i] = [i].f`, where the `[i]` on the right
/// reads the element from the entry's own index — `IndexRef` — so the index is
/// written once and evaluated once.
///
/// Every value — the index and the value of an entry included — is evaluated in the
/// frame the statement started in, and the elements are then applied in the order
/// they were written, so a later element sees the frame the earlier ones built and
/// a name that appears twice is bound twice, the last one winning.
///
/// A path write goes deeper still: `$e.$x = v`, `$e.[i] = v` and their `op=` and
/// `.=` forms name a base — a value name, `self`, or a leading `[i]` for one
/// element of the subject — and any number of field and index steps under it.
/// Each level is read once while the value is evaluated, so `PathRef` sees exactly
/// what the path holds, and the write rebuilds the path inside out and rebinds
/// the base: `$e.$x = v` is `$e = set_field($e, $x, v)`. A function field is
/// written the same way, and the definition form `$e.f($x) = body` binds the
/// lambda `{ $x -> body }` under `&f`.
priv enum Binding {
  BindName(String, Node)
  BindSelf(Node)
  BindIndex(Node, Node)
  /// One path write: a base — a value name, `self`, or a leading `[i]` — then the
  /// fields and indexes written under it, and the value that goes at the end of
  /// the path.
  BindPath(Node, Array[PathStep], Node)
}

///|
/// One step of a path a binding writes: a field of an env, or one index of a
/// vector or map. A field carries the position of its name and an index the node
/// that holds it, so a diagnostic points at the step that failed.
priv enum PathStep {
  PathField(String, Position)
  PathIndex(Node)
  /// The leading bare index: one element of the subject, read through the same
  /// `get` a bare `[i]` calls and written through the same `set` an index entry
  /// calls. The steps above it are dot forms, so those go through the receiver.
  PathSubject(Node)
}

///|
/// One parameter of a function or lambda. A default expression is evaluated at
/// call time in the environment built so far, so `f($a, $b = $a + 1)` works.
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
