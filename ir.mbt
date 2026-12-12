///|
/// One core expression together with the position it starts at.
priv struct CoreNode {
  core : CoreExpr
  pos : Position
}

///|
/// The core IR: the syntax tree with every call spelling already merged into
/// `CCall`, and the dot's two other spellings kept apart. The parser keeps the
/// surface forms (see `ast.mbt`) because a definition has to tell `f $ x` and
/// `x.f(a)` apart from `f(a)`; by the time code reaches this tree those
/// decisions are made, and the evaluator only has to know one kind of call.
/// `CWith` runs a body in a frame on its receiver; `CField` reads one name out
/// of an env, which is the only value that has names to read; `CSelfRef` reads
/// the frame's subject, which is not a name at all.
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
  /// The subject of the frame the code runs in.
  CSelfRef
  /// The index of the entry whose value is being read.
  CIndexRef
  /// The place at the end of the path a binding writes, read while its value is
  /// evaluated. The path itself travels in the binding.
  CPathRef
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
/// How a call finds its callee: a name read where the call is written, or a
/// method name read in the frame the receiver opens, with the receiver node that
/// frame is built on. A method name carries its own position, so a missing name
/// points at the name instead of at the receiver.
priv enum Callee {
  CalleeName(String)
  CalleeMethod(String, Position, CoreNode)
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
/// One binding of a core statement. Every value is evaluated before any element is
/// applied; the elements are then applied in the order they were written.
priv enum CoreBinding {
  /// A name: a value name or a function name.
  CBNamed(String, CoreNode)
  /// The subject: `self = value`, which opens a frame on the value.
  CBSelf(CoreNode)
  /// One index entry: `[i] = value`, which is `self = set(i, value)` applied now.
  CBIndex(CoreNode, CoreNode)
  /// One path write: the base — a value name, `self`, or a leading `[i]` — the
  /// steps under it, and the value written at the end of the path.
  CBPath(CoreNode, Array[CorePathStep], CoreNode)
}

///|
/// One step of a core path write: a field name, or one index expression. The
/// index is evaluated once, while the value is read, and the write reuses it.
priv enum CorePathStep {
  CPathField(String, Position)
  CPathIndex(CoreNode)
  /// One element of the subject, read and written through the names `get` and
  /// `set` the way a bare `[i]` is.
  CPathSubject(CoreNode)
}
