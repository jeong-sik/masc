(* Multi-account person runtime side-table lookup, missing-dir creation,
   candidate_backpressure preservation across reload, disabled default-route
   fallback, uncertain-zone fail-closed, and RFC §6.5 operator usage isolation.
   Linked without masc_test_deps because masc_test_deps auto-publishes
   single-user access. *)

open Authz_types
module Access = Runtime_account_access
module Layout = Runtime_account_home_layout
module B = Authz_bootstrap
module E = Authz_invite_event
module Z = Authz_zone

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture Authz value refused"
;;

let get_text = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "fixture step failed: %s" detail
;;

let start_ms = 1_700_000_000_000
let workspace = get (Workspace_id.of_string "workspace-1")

let commit zone ~author ~kind body =
  match Z.commit zone { Z.author; kind; body } with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "record refused: %s" (Z.error_detail error)
;;

let admit_person zone ~name ~hex =
  let user_id = get (User_id.of_string (String.make 32 hex)) in
  let invite_id = get (Invite_id.of_string ("invite-" ^ name)) in
  let namespace = get (Account_home_namespace.of_string ("ns-" ^ name)) in
  commit
    zone
    ~author:Authz_records.Author.Local_operator
    ~kind:Authz_record.Kind.Invite
    (get
       (E.to_body
          (E.Issued
             { invite_id
             ; token_digest = E.Token_digest.of_token ("token-" ^ name)
             ; expires_at_ms = start_ms + 3_600_000
             ; role = E.Admin
             })));
  commit
    zone
    ~author:(Authz_records.Author.Authenticated (Principal.Human user_id))
    ~kind:Authz_record.Kind.Admission
    (get
       (Authz_admission_event.to_body
          { Authz_admission_event.user_id
          ; identity = get (Authz_external_identity.google ~sub:name)
          ; through = Authz_admission_event.Invite invite_id
          ; membership = { workspace_id = workspace; account_home_namespace = namespace }
          }));
  user_id, namespace
;;

let make_keeper_with_optional_runtime zone ~user_id ~keeper_name ~policy ~engine_name ~runtime =
  let keeper_id = get (Keeper_id.of_string keeper_name) in
  let turn_scope =
    { Authorization_scope.runtimes = Runtime_scope.all
    ; channels = Channel_scope.only (Channel.Set.of_list Channel.[ Autonomous; Direct ])
    ; allowed_effects = Effect_scope.all
    }
  in
  (match
     Authz_keeper.make
       zone
       ~user_id
       ~keeper_id
       ~turn_scope
       ~draw:(fun () -> policy)
       ~draw_engine_name:(fun () -> engine_name)
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
  Option.iter
    (fun runtime_id ->
      match Authz_keeper.assign zone ~user_id ~keeper_id ~runtime_id with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Authz_keeper.error_detail error))
    runtime
;;

(* "operator" is a reserved top-level runtime.toml name since #57928, so the
   operator's CLI runtime is declared under [providers.operator_cli]. The
   operator asks for the person's model too, on the account the person's runs
   as, at an effort of their own. [efforts] is what the service is said to take
   of that model; left out, the catalog says it. *)
let write_runtime_toml ?efforts path ~operator_home ~operator_effort ~max_context =
  let text =
    Printf.sprintf
      {|
[runtime]
default = "main"
max-context = %d

[runtime.assignments]
kp-alice = "main"
kp-unassigned = "main"
kp-ghost = "main"

[providers.operator_cli]
display-name = "Operator"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = %S

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = %S

[runtime.orders.main]
steps = [{ service = "claude-code", model = "first", accounts = ["operator_cli"] }]

[runtime.orders.claude-sonnet-5]
steps = [
  { service = "claude-code", model = "claude-sonnet-5", effort = %S, accounts = ["claude_code"] },
]

[runtime.services.claude-code.models.first]
max-context = 200000
%s|}
      max_context
      operator_home
      operator_home
      operator_effort
      (match efforts with
       | None -> ""
       | Some efforts ->
         Printf.sprintf
           {|
[runtime.services.claude-code.models.claude-sonnet-5.capabilities]
accepted-reasoning-efforts = [%s]
|}
           (String.concat ", " (List.map (Printf.sprintf "%S") efforts)))
  in
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch text)
;;

let test_person_side_table () =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "runtime-person-side-table-" "" in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree root)
      (fun () ->
        let base_path = Filename.concat root "base" in
        Unix.mkdir base_path 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        let now_ms () = start_ms in
        (match
           B.fresh_bootstrap
             { B.base_path
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = workspace
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        let zone =
          match
            Z.open_at_start ~changes:None
              ~now_ms
              ~log_path:(Authz_log.path_of_base_path ~base_path)
              ~store_path:store
          with
          | Ok zone -> zone
          | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        in
        let user_id, namespace = admit_person zone ~name:"alice" ~hex:'a' in
        let account = get (Provider_account_id.of_string "account-alice") in
        (match
           Authz_provider_account.link
             zone
             ~user_id
             ~provider_account_id:account
             ~integration_id:(get (Integration_id.of_string "claude_code"))
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
        (* The id does not say the effort: a Runtime keeps the one it was made
           with, however ids are spelled now. *)
        let runtime_id_str = "account-alice.claude-sonnet-5" in
        let runtime_id = get (Runtime_id.of_string runtime_id_str) in
        let effort = Llm_provider.Reasoning_effort.Medium in
        (match
           Authz_runtime.make
             zone
             ~user_id
             ~provider_account_id:account
             ~runtime_id
             ~asked:
               { Authz_runtime_event.model = "claude-sonnet-5"; effort = Some effort; thinking = None }
             ~self_effects:Effect.(Set.of_list [ Read_state; Invoke_model; Use_tool ])
             ~draw:(fun () -> "grant-alice")
         with
         | Ok (_ : Grant_id.t) -> ()
         | Error error -> Alcotest.fail (Authz_write.error_detail error));
        make_keeper_with_optional_runtime
          zone
          ~user_id
          ~keeper_name:"keeper-alice"
          ~policy:"policy-alice"
          ~engine_name:"kp-alice"
          ~runtime:(Some runtime_id);
        make_keeper_with_optional_runtime
          zone
          ~user_id
          ~keeper_name:"keeper-unassigned"
          ~policy:"policy-unassigned"
          ~engine_name:"kp-unassigned"
          ~runtime:None;
        (match
           Access.publish
             (Access.Multi_account
                { zone; base_path; now = (fun () -> Float.of_int start_ms /. 1000.) })
         with
         | Ok (_ : Access.published) -> ()
         | Error error -> Alcotest.fail (Access.publish_error_to_string error));
        Alcotest.(check bool) "Runtime.is_multi_account" true (Runtime.is_multi_account ());
        let operator_home = Filename.concat root "operator-claude" in
        Unix.mkdir operator_home 0o700;
        let toml_path = Filename.concat root "runtime.toml" in
        write_runtime_toml toml_path ~operator_home ~operator_effort:"low" ~max_context:1000000;
        let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
        Fun.protect
          ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
          (fun () ->
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "init_default failed: %s" msg);
            (* Note: person_runtime_root does NOT exist beforehand; lookup must create it. *)
            let person_root = Layout.person_runtime_root ~base_path ~namespace in
            Alcotest.(check bool)
              "person root absent before first lookup"
              false
              (Sys.file_exists person_root);
            let config = Masc.Workspace.default_config base_path in
            List.iter (fun name ->
              Alcotest.(check bool)
                "an agent delegation has no personal or unknown target status"
                true
                (Option.is_none (Masc.Keeper_tool_surface_ops.delegate_roster config name)))
              [ "kp-alice"; "kp-unassigned"; "kp-ghost" ];
            Alcotest.(check bool)
              "comparing delegation targets did not prepare a personal account"
              false
              (Sys.file_exists person_root);
            (* Entrypoint 1: runtime_id_for_keeper ignores operator runtime.toml assignments & defaults. *)
            Alcotest.(check (option string))
              "assigned person keeper resolves authz runtime"
              (Some runtime_id_str)
              (Runtime.runtime_id_for_keeper "kp-alice");
            Alcotest.(check (option string))
              "unassigned person keeper gets None (no default or TOML assignment fallback)"
              None
              (Runtime.runtime_id_for_keeper "kp-unassigned");
            Alcotest.(check (option string))
              "unknown keeper gets None (no TOML assignment fallback)"
              None
              (Runtime.runtime_id_for_keeper "kp-ghost");
            Alcotest.(check (list string))
              "a runtime.toml row naming a person's Keeper is not listed as an assignment"
              [ "kp-ghost" ]
              (List.map fst (Runtime.keeper_assignments ()));
            (* Entrypoint 2: get_runtime_by_id builds person runtime and creates dirs.
               #55931: the host table stays readable for Operator Keepers. *)
            Alcotest.(check bool)
              "host get_runtime_by_id finds the operator runtime"
              true
              (Option.is_some (Runtime.get_runtime_by_id "operator_cli.first"));
            (* A personal account home is created on first use and can
               yield across publication. Neither version has a cached row. *)
            let first_route = Runtime.Routing.capture () in
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "initial concurrent reload failed: %s" msg);
            let delayed =
              Option.get (Runtime.Routing.get_runtime_by_id first_route runtime_id_str)
            in
            Runtime_candidate_backpressure.note_rate_limit
              ~candidate:delayed.candidate_backpressure ~retry_after:(Some 42.0);
            let rt1 =
              match Runtime.get_runtime_by_id runtime_id_str with
              | Some rt -> rt
              | None -> Alcotest.fail "person runtime not resolved by get_runtime_by_id"
            in
            Alcotest.(check string) "person runtime id" runtime_id_str rt1.Runtime_instance.id;
            Alcotest.(check bool) "first materialization across a reload shares the observation"
              true (rt1.candidate_backpressure == delayed.candidate_backpressure);
            Alcotest.(check bool) "first delayed rate limit reaches the current candidate"
              true (Option.is_some
                (Runtime_candidate_backpressure.candidate_backpressure
                  ~now:(Float.of_int start_ms /. 1000.) ~candidate:rt1.candidate_backpressure));
            Alcotest.(check bool)
              "execution marks person account"
              true
              (Runtime_execution.is_person_execution rt1.Runtime_instance.execution);
            let expected_home =
              get_text
                (Layout.home
                   ~runtime_root:person_root
                   Layout.Claude_home
                   ~account_id:(Provider_account_id.to_string account))
            in
            Alcotest.(check bool)
              "missing person home dir created on lookup"
              true
              (Sys.file_exists expected_home && Sys.is_directory expected_home);
            (* Entrypoint 3: resolve_assignment resolves the person runtime, and an
               operator's order as a host assignment (#55931). A person Keeper's
               own lookup never reaches it; see resolve_assignment_for_keeper below. *)
            (match Runtime.resolve_assignment runtime_id_str with
             | `Lane lane ->
               Alcotest.(check (list string))
                 "lane has person runtime"
                 [ runtime_id_str ]
                 (Runtime_lane.ordered_candidates lane)
             | `Missing ->
               Alcotest.fail "resolve_assignment failed for person runtime");
            (match Runtime.resolve_assignment "main" with
             | `Lane lane ->
               Alcotest.(check (list string))
                 "an operator's order resolves as a host assignment"
                 [ "operator_cli.first" ]
                 (Runtime_lane.ordered_candidates lane)
             | `Missing ->
               Alcotest.fail "an operator's order must resolve as a host assignment");
            (* Entrypoint 4 + candidate_backpressure preservation across reload. *)
            Runtime_candidate_backpressure.note_rate_limit
              ~candidate:rt1.candidate_backpressure
              ~retry_after:(Some 42.0);
            let snap1 = Runtime.keeper_dispatch_snapshot ~keeper_name:"kp-alice" in
            let snap_unassigned = Runtime.keeper_dispatch_snapshot ~keeper_name:"kp-unassigned" in
            Alcotest.(check bool)
              "unassigned dispatch snapshot has no default route fallback"
              true
              (Runtime.same_keeper_dispatch
                 snap_unassigned
                 (Runtime.keeper_dispatch_snapshot ~keeper_name:"kp-ghost"));
            write_runtime_toml toml_path ~operator_home ~operator_effort:"high" ~max_context:1000000;
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "reload with another operator step failed: %s" msg);
            let rt2 =
              match Runtime.get_runtime_by_id runtime_id_str with
              | Some rt -> rt
              | None -> Alcotest.fail "person runtime missing after the operator changed a step"
            in
            List.iter
              (fun (rt : Runtime_instance.t) ->
                Alcotest.(check (option string))
                  "the person's Runtime asks for the effort its record says"
                  (Some (Llm_provider.Reasoning_effort.to_string effort))
                  (Option.map Llm_provider.Reasoning_effort.to_string rt.model.reasoning_effort))
              [ rt1; rt2 ];
            Alcotest.(check bool)
              "candidate_backpressure physical cell preserved when the operator changes a step"
              true
              (rt1.candidate_backpressure == rt2.candidate_backpressure);
            Alcotest.(check bool)
              "candidate_backpressure state preserved when the operator changes a step"
              true
              (Option.is_some
                 (Runtime_candidate_backpressure.candidate_backpressure
                    ~now:(Float.of_int start_ms /. 1000.)
                    ~candidate:rt2.candidate_backpressure));
            let snap2 = Runtime.keeper_dispatch_snapshot ~keeper_name:"kp-alice" in
            Alcotest.(check bool)
              "keeper_dispatch_snapshot preserves candidate when the operator changes a step"
              true
              (Runtime.same_keeper_dispatch snap1 snap2);
            let old_lookup = Runtime.Routing.get_runtime_by_id (Runtime.Routing.capture ()) in
            (* The workspace's cap holds for a person too, and another window
               issues a fresh candidate_backpressure cell. *)
            write_runtime_toml toml_path ~operator_home ~operator_effort:"high" ~max_context:500000;
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "modified reload failed: %s" msg);
            let rt3 =
              match Runtime.get_runtime_by_id runtime_id_str with
              | Some rt -> rt
              | None -> Alcotest.fail "person runtime missing after modified reload"
            in
            Alcotest.(check int)
              "the person's window stays within the workspace's cap"
              500000
              (Runtime_instance.max_context_of_runtime rt3);
            Alcotest.(check bool)
              "changed binding resets candidate_backpressure cell"
              false
              (rt2.candidate_backpressure == rt3.candidate_backpressure);
            let snap3 = Runtime.keeper_dispatch_snapshot ~keeper_name:"kp-alice" in
            Alcotest.(check bool)
              "keeper_dispatch_snapshot detects rebound candidate cell"
              false
              (Runtime.same_keeper_dispatch snap2 snap3);
            (* The previous turn still owns a route snapshot. A lookup
               through it must not replace the active generation's cell. *)
            Runtime_candidate_backpressure.note_rate_limit
              ~candidate:rt3.candidate_backpressure ~retry_after:(Some 42.0);
            let again = Option.get (Runtime.Routing.get_runtime_by_id first_route runtime_id_str) in
            Alcotest.(check bool) "a snapshot initially empty retains its first binding" true
              (again == delayed);
            let old_runtime = Option.get (old_lookup runtime_id_str) in
            Alcotest.(check bool) "previous turn keeps its materialized binding" true
              (old_runtime == rt2);
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "same binding reload failed: %s" msg);
            let rt4 = Option.get (Runtime.get_runtime_by_id runtime_id_str) in
            Alcotest.(check bool)
              "late lookup cannot replace current personal backpressure" true
              (rt3.candidate_backpressure == rt4.candidate_backpressure);
            Alcotest.(check bool) "the current observation still applies" true
              (Option.is_some
                 (Runtime_candidate_backpressure.candidate_backpressure
                    ~now:(Float.of_int start_ms /. 1000.)
                    ~candidate:rt4.candidate_backpressure));
            (* #55931: host runtime table stays readable for Operator Keepers while
               Person Keepers and unregistered keepers NEVER fall back to operator defaults. *)
            Alcotest.(check bool)
              "host get_runtimes populated for Operator Keepers"
              true
              (List.length (Runtime.get_runtimes ()) > 0);
            Alcotest.(check bool)
              "host get_default_runtime populated for Operator Keepers"
              true
              (Option.is_some (Runtime.get_default_runtime ()));
            Alcotest.(check bool)
              "person keeper resolve_assignment_for_keeper cannot resolve host default route"
              true
              (match Runtime.resolve_assignment_for_keeper ~keeper_name:"kp-alice" "main" with
               | `Missing -> true
               | `Lane _ -> false);
            let op_name = get (Engine_name.of_string "op-side-table") in
            (match Authz_keeper.register_operator zone ~author:Authz_records.Author.Local_operator op_name with
             | Ok () -> ()
             | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
            Alcotest.(check (option string))
              "registered Operator keeper falls back to host default route"
              (Some "main")
              (Masc.Keeper_meta_contract.runtime_route_of_keeper_name "op-side-table");
            Alcotest.(check bool)
              "registered Operator keeper cannot resolve a person runtime via resolve_assignment_for_keeper"
              true
              (match Runtime.resolve_assignment_for_keeper ~keeper_name:"op-side-table" runtime_id_str with
               | `Missing -> true
               | `Lane _ -> false);
            (* The MCP tool refuses a person's runtime to an operator Keeper
               and does not offer it. *)
            let before_assign = In_channel.with_open_bin toml_path In_channel.input_all in
            (match
               Masc.Keeper_runtime_assign.assign
                 ~runtime_config_path:toml_path
                 ~keeper_name:"op-side-table"
                 ~runtime_id:runtime_id_str
             with
             | Masc.Keeper_runtime_assign.Unknown_runtime { choices; _ } ->
               Alcotest.(check bool)
                 "the assign tool does not offer a person runtime to an operator keeper"
                 false
                 (List.mem runtime_id_str choices);
               Alcotest.(check bool)
                 "the assign tool offers the host default route"
                 true
                 (List.mem "main" choices)
             | Masc.Keeper_runtime_assign.Committed _
             | Masc.Keeper_runtime_assign.Unchanged _
             | Masc.Keeper_runtime_assign.Not_read _
             | Masc.Keeper_runtime_assign.Write_failed _ ->
               Alcotest.fail "the assign tool must refuse a person runtime to an operator keeper");
            Alcotest.(check string)
              "the refused assignment leaves runtime.toml as it was"
              before_assign
              (In_channel.with_open_bin toml_path In_channel.input_all);
            let ordered_ids =
              Masc.Keeper_effective_tool_surface.For_testing.candidate_ids
            in
            Alcotest.(check (list string))
              "operator keeper surface candidates cannot resolve a person runtime"
              []
              (ordered_ids ~keeper_name:"op-side-table" runtime_id_str);
            Alcotest.(check (list string))
              "person keeper surface candidates cannot resolve host default route"
              []
              (ordered_ids ~keeper_name:"kp-alice" "main");
            Alcotest.(check (list string))
              "unregistered keeper surface candidates cannot resolve host default route"
              []
              (ordered_ids ~keeper_name:"kp-ghost" "main");
            Alcotest.(check (list string))
              "unregistered keeper surface candidates cannot resolve a person runtime"
              []
              (ordered_ids ~keeper_name:"kp-ghost" runtime_id_str);
            Alcotest.(check (list string))
              "person keeper surface candidates resolve its own person runtime"
              [ runtime_id_str ]
              (ordered_ids ~keeper_name:"kp-alice" runtime_id_str);
            Alcotest.(check bool)
              "operator keeper surface candidates resolve host default route"
              true
              (ordered_ids ~keeper_name:"op-side-table" "main" <> []);
            Alcotest.(check (option string))
              "Keeper_meta_contract.runtime_route_of_keeper_name returns None for unassigned"
              None
              (Masc.Keeper_meta_contract.runtime_route_of_keeper_name "kp-unassigned");
            Alcotest.(check bool)
              "Keeper_meta_contract.runtime_route says that none is assigned"
              true
              (Masc.Keeper_meta_contract.runtime_route ~keeper_name:"kp-unassigned"
               = Error Masc.Keeper_meta_contract.Runtime_unassigned);
            (* Which tools a Keeper has depends on its client. Runtimes are
               loaded here, so the assignment is all that is missing. *)
            let declarations =
              List.fold_left Filename.concat base_path [ ".masc"; "config"; "keepers" ]
            in
            Fs_compat.mkdir_p declarations;
            Fs_compat.save_file
              (Filename.concat declarations "kp-unassigned.toml")
              "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n\
               instructions = \"Help the person who owns this Keeper.\"\n";
            Alcotest.(check (option string))
              "the tool list of an unassigned Keeper gives the reason its route gives"
              (Some
                 Masc.Keeper_meta_contract.(missing_runtime_route_to_string Runtime_unassigned))
              (match
                 Masc.Keeper_effective_tool_surface.approval_surface
                   ~base_path
                   ~keeper_name:"kp-unassigned"
               with
               | Ok (_ : Masc.Keeper_effective_tool_surface.approval_surface) -> None
               | Error detail -> Some detail);
            Alcotest.(check (option string))
              "Keeper_meta_contract.runtime_route_of_keeper_name resolves assigned person keeper"
              (Some runtime_id_str)
              (Masc.Keeper_meta_contract.runtime_route_of_keeper_name "kp-alice");
            (* RFC §6.5: person usage never updates operator usage table or sink observer. *)
            let observer_calls = ref 0 in
            Runtime_provider_usage_window.set_record_observer (fun ~scope:_ ~observed_at:_ _ ->
              incr observer_calls);
            let report : Runtime_provider_usage_window.report =
              { source = Runtime_provider_usage_window.Claude_code_rate_limit_event
              ; windows =
                  [ { limit_id = None
                    ; model_group = None
                    ; kind = Runtime_provider_usage_window.Five_hour
                    ; role = Runtime_provider_usage_window.Gates_model_calls
                    ; utilization = Runtime_provider_usage_window.Fraction 0.75
                    ; resets_at = Some 1_700_010_000
                    }
                  ]
              }
            in
            Runtime_provider_usage_window.record
              ~scope:(Runtime_quota_window.scope_of_claude_code_home (Some expected_home))
              ~observed_at:1_700_000_100.0
              report;
            Alcotest.(check int) "usage observer never called for person" 0 !observer_calls;
            Alcotest.(check int)
              "recorded_scopes stays empty for person"
              0
              (List.length (Runtime_provider_usage_window.recorded_scopes ()));
            Alcotest.(check bool)
              "http_read_of_runtime returns None for person runtime"
              true
              (Option.is_none (Runtime_provider_usage_read.http_read_of_runtime rt3));
            (* The operator's own scope still records while the process serves
               several accounts. *)
            let operator_scope =
              Runtime_quota_window.scope_of_claude_code_home (Some operator_home)
            in
            Runtime_provider_usage_window.record
              ~scope:operator_scope
              ~observed_at:1_700_000_200.0
              report;
            Alcotest.(check int) "operator usage reaches the history sink" 1 !observer_calls;
            Alcotest.(check bool)
              "recorded_scopes holds the operator scope"
              true
              (List.exists
                 (Runtime_quota_window.scope_equal operator_scope)
                 (Runtime_provider_usage_window.recorded_scopes ()));
            (* A restart reads the operator's stored reports back too. *)
            let restored_scope = Runtime_quota_window.scope_of_credential ~provider_id:"metered" None in
            Runtime_provider_usage_window.restore
              ~scope:restored_scope
              ~now:1_700_000_300.0
              [ 1_700_000_250.0, report ];
            Alcotest.(check bool)
              "restore holds the operator's stored report"
              true
              (List.exists
                 (Runtime_quota_window.scope_equal restored_scope)
                 (Runtime_provider_usage_window.recorded_scopes ()));
            (* An operator HTTP runtime keeps its usage read: the read still
               asks [authorize_api] for the operator's key. usage-read needs a
               declared credential; the variable is unset, which builds the
               runtime with an empty key. *)
            (match
               Runtime_toml.parse_string
                 {|
[providers.metered]
protocol = "openai-compatible-http"
endpoint = "https://127.0.0.1/v1"

[providers.metered.credentials]
type = "env"
key = "MASC_SIDE_TABLE_METERED_KEY"

[providers.metered.usage-read]
shape = "kimi-coding-usages"
url = "https://127.0.0.1/coding/v1/usages"

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "metered", model = "selected" }]

[runtime.services.metered.models.selected]
max-context = 8192
tools-support = false
|}
             with
             | Error errors ->
               Alcotest.failf "operator HTTP fixture must parse: %s"
                 (String.concat "; "
                    (List.map
                       (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message)
                       errors))
             | Ok cfg ->
               (match cfg.Runtime_schema.bindings with
                | [ binding ] ->
                  (match Runtime_instance.of_binding cfg binding with
                   | Error reason ->
                     Alcotest.failf "operator HTTP runtime: %s"
                       (Runtime_config_error.string_of_drop_reason reason)
                   | Ok operator_http ->
                     Alcotest.(check bool)
                       "an operator HTTP runtime keeps its usage read"
                       true
                       (Option.is_some (Runtime_provider_usage_read.http_read_of_runtime operator_http)))
                | [] | _ :: _ :: _ -> Alcotest.fail "operator HTTP fixture holds one binding"));
            (* The admin accounts read shows the operator's own credential
               state and the usage recorded above. *)
            let accounts =
              (Masc.Runtime_accounts_view.load ~now:(Unix.gettimeofday ())).accounts
            in
            (match
               List.find_opt
                 (fun (account : Masc.Runtime_accounts_view.account) ->
                    List.mem "operator_cli.first" account.runtime_ids)
                 accounts
             with
             | None -> Alcotest.fail "the accounts read lists the operator runtime"
             | Some account ->
               Alcotest.(check bool)
                 "the operator's credential state is its own, not person_scoped"
                 true
                 (account.credential_state = Runtime_credential_state.Client_managed));
            Alcotest.(check bool)
              "the accounts read shows the operator's recorded usage"
              true
              (List.exists
                 (fun (account : Masc.Runtime_accounts_view.account) ->
                    match account.usage with
                    | Reported _ -> true
                    | Reported_no_windows _ | Not_reported_since_start -> false)
                 accounts);
            (* The service stops taking the effort of her record. The operator's
               step on the same model and account still answers, and she does not
               get it. *)
            write_runtime_toml toml_path ~operator_home ~operator_effort:"low" ~efforts:[ "low" ]
              ~max_context:500000;
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "reload without the person's effort failed: %s" msg);
            Alcotest.(check bool)
              "the operator's step on the same model and account answers"
              true
              (Option.is_some (Runtime.get_runtime_by_id "claude_code.claude-sonnet-5-low"));
            Alcotest.(check (option string))
              "her Keeper still names her Runtime"
              (Some runtime_id_str)
              (Runtime.runtime_id_for_keeper "kp-alice");
            Alcotest.(check bool)
              "a refused Runtime of a person is not there"
              true
              (Option.is_none (Runtime.get_runtime_by_id runtime_id_str));
            List.iter
              (fun (label, resolved) ->
                Alcotest.(check bool)
                  label
                  true
                  (match resolved with
                   | `Missing -> true
                   | `Lane _ -> false))
              [ "and resolves to nothing", Runtime.resolve_assignment runtime_id_str
              ; ( "for her Keeper too"
                , Runtime.resolve_assignment_for_keeper ~keeper_name:"kp-alice" runtime_id_str )
              ];
            Alcotest.(check (list string))
              "so a turn of her Keeper has no candidate, the operator's included"
              []
              (ordered_ids ~keeper_name:"kp-alice" runtime_id_str);
            write_runtime_toml toml_path ~operator_home ~operator_effort:"high" ~max_context:500000;
            (match Runtime.init_default ~config_path:toml_path with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "reload with the person's effort back failed: %s" msg);
            Alcotest.(check bool)
              "her Runtime is back once the service takes the effort again"
              true
              (Option.is_some (Runtime.get_runtime_by_id runtime_id_str));
            (* Stopped/uncertain authz zone must fail closed without falling back to cached entries. *)
            Out_channel.with_open_gen
              [ Open_append; Open_binary ]
              0o600
              (Authz_log.path_of_base_path ~base_path)
              (fun channel -> Out_channel.output_string channel "{}\n");
            (match
               Authz_provider_account.link
                 zone
                 ~user_id
                 ~provider_account_id:(get (Provider_account_id.of_string "account-late"))
                 ~integration_id:(get (Integration_id.of_string "claude_code"))
             with
             | Ok () -> Alcotest.fail "stopped zone allowed append"
             | Error (_ : Authz_provider_account.error) -> ());
            Alcotest.(check (option string))
              "uncertain zone runtime_id_for_keeper fails closed"
              None
              (Runtime.runtime_id_for_keeper "kp-alice");
            Alcotest.(check bool)
              "uncertain zone get_runtime_by_id fails closed"
              true
              (Option.is_none (Runtime.get_runtime_by_id runtime_id_str));
            Alcotest.(check bool) "old publication still consults the current account zone" true
              (Option.is_none (old_lookup runtime_id_str));
            (match Runtime.resolve_assignment runtime_id_str with
             | `Missing -> ()
             | `Lane _ ->
               Alcotest.fail "uncertain zone resolve_assignment must fail closed")))
  )
;;

let () =
  Alcotest.run
    "runtime_person_side_table"
    [ "side_table", [ Alcotest.test_case "lookup_reload_and_isolation" `Quick test_person_side_table ] ]
;;
