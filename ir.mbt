///|
/// One core expression together with the position it starts at.
priv struct CoreNode {
  core : CoreExpr
  pos : Position
}

///|
/// The core IR: the syntax tree with every call spelling already merged into
/// `CCall`, and every dot spelling into `CWith`.
///
/// `CCall` names its callee and nothing else: a call written after a dot runs in
/// the frame the dot opened, so the frame, not the node, carries the receiver.
/// `CWith` runs a body in a frame on its receiver; the values it wrote beside the
/// dot were evaluated in the frame the dot is written in, before the frame was
/// built, and travel in its array, which the body reads through `CPrepared`.
/// `CSelfRef` reads the frame's subject, which is not a name at all.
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
  /// One value the enclosing `CWith` wrote beside its dot and evaluated in the
  /// caller before opening the frame: a dot argument, an index, or a value a
  /// write under the dot carries. The index is the position in that array.
  CPrepared(Int32)
  CVectorLit(Array[CoreNode])
  CMapLit(Array[(CoreNode, CoreNode)])
  CFnLit(Array[CoreParam], CoreNode)
  CCall(String, Array[Arg[CoreNode]])
  CWith(CoreNode, Array[CoreNode], CoreNode)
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
/// One parameter of a function or lambda, with an optional default.
priv struct CoreParam {
  name : String
  default : CoreNode?
}

///|
/// A core statement. An explicit `self = value` (including `.e` sugar) lowers to a
/// `CBSelf` binding; ordinary expression statements, continuations and `> expr`
/// stay `CEval`, which evaluates for its value and effects without changing the
/// subject.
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
}
