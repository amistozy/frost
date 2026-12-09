///|
/// One core expression together with the position it starts at.
priv struct CoreNode {
  core : CoreExpr
  pos : Position
}

///|
/// The core IR: the syntax tree with every call spelling already merged into
/// `CCall`, and the two dot forms kept apart. The parser keeps the surface forms
/// (see `ast.mbt`) because a definition has to tell `f $ x` and `x.f(a)` apart
/// from `f(a)`; by the time code reaches this tree those decisions are made, and
/// the evaluator only has to know one kind of call. `CField`, `CWith` and
/// `CQuote` are not calls: whether `receiver.name` reads a field, calls a
/// function it holds, or names a method depends on the value the receiver
/// evaluates to, so the evaluator decides.
priv enum CoreExpr {
  CNilLit
  CBoolLit(Bool)
  // A literal carries the value it denotes, built while the tree is built
  // rather than on every evaluation: numbers and strings are immutable, so one
  // allocation per occurrence in the source is enough.
  CNumberLit(Value)
  CStringLit(Value)
  CInterpolated(Array[CorePiece])
  CVarRef(String)
  CVectorLit(Array[CoreNode])
  CMapLit(Array[(CoreNode, CoreNode)])
  CFnLit(Array[CoreParam], CoreNode)
  CCall(Callee, Array[Arg[CoreNode]])
  CField(CoreNode, String, Position)
  CWith(CoreNode, CoreNode)
  CIf(CoreNode, CoreNode, CoreNode?)
  CBlock(Array[CoreStmt])
  CUnary(UnOp, CoreNode)
  CBin(BinOp, CoreNode, CoreNode)
  CAnd(CoreNode, CoreNode)
  COr(CoreNode, CoreNode)
}

///|
/// One piece of an interpolated literal: text to copy, or an expression whose
/// displayed value is copied. The text stays a `String` rather than a `Value`
/// because it is never handed out on its own — the evaluator writes it straight
/// into the builder that becomes the literal's value.
priv enum CorePiece {
  CText(String)
  CHole(CoreNode)
}

///|
/// How a call finds its callee: a name read at the call site, or a method name
/// looked up in the builtin method table and then at the call site, which
/// reports itself as a method when the name is missing. A method name carries
/// its own position, so that error points at the name instead of at the
/// receiver.
priv enum Callee {
  CalleeName(String)
  CalleeMethod(String, Position)
}

///|
/// One parameter of a function or lambda, with an optional default.
priv struct CoreParam {
  name : String
  default : CoreNode?
}

///|
/// A core statement.
priv enum CoreStmt {
  CBind(CoreBinding)
  CBindMany(Array[CoreBinding])
  CEval(CoreNode)
}

///|
/// One binding of a core statement: `name = value`, or a method when `method`
/// is set. The values are all evaluated before any name is bound.
priv struct CoreBinding {
  name : String
  value : CoreNode
}
