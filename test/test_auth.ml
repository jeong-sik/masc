(** Auth Module Tests *)

(* Initialize RNG for crypto operations *)
let () = Mirage_crypto_rng_unix.use_default ()

open Alcotest
module Auth = Auth
module Tool_spec = Tool_spec
module Tool_dispatch = Tool_dispatch
module Types = Masc_domain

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
  check bool "no Google client by default" true (Option.is_none cfg.google);
  check bool "no GitHub client by default" true (Option.is_none cfg.github)

let test_auth_config_parse_defaults_match_default_config () =
  match Masc_domain.auth_config_of_yojson (`Assoc []) with
  | Error msg -> fail ("auth_config_of_yojson failed: " ^ msg)
  | Ok parsed ->
    check bool "an empty object is default_auth_config" true
      (parsed = Masc_domain.default_auth_config)
;;

let test_auth_config_rejects_present_invalid_fields () =
  let invalid_inputs =
    [ `Int 42
    ; `Assoc [ "google", `Null ]
    ; `Assoc [ "google", `String "client" ]
    ; `Assoc [ "github", `Assoc [] ]
    ; `Assoc [ "unknown", `Bool true ]
    ; `Assoc [ "enabled", `Bool true ]
    ; `Assoc [ "google", `Assoc []; "google", `Assoc [] ]
    ]
  in
  List.iter
    (fun json ->
       match Masc_domain.auth_config_of_yojson json with
       | Error _ -> ()
       | Ok _ -> fail "present invalid auth configuration must be rejected")
    invalid_inputs
;;

(* With no config file, the stat's ENOENT is the whole load: nothing else in it
   suspends. A fiber beside the load runs before the load returns only when
   the stat hands the scheduler back while it waits. *)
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
