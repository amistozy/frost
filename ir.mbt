///|
/// The argument list of one core call: each argument's optional written name
/// and its expression.
type CoreArguments = Array[Arg[CoreNode]]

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
/// Statements are expressions here: `CLet` binds one name for its body — or,
/// with no name, discards an expression for its effects before its body — and
/// `CPrepare` evaluates a flat list of right-hand sides in the current frame and
/// stores them in the frame's prepare slots, which its body reads through
/// negative `CPrepared` indexes (so binding lists can be lowered to sequential
/// `CLet`/`CWith` applications). A block that answers its environment ends in
/// `CEnvValue`; a tail `self = value` write is a `CWith` around its body. A whole
/// top-level program lowers to the same chain, with its final answer wrapped in a
/// one-slot `CPrepare` whose body is `CEnvValue` so the answer rides in the slot
/// and the frame is recorded.
priv enum CoreExpr {
  CNilLit
  CBoolLit(Bool)
  // A literal carries the value it denotes, built while the tree is built
  // rather than on every evaluation: numbers and strings are immutable, so one
  // allocation per occurrence in the source is enough.
  CNumberLit(Value)
  CStringLit(Value)
  /// A module path expression: evaluates to the module's value, loading and
  /// caching it through the interpreter's loader on first use.
  CModulePath(String)
  CInterpolated(Array[CorePiece])
  CVarRef(String)
  /// A read from the frame's ambient table (`^$x` / `^&f`).
  CAmbientRef(String)
  /// A call of an ambient name (`^f(...)`).
  CAmbientCall(String, CoreArguments)
  /// The subject of the frame the code runs in.
  CSelfRef
  /// One previously evaluated value. A non-negative index reads the enclosing
  /// `CWith`'s value array (a dot argument, an index, or a value a write under
  /// the dot carries). A negative index reads the frame's prepare slots from the
  /// end (`-1` is the value just prepared).
  CPrepared(Int32)
  /// Vector literal entries: values and `..expr` spreads evaluated left to right.
  CVectorLit(Array[CoreVectorItem])
  CMapLit(Array[(CoreNode, CoreNode)])
  /// A function literal: a definition's function, or the `call` field of a
  /// lambda environment.
  CFnLit(Array[CoreParam], CoreNode)
  /// A call of the named value; an env callee dispatches to its `&call` field.
  CCall(String, CoreArguments)
  CWith(CoreNode, Array[CoreNode], CoreNode)
  /// A UCS conditional split lowered from `if`/`if?`/`if!` branches. The
  /// evaluator tries branches in order, binding pattern captures only for the
  /// success path of the branch that matched.
  CUcs(CoreUcs)
  /// `$x = value; body`, or `value; body` when the name is absent: the value is
  /// evaluated for its effects and `body` runs in the same frame.
  CLet(String?, CoreNode, CoreNode)
  /// Evaluate `values` left to right in the current frame into prepare slots
  /// attached to the frame that body runs in, then run `body` in that frame.
  /// Body reads them through negative `CPrepared` indexes (`-1` is the last value
  /// just appended); non-negative indexes keep reading the enclosing dot form's
  /// prepared values.
  CPrepare(Array[CoreNode], CoreNode)
  /// The current subject with the frame's scope: what an empty block or a block
  /// ending in any binding answers. The evaluator also records this frame so
  /// the top-level answer wrapper can read it back.
  CEnvValue
  /// A simple `if` with one condition term and an else branch: the common shape
  /// evaluates its condition directly instead of walking a split.
  CIf(CoreNode, CoreNode, CoreNode)
  CUnary(UnOp, CoreNode)
  CBin(BinOp, CoreNode, CoreNode)
  CAnd(CoreNode, CoreNode)
  COr(CoreNode, CoreNode)
}

///|
/// One lowered vector literal entry: a value or a `..expr` spread.
priv enum CoreVectorItem {
  CVectorValue(CoreNode)
  CVectorSpread(CoreNode)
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
/// One parameter of a function or lambda, with an optional default. The name
/// `_` marks a placeholder that consumes an argument without binding it.
priv struct CoreParam {
  name : String
  default : CoreNode?
}

///|
/// The `with` bindings of a lowered pattern alternative.
type CorePatternDefaults = Array[(String, CoreNode)]

///|
/// One lowered pattern. Static patterns keep their structure; an env pattern's
/// field expressions are lowered to core nodes that run in a frame on the
/// matched value.
priv enum CorePattern {
  CPWild
  CPCapture(String)
  CPNonNilCapture(String)
  CPAlias(CorePattern, String)
  /// Or-pattern: alternatives are tried in order; failed captures are rolled
  /// back before the next alternative.
  CPOr(Array[CorePattern])
  /// An alternative with extra bindings evaluated when it matches.
  CPWith(CorePattern, CorePatternDefaults)
  CPNil
  CPBool(Bool)
  CPNumber(Double)
  CPString(String)
  CPVector(Array[CorePattern], VectorRest, Array[CorePattern])
  CPMap(Array[(PatternKey, CorePattern)], Bool)
  CPEnv(Array[(CoreNode, CorePattern)])
}

///|
/// One condition atom of a lowered UCS branch.
priv enum CoreCond {
  CCondTerm(CoreNode)
  CCondIs(CoreNode, CorePattern)
}

///|
/// What a UCS branch does after its condition atoms succeed.
priv enum CoreTail {
  CTailResult(CoreNode)
  CTailNested(CoreUcs)
}

///|
/// One lowered branch with the position its clause starts at.
priv enum CoreBranchKind {
  CTermBranch(Array[CoreCond], CoreTail)
  CPatternBranch(CorePattern, Array[CoreCond], CoreTail)
}

///|
/// One lowered branch.
priv struct CoreBranch {
  kind : CoreBranchKind
}

///|
/// A lowered split: branches in order plus an optional default branch.
priv struct CoreSplit {
  branches : Array[CoreBranch]
  else_branch : CoreNode?
}

///|
/// A lowered top-level UCS expression.
priv enum CoreUcs {
  CTermSplit(CoreSplit)
  CPatternSplit(CoreNode, CoreSplit)
}
