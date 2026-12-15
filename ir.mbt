///|
/// One core expression together with the position it starts at.
priv struct CoreNode {
  core : CoreExpr
  pos : Position
}

///|
/// The core IR: an expression tree with every statement lowered into `let`-like
/// forms, every call spelling merged into `CCall`, and every dot spelling into
/// `CWith`.
///
/// `CCall` names its callee and nothing else: a call written after a dot runs in
/// the frame the dot opened, so the frame, not the node, carries the receiver.
/// `CWith` runs a body in a frame on its receiver; the values it wrote beside the
/// dot were evaluated in the frame the dot is written in, before the frame was
/// built, and travel in its array, which the body reads through `CPrepared`.
/// `CSelfRef` reads the frame's subject, which is not a name at all.
///
/// Statements are expressions here: `CLet` binds one name for its body, `CPrepare`
/// evaluates a flat list of right-hand sides in the current frame and exposes
/// them through `CPrepared` before running its body (so binding lists can be
/// lowered to sequential `CLet`/`CWith` applications), `CPrepareBody` restores
/// the enclosing slots before the block body runs, and `CSeq` sequences a
/// discarded expression before the next one. A block that answers its environment
/// ends in `CEnvValue`; a tail `self = value` write is a `CWith` around its body.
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
  /// One previously evaluated value. A non-negative index reads the enclosing
  /// `CWith`'s value array (a dot argument, an index, or a value a write under
  /// the dot carries). A negative index reads the current `CPrepare` slots from
  /// the end (`-1` is the value just prepared).
  CPrepared(Int32)
  CVectorLit(Array[CoreNode])
  CMapLit(Array[(CoreNode, CoreNode)])
  CFnLit(Array[CoreParam], CoreNode)
  CCall(String, Array[Arg[CoreNode]])
  CWith(CoreNode, Array[CoreNode], CoreNode)
  CIf(CoreNode, CoreNode, CoreNode?)
  /// `$x = value; body`.
  CLet(String, CoreNode, CoreNode)
  /// Evaluate `values` left to right in the current frame into the prepared
  /// slots, then run `body` in the same scope. Body reads them through negative
  /// `CPrepared` indexes (`-1` is the last value just appended); non-negative
  /// indexes keep reading the enclosing dot form's prepared values.
  CPrepare(Array[CoreNode], CoreNode)
  /// Marks the end of a binding list's sequential applications: restores the
  /// slots of an enclosing `CPrepare` before `body` runs, so a nested binding
  /// list cannot take its caller's slots away. Lowering puts it between the
  /// wrappers and the block body.
  CPrepareBody(CoreNode)
  /// `first; second`: `first` evaluates for its value and effects, then `second`
  /// runs in the same frame.
  CSeq(CoreNode, CoreNode)
  /// The current frame as an environment value: what an empty block, or a block
  /// ending in name bindings, answers.
  CEnvValue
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
/// One binding of a top-level program item. Every value is evaluated before any
/// element is applied; the elements are then applied in the order they were
/// written.
priv enum CoreBinding {
  /// A name: a value name or a function name.
  CBNamed(String, CoreNode)
  /// The subject: `self = value`, which opens a frame on the value.
  CBSelf(CoreNode)
  /// One index entry: `[i] = value`, which is `self = set(i, value)` applied now.
  CBIndex(CoreNode, CoreNode)
}

///|
/// One item of a top-level program. Top-level bindings extend the interpreter's
/// persistent frame; expressions run for their value and effects.
priv enum CoreItem {
  ItemExpr(CoreNode)
  ItemBind(CoreBinding)
  ItemBindMany(Array[CoreBinding])
}
