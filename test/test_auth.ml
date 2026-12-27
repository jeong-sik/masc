(** Auth Module Tests *)

(* Initialize RNG for crypto operations *)
let () = Mirage_crypto_rng_unix.use_default ()

open Alcotest
module Auth = Auth
module Tool_spec = Tool_spec
module Tool_dispatch = Tool_dispatch
module Types = Masc_domain

let unknown_tool_denial_count ~agent_name ~tool_class =
  Masc.Otel_metric_store.metric_value_or_zero
    Masc.Otel_metric_store.metric_auth_unknown_tool_denials
    ~labels:[ ("agent_name", agent_name); ("tool_class", tool_class) ]
    ()

let keeper_tools_a_worker_may_call =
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
    ~pat_binding:Authz_types.Pat_binding.Not_pat ~narrowing:Auth.Unnarrowed ~tool_name

let test_authorize_unknown_non_masc_tool_denied () =
  let before =
    unknown_tool_denial_count
      ~agent_name:"worker_agent" ~tool_class:"external"
  in
  match
    authorize_tool ~agent_name:"worker_agent" ~role:Masc_domain.Worker
      ~tool_name:"external_unknown_tool"
  with
  | Ok () -> fail "unknown non-masc tool should be denied"
  | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) ->
      check (float 0.0001) "denial counter increments"
        (before +. 1.0)
        (unknown_tool_denial_count
           ~agent_name:"worker_agent" ~tool_class:"external")
  | Error e -> fail (Printf.sprintf "wrong error: %s" (Masc_domain.masc_error_to_string e))

let test_authorize_retired_dotted_tool_prefixes_denied () =
  List.iter
    (fun tool_name ->
       match
         authorize_tool ~agent_name:"worker_agent" ~role:Masc_domain.Worker ~tool_name
       with
       | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) -> ()
       | Ok () -> fail ("unexpected allow: " ^ tool_name)
       | Error e -> fail (Masc_domain.masc_error_to_string e))
    [ "decision.unlisted_tool"; "experiment.unlisted_tool"; "client.unlisted_tool" ]

let test_authorize_tool_known_keeper_tool_worker_allowed () =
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
      (Ok ()) keeper_tools_a_worker_may_call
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

(* An Admin who uses a PAT comes with the role of a Member. Without the
   permission in the refusal they read only that they, an Admin, cannot use an
   Admin tool, and a PAT with every scope is refused the same way. *)
let test_authorize_tool_says_what_no_pat_carries () =
  let refused_action pat_binding =
    match
      Auth.authorize_tool_for_principal ~agent_name:"person" ~role:Masc_domain.Worker
        ~pat_binding ~narrowing:Auth.Unnarrowed ~tool_name:"masc_keeper_down"
    with
    | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden { action; agent = _ })) -> action
    | Ok () -> fail "a Member was let through to an Admin tool"
    | Error e -> fail (Masc_domain.masc_error_to_string e)
  in
  let names_the_permission action =
    String_util.contains_substring action
      (Masc_domain.permission_to_string Masc_domain.CanAdmin)
  in
  check bool "the widest PAT is told what it does not get" true
    (names_the_permission
       (refused_action
          (Authz_types.Pat_binding.Pat
             { Authz_types.Pat_scope.scope = Authz_types.Authorization_scope.all
             ; expires_at = None
             })));
  check bool "a session of a Member is not told about a PAT" false
    (names_the_permission (refused_action Authz_types.Pat_binding.Not_pat))
;;

let test_authorize_tool_unknown_keeper_prefix_denied () =
  let result =
    authorize_tool ~agent_name:"keeper-delta-agent"
      ~role:Masc_domain.Worker ~tool_name:"keeper_totally_fake"
  in
  match result with
  | Ok () -> fail "unknown keeper_* prefix should not bypass the catalog"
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
    ];
    "config", [
      test_case "default config" `Quick test_default_auth_config;
    ];
    "permissions", [
      test_case "worker permissions" `Quick test_worker_permissions;
      test_case "admin permissions" `Quick test_admin_permissions;
    ];
    "authorization", [
      test_case "unknown non-masc tool denied"
        `Quick test_authorize_unknown_non_masc_tool_denied;
      test_case "retired dotted tool prefixes denied"
        `Quick test_authorize_retired_dotted_tool_prefixes_denied;
      test_case "known keeper tool allows worker"
        `Quick test_authorize_tool_known_keeper_tool_worker_allowed;
      test_case "unknown internal tool denied"
        `Quick test_authorize_tool_unknown_internal_denied;
      test_case "catalog permission enforced"
        `Quick test_authorize_tool_enforces_catalog_permission;
      test_case "refusal says what no PAT carries"
        `Quick test_authorize_tool_says_what_no_pat_carries;
      test_case "fake keeper prefix denied"
        `Quick test_authorize_tool_unknown_keeper_prefix_denied;
    ];
  ]
