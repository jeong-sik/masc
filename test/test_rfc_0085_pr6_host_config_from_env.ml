open Alcotest

(** [Host_config.host ()] reads the adopted workspace and the
    data-location env vars [MASC_CONFIG_DIR] and [MASC_BASE_PATH_LEASE_DIR],
    and reads a blank adopted workspace as unset. *)

let with_env key value f =
  let original = Sys.getenv_opt key in
  (match value with
   | Some v -> Unix.putenv key v
   | None ->
     (* Best-effort unset by setting to empty; host () trims so this acts
        as None on the read path. *)
     Unix.putenv key "");
  let restore () =
    match original with
    | Some v -> Unix.putenv key v
    | None -> Unix.putenv key ""
  in
  Fun.protect ~finally:restore f
;;

let test_base_path_field_reads_the_adopted_workspace () =
  Adopted_workspace.with_adopted (Some "/some/base/path") (fun () ->
    let h = Host_config.host () in
    check (option string) "base_path field reflects the adopted workspace"
      (Some "/some/base/path") h.base_path)
;;

let test_config_dir_field_reads_env () =
  with_env "MASC_CONFIG_DIR" (Some "/etc/masc") (fun () ->
    let h = Host_config.host () in
    check (option string) "config_dir field reflects env" (Some "/etc/masc") h.config_dir)
;;

let lease_root =
  testable Host_config.pp_base_path_lease_root Host_config.equal_base_path_lease_root
;;

let test_base_path_lease_root_reads_env () =
  with_env "MASC_BASE_PATH_LEASE_DIR" (Some "/run/masc-lease") (fun () ->
    let h = Host_config.host () in
    check
      lease_root
      "MASC_BASE_PATH_LEASE_DIR overrides the lease root"
      (Host_config.Lease_dir_override "/run/masc-lease")
      h.base_path_lease_root)
;;

let test_unset_lease_dir_puts_the_lease_beside_the_base_path () =
  with_env "MASC_BASE_PATH_LEASE_DIR" None (fun () ->
    let h = Host_config.host () in
    check
      lease_root
      "no MASC_BASE_PATH_LEASE_DIR leaves the lease beside the BasePath"
      Host_config.Beside_base_path
      h.base_path_lease_root)
;;

let test_blank_adopted_workspace_yields_none () =
  Adopted_workspace.with_adopted (Some "  ") (fun () ->
    let h = Host_config.host () in
    check (option string) "a blank adopted workspace -> None" None h.base_path)
;;

let () =
  run
    "rfc-0085-pr-6-host-config-from-env"
    [ ( "env-derived fields"
      , [ test_case "base_path" `Quick test_base_path_field_reads_the_adopted_workspace
        ; test_case "config_dir" `Quick test_config_dir_field_reads_env
        ; test_case
            "base path lease root override"
            `Quick
            test_base_path_lease_root_reads_env
        ; test_case
            "unset lease dir is beside the base path"
            `Quick
            test_unset_lease_dir_puts_the_lease_beside_the_base_path
        ] )
    ; ( "blank adoption semantics"
      , [ test_case "blank -> None" `Quick test_blank_adopted_workspace_yields_none ] )
    ]
;;
