(** Auth Module Tests *)

(* Initialize RNG for crypto operations *)
let () = Mirage_crypto_rng_unix.use_default ()

open Alcotest
module Auth = Auth
module Tool_spec = Tool_spec
module Tool_dispatch = Tool_dispatch
module Types = Masc_domain

(* [Alcotest.(check bool)] prints only [false] when a substring assertion on an
   error text fails, so the actual detail never reaches the log. Asserting
   through [failf] prints the needle and the text that was searched. *)
let check_contains ~name ~needle detail =
  if not (String_util.contains_substring detail needle) then
    Alcotest.failf "%s: %S is missing from %S" name needle detail

(* Setup a temp directory for testing *)
let setup_test_workspace () =
  (* Use PID + timestamp for deterministic unique dir *)
  let unique_id = Printf.sprintf "masc-auth-test-%d-%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.)) in
  let tmp = Filename.concat (Filename.get_temp_dir_name ()) unique_id in
  Unix.mkdir tmp 0o755;
  let masc_dir = Filename.concat tmp Common.masc_dirname in
  Unix.mkdir masc_dir 0o755;
  tmp

let cleanup_test_workspace dir =
  (* Simple recursive delete *)
  let rec rm_rf path =
    if Sys.is_directory path then begin
      Array.iter (fun f -> rm_rf (Filename.concat path f)) (Sys.readdir path);
      Unix.rmdir path
    end else
      Sys.remove path
  in
  try rm_rf dir with _ -> ()

let permission_bits path =
  (Unix.stat path).Unix.st_perm land 0o777

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let write_file path content =
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let with_eio_runtime f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  Fun.protect
    ~finally:(fun () ->
      Eio_guard.disable ();
      Fs_compat.clear_fs ())
    f

let strict_unknown_tool_denial_count ~agent_name ~tool_class =
  Masc.Otel_metric_store.metric_value_or_zero
    Masc.Otel_metric_store.metric_auth_strict_unknown_tool_denials
    ~labels:[ ("agent_name", agent_name); ("tool_class", tool_class) ]
    ()

let keeper_strict_auth_regression_tools =
  [
    "tool_search_files";
    "tool_execute";
    "keeper_task_claim";
    "tool_read_file";
    "masc_board_search";
    "keeper_tools_list";
    "keeper_capability_search";
    "keeper_analyze_image";
    "masc_browser_tabs";
    "masc_browser_read";
    "masc_browser_session";
    "masc_browser_goto";
    "masc_browser_interact";
    "masc_web_search";
    "masc_web_fetch";
    "masc_file_list";
    "masc_file_upload";
    "masc_file_delete";
  ]

(* ============================================ *)
(* Token generation tests                       *)
(* ============================================ *)

let test_token_generation () =
  let token = Auth.generate_token () in
  check int "token length is 64 hex chars" 64 (String.length token);
  check bool "token is hex" true
    (String.for_all (fun c ->
      (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
    ) token)

let test_sha256_hash () =
  let hash1 = Auth.sha256_hash "hello" in
  let hash2 = Auth.sha256_hash "hello" in
  let hash3 = Auth.sha256_hash "world" in
  check string "same input same hash" hash1 hash2;
  check bool "different input different hash" true (hash1 <> hash3);
  check int "hash length is 64 chars" 64 (String.length hash1)

(* ============================================ *)
(* Auth config tests                            *)
(* ============================================ *)

let test_default_auth_config () =
  let cfg = Masc_domain.default_auth_config in
  check bool "auth enabled by default" true cfg.enabled;
  check bool "token required by default" true cfg.require_token;
  check int "24hr expiry by default" 24 cfg.token_expiry_hours

let test_auth_config_parse_defaults_match_default_config () =
  match Masc_domain.auth_config_of_yojson (`Assoc [ "enabled", `Bool true ]) with
  | Error msg -> fail ("auth_config_of_yojson failed: " ^ msg)
  | Ok parsed ->
    check
      bool
      "omitted require_token matches default_auth_config"
      Masc_domain.default_auth_config.require_token
      parsed.require_token;
    check
      int
      "omitted token_expiry_hours matches default_auth_config"
      Masc_domain.default_auth_config.token_expiry_hours
      parsed.token_expiry_hours
;;

let test_auth_config_rejects_present_invalid_fields () =
  let invalid_inputs =
    [ `Int 42
    ; `Assoc [ "require_token", `Null ]
    ; `Assoc [ "require_token", `String "true" ]
    ; `Assoc [ "workspace_secret_hash", `Bool false ]
    ; `Assoc [ "workspace_secret_hash", `String "abc" ]
    ; `Assoc [ "token_expiry_hours", `String "24" ]
    ; `Assoc [ "token_expiry_hours", `Int 0 ]
    ; `Assoc [ "token_expiry_hours", `Int (-1) ]
    ; `Assoc [ "token_expiry_hours", `Int 8_761 ]
    ; `Assoc [ "unknown", `Bool true ]
    ; `Assoc [ "enabled", `Bool true; "enabled", `Bool false ]
    ]
  in
  List.iter
    (fun json ->
       match Masc_domain.auth_config_of_yojson json with
       | Error _ -> ()
       | Ok _ -> fail "present invalid auth configuration must be rejected")
    invalid_inputs
;;

let test_load_auth_config_rejects_malformed_file () =
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      Auth.save_auth_config dir Masc_domain.default_auth_config;
      let file = Auth.auth_config_file dir in
      write_file file {|{"require_token":null}|};
      match Auth.load_auth_config dir with
      | _ -> fail "malformed auth configuration file must not load"
      | exception (Auth.Auth_config_error { file = actual_file; reason } as error) ->
        check string "error identifies config file" file actual_file;
        check_contains ~name:"error identifies invalid field"
          ~needle:"require_token" reason;
        check string "public exception hides path and parser detail"
          "Auth.Auth_config_error"
          (Printexc.to_string error))
;;

let test_save_load_auth_config () =
  let dir = setup_test_workspace () in
  let cfg = { Masc_domain.default_auth_config with enabled = true; require_token = true } in
  Auth.save_auth_config dir cfg;
  let loaded = Auth.load_auth_config dir in
  check bool "enabled persisted" true loaded.enabled;
  check bool "require_token persisted" true loaded.require_token;
  cleanup_test_workspace dir

let test_auth_config_reloads_same_metadata_rewrite () =
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      Auth.save_auth_config dir Masc_domain.default_auth_config;
      let file = Auth.auth_config_file dir in
      let original = read_file file in
      let original_mtime = (Unix.stat file).st_mtime in
      ignore (Auth.load_auth_config dir);
      let invalid_prefix = {|{"require_token":null}|} in
      let padding_length = String.length original - String.length invalid_prefix in
      if padding_length < 0 then fail "saved auth config must fit malformed fixture";
      let invalid =
        invalid_prefix ^ String.make padding_length ' '
      in
      write_file file invalid;
      Unix.utimes file original_mtime original_mtime;
      match Auth.load_auth_config dir with
      | _ -> fail "same-metadata malformed rewrite must be rejected"
      | exception Auth.Auth_config_error _ -> ())
;;

let test_auth_config_save_is_atomic_and_rejects_invalid_values () =
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      Auth.save_auth_config dir Masc_domain.default_auth_config;
      let file = Auth.auth_config_file dir in
      let first_inode = (Unix.stat file).st_ino in
      let updated =
        { Masc_domain.default_auth_config with require_token = false }
      in
      Auth.save_auth_config dir updated;
      let second_inode = (Unix.stat file).st_ino in
      check bool "atomic replacement changes inode" true (first_inode <> second_inode);
      let invalid = { updated with token_expiry_hours = 0 } in
      (match Auth.save_auth_config dir invalid with
       | () -> fail "invalid expiry must not be persisted"
       | exception Auth.Auth_config_error _ -> ());
      check bool "last valid policy preserved" false (Auth.load_auth_config dir).require_token)
;;

let test_save_load_auth_config_in_eio_runtime () =
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      with_eio_runtime (fun () ->
        let cfg = { Masc_domain.default_auth_config with enabled = true; require_token = true } in
        Auth.save_auth_config dir cfg;
        let loaded = Auth.load_auth_config dir in
        check bool "enabled persisted in eio" true loaded.enabled;
        check bool "require_token persisted in eio" true loaded.require_token))

(* With no config file, the stat's ENOENT is the whole load: nothing else in it
   suspends. A fiber beside the load runs before the load returns only when
   the stat hands the scheduler back while it waits. *)
let test_load_auth_config_yields_while_it_stats () =
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      with_eio_runtime (fun () ->
        let beside_ran = ref false in
        let beside_ran_before_return = ref false in
        let loaded = ref None in
        Eio.Fiber.both
          (fun () ->
            loaded := Some (Auth.load_auth_config dir);
            beside_ran_before_return := !beside_ran)
          (fun () -> beside_ran := true);
        check bool "a missing file loads the default" true
          (!loaded = Some Masc_domain.default_auth_config);
        check bool "the fiber beside the load ran while it waited" true
          !beside_ran_before_return))

let test_auth_config_saved_private () =
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      let cfg = { Masc_domain.default_auth_config with enabled = true } in
      Auth.save_auth_config dir cfg;
      check int "auth config mode 0600" 0o600
        (permission_bits (Auth.auth_config_file dir)))

(* ============================================ *)
(* Permission tests                             *)
(* ============================================ *)

let test_worker_permissions () =
  check bool "worker can read" true
    (Masc_domain.has_permission Masc_domain.Worker Masc_domain.CanReadState);
  check bool "worker can claim" true
    (Masc_domain.has_permission Masc_domain.Worker Masc_domain.CanClaimTask);
  check bool "worker can broadcast" true
    (Masc_domain.has_permission Masc_domain.Worker Masc_domain.CanBroadcast);
  check bool "worker cannot admin" false
    (Masc_domain.has_permission Masc_domain.Worker Masc_domain.CanAdmin);
  check bool "worker cannot init" false
    (Masc_domain.has_permission Masc_domain.Worker Masc_domain.CanInit)

let test_admin_permissions () =
  check bool "admin can read" true
    (Masc_domain.has_permission Masc_domain.Admin Masc_domain.CanReadState);
  check bool "admin can init" true
    (Masc_domain.has_permission Masc_domain.Admin Masc_domain.CanInit);
  check bool "admin can reset" true
    (Masc_domain.has_permission Masc_domain.Admin Masc_domain.CanReset);
  check bool "admin can admin" true
    (Masc_domain.has_permission Masc_domain.Admin Masc_domain.CanAdmin)

(* ============================================ *)
(* Authorization tests                          *)
(* ============================================ *)

(* The check the dispatcher runs for a caller the gate admitted, without a
   PAT binding: the role against the tool's catalog permission. *)
let authorize_tool ~agent_name ~role ~tool_name =
  Auth.authorize_tool_for_principal ~agent_name ~role
    ~pat_binding:Authz_types.Pat_binding.Not_pat ~tool_name

let test_authorize_unknown_non_masc_tool_strict_denied () =
  let before =
    strict_unknown_tool_denial_count
      ~agent_name:"worker_agent" ~tool_class:"external"
  in
  match
    authorize_tool ~agent_name:"worker_agent" ~role:Masc_domain.Worker
      ~tool_name:"external_unknown_tool"
  with
  | Ok () -> fail "unknown non-masc tool should be denied in strict mode"
  | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) ->
      check (float 0.0001) "denial counter increments"
        (before +. 1.0)
        (strict_unknown_tool_denial_count
           ~agent_name:"worker_agent" ~tool_class:"external")
  | Error e -> fail (Printf.sprintf "wrong error: %s" (Masc_domain.masc_error_to_string e))

let test_authorize_retired_dotted_tool_prefixes_strict_denied () =
  List.iter
    (fun tool_name ->
       match
         authorize_tool ~agent_name:"worker_agent" ~role:Masc_domain.Worker ~tool_name
       with
       | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) -> ()
       | Ok () -> fail ("unexpected allow: " ^ tool_name)
       | Error e -> fail (Masc_domain.masc_error_to_string e))
    [ "decision.unlisted_tool"; "experiment.unlisted_tool"; "client.unlisted_tool" ]

let test_authorize_tool_known_keeper_tool_strict_worker_allowed () =
  (match Tool_catalog.registered_metadata "masc_browser_session" with
   | Some metadata ->
     check bool "browser lifecycle requires write authority" true
       (metadata.required_permission = Masc_domain.CanBroadcast)
   | None -> fail "browser session has no catalog authority");
  let result =
    List.fold_left
      (fun acc tool_name ->
         match acc with
         | Error _ as e -> e
         | Ok () ->
             authorize_tool ~agent_name:"keeper-delta-agent"
               ~role:Masc_domain.Worker ~tool_name)
      (Ok ()) keeper_strict_auth_regression_tools
  in
  match result with
  | Ok () -> ()
  | Error e -> fail (Masc_domain.masc_error_to_string e)

let test_authorize_tool_unknown_internal_denied () =
  let result =
    authorize_tool ~agent_name:"worker_agent"
      ~role:Masc_domain.Worker ~tool_name:"masc_unlisted_tool"
  in
  match result with
  | Ok () -> fail "unregistered masc_* tool should be denied"
  | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) -> ()
  | Error e -> fail (Printf.sprintf "wrong error: %s" (Masc_domain.masc_error_to_string e))

let test_authorize_tool_enforces_catalog_permission () =
  List.iter
    (fun tool_name ->
       (match
          authorize_tool
            ~agent_name:"worker_agent"
            ~role:Masc_domain.Worker
            ~tool_name
        with
        | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) -> ()
        | Ok () -> fail (tool_name ^ " unexpectedly accepted Worker")
        | Error e -> fail (Masc_domain.masc_error_to_string e));
       match
         authorize_tool
           ~agent_name:"admin_agent"
           ~role:Masc_domain.Admin
           ~tool_name
       with
       | Ok () -> ()
       | Error e -> fail (Masc_domain.masc_error_to_string e))
    [ "masc_start"; "masc_keeper_up"; "masc_keeper_reset"; "masc_keeper_down" ]
;;

let test_authorize_tool_unknown_keeper_prefix_strict_denied () =
  let result =
    authorize_tool ~agent_name:"keeper-delta-agent"
      ~role:Masc_domain.Worker ~tool_name:"keeper_totally_fake"
  in
  match result with
  | Ok () -> fail "unknown keeper_* prefix should not bypass strict auth"
  | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) -> ()
  | Error e -> fail (Printf.sprintf "wrong error: %s" (Masc_domain.masc_error_to_string e))

let test_auth_config_ignores_deprecated_shared_source () =
  let json =
    `Assoc
      [ "enabled", `Bool true
      ; "require_token", `Bool true
      ; "token_expiry_hours", `Int 24
      ; "shared_source", `Assoc [ "url", `String "http://legacy.local"; "token", `String "old" ]
      ]
  in
  let parsed =
    match Masc_domain.auth_config_of_yojson json with
    | Ok cfg -> cfg
    | Error msg -> fail ("legacy shared_source config must decode cleanly: " ^ msg)
  in
  check bool "enabled preserved" true parsed.enabled;
  check bool "require_token preserved" true parsed.require_token;
  let reencoded = Masc_domain.auth_config_to_yojson parsed in
  check bool "re-serialized config omits deprecated shared_source" true
    (match reencoded with
     | `Assoc fields -> Option.is_none (List.assoc_opt "shared_source" fields)
     | _ -> false);
  let dir = setup_test_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_test_workspace dir)
    (fun () ->
      Auth.save_auth_config dir Masc_domain.default_auth_config;
      write_file (Auth.auth_config_file dir) (Yojson.Safe.to_string json);
      let loaded = Auth.load_auth_config dir in
      check bool "load_auth_config loads legacy shared_source file" true loaded.enabled)
;;

(* ============================================ *)
(* Test suite                                   *)
(* ============================================ *)

let () =
  Random.init 42;
  run "Auth" [
    "token_generation", [
      test_case "parse defaults match default_auth_config" `Quick
        test_auth_config_parse_defaults_match_default_config;
      test_case "reject present invalid config fields" `Quick
        test_auth_config_rejects_present_invalid_fields;
      test_case "generate token" `Quick test_token_generation;
      test_case "sha256 hash" `Quick test_sha256_hash;
    ];
    "config", [
      test_case "default config" `Quick test_default_auth_config;
      test_case "save/load config" `Quick test_save_load_auth_config;
      test_case "legacy shared_source key is ignored and omitted on re-encode" `Quick
        test_auth_config_ignores_deprecated_shared_source;
      test_case "reload rejects same-metadata rewrite" `Quick
        test_auth_config_reloads_same_metadata_rewrite;
      test_case "atomic save rejects invalid values" `Quick
        test_auth_config_save_is_atomic_and_rejects_invalid_values;
      test_case "reject malformed config file" `Quick
        test_load_auth_config_rejects_malformed_file;
      test_case "save/load config in Eio runtime" `Quick
        test_save_load_auth_config_in_eio_runtime;
      test_case "load yields while it stats" `Quick
        test_load_auth_config_yields_while_it_stats;
      test_case "auth config saved private" `Quick
        test_auth_config_saved_private;
    ];
    "permissions", [
      test_case "worker permissions" `Quick test_worker_permissions;
      test_case "admin permissions" `Quick test_admin_permissions;
    ];
    "authorization", [
      test_case "strict unknown non-masc tool denied"
        `Quick test_authorize_unknown_non_masc_tool_strict_denied;
      test_case "strict retired dotted tool prefixes denied"
        `Quick test_authorize_retired_dotted_tool_prefixes_strict_denied;
      test_case "strict known keeper tool allows worker"
        `Quick test_authorize_tool_known_keeper_tool_strict_worker_allowed;
      test_case "strict unknown internal tool denied"
        `Quick test_authorize_tool_unknown_internal_denied;
      test_case "strict catalog permission enforced"
        `Quick test_authorize_tool_enforces_catalog_permission;
      test_case "strict fake keeper prefix denied"
        `Quick test_authorize_tool_unknown_keeper_prefix_strict_denied;
    ];
  ]
