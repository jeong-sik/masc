(* The dashboard Keeper purge removes the per-Keeper stores that sit outside
   the Keeper's runtime directory, so a later Keeper with the same name does
   not read them as its own
   (RFC-deleting-a-keeper-removes-what-was-made-for-it 3.2). *)

open Alcotest

module Workspace = Masc.Workspace
module Shutdown = Masc.Keeper_shutdown_types
module Approval = Masc.Keeper_tool_approval_mode
module AQ = Masc.Keeper_approval_queue
module Rules = Masc.Keeper_approval_queue_rules
module Rule_types = Keeper_approval_queue_rules_types
module Gate = Masc.Keeper_gate
module Gate_mode = Masc.Keeper_gate_mode
module Secret_projection = Masc.Keeper_secret_projection
module Identity_tools = Masc.Keeper_identity_tools
module Switch = Masc.Keeper_identity_switch
module Client_store = Keeper_oauth_client_store
module OAuth_pending = Keeper_oauth_pending
module Native_cwd = Masc.Keeper_native_cwd

(* Neither name is part of a path another store uses. *)
let purged = "zq-purged"
let kept = "zq-kept"

let write path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let with_base_path f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Eio_main.run @@ fun _env ->
  let base_path = Filename.temp_dir "purge-inherited-stores-" "" in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Config_dir_resolver.reset ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      let (_ : string) = Workspace.init config ~agent_name:None in
      let resolved_base = config.Workspace.base_path in
      Fs_compat.mkdir_p
        (Filename.dirname (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:resolved_base));
      f config resolved_base)
;;

let purge config keeper_name =
  Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
    config
    ~keeper_name
    ~remove_configuration:false
    { Shutdown.requested_name = keeper_name }
;;

let purge_exn config keeper_name =
  match purge config keeper_name with
  | Ok () -> ()
  | Error detail -> failf "artifact purge of %s: %s" keeper_name detail
;;

let sqlite_files db_path =
  [ db_path; db_path ^ "-wal"; db_path ^ "-shm"; db_path ^ "-journal" ]
;;

(* One file for every store the purge removes by path, under the name each
   store's own path function gives. *)
let store_files ~base_path keeper_name =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  [ "tool usage"
  , [ Masc.Keeper_registry_tool_usage_persistence.tool_usage_path ~base_path keeper_name ]
  ; ( "memory digest"
    , [ Masc.Keeper_memory_digest.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name ] )
  ; ( "memory search index"
    , sqlite_files (Masc.Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:keeper_name) )
  ; ( "memory archive"
    , [ Masc.Librarian_log_store.archive_path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name ] )
  ; ( "compaction store"
    , sqlite_files (Masc.Keeper_compaction.db_path ~keepers_dir ~keeper_id:keeper_name) )
  ; "ask log", [ Masc.Keeper_ask_store.log_path ~base_path ~keeper_name ]
  ; ( "external attention log"
    , [ Masc.Keeper_external_attention.attention_path ~base_path ~keeper_name ] )
  ]
;;

let write_store_files ~base_path keeper_name =
  let files = store_files ~base_path keeper_name in
  List.iter (fun (_, paths) -> List.iter (fun path -> write path "left behind\n") paths) files;
  files
;;

let present files =
  List.concat_map
    (fun (label, paths) ->
       List.filter_map
         (fun path -> if Sys.file_exists path then Some (label ^ ": " ^ path) else None)
         paths)
    files
;;

let missing files =
  List.concat_map
    (fun (label, paths) ->
       List.filter_map
         (fun path -> if Sys.file_exists path then None else Some (label ^ ": " ^ path))
         paths)
    files
;;

let test_purge_removes_the_stores_a_successor_would_read () =
  with_base_path @@ fun config base_path ->
  let purged_files = write_store_files ~base_path purged in
  let kept_files = write_store_files ~base_path kept in
  check (list string) "every store file is written" [] (missing purged_files);
  purge_exn config purged;
  check (list string) "no store file of the purged Keeper is left" [] (present purged_files);
  check (list string) "another Keeper's stores stay" [] (missing kept_files);
  purge_exn config purged
;;

let made what = function
  | Ok folder -> folder
  | Error detail -> failf "%s: %s" what detail
;;

(* The folders of the official clients are in the user's config directory,
   outside every folder the other cases look in. *)
let test_purge_removes_the_private_client_folders () =
  with_base_path @@ fun config base_path ->
  Masc_test_deps.with_user_config_dir @@ fun config_dir ->
  let folders_of keeper_name =
    let config_dir = Some config_dir in
    let workspace client =
      Native_cwd.resolve ~config_dir ~base_path ~keeper_name ~sandbox_profile:None client
    in
    List.map
      (fun (label, folder) ->
         let folder = made (label ^ " of " ^ keeper_name) folder in
         write (Filename.concat folder "left/behind") "words";
         label, [ folder ])
      [ "Codex workspace", workspace Native_cwd.Codex_app_server
      ; "Claude Code workspace", workspace Native_cwd.Claude_code
      ; "ACP workspace", workspace Native_cwd.Acp
      ; "Codex home", Native_cwd.codex_home ~config_dir ~base_path ~keeper_name
      ; "Muse home", Native_cwd.muse_home ~config_dir ~base_path ~keeper_name
      ; "Antigravity folder", Native_cwd.antigravity_dir ~config_dir ~base_path ~keeper_name
      ]
  in
  let purged_folders = folders_of purged in
  let kept_folders = folders_of kept in
  purge_exn config purged;
  check (list string) "no folder of the purged Keeper is left" [] (present purged_folders);
  check (list string) "another Keeper's folders stay" [] (missing kept_folders)
;;

(* Go makes the folders of its module cache read-only, and the commands a
   Codex Keeper runs find that cache through the Keeper's own HOME. *)
let test_purge_removes_a_folder_without_the_write_bit () =
  with_base_path @@ fun config base_path ->
  Masc_test_deps.with_user_config_dir @@ fun config_dir ->
  let home =
    Native_cwd.codex_home ~config_dir:(Some config_dir) ~base_path ~keeper_name:purged
    |> made "Codex home"
  in
  let cached = Filename.concat home "go/pkg/mod/example.org@v1.0.0" in
  write (Filename.concat cached "go.mod") "module example.org\n";
  Unix.chmod cached 0o555;
  purge_exn config purged;
  check bool "the home is gone" false (Sys.file_exists home)
;;

(* The Muse home holds links to the operator's sign-in. *)
let test_purge_leaves_what_a_link_in_a_folder_leads_to () =
  with_base_path @@ fun config base_path ->
  Masc_test_deps.with_user_config_dir @@ fun config_dir ->
  let home =
    Native_cwd.muse_home ~config_dir:(Some config_dir) ~base_path ~keeper_name:purged
    |> made "Muse home"
  in
  let sign_in = Filename.concat config_dir "operator" in
  let account = Filename.concat sign_in "auth.json" in
  write account "account";
  Unix.symlink sign_in (Filename.concat home "folder");
  Unix.symlink account (Filename.concat home "file");
  purge_exn config purged;
  check bool "the home is gone" false (Sys.file_exists home);
  check bool "the operator's file stays" true (Sys.file_exists account)
;;

let approval_mode =
  testable
    (fun formatter mode -> Format.pp_print_string formatter (Approval.mode_to_string mode))
    ( = )
;;

let stored_overrides ~base_path =
  match Approval.keeper_overrides ~base_path with
  | Error detail -> failf "tool approval store: %s" detail
  | Ok rows ->
    List.sort String.compare
      (List.map (fun (row : Approval.override_row) -> row.keeper_name) rows)
;;

let set_mode registry ~base_path keeper_name mode =
  match Approval.set registry ~base_path ~actor:"test" ~keeper_name mode with
  | Ok (Approval.Applied | Approval.Applied_audit_failed _) -> ()
  | Error detail -> failf "set tool approval of %s: %s" keeper_name detail
;;

(* The registry is one per process. Each case leaves both names at the
   default, with the store file out of the way first so the reset can write. *)
let with_registry ~base_path f =
  let registry = Approval.shared () in
  let store = Masc.Keeper_gate_path.tool_approval_modes ~base_path in
  Fun.protect
    ~finally:(fun () ->
      (try Sys.remove store with
       | Sys_error _ -> ());
      List.iter
        (fun keeper_name ->
           ignore (Approval.set registry ~base_path ~actor:"test" ~keeper_name Approval.Auto))
        [ purged; kept ])
    (fun () -> f registry store)
;;

let contains ~sub text =
  let sub_length = String.length sub in
  let rec from index =
    index + sub_length <= String.length text
    && (String.equal (String.sub text index sub_length) sub || from (index + 1))
  in
  from 0
;;

(* Turns read the stance from the process registry, so the purge has to clear
   the registry and the stored row together: without a server restart the
   name reads [Auto] again. *)
let test_purge_revokes_the_tool_approval_override () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry _store ->
  set_mode registry ~base_path purged Approval.Yolo;
  set_mode registry ~base_path kept Approval.Yolo;
  check (list string) "both overrides are stored" [ kept; purged ] (stored_overrides ~base_path);
  purge_exn config purged;
  check approval_mode "the purged name reads the default" Approval.Auto
    (Approval.resolve registry ~keeper_name:purged);
  check approval_mode "another Keeper keeps its stance" Approval.Yolo
    (Approval.resolve registry ~keeper_name:kept);
  check (list string) "only the other Keeper's row is stored" [ kept ]
    (stored_overrides ~base_path);
  purge_exn config purged;
  check (list string) "a second purge changes nothing" [ kept ] (stored_overrides ~base_path)
;;

(* An override can be live with no stored row, when the store file was taken
   away by hand. The purge clears the registry all the same. *)
let test_purge_revokes_an_override_that_is_only_live () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry store ->
  set_mode registry ~base_path purged Approval.Yolo;
  Sys.remove store;
  check (list string) "no row is stored" [] (stored_overrides ~base_path);
  purge_exn config purged;
  check approval_mode "the purged name reads the default" Approval.Auto
    (Approval.resolve registry ~keeper_name:purged)
;;

(* Every Keeper's row is in one file. When that file cannot be read the purge
   cannot tell whether this Keeper's row is in it and would come back at the
   next server start, so it stops and names the file. The name reads the
   default from that moment, and the purge passes once the file is repaired. *)
let test_purge_stops_on_an_unreadable_tool_approval_store () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry store ->
  set_mode registry ~base_path purged Approval.Yolo;
  check bool "the store is written" true (Sys.file_exists store);
  write store "not json";
  (match purge config purged with
   | Ok () -> fail "the purge passed a tool approval store it could not read"
   | Error detail ->
     check bool "the error names the store file" true
       (contains ~sub:(Filename.basename store) detail));
  check approval_mode "the purged name reads the default at once" Approval.Auto
    (Approval.resolve registry ~keeper_name:purged);
  Sys.remove store;
  purge_exn config purged
;;

(* A purge can stop part way and leave the name free to start again. The
   record of who wrote the conversation goes last, so no turn is left without
   it. *)
let test_a_stopped_purge_takes_the_turns_before_their_writers () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry store ->
  set_mode registry ~base_path purged Approval.Yolo;
  let turns =
    Masc.Keeper_canonical_turn_store.db_path
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      ~keeper_id:purged
  in
  let writers =
    Masc.Keeper_session_record.(path (place ~base_path ~keeper_name:purged))
  in
  write turns "turns";
  write writers "writers";
  write store "not json";
  (match purge config purged with
   | Ok () -> fail "the purge passed a tool approval store it could not read"
   | Error (_ : string) -> ());
  check bool "the turns are gone" false (Sys.file_exists turns);
  check bool "their writers are still there" true (Sys.file_exists writers);
  Sys.remove store;
  purge_exn config purged;
  check bool "a finished purge takes the writers too" false (Sys.file_exists writers)
;;

let test_purge_plan_includes_rules_and_identity_secrets () =
  let plan =
    Shutdown.dashboard_purge_artifact_plan
      ~keeper_name:purged
      { Shutdown.requested_name = purged }
  in
  check bool "plan includes Always Allowed rules" true
    (List.exists (fun entry -> entry = Shutdown.Keeper_approval_rules_artifact) plan);
  check bool "plan includes identity and secrets" true
    (List.exists (fun entry -> entry = Shutdown.Keeper_identity_and_secrets_artifact) plan)
;;

(* Issue #58102: deleting a Keeper must remove its standing Always Allowed
   rules so a recreated Keeper with the same name cannot bypass the Gate
   without approval, while another Keeper keeps its own rules and retained
   application receipts still prevent rule resurrection. *)
let test_purge_removes_always_allowed_rules_and_blocks_successor () =
  with_base_path @@ fun config base_path ->
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      Keeper_approval.Audit.For_testing.reset_store ())
    (fun () ->
      (match AQ.install_persistence ~base_path with
       | Ok _ -> ()
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
      (match Gate_mode.set config ~actor:"test" Gate_mode.Manual with
       | Ok _ -> ()
       | Error detail -> failf "set gate mode: %s" detail);
      let input_a = `Assoc [ "target", `String "issue-58102-a" ] in
      let input_b = `Assoc [ "target", `String "issue-58102-b" ] in
      let upsert ~keeper_name ~input ~approval_id ~resolution_sequence ~expires_at =
        match
          Rules.upsert_rule
            ~base_path
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
            ~created_by:"operator"
            ~source_approval_id:approval_id
            ~resolution_sequence
            ~expires_at
            ()
        with
        | Ok (Rules.Applied { rule; _ }) -> rule
        | Ok (Rules.Already_applied _ | Rules.Superseded _) ->
          failf "rule upsert for %s did not apply" keeper_name
        | Error error -> fail (Rule_types.rule_store_error_to_string error)
      in
      let purged_rule_a =
        upsert ~keeper_name:purged ~input:input_a
          ~approval_id:"approval-purged-a" ~resolution_sequence:1 ~expires_at:None
      in
      let (_ : Rule_types.approval_rule) =
        upsert ~keeper_name:purged ~input:input_b
          ~approval_id:"approval-purged-b" ~resolution_sequence:2
          ~expires_at:(Some 4_102_444_800.0)
      in
      let kept_rule =
        upsert ~keeper_name:kept ~input:input_a
          ~approval_id:"approval-kept-a" ~resolution_sequence:3 ~expires_at:None
      in
      let gate_request keeper_name input : Gate.request =
        { keeper_name
        ; operation = "external-effect"
        ; effect_kind = Outside_text_laws.Writes_outside
        ; call_summary = None
        ; input
        ; base_path
        ; sandbox_profile = None
        ; causal_context = None
        ; task_id = None
        ; continuation_channel = None
        }
      in
      (match Gate.decide ~keeper_always_allow:false (gate_request purged input_a) with
       | Gate.Allow { source = Gate.Exact_always_rule rule_id; _ } ->
         check string "before purge Gate matches exact rule" purged_rule_a.id rule_id
       | Gate.Allow _ -> fail "before purge Gate used a broader Always Allowed source"
       | Gate.Deferred _ -> fail "before purge Gate unexpectedly deferred"
       | Gate.Refused _ -> fail "a tool cable stopped the call"
       | Gate.Unavailable reason -> fail (Gate.unavailable_reason_to_string reason));
      purge_exn config purged;
      let find keeper_name input =
        match
          Rules.find_matching_rule
            ~base_path ~keeper_name ~tool_name:"external-effect" ~input ()
        with
        | Ok lookup -> lookup
        | Error error -> fail (Rule_types.rule_store_error_to_string error)
      in
      check bool "purged permanent rule is absent" true
        (find purged input_a = Rule_types.Rule_match_absent);
      check bool "purged expiring rule is absent" true
        (find purged input_b = Rule_types.Rule_match_absent);
      (match find kept input_a with
       | Rule_types.Rule_match_active { rule_id } ->
         check string "other Keeper keeps its rule" kept_rule.id rule_id
       | Rule_types.Rule_match_expired _ | Rule_types.Rule_match_absent ->
         fail "other Keeper's rule was lost");
      (* A recreated Keeper with the same name must not pass the Gate without approval. *)
      (match Gate.decide ~keeper_always_allow:false (gate_request purged input_a) with
       | Gate.Deferred { reason = Gate.Human_requested; _ } -> ()
       | Gate.Deferred _ -> fail "recreated Keeper deferred for unexpected reason"
       | Gate.Allow _ -> fail "recreated Keeper inherited deleted Always Allowed rule"
       | Gate.Refused _ -> fail "a tool cable stopped the call"
       | Gate.Unavailable reason -> fail (Gate.unavailable_reason_to_string reason));
      (match Gate.decide ~keeper_always_allow:false (gate_request kept input_a) with
       | Gate.Allow { source = Gate.Exact_always_rule rule_id; _ } ->
         check string "other Keeper still passes via exact rule" kept_rule.id rule_id
       | Gate.Allow _ -> fail "other Keeper passed via broader source"
       | Gate.Deferred _ -> fail "other Keeper was unexpectedly deferred"
       | Gate.Refused _ -> fail "a tool cable stopped the call"
       | Gate.Unavailable reason -> fail (Gate.unavailable_reason_to_string reason));
      (* Retained application receipts still prevent delayed delivery from resurrecting the rule. *)
      (match
         Rules.upsert_rule
           ~base_path
           ~keeper_name:purged
           ~tool_name:"external-effect"
           ~input:input_a
           ~created_by:"operator"
           ~source_approval_id:"approval-purged-a"
           ~resolution_sequence:1
           ~expires_at:None
           ()
       with
       | Ok (Rules.Already_applied None) -> ()
       | Ok (Rules.Applied _ | Rules.Already_applied (Some _) | Rules.Superseded _) ->
         fail "retained delivery resurrected purged Always Allowed rule"
       | Error error -> fail (Rule_types.rule_store_error_to_string error));
      purge_exn config purged;
      match Rules.list_rules ~base_path () with
      | Ok [ remaining ] ->
        check string "second purge preserves other Keeper's rule" kept_rule.id remaining.id
      | Ok _ -> fail "unexpected rule list after second purge"
      | Error error -> fail (Rule_types.rule_store_error_to_string error))
;;

(* An unreadable Always Allowed rule store stops the purge and names the file,
   because a rule inside it would keep authorizing a same-name successor. *)
let test_purge_stops_on_an_unreadable_always_allowed_store () =
  with_base_path @@ fun config base_path ->
  let store = Masc.Keeper_gate_path.always_allowed ~base_path in
  write store "not json";
  (match purge config purged with
   | Ok () -> fail "the purge passed an Always Allowed store it could not read"
   | Error detail ->
     check bool "the error names the store file" true
       (contains ~sub:(Filename.basename store) detail));
  Sys.remove store;
  purge_exn config purged
;;

let provider_or_fail id =
  match Keeper_oauth_declarations.find id with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
    failf "declaration %s unreadable: %s" id problem
  | None -> failf "declaration %s not found" id
;;

let env_has_entry ~prefix entries =
  Array.exists (fun entry -> String.starts_with ~prefix entry) entries
;;

(* Issue #58102: deleting a Keeper removes its workspace-scoped secrets,
   identity tool catalogs, OAuth client bindings, and retires its in-flight
   OAuth scopes, while keeping another Keeper's records and shared operator
   apps untouched. *)
let test_purge_removes_secrets_and_identity_and_retires_pending_oauth () =
  with_base_path @@ fun config base_path ->
  let provider = provider_or_fail "atlassian" in
  let provider_id = provider.Keeper_oauth_provider.id in
  let identity_dir = Identity_tools.identity_dir ~base_path in
  (match
     Client_store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
       { Client_store.App.client_id = "shared-install-app"
       ; client_secret = Some "shared-install-secret"
       ; scopes = [ "read:jira:agent-interface" ]
       }
   with
   | Ok () -> ()
   | Error detail -> failf "save shared app: %s" detail);
  let sample_tool =
    { Mcp_client.name = "getJiraIssue"
    ; output = Mcp_output_contract.empty
    ; description = "Read a Jira issue"
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "issue_key", `Assoc [ "type", `String "string" ] ]
          ]
    ; read_only = Some true
    }
  in
  let seed_keeper keeper_name =
    let scope = Secret_projection.Keeper_secret in
    (match
       Secret_projection.set_file_entry ~base_path ~keeper_name ~scope
         ~container_path:provider.Keeper_oauth_provider.refresh_token_file
         ~value:("refresh-for-" ^ keeper_name)
     with
     | Ok () -> ()
     | Error detail -> failf "seed refresh token for %s: %s" keeper_name detail);
    (match
       Secret_projection.set_file_entry ~base_path ~keeper_name ~scope
         ~container_path:"/etc/custom/nested.pem"
         ~value:("nested-secret-" ^ keeper_name)
     with
     | Ok () -> ()
     | Error detail -> failf "seed nested file secret for %s: %s" keeper_name detail);
    (match
       Secret_projection.set_env_entry ~base_path ~keeper_name ~scope
         ~name:provider.Keeper_oauth_provider.access_token_env
         ~value:("access-for-" ^ keeper_name)
     with
     | Ok () -> ()
     | Error detail -> failf "seed access token for %s: %s" keeper_name detail);
    (match
       Secret_projection.set_env_entry ~base_path ~keeper_name ~scope
         ~name:"CUSTOM_KEEPER_TOKEN"
         ~value:("custom-for-" ^ keeper_name)
     with
     | Ok () -> ()
     | Error detail -> failf "seed custom env for %s: %s" keeper_name detail);
    (match
       Client_store.save_binding
         ~path:(Identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider_id)
         (Client_store.Bound_to_registered
            { Client_store.Registered.client_id = "dyn-" ^ keeper_name
            ; client_secret = Some ("dyn-secret-" ^ keeper_name)
            ; secret_expires_at = None
            })
     with
     | Ok () -> ()
     | Error detail -> failf "seed client binding for %s: %s" keeper_name detail);
    write
      (Identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider_id:"custom-undeclared")
      {|{"kind":"operator_app","client_id":"custom"}|};
    write
      (Identity_tools.catalog_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider_id:"custom-undeclared")
      {|{"provider_id":"custom-undeclared","provider_label":"Custom","discovered_at":0,"tools":[]}|};
    let pending = OAuth_pending.for_base_path base_path in
    let attachment = OAuth_pending.capture_attachment ~account:Keeper_oauth_account.default pending ~keeper:keeper_name ~provider_id in
    let publication =
      match OAuth_pending.begin_catalog attachment with
      | Some publication -> publication
      | None -> failf "seed catalog publication superseded for %s" keeper_name
    in
    (match
       Identity_tools.save ~publication
         { Identity_tools.provider_id
         ; provider_label = provider.Keeper_oauth_provider.label
         ; discovered_at = 100.0
         ; tools = [ sample_tool ]
         }
     with
     | OAuth_pending.Published () -> ()
     | OAuth_pending.Publication_superseded -> fail "seed catalog save superseded"
     | OAuth_pending.Publication_failed detail -> failf "seed catalog save failed: %s" detail);
    let inflight_attachment =
      OAuth_pending.capture_attachment ~account:Keeper_oauth_account.default pending ~keeper:keeper_name ~provider_id
    in
    let inflight_publication =
      match OAuth_pending.begin_catalog inflight_attachment with
      | Some publication -> publication
      | None -> fail "inflight catalog publication superseded"
    in
    inflight_attachment, inflight_publication
  in
  let purged_attachment, purged_publication = seed_keeper purged in
  let kept_attachment, _kept_publication = seed_keeper kept in
  check int "before switch-off Keeper offers attached tool" 1
    (List.length (Identity_tools.for_turn ~base_path ~keeper_name:purged).offered);
  (* Operator switches Atlassian off for [purged] and another provider off for
     [kept]. Purging [purged] must clear [purged]'s off-switch so a recreated
     Keeper with the same name does not inherit a disabled service on re-attach,
     while leaving [kept]'s switch row intact. *)
  (match
     Switch.set config ~actor:"test-operator" ~keeper_name:purged
       ~provider_id ~enabled:false
   with
   | Ok () -> ()
   | Error detail -> failf "disable purged provider: %s" detail);
  (match
     Switch.set config ~actor:"test-operator" ~keeper_name:kept
       ~provider_id:"kept-other-provider" ~enabled:false
   with
   | Ok () -> ()
   | Error detail -> failf "disable kept provider: %s" detail);
  check int "while switched off Keeper offers no tools" 0
    (List.length (Identity_tools.for_turn ~base_path ~keeper_name:purged).offered);
  (match Switch.is_disabled ~base_path ~keeper_name:purged ~provider_id with
   | Ok disabled -> check bool "before purge switch is off" true disabled
   | Error detail -> failf "is_disabled before purge: %s" detail);
  (* A login that both use: the record is what gives the Keeper its token. *)
  let shared_account = Keeper_oauth_account.default in
  let shared_provider_id = "a-shared-service" in
  List.iter
    (fun keeper ->
      match
        Keeper_shared_login.write_use ~base_path ~keeper ~provider_id:shared_provider_id
          ~account:shared_account
      with
      | Ok () -> ()
      | Error detail -> failf "write_use: %s" detail)
    [ purged; kept ];
  (* One that only the purged Keeper uses, with the mark of a move whose last
     write did not happen. *)
  let left_provider_id = "a-login-that-stays" in
  let expect_ok what = function
    | Ok value -> value
    | Error detail -> failf "%s: %s" what detail
  in
  expect_ok "save"
    (Keeper_shared_login.save ~base_path ~provider_id:left_provider_id ~account:shared_account
       { Keeper_shared_login.access_token = "shared-access"
       ; expires_at = None
       ; refresh_token = Some "shared-refresh"
       ; client =
           { Keeper_oauth_client_store.binding =
               Keeper_oauth_client_store.Bound_to_registered
                 { Keeper_oauth_client_store.Registered.client_id = "shared-client"
                 ; client_secret = None
                 ; secret_expires_at = None
                 }
           ; issuer = None
           }
       ; moving = true
       });
  expect_ok "write_use"
    (Keeper_shared_login.write_use ~base_path ~keeper:purged ~provider_id:left_provider_id
       ~account:shared_account);
  purge_exn config purged;
  check bool "a login that nobody uses now is still one that can be joined and revoked" true
    (match
       expect_ok "load"
         (Keeper_shared_login.load ~base_path ~provider_id:left_provider_id
            ~account:shared_account)
     with
     | Some login -> not login.Keeper_shared_login.moving
     | None -> false);
  check bool "only the other Keeper uses the shared login now" true
    (Keeper_shared_login.users ~base_path ~provider_id:shared_provider_id ~account:shared_account
     = Ok [ kept ]);
  (* Recreated Keeper with the same name sees no secrets, no catalogs, no
     client bindings, and no inherited off-switches. *)
  check bool "purged secrets directory removed" false
    (Sys.file_exists (Secret_projection.secret_root ~base_path ~keeper_name:purged));
  check bool "purged identity catalogs directory removed" false
    (Sys.file_exists (Identity_tools.catalogs_dir ~base_path ~keeper_name:purged));
  check bool "purged identity clients directory removed" false
    (Sys.file_exists (Identity_tools.clients_dir ~base_path ~keeper_name:purged));
  (match Switch.is_disabled ~base_path ~keeper_name:purged ~provider_id with
   | Ok disabled -> check bool "purged Keeper off-switch was cleared" false disabled
   | Error detail -> failf "is_disabled after purge: %s" detail);
  (match Switch.disabled_providers_for_keeper ~base_path ~keeper_name:purged with
   | Ok rows -> check (list string) "purged Keeper has no disabled switch rows" [] rows
   | Error detail -> failf "disabled_providers_for_keeper purged: %s" detail);
  let recreated_offering = Identity_tools.for_turn ~base_path ~keeper_name:purged in
  check int "recreated Keeper gets no offered tools" 0
    (List.length recreated_offering.offered);
  check int "recreated Keeper has no unusable provider errors" 0
    (List.length recreated_offering.unusable);
  (match Identity_tools.attached_provider_ids ~base_path ~keeper_name:purged with
   | Ok ids -> check (list string) "recreated Keeper has no attached providers" [] ids
   | Error detail -> failf "attached_provider_ids: %s" detail);
  (match
     Client_store.load_binding
       ~path:(Identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name:purged ~provider_id)
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "recreated Keeper inherited client binding"
   | Error detail -> failf "load_binding for purged: %s" detail);
  (match
     Secret_projection.read_file_entry ~base_path ~keeper_name:purged
       ~scope:Secret_projection.Keeper_secret
       ~container_path:provider.Keeper_oauth_provider.refresh_token_file
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "recreated Keeper inherited refresh token"
   | Error detail -> failf "read_file_entry for purged: %s" detail);
  (match Secret_projection.local_env_for_keeper ~host_env:[||] ~base_path ~keeper_name:purged () with
   | Ok (Some entries) ->
     check bool "recreated Keeper env has no access token" false
       (env_has_entry
          ~prefix:(provider.Keeper_oauth_provider.access_token_env ^ "=")
          entries);
     check bool "recreated Keeper env has no custom secret" false
       (env_has_entry ~prefix:"CUSTOM_KEEPER_TOKEN=" entries)
   | Ok None -> ()
   | Error detail -> failf "local_env_for_keeper for purged: %s" detail);
  (* In-flight pre-purge OAuth attachment/publication cannot write back after purge. *)
  check bool "purged OAuth attachment was retired" false
    (OAuth_pending.attachment_current purged_attachment);
  (match
     Identity_tools.save ~publication:purged_publication
       { Identity_tools.provider_id
       ; provider_label = provider.Keeper_oauth_provider.label
       ; discovered_at = 200.0
       ; tools = [ sample_tool ]
       }
   with
   | OAuth_pending.Publication_superseded -> ()
   | OAuth_pending.Published () ->
     fail "stale pre-purge catalog publication re-created catalog after purge"
   | OAuth_pending.Publication_failed detail ->
     failf "stale publication failed unexpectedly: %s" detail);
  check bool "purged identity catalogs directory stays absent" false
    (Sys.file_exists (Identity_tools.catalogs_dir ~base_path ~keeper_name:purged));
  (* Another Keeper and the install-wide shared operator app remain intact. *)
  check bool "other Keeper OAuth attachment stays current" true
    (OAuth_pending.attachment_current kept_attachment);
  check int "other Keeper keeps its offered tool" 1
    (List.length (Identity_tools.for_turn ~base_path ~keeper_name:kept).offered);
  (match
     Client_store.load_binding
       ~path:(Identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name:kept ~provider_id)
   with
   | Ok (Some _) -> ()
   | Ok None -> fail "other Keeper lost its client binding"
   | Error detail -> failf "load_binding for kept: %s" detail);
  (match
     Secret_projection.read_file_entry ~base_path ~keeper_name:kept
       ~scope:Secret_projection.Keeper_secret
       ~container_path:provider.Keeper_oauth_provider.refresh_token_file
   with
   | Ok (Some value) -> check string "other Keeper keeps refresh token" ("refresh-for-" ^ kept) value
   | Ok None -> fail "other Keeper lost its refresh token"
   | Error detail -> failf "read_file_entry for kept: %s" detail);
  (match Secret_projection.local_env_for_keeper ~host_env:[||] ~base_path ~keeper_name:kept () with
   | Ok (Some entries) ->
     check bool "other Keeper keeps access token" true
       (env_has_entry
          ~prefix:(provider.Keeper_oauth_provider.access_token_env ^ "=access-for-" ^ kept)
          entries);
     check bool "other Keeper keeps custom env secret" true
       (env_has_entry ~prefix:("CUSTOM_KEEPER_TOKEN=custom-for-" ^ kept) entries)
   | Ok None -> fail "other Keeper has no env projection"
   | Error detail -> failf "local_env_for_keeper for kept: %s" detail);
  (match Client_store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
   | Ok (Some app) -> check string "shared operator app stays intact" "shared-install-app" app.client_id
   | Ok None -> fail "shared operator app was deleted"
   | Error detail -> failf "load_app: %s" detail);
  (match
     Switch.disabled_providers_for_keeper ~base_path ~keeper_name:kept
   with
   | Ok rows ->
     check (list string) "other Keeper keeps its identity switch row"
       [ "kept-other-provider" ]
       rows
   | Error detail -> failf "disabled_providers_for_keeper kept: %s" detail);
  purge_exn config purged;
  (* Recreating the same-named Keeper and attaching Atlassian fresh offers the
     tool immediately instead of inheriting the deleted Keeper's off-switch. *)
  let pending = OAuth_pending.for_base_path base_path in
  let fresh_attachment =
    OAuth_pending.capture_attachment ~account:Keeper_oauth_account.default pending ~keeper:purged ~provider_id
  in
  let fresh_publication =
    match OAuth_pending.begin_catalog fresh_attachment with
    | Some publication -> publication
    | None -> fail "fresh post-purge catalog publication superseded"
  in
  (match
     Identity_tools.save ~publication:fresh_publication
       { Identity_tools.provider_id
       ; provider_label = provider.Keeper_oauth_provider.label
       ; discovered_at = 300.0
       ; tools = [ sample_tool ]
       }
   with
   | OAuth_pending.Published () -> ()
   | OAuth_pending.Publication_superseded -> fail "fresh post-purge save superseded"
   | OAuth_pending.Publication_failed detail -> failf "fresh post-purge save failed: %s" detail);
  check int "recreated Keeper attaching fresh is not blocked by old off-switch" 1
    (List.length (Identity_tools.for_turn ~base_path ~keeper_name:purged).offered)
;;

(* An unreadable identity/disabled.json stops the purge loudly instead of
   silently leaving corrupt switch state behind for a same-name successor. *)
let test_purge_stops_on_an_unreadable_identity_switch_store () =
  with_base_path @@ fun config base_path ->
  let path = Switch.path ~base_path in
  let corrupt = "{not a list" in
  write path corrupt;
  (match purge config purged with
   | Ok () -> fail "the purge passed an unreadable identity/disabled.json"
   | Error detail ->
     check bool "the error identifies the identity switch store" true
       (contains ~sub:"identity switch store" detail));
  check string "corrupt identity/disabled.json is not silently overwritten"
    corrupt
    (In_channel.with_open_bin path In_channel.input_all);
  Sys.remove path;
  purge_exn config purged
;;

(* RFC-deleting-a-keeper-removes-what-was-made-for-it 3.2 & 5:
   purging a Keeper named [base] keeps the shared [secrets/base] scope, while
   workspace-scoped identity catalogs and client bindings are still removed. *)
let test_purge_preserves_shared_base_secrets () =
  with_base_path @@ fun config base_path ->
  (match
     Secret_projection.set_env_entry ~base_path ~keeper_name:"base"
       ~scope:Secret_projection.Shared_secret ~name:"SHARED_WORKSPACE_TOKEN"
       ~value:"shared-secret"
   with
   | Ok () -> ()
   | Error detail -> failf "seed shared base secret: %s" detail);
  write
    (Identity_tools.catalog_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"base" ~provider_id:"custom")
    "{}";
  write
    (Identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"base" ~provider_id:"custom")
    "{}";
  purge_exn config "base";
  check bool "shared secrets/base root is preserved" true
    (Sys.file_exists (Secret_projection.secret_root ~base_path ~keeper_name:"base"));
  (match Secret_projection.local_env_for_keeper ~host_env:[||] ~base_path ~keeper_name:kept () with
   | Ok (Some entries) ->
     check bool "shared workspace secret remains readable" true
       (env_has_entry ~prefix:"SHARED_WORKSPACE_TOKEN=shared-secret" entries)
   | Ok None -> fail "shared workspace secret missing"
   | Error detail -> failf "local_env_for_keeper: %s" detail);
  check bool "identity catalogs for base keeper removed" false
    (Sys.file_exists (Identity_tools.catalogs_dir ~base_path ~keeper_name:"base"));
  check bool "identity clients for base keeper removed" false
    (Sys.file_exists (Identity_tools.clients_dir ~base_path ~keeper_name:"base"))
;;

let test_purge_rejects_invalid_keeper_name_without_touching_files () =
  with_base_path @@ fun config base_path ->
  (match
     Secret_projection.set_env_entry ~base_path ~keeper_name:kept
       ~scope:Secret_projection.Keeper_secret ~name:"KEPT_SECRET" ~value:"still-here"
   with
   | Ok () -> ()
   | Error detail -> failf "seed kept secret: %s" detail);
  (match purge config ("../" ^ kept) with
   | Ok () -> fail "purge accepted path-traversal keeper name"
   | Error _ -> ());
  check bool "other Keeper secret directory untouched after invalid purge" true
    (Sys.file_exists (Secret_projection.secret_root ~base_path ~keeper_name:kept))
;;

let () =
  run
    "keeper_purge_inherited_stores"
    [ ( "purge"
      , [ test_case
            "removes the stores a successor would read"
            `Quick
            test_purge_removes_the_stores_a_successor_would_read
        ; test_case
            "revokes the tool approval override"
            `Quick
            test_purge_revokes_the_tool_approval_override
        ; test_case
            "revokes an override that is only live"
            `Quick
            test_purge_revokes_an_override_that_is_only_live
        ; test_case
            "stops on an unreadable tool approval store"
            `Quick
            test_purge_stops_on_an_unreadable_tool_approval_store
        ; test_case
            "a stopped purge takes the turns before their writers"
            `Quick
            test_a_stopped_purge_takes_the_turns_before_their_writers
        ; test_case
            "plan includes Always Allowed rules and identity/secrets"
            `Quick
            test_purge_plan_includes_rules_and_identity_secrets
        ; test_case
            "removes Always Allowed rules and blocks same-name successor"
            `Quick
            test_purge_removes_always_allowed_rules_and_blocks_successor
        ; test_case
            "stops on an unreadable Always Allowed rule store"
            `Quick
            test_purge_stops_on_an_unreadable_always_allowed_store
        ; test_case
            "removes secrets, identity records, and retires pending OAuth scopes"
            `Quick
            test_purge_removes_secrets_and_identity_and_retires_pending_oauth
        ; test_case
            "stops on an unreadable identity switch store"
            `Quick
            test_purge_stops_on_an_unreadable_identity_switch_store
        ; test_case
            "removes the private client folders"
            `Quick
            test_purge_removes_the_private_client_folders
        ; test_case
            "removes a folder without the write bit"
            `Quick
            test_purge_removes_a_folder_without_the_write_bit
        ; test_case
            "leaves what a link in a folder leads to"
            `Quick
            test_purge_leaves_what_a_link_in_a_folder_leads_to
        ; test_case
            "preserves shared base secrets"
            `Quick
            test_purge_preserves_shared_base_secrets
        ; test_case
            "rejects invalid keeper name without touching files"
            `Quick
            test_purge_rejects_invalid_keeper_name_without_touching_files
        ] )
    ]
;;
