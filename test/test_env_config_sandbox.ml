(** Sandbox config SSOT tests.

    Pin defaults, env-override semantics, and JSON shape for
    {!Env_config_sandbox}. *)

open Alcotest

module S = Env_config_sandbox

let approx = float 0.001

(* ---------------------------------------------------------------- *)
(* Test helpers                                                     *)
(* ---------------------------------------------------------------- *)

let with_env name value f =
  let prev = Sys.getenv_opt name in
  (match value with
   | Some v -> Unix.putenv name v
   | None -> Unix.putenv name "");
  Fun.protect
    ~finally:(fun () ->
      match prev with
      | Some v -> Unix.putenv name v
      | None -> Unix.putenv name "")
    f

(* Sandbox-related env vars that may be set by the operator's shell —
   we clear them for default-pinning tests so the result is independent
   of CI/dev-machine environment. *)
let sandbox_env_names =
  [ "MASC_KEEPER_SANDBOX_PIDS_LIMIT"
  ; "MASC_KEEPER_SANDBOX_NOFILE_LIMIT"
  ; "MASC_KEEPER_SANDBOX_MEMORY"
  ; "MASC_KEEPER_SANDBOX_TMPFS_SIZE"
  ; "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE"
  ; "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS"
  ; "MASC_KEEPER_SANDBOX_REQUIRE_USERNS"
  ; "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED"
  ; "MASC_KEEPER_SANDBOX_CLEANUP_INTERVAL_SEC"
  ; "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED"
  ; "MASC_KEEPER_SHELL_TIMEOUT_IO_SEC"
  ; "MASC_KEEPER_SHELL_TIMEOUT_READ_SEC"
  ; "MASC_KEEPER_SHELL_TIMEOUT_CLEANUP_RM_SEC"
  ]

(* Run [f] with every name in [sandbox_env_names] cleared (set to "").
   Every getter treats "" as unset and yields its default, so no
   string-typed name needs a pre-seeded literal. Saves and restores prior
   values in a Fun.protect block. *)
let with_clean_sandbox_env f =
  let saved = List.map (fun n -> n, Sys.getenv_opt n) sandbox_env_names in
  List.iter (fun n -> Unix.putenv n "") sandbox_env_names;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (n, v) ->
          match v with
          | Some s -> Unix.putenv n s
          | None -> Unix.putenv n "")
        saved)
    f

(* ---------------------------------------------------------------- *)
(* 1. Env-override                                                  *)
(* ---------------------------------------------------------------- *)

let test_env_overrides_default () =
  with_clean_sandbox_env @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_MEMORY" (Some "4g") (fun () ->
    check string "memory env override wins" "4g" (S.Hardening.memory ()));
  (* After with_env restore, memory is back to whatever the cleared env
     yields, which is the default. *)
  check string "memory falls back to default after clean restore"
    "2g" (S.Hardening.memory ())

let test_empty_env_treated_as_unset () =
  with_clean_sandbox_env @@ fun () ->
  with_env "MASC_KEEPER_SHELL_TIMEOUT_IO_SEC" (Some "") (fun () ->
    check approx "empty env still hits default" 30.0
      (S.Shell_timeout.timeout_sec ~bucket:S.Shell_timeout.Io ()));
  with_env "MASC_KEEPER_SANDBOX_MEMORY" (Some "") (fun () ->
    check string "empty string env hits default" "2g" (S.Hardening.memory ()));
  with_env "MASC_KEEPER_SANDBOX_MEMORY" (Some "   ") (fun () ->
    check string "whitespace-only string env hits default" "2g"
      (S.Hardening.memory ()));
  with_env "MASC_KEEPER_SANDBOX_MEMORY" (Some " 4g ") (fun () ->
    check string "non-empty string env kept verbatim" " 4g "
      (S.Hardening.memory ()))

let test_invalid_float_falls_to_global_default () =
  with_clean_sandbox_env @@ fun () ->
  with_env "MASC_KEEPER_SHELL_TIMEOUT_IO_SEC" (Some "not-a-float") (fun () ->
    check approx "invalid float -> global_default_sec"
      S.Shell_timeout.global_default_sec
      (S.Shell_timeout.timeout_sec ~bucket:S.Shell_timeout.Io ()))

(* ---------------------------------------------------------------- *)
(* 3. Shell_timeout bucket variant                                  *)
(* ---------------------------------------------------------------- *)

let test_per_bucket_env_var_shape () =
  check string "Io env var name"
    "MASC_KEEPER_SHELL_TIMEOUT_IO_SEC"
    (S.Shell_timeout.per_bucket_env_var ~bucket:S.Shell_timeout.Io);
  check string "Cleanup_rm env var name"
    "MASC_KEEPER_SHELL_TIMEOUT_CLEANUP_RM_SEC"
    (S.Shell_timeout.per_bucket_env_var
       ~bucket:S.Shell_timeout.Cleanup_rm)

let test_per_bucket_env_override () =
  with_clean_sandbox_env @@ fun () ->
  with_env "MASC_KEEPER_SHELL_TIMEOUT_READ_SEC" (Some "7.5") (fun () ->
    check approx "Read bucket env override wins"
      7.5
      (S.Shell_timeout.timeout_sec ~bucket:S.Shell_timeout.Read ()))

let () =
  run "env_config_sandbox"
    [ ( "env-override",
        [ test_case "env override wins" `Quick test_env_overrides_default
        ; test_case "empty env treated as unset" `Quick
            test_empty_env_treated_as_unset
        ; test_case "invalid float -> global_default" `Quick
            test_invalid_float_falls_to_global_default
        ] )
    ; ( "shell-timeout-bucket",
        [ test_case "env var name shape" `Quick
            test_per_bucket_env_var_shape
        ; test_case "per-bucket env override" `Quick
            test_per_bucket_env_override
        ] )
    ]
