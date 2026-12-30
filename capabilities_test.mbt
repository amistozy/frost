///|
/// Remove a path recursively, ignoring missing paths and cleanup errors.
async fn cap_remove(path : String) -> Unit {
  @afs.remove(path, recursive=true, allow_missing=true) catch {
    _ => ()
  }
}

///|
async test "process allowlist restricts run_process commands" {
  let interpreter = @frost.Interpreter::builder()
    .allow_process_commands(["frost_missing_command_for_test"])
    .build()
  let blocked = interpreter.eval_async("$r <- run_process(\"moon\", @{}); why") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.display(blocked),
    "`run_process` command `moon` is not allowed by this interpreter",
  )
  let allowed = interpreter.eval_async(
    "$r <- run_process(\"frost_missing_command_for_test\", @{}); why",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  let reason = interpreter.display(allowed)
  assert_true(!reason.contains("not allowed"))
  let bad = interpreter.eval_async("$r <- run_process(42, @{}); why") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(bad), "`run_process` expects a string command")
  let missing_arguments = interpreter.eval_async(
    "$r <- run_process(\"moon\"); why",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.display(missing_arguments),
    "`run_process` expects 2 arguments, got 1",
  )
}

///|
async test "http allowlist restricts schemes and hosts" {
  let interpreter = @frost.Interpreter::builder()
    .allow_http_hosts(["Example.COM"])
    .build()
  for
    (url, expected) in [
      (
        "https://other.example/", "`http_get` URL `https://other.example/` is not allowed by this interpreter",
      ),
      (
        "ftp://example.com/file", "`http_get` URL `ftp://example.com/file` is not allowed by this interpreter",
      ),
      (
        "http://user@example.com/", "`http_get` URL `http://user@example.com/` is not allowed by this interpreter",
      ),
      (
        "http://[::1", "`http_get` URL `http://[::1` is not allowed by this interpreter",
      ),
      (
        "http://:80/", "`http_get` URL `http://:80/` is not allowed by this interpreter",
      ),
    ] {
    let value = interpreter.eval_async("$r <- http_get(\"\{url}\"); why") catch {
      error => fail("unexpected error: \{error.message()}")
    }
    assert_eq(interpreter.display(value), expected)
  }
  let bad = interpreter.eval_async("$r <- http_get(42); why") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(bad), "`http_get` expects a string URL")
  let missing = interpreter.eval_async("$r <- http_get; why") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.display(missing),
    "`http_get` expects 1 argument, got 0",
  )
}

///|
async test "filesystem root rejects symlinks below the root" {
  let root = ".frost_symlink_root"
  let outside = ".frost_symlink_outside"
  cap_remove(root)
  cap_remove(outside)
  let base = @afs.realpath(".") catch { _ => "." }
  let root_path = "\{base}/\{root}"
  let outside_path = "\{base}/\{outside}"
  let mut setup = true
  @afs.mkdir(root_path, recursive=true, allow_existing=true) catch {
    _ => setup = false
  }
  @afs.mkdir(outside_path, recursive=true, allow_existing=true) catch {
    _ => setup = false
  }
  if setup {
    @fs.write_string_to_file("\{outside_path}/secret.txt", "secret") catch {
      _ => setup = false
    }
  }
  let link_path = "\{root_path}/link"
  if setup {
    @afs.symlink(target=outside_path, link_path) catch {
      _ => setup = false
    }
  }
  if !setup {
    cap_remove(root_path)
    cap_remove(outside_path)
    return
  }
  let root_for_frost = root_path.replace_all(old="\\", new="/")
  let interpreter = @frost.Interpreter::builder()
    .allow_filesystem_in(root_for_frost)
    .build()
  let read_error = host_runtime_error(
    interpreter,
    "read_text(\"\{root_for_frost}/link/secret.txt\")",
  )
  assert_true(read_error.contains("traverses a symbolic link"))
  let write_error = host_runtime_error(
    interpreter,
    "write_text(\"\{root_for_frost}/link/created.txt\", \"x\")",
  )
  assert_true(write_error.contains("traverses a symbolic link"))
  assert_false(@fs.path_exists("\{outside_path}/created.txt"))
  let ok = interpreter.eval_async(
    "write_text(\"\{root_for_frost}/ok.txt\", \"ok\"); read_text(\"\{root_for_frost}/ok.txt\")",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(ok), "ok")
  cap_remove(root_path)
  cap_remove(outside_path)
}

///|
async test "http allowlist forwards an allowed URL but reports request failures" {
  let interpreter = @frost.Interpreter::builder()
    .allow_http_hosts(["127.0.0.1"])
    .build()
  ignore(
    interpreter.eval_async(
      "$r <- http_get(\"http://127.0.0.1:99999/\"); > @{$r, why != nil}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, true}\n")
}
