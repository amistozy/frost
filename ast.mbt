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
///   the current value with those names added to its scope; a statement that
///   writes the subject (`self =` or `[i] =`) answers that subject. `$name = value;` extends the
///   environment for the rest of the block, and `$a = 1, $b = 2;` binds several
///   names in one statement; an expression statement evaluates for its value and
///   effects without changing the subject, while a leading `.e` is sugar for
///   `self = e` and threads its value as the subject. There is no assignment node
///   because variables are immutable:
///   `$name op= value` is sugar for `$name = $name op value`, and the parser
///   rewrites it away.
/// * `FnLit` is the internal representation of a function: the right-hand side
///   of the sugar `f(a) = ...`, and the `call` field a lambda literal desugars
///   to. The literal is anonymous: a `&name` binding labels the slot it is
///   stored in, not the function, so two names can hold the same function.
/// * `Call` is a call of one name: `f(arguments)`. Every spelling that calls a
///   name builds or extends this node, so the callee travels as a name and the
///   evaluator never has to ask what a callee expression evaluated to.
/// * `With` is one dot form: a receiver, the values the form wrote beside it,
///   and the block to run in the frame the receiver opens. Every dot spelling
///   that reads or calls is this node: `receiver.name(arguments)` is
///   `receiver.{ name(values) }`, `receiver.$x` is `receiver.{ $x }`,
///   `receiver.[i]` is `receiver.{ [i] }`, and `receiver.{ body }` is itself, so a
///   name read, a call and a block are one form and differ only in the block they
///   run. The receiver and the written values are evaluated in the frame the dot
///   is written in, in source order, before the block runs; the block reads the
///   i-th one with `Prepared(i)`. A `nil` receiver resolves to the current
///   `self`, so `nil.{ ... }` opens the same frame as `self.{ ... }`. A write under a
///   dot is a `Binding` instead — the base, the steps and the value, as written —
///   and lowering turns it into these forms; see `BindPath`.
/// * `VarRef` is a name read: `$x` for a value and `&f` for the callable itself,
///   which is how `$g = &f` stores a function or an env instead of calling it.
/// * `SelfRef` is the subject: `self` reads the value the frame's dot set. It is
///   a node of its own rather than a name because no table holds it — a frame
///   carries it beside its bindings, and a call inherits the caller's.
/// * `Index` is `[expr]`, one element of the subject: sugar for `get(expr)`,
///   which is what it lowers to. It stays a node of its own so a statement can
///   tell `[i] = value` from a definition of `get`.
/// * `And` / `Or` are separate nodes because they short-circuit and return one
///   of their operands rather than a coerced boolean.
/// * `Interpolated` is a string expression with holes: `"n = "(n)"!"`.
///   Adjacent string literals concatenate and `(expr)` holes may follow each
///   other, so `"a" "b"(x)(y)` joins text and holes left to right. Every hole
///   is ordinary code outside the string, which costs neither the lexer nor an
///   editor grammar anything.
priv enum Expr {
  NilLit
  BoolLit(Bool)
  NumberLit(Double)
  StringLit(String)
  /// A relative module path expression: evaluates to the value the module
  /// found at this path produces.
  ModulePath(String)
  Interpolated(Array[StrPiece])
  VarRef(String)
  /// A read from the frame's ambient table: `^$x` or `^&f`.
  AmbientRef(String)
  /// A call of an ambient name: `^f(arguments)`.
  AmbientCall(String, Array[Arg[Node]])
  SelfRef
  Index(Node)
  /// The index of the entry whose value is being read: the sugar `[i] += v` reads
  /// the element through it, so `i` is written once and evaluated once.
  IndexRef
  /// A vector literal: values and `..expr` spreads, evaluated left to right.
  VectorLit(Array[VectorItem])
  MapLit(Array[(Node, Node)])
  FnLit(Array[Param], Node)
  Call(String, Array[Arg[Node]])
  /// `f($i = 10) => body`: the definition form with `=>` for `=`, which calls
  /// what it defines at once. The parameters already default to the names they
  /// shadow, and `values` holds the arguments of that call, so lowering is where
  /// the block that binds the function and calls it appears. The flattened label
  /// `<= f($i = 10); rest` parses to the same node with the rest of the enclosing
  /// block as `body`.
  Loop(String, Array[Param], Array[Node], Node)
  With(Node, Array[Node], Node)
  /// The i-th value the enclosing form wrote beside its dot: evaluated in the
  /// frame the dot is written in, read inside the block the dot opens.
  Prepared(Int32)
  /// The place a write under a dot targets, read back inside the value of `.=`:
  /// `$e.$x .= f` applies `f` to what `$x` holds. The path itself travels in the
  /// binding, so this node only says where the read goes; lowering replaces it
  /// with the read of the last step.
  PathRef
  /// A UCS conditional: its outermost split plus the optional fallback written
  /// after the whole expression.
  Ucs(Ucs)
  Block(Array[Stmt])
  Unary(UnOp, Node)
  Binary(BinOp, Node, Node)
  And(Node, Node)
  Or(Node, Node)
}

///|
/// One entry of a vector literal: a plain value, or `..expr` spreading a
/// vector's elements (`nil` spreads as empty).
priv enum VectorItem {
  VectorValue(Node)
  VectorSpread(Node)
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
/// later items and later `eval_async` calls. Inside a block, `Bind` extends the
/// block's local environment for the rest of that block. `BindMany` is the
/// `$a = 1, $b = 2;` form of the same statement.
priv enum Stmt {
  Bind(Binding)
  BindMany(Array[Binding])
  Eval(Node)
  /// `$x, $y <- f(a); rest`: the rest of the block is the call's last argument, a
  /// lambda with the names written before `<-`, so the statement answers what the
  /// call answers. The three parts are kept as they were written — the call is
  /// still a call of the arguments it wrote — and lowering is where the block
  /// becomes one more of them; see `lower_continuation`.
  Continuation(Array[Param], Node, Node)
  /// `> expr` prints the expression the way `println $ expr` does. The arrow's
  /// position is kept beside the expression, so a diagnostic about the call it
  /// becomes still points at the `>`; lowering is where the call of `&println`
  /// appears, beside the `&get` a bracket stands for.
  Print(Position, Node)
}

///|
/// One element of a binding statement.
///
/// `$name = value` and `&name = value` bind names in their two slots; the bare
/// form of an `&` name calls it while `&name` reads it. Either sigil takes every
/// binding form and any value — a function, data, or an env carrying a `call`
/// field. `self = value` binds no name: it opens a
/// frame on the value the way a dot does, so the value's table answers first and
/// the names the frame had bound become its ambient. `[i] = value` is that same
/// binding one step further, `self = set(i, value)`, but it is applied when
/// the element's turn comes, not while the values are read, which is what lets the
/// entries of one statement compose.
///
/// The sugar forms all belong to a name: `f($a) = expr` binds a function to `&f`,
/// a lambda literal `{ $a -> expr }` is sugar for the block `{ call($a) = expr }`,
/// `$name op= value` is `$name = $name op value`, and `$name .= f` is
/// `$name = $name.f`; `&name` takes the same two forms. Both reach an index
/// entry as well: `[i] op= v` is
/// `[i] = [i] op v` and `[i] .= f` is `[i] = [i].f`, where the `[i]` on the right
/// reads the element from the entry's own index, so the index is written once and
/// evaluated once.
///
/// Every value — the index and the value of an entry included — is evaluated in the
/// frame the statement started in, and the elements are then applied in the order
/// they were written, so a later element sees the frame the earlier ones built and
/// a name that appears twice is bound twice, the last one winning. A write under
/// a dot is applied at its turn too: its path reads and writes the target the
/// element then has, so two path writes to one base compose while their values
/// still come from the starting frame.
///
/// A write under a dot is an element of its own, kept as it is written: `$e.$x = v`
/// names the base `$e`, the step `$x` and the value `v`; a lone write lowers to
/// `$e = $e.{ $x = v }` — a block that writes the name in the frame the dot opens
/// and answers the environment it built. `$e.$x += v`, `$e.$x .= f` and the
/// definition form `$e.f($x) = body` are the same element with another value.
priv enum Binding {
  BindName(String, Node)
  BindSelf(Node)
  BindIndex(Node, Node)
  /// One write under a dot: the base — a name (`$e` or `&e`), `self`, or one
  /// element of the subject — the steps written under it, and what goes at the end
  /// of the path.
  BindPath(Node, Array[PathStep], PathValue)
}

///|
/// One step of a path a binding writes: a name read in the frame the step reaches,
/// one index of a vector or map, or a function field written in call form, which is
/// how a definition names its parameters and is only ever the last step. Its
/// parameters and its body travel in the value, as the lambda the definition built.
priv enum PathStep {
  PathField(String, Position)
  PathIndex(Node)
  PathCall(String, Position)
}

///|
/// What a path write writes at the end of the path.
priv enum PathValue {
  /// `= value`: the value goes at the end of the path.
  PathWrite(Node)
  /// `op= value`: the level is read where the path ends and combined with the
  /// value, the way `$name op= v` reads the name. The position is the operator's.
  PathUpdate(BinOp, Position, Node)
  /// `.= tail`: the dot tail is applied to the level where the path ends.
  PathDotted(Node)
  /// `f(params) = body`: the body is a lambda, never a value the statement
  /// evaluates.
  PathDefine(Node)
}

///|
/// The parameter name that consumes an argument without binding it: `_`.
let wildcard_param : String = "_"

///|
/// One parameter of a function or lambda. A default expression is evaluated at
/// call time in the environment built so far, so `f($a, $b = $a + 1)` works.
/// A parameter named `_` is a placeholder: it consumes its argument without
/// binding a name and never has a default.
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

///|
/// A read of the value the enclosing dot form wrote at `index`.
fn prepared_node(index : Int32, pos : Position) -> Node {
  { expr: Prepared(index), pos, }
}

///|
/// The block a lambda literal stands for: `{ params -> body }` is sugar for
/// `{ call(params) = body }`, the current value with its scope extended by a
/// `&call` field holding the function. `FnLit` stays internal to definitions and
/// to the `call` field this block binds.
fn lambda_env(params : Array[Param], body : Node, pos : Position) -> Node {
  let function = { expr: FnLit(params, body), pos, }
  { expr: Block([Stmt::Bind(BindName("&call", function))]), pos, }
}

///|
/// Append one value to the form being built and answer the read of it, so the
/// block reads what the form evaluated beside the receiver.
fn take_value(values : Array[Node], node : Node) -> Node {
  values.push(node)
  prepared_node(values.length() - 1, node.pos)
}

///|
/// Whether an expression takes one more argument: a name call appends it, and a
/// dot call hoists it beside the values it already wrote. Nothing else has an
/// argument list to add to.
fn takes_argument(expression : Node) -> Bool {
  match expression.expr {
    Call(_, _) | AmbientCall(_, _) => true
    With(_, _, body) => body.expr is Call(_, _)
    _ => false
  }
}

///|
/// `expression` with `argument` added as its last argument. A name call appends
/// it; a dot call hoists it into the values the form wrote, which are evaluated in
/// the frame the dot is written in and read back inside the frame the receiver
/// opens, so a block handed to a dot call is one of them.
fn append_argument(expression : Node, argument : Arg[Node]) -> Node {
  match expression.expr {
    Call(name, arguments) =>
      { ..expression, expr: Call(name, [..arguments, argument]), }
    AmbientCall(name, arguments) =>
      { ..expression, expr: AmbientCall(name, [..arguments, argument]), }
    With(receiver, values, { expr: Call(name, arguments), pos: body_pos, }) => {
      let value = take_value(values, argument.value)
      let arguments = [..arguments, { name: argument.name, value, }]
      {
        ..expression,
        expr: With(receiver, values, {
          expr: Call(name, arguments),
          pos: body_pos,
        }),
      }
    }
    _ => abort("only a call takes an argument")
  }
}

///|
/// The `with` bindings of a pattern alternative: names and default expressions.
type PatternDefaults = Array[(String, Node)]

///|
/// A pattern in a UCS condition. Literal, vector and map patterns are pure
/// structural checks; an env pattern evaluates its field expressions in a frame
/// on the matched value and matches their results, which may call methods or
/// hooks.
priv enum Pattern {
  PWild
  /// A capture binds a value name (`$x`) or an `&` name (`&f`).
  PCapture(String)
  /// A non-nil capture: `$x?` / `&f?` match only non-`nil` values and bind the
  /// name in its slot.
  PNonNilCapture(String)
  PAlias(Pattern, String)
  /// Or-pattern: alternatives are tried left to right and the first match keeps
  /// its captures. Alternatives need not bind the same names.
  POr(Array[Pattern])
  /// An alternative with extra bindings supplied when it matches: `(p with
  /// $x = expr, ...)`. Defaults are evaluated in the surrounding frame.
  PWith(Pattern, PatternDefaults)
  PNil
  PBool(Bool)
  PNumber(Double)
  PString(String)
  /// Vector patterns: fixed prefix patterns, a rest marker that is absent,
  /// ignores the middle items, or captures them in a binding, and fixed suffix
  /// patterns. Without a rest marker the length must equal the prefix count.
  PVector(Array[Pattern], VectorRest, Array[Pattern])
  /// Map patterns: literal keys and a flag saying whether `..` allows extra
  /// entries. Without `..`, the key set must match exactly.
  PMap(Array[(PatternKey, Pattern)], Bool)
  /// Env patterns: `expr = pattern` fields checked left to right. Each `expr`
  /// is evaluated in a frame on the matched value; extra env fields are ignored.
  PEnv(Array[(Node, Pattern)])
}

///|
/// What a vector pattern does with the items between its fixed prefix and its
/// fixed suffix.
priv enum VectorRest {
  VectorRestNone
  VectorRestIgnore
  VectorRestCapture(String)
}

///|
/// A literal key in a map pattern. Keys use the same pure text form a map
/// literal stores, without asking any hooks.
priv enum PatternKey {
  PatternKeyNil
  PatternKeyBool(Bool)
  PatternKeyNumber(Double)
  PatternKeyString(String)
}

///|
/// How a UCS branch continues once its condition expressions succeed: return
/// an expression, or run a nested split (a term split after `and`, or a pattern
/// split after `is`).
priv enum UcsTail {
  UcsResult(Node)
  UcsNested(UcsExpr)
}

///|
/// One branch of a UCS split. Condition expressions are evaluated left to
/// right; pattern tests are nested single-branch pattern splits.
priv enum UcsBranchKind {
  UcsTermBranch(Array[Node], UcsTail)
  UcsPatternBranch(Pattern, Array[Node], UcsTail)
}

///|
/// One branch with the position its condition starts at.
priv struct UcsBranch {
  kind : UcsBranchKind
  pos : Position
}

///|
/// A sequence of branches plus an optional default branch written inside its
/// braces.
priv struct UcsSplit {
  branches : Array[UcsBranch]
  else_branch : Node?
  pos : Position
}

///|
/// A UCS split: a term split, or a pattern split whose scrutinee is evaluated
/// once before its pattern branches run.
priv enum UcsExpr {
  UcsTermSplit(UcsSplit)
  UcsPatternSplit(Node, UcsSplit)
}

///|
/// A UCS expression: the outermost split and the optional fallback written
/// after the whole expression.
priv struct Ucs {
  split : UcsExpr
  fallback : Node?
}
