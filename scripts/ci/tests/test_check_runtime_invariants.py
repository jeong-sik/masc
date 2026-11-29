"""Unit tests for scripts/ci/check_runtime_invariants.py (MASC-FFI-001/ENV-002/EIO-003).

Every case runs against a temporary fixture tree with the real checker
imported, so no built binary is needed:

    python3 -I scripts/ci/tests/test_check_runtime_invariants.py
"""

import contextlib
import importlib.util
import io
import json
import pathlib
import shutil
import sys
import tempfile
import unittest

SCRIPTS = pathlib.Path(__file__).resolve().parents[2]
CHECKER = SCRIPTS / "ci/check_runtime_invariants.py"

_spec = importlib.util.spec_from_file_location(
    "check_runtime_invariants", CHECKER
)
assert _spec is not None and _spec.loader is not None
check = importlib.util.module_from_spec(_spec)
sys.modules["check_runtime_invariants"] = check
_spec.loader.exec_module(check)


CLEAN_STUB = """
#include <sys/vfs.h>
CAMLprim value ml_foo(value v) {
  caml_enter_blocking_section();
  struct statvfs st;
  int rc = statvfs("/", &st);
  caml_leave_blocking_section();
  return Val_int(rc);
}
"""

BAD_STUB = """
#include <sys/vfs.h>
CAMLprim value ml_bar(value v) {
  struct statvfs st;
  int rc = statvfs("/", &st);
  return Val_int(rc);
}
"""

CLEAN_PUTENV = """
let () =
  let s = Config_boot_overrides.put_process_env ~name:"X" ~value:"Y" in
  print_endline s
"""

BAD_PUTENV = """
let () =
  Unix.putenv "MASC_FEATURE" "1";
  print_endline "done"
"""

CLEAN_CANCEL = """
let run () =
  try Eio.Fiber.run (fun () -> f ()) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.warn "failed: %s" (Printexc.to_string exn)
"""

BAD_CANCEL = """
let run () =
  try Eio.Fiber.run (fun () -> f ()) with exn ->
    Log.warn "failed: %s" (Printexc.to_string exn)
"""

ALLOWED_CANCEL = """
let run () =
  try Eio.Fiber.run (fun () -> f ()) with exn ->
    (* masc-invariant: allow *) Log.warn "failed"
"""


class InvariantChecker(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="masc-invariants-")
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name).resolve()
        self.checker_path = self.root / "scripts/ci/check_runtime_invariants.py"
        self.checker_path.parent.mkdir(parents=True)
        shutil.copyfile(CHECKER, self.checker_path)
        for sub in ("lib", "bin", "packages"):
            (self.root / sub).mkdir(parents=True)

    def write(self, rel: str, text: str) -> None:
        p = self.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)

    def scan(self):
        return check.scan_repo(self.root)

    def rules(self, violations):
        return sorted({v.rule_id for v in violations})

    def exit_code(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        argv0 = sys.argv
        sys.argv = ["check_runtime_invariants.py", *argv]
        try:
            with contextlib.redirect_stdout(out), \
                    contextlib.redirect_stderr(err):
                code = check.main()
        finally:
            sys.argv = argv0
        return code, out.getvalue(), err.getvalue()

    # -- MASC-FFI-001 -----------------------------------------------------

    def test_clean_stub_with_blocking_section_passes(self):
        self.write("lib/example/clean_stubs.c", CLEAN_STUB)
        self.assertEqual(self.scan(), [])

    def test_stub_missing_blocking_section_is_flagged(self):
        self.write("lib/example/bad_stubs.c", BAD_STUB)
        found = self.scan()
        self.assertEqual(self.rules(found), ["MASC-FFI-001"])
        self.assertIn("statvfs", found[0].message)
        self.assertIn("ml_bar", found[0].message)

    def test_commented_blocking_call_is_not_flagged(self):
        self.write("lib/example/commented.c", """
CAMLprim value ml_quiet(value v) {
  /* statvfs("/", &st); */
  return Val_int(0);
}
""")
        self.assertEqual(self.scan(), [])

    # -- MASC-ENV-002 -----------------------------------------------------

    def test_putenv_outside_allowed_file_is_flagged(self):
        self.write("lib/feature/flag.ml", BAD_PUTENV)
        found = self.scan()
        self.assertEqual(self.rules(found), ["MASC-ENV-002"])

    def test_putenv_in_allowed_config_file_passes(self):
        self.write("lib/config/config_boot_overrides.ml", BAD_PUTENV)
        self.assertEqual(self.scan(), [])

    def test_putenv_in_test_code_passes(self):
        self.write("lib/feature/test_feature.ml", BAD_PUTENV)
        self.write("packages/agent_core/test/test_provider.ml", BAD_PUTENV)
        self.assertEqual(self.scan(), [])

    def test_commented_putenv_is_not_flagged(self):
        self.write("lib/feature/flag.ml", """
(* Unix.putenv "MASC_FEATURE" "1" *)
let () = print_endline "done"
""")
        self.assertEqual(self.scan(), [])

    # -- MASC-EIO-003 -----------------------------------------------------

    def test_cancelled_arm_above_catch_all_passes(self):
        self.write("lib/fiber/run.ml", CLEAN_CANCEL)
        self.assertEqual(self.scan(), [])

    def test_bare_catch_all_without_cancelled_is_flagged(self):
        self.write("lib/fiber/run.ml", BAD_CANCEL)
        found = self.scan()
        self.assertEqual(self.rules(found), ["MASC-EIO-003"])

    def test_allow_marker_excuses_catch_all(self):
        self.write("lib/fiber/run.ml", ALLOWED_CANCEL)
        self.assertEqual(self.scan(), [])

    def test_reraising_catch_all_passes(self):
        self.write("lib/fiber/run.ml", """
let run () =
  try f () with exn -> raise exn
""")
        self.assertEqual(
            [v for v in self.scan() if v.rule_id == "MASC-EIO-003"], []
        )

    # -- Baseline ratchet -------------------------------------------------

    def test_baseline_roundtrip_hides_legacy_and_blocks_new(self):
        self.write("lib/example/bad_stubs.c", BAD_STUB)
        code, out, _ = self.exit_code(
            "--root", str(self.root), "--write-baseline"
        )
        self.assertEqual(code, 0, out)
        code, out, _ = self.exit_code("--root", str(self.root))
        self.assertEqual(code, 0, out)
        self.assertIn("ok", out)
        # A second, different violation must fail even beside the baseline.
        self.write("lib/feature/flag.ml", BAD_PUTENV)
        code, _, err = self.exit_code("--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("MASC-ENV-002", err)

    def test_same_key_addition_is_blocked_by_the_count_ratchet(self):
        # A second occurrence of an already-known (rule, path, signature)
        # must fail: the baseline ratchets counts, not mere keys.
        self.write("lib/example/bad_stubs.c", BAD_STUB)
        code, _, _ = self.exit_code(
            "--root", str(self.root), "--write-baseline"
        )
        self.assertEqual(code, 0)
        # Add another identical statvfs call to the same stub function.
        self.write("lib/example/bad_stubs.c", """
#include <sys/vfs.h>
CAMLprim value ml_bar(value v) {
  struct statvfs st;
  int rc = statvfs("/", &st);
  rc += statvfs("/tmp", &st);
  return Val_int(rc);
}
""")
        code, _, err = self.exit_code("--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("found 2, baseline allows 1", err)

    def test_shrinking_without_baseline_regen_fails(self):
        # Fixing a violation without regenerating the baseline fails:
        # the ratchet is exact in both directions.
        self.write("lib/example/bad_stubs.c", BAD_STUB)
        code, _, _ = self.exit_code(
            "--root", str(self.root), "--write-baseline"
        )
        self.assertEqual(code, 0)
        self.write("lib/example/bad_stubs.c", CLEAN_STUB)
        code, _, err = self.exit_code("--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("stale", err)

    def test_shrink_then_regen_passes(self):
        self.write("lib/example/bad_stubs.c", BAD_STUB)
        code, _, _ = self.exit_code(
            "--root", str(self.root), "--write-baseline"
        )
        self.assertEqual(code, 0)
        self.write("lib/example/bad_stubs.c", CLEAN_STUB)
        code, _, _ = self.exit_code(
            "--root", str(self.root), "--write-baseline"
        )
        self.assertEqual(code, 0)
        code, out, _ = self.exit_code("--root", str(self.root))
        self.assertEqual(code, 0, out)

    def test_status_cancelled_swallow_is_flagged(self):
        # `Status.Cancelled` is not Eio cancellation and must not excuse.
        self.write("lib/fiber/run.ml", """
let run () =
  try Eio.Fiber.run (fun () -> f ()) with exn ->
    Status.Cancelled
""")
        self.assertEqual(self.rules(self.scan()), ["MASC-EIO-003"])

    def test_raise_prefixed_helper_name_is_not_excused(self):
        # `raise_label` only has a `raise` prefix; it is not a re-raise.
        self.write("lib/fiber/run.ml", """
let run () =
  try Eio.Fiber.run (fun () -> f ()) with exn ->
    Error (raise_label exn)
""")
        self.assertEqual(self.rules(self.scan()), ["MASC-EIO-003"])

    def test_raise_with_backtrace_is_excused(self):
        self.write("lib/fiber/run.ml", """
let run () =
  try Eio.Fiber.run (fun () -> f ()) with exn ->
    let bt = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace exn bt
""")
        self.assertEqual(self.scan(), [])

    def test_exception_arm_does_not_see_raise_in_next_definition(self):
        # Pattern A must stop at the next top-level definition. A later
        # `raise` is unrelated to this catch-all arm and cannot excuse it.
        self.write("lib/fiber/run.ml", """
let run value =
  match Eio.Fiber.run (fun () -> value) with
  | exception exn -> Log.warn "failed: %s" (Printexc.to_string exn)

let unrelated () = raise (Failure "later")
""")
        found = self.scan()
        self.assertEqual(self.rules(found), ["MASC-EIO-003"])

    def test_clean_tree_passes_with_empty_baseline(self):
        self.write("lib/example/clean_stubs.c", CLEAN_STUB)
        self.write("lib/feature/flag.ml", CLEAN_PUTENV)
        code, out, _ = self.exit_code(
            "--root", str(self.root), "--write-baseline"
        )
        self.assertEqual(code, 0, out)
        baseline = self.root / "config/runtime-invariants-baseline.json"
        self.assertEqual(json.loads(baseline.read_text())["violations"], [])
        code, out, _ = self.exit_code("--root", str(self.root))
        self.assertEqual(code, 0, out)


if __name__ == "__main__":
    unittest.main()
