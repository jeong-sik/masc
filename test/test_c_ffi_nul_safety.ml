(* C FFI boundary: an OCaml string is length-delimited but the C stubs hand
   it to strdup/open. An embedded NUL must raise Invalid_argument instead
   of silently truncating the path or argument the child locks/spawns. *)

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

let test_spawn_rejects_nul_executable () =
  check bool "spawn with NUL executable is rejected" true
    (invalid_argument (fun () ->
         posix_spawn "a\000b" [| "a" |] [||] (None, false) []))
;;

let test_spawn_rejects_nul_argv () =
  check bool "spawn with NUL argv is rejected" true
    (invalid_argument (fun () ->
         posix_spawn "/bin/true" [| "a\000b" |] [||] (None, false) []))
;;

let test_spawn_rejects_nul_cwd () =
  check bool "spawn with NUL cwd is rejected" true
    (invalid_argument (fun () ->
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
        ; test_case "spawn rejects NUL cwd" `Quick test_spawn_rejects_nul_cwd
        ; test_case "liveness lock rejects NUL path" `Quick test_liveness_lock_rejects_nul_path
        ] ) ]
;;
