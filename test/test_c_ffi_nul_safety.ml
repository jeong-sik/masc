(* C FFI boundary: an OCaml string is length-delimited but the C stubs hand
   it to strdup/open. An embedded NUL must be refused instead of silently
   truncating the path or argument the child locks/spawns. The spawn stub
   answers as Unix.create_process does: ENOENT for a path (executable, cwd),
   EINVAL naming the executable for an argument or environment entry. The
   liveness lock raises Invalid_argument. *)

open Alcotest

external posix_spawn
  : string
    -> string array
    -> string array
    -> (string option * bool)
    -> (int * Unix.file_descr) list
    -> int
  = "masc_posix_spawn"

external try_open_liveness : string -> Unix.file_descr option
  = "masc_try_open_liveness_lock"

let invalid_argument thunk =
  try
    ignore (thunk ());
    false
  with Invalid_argument _ -> true
;;

let unix_error =
  testable (fun ppf error -> Format.pp_print_string ppf (Unix.error_message error)) ( = )
;;

let refusal = option (triple unix_error string string)

let spawn_refusal thunk =
  match thunk () with
  | (_ : int) -> None
  | exception Unix.Unix_error (error, call, argument) -> Some (error, call, argument)
;;

let test_spawn_rejects_nul_executable () =
  check refusal "spawn with NUL executable answers ENOENT"
    (Some (Unix.ENOENT, "posix_spawn", "a\000b"))
    (spawn_refusal (fun () -> posix_spawn "a\000b" [| "a" |] [||] (None, false) []))
;;

let test_spawn_rejects_nul_argv () =
  check refusal "spawn with NUL argv answers EINVAL naming the executable"
    (Some (Unix.EINVAL, "posix_spawn", "/bin/true"))
    (spawn_refusal (fun () ->
         posix_spawn "/bin/true" [| "a\000b" |] [||] (None, false) []))
;;

(* The message names the executable, not the entry: an environment value
   stays out of it. *)
let test_spawn_rejects_nul_env () =
  check refusal "spawn with NUL env entry answers EINVAL naming the executable"
    (Some (Unix.EINVAL, "posix_spawn", "/bin/true"))
    (spawn_refusal (fun () ->
         posix_spawn "/bin/true" [| "true" |] [| "A=b\000c" |] (None, false) []))
;;

let test_spawn_rejects_nul_cwd () =
  check refusal "spawn with NUL cwd answers ENOENT"
    (Some (Unix.ENOENT, "posix_spawn", "a\000b"))
    (spawn_refusal (fun () ->
         posix_spawn "/bin/true" [| "true" |] [||] (Some "a\000b", false) []))
;;

let test_liveness_lock_rejects_nul_path () =
  check bool "liveness lock with NUL path is rejected" true
    (invalid_argument (fun () -> try_open_liveness "a\000b"))
;;

let () =
  run "C FFI NUL safety"
    [ ( "ffi_boundary"
      , [ test_case "spawn rejects NUL executable" `Quick test_spawn_rejects_nul_executable
        ; test_case "spawn rejects NUL argv" `Quick test_spawn_rejects_nul_argv
        ; test_case "spawn rejects NUL env" `Quick test_spawn_rejects_nul_env
        ; test_case "spawn rejects NUL cwd" `Quick test_spawn_rejects_nul_cwd
        ; test_case "liveness lock rejects NUL path" `Quick test_liveness_lock_rejects_nul_path
        ] ) ]
;;
