///|
test "fs path helpers normalize separators, dot segments and roots" {
  assert_true(is_absolute_fs_path("/tmp/x"))
  assert_true(is_absolute_fs_path("\\tmp\\x"))
  assert_true(is_absolute_fs_path("C:\\work\\x"))
  assert_true(is_absolute_fs_path("d:relative"))
  assert_false(is_absolute_fs_path("1:/not-a-drive"))
  assert_false(is_absolute_fs_path(""))
  assert_eq(normalize_fs_path("/a//b/./c/../d"), "/a/b/d")
  assert_eq(normalize_fs_path("/.."), "/")
  assert_eq(normalize_fs_path("C:\\a\\..\\b"), "C:/b")
  assert_eq(normalize_fs_path("C:"), "C:/")
  assert_eq(normalize_fs_path("C:relative"), "C:/relative")
  assert_eq(normalize_fs_path("a/../.."), "..")
  assert_eq(normalize_fs_path("../a/../../b"), "../../b")
  assert_eq(normalize_fs_path(""), ".")
  assert_eq(normalize_fs_path("a/./b/"), "a/b")
  assert_eq(resolve_fs_path("/a/../b"), "/b")
}

///|
test "fs path root containment uses normalized paths" {
  assert_true(fs_normalized_within("/", "/a/b"))
  assert_false(fs_normalized_within("/", "C:/a"))
  assert_true(fs_normalized_within(".", "."))
  assert_true(fs_normalized_within(".", "a"))
  assert_false(fs_normalized_within(".", ".."))
  assert_false(fs_normalized_within(".", "../a"))
  assert_false(fs_normalized_within(".", "/etc/passwd"))
  assert_true(fs_normalized_within("/root", "/root"))
  assert_true(fs_normalized_within("/root", "/root/a"))
  assert_false(fs_normalized_within("/root", "/roota"))
  assert_true(fs_normalized_within("/root/", "/root/a"))
}

///|
test "fs_failure keeps non-IO error text" {
  let error = fs_failure(Position::new(1, 1), "read_text", Failure("boom"))
  assert_true(error.message().contains("`read_text` failed: Failure: boom"))
}

///|
test "fs symlink traversal helper follows each root and relative shape" {
  assert_false(fs_path_traverses_symlink("/allowed", "/allowed"))
  assert_false(fs_path_traverses_symlink("/allowed", "/other/x"))
  assert_false(fs_path_traverses_symlink("/allowed/", "/allowed/missing"))
  assert_false(fs_path_traverses_symlink("/", "/missing"))
  assert_false(fs_path_traverses_symlink(".", "."))
  assert_false(fs_path_traverses_symlink(".", "missing"))
  assert_false(fs_path_traverses_symlink(".", ".//."))
}
