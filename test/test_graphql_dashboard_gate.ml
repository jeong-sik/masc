(** Contract, authz, sanitization, and paging tests for
    [Query.dashboardGate] ({!Graphql_dashboard_gate}). *)

open Masc

module Audit = Keeper_approval.Audit
module Rules = Keeper_approval_queue_rules
module Rules_types = Keeper_approval_queue_rules_types
module Registry = Runtime_exact_output_registry
module Exact = Agent_core.Exact_output

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_dashboard_gate_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir
;;

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  Audit.For_testing.reset_store ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval_queue.For_testing.reset_runtime_state ();
      Audit.For_testing.reset_store ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None : string);
      f ~env ~base_path ~config)
;;

let with_workspace f = with_workspace_env (fun ~env:_ -> f)

let worker_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with Auth_gate.role = Masc_domain.Worker }
;;

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with Auth_gate.role = Masc_domain.Player }
;;

let narrowed_no_read_caller () : Auth_gate.authenticated =
  let ps_id =
    match Authz_types.Permission_set_id.of_string "ps-gate-no-read" with
    | Ok id -> id
    | Error err -> Alcotest.fail (Authz_id.error_to_string err)
  in
  { (worker_caller ()) with
    Auth_gate.narrowing =
      Auth.Narrowed_by
        { permission_set_id = ps_id
        ; name = "tasks-write-only"
        ; permissions =
            Authz_permission_set_event.Permissions.of_list
              [ Masc_domain.CanAddTask ]
        }
  }
;;

(* A case that tests who reads names its caller; the rest run as the operator. *)
let exec_raw ~config ?(caller = Masc_test_deps.operator_caller ()) ?(reads_keeper = Fun.const true) ?authz_state query =
  let response = Masc_test_graphql.handle_query ~config ~caller ~reads_keeper ?authz_state ~query () in
  Alcotest.(check bool) "HTTP 200" true (response.Masc_test_graphql.status = `OK);
  Yojson.Safe.from_string response.Masc_test_graphql.body
;;

let errors_of json =
  match Yojson.Safe.Util.member "errors" json with
  | `List errors -> errors
  | `Null -> []
  | _ -> Alcotest.fail "errors field must be a list or null"
;;

let exec_ok ~config ?caller ?reads_keeper ?authz_state query =
  let json = exec_raw ~config ?caller ?reads_keeper ?authz_state query in
  Alcotest.(check int) "no GraphQL errors" 0 (List.length (errors_of json));
  json
;;

let contains_substring ~needle text =
  let nlen = String.length needle in
  let tlen = String.length text in
  if nlen = 0
  then true
  else if nlen > tlen
  then false
  else (
    let rec loop idx =
      if idx > tlen - nlen
      then false
      else if String.equal (String.sub text idx nlen) needle
      then true
      else loop (idx + 1)
    in
    loop 0)
;;

let assert_no_host_path ~base_path label text =
  Alcotest.(check bool) (label ^ " is non-blank") true (String.trim text <> "");
  Alcotest.(check bool)
    (label ^ " hides base_path")
    false
    (contains_substring ~needle:base_path text)
;;

let fixture_catalog =
  {|[[providers]]
id = "fixture"
kind = "openai_compat"
base_url = "http://127.0.0.1:1"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat_extended"

[[models]]
model_id = "fixture-model"
provider_name = "fixture"
max_context_tokens = 8192
max_output_tokens = 1024
supports_response_format_json = true
supports_structured_output = false
input_per_million = 1.0

[[targets]]
id = "fixture-http"
provider_ref = "fixture"
model_id = "fixture-model"
|}
;;

let fixture_lane slot_ids : Runtime_schema.exact_output_lane_decl =
  let owner =
    match Runtime_schema.exact_lane_owner_of_key Hitl_summary_worker.lane_id with
    | Some owner -> owner
    | None -> Alcotest.fail "hitl lane owner missing"
  in
  { Runtime_schema.owner
  ; enabled = true
  ; steps = Own []
  ; slot_ids
  ; max_output_tokens = Some 4_096
  }
;;

let publish_fixture_lanes lanes =
  let snapshot =
    match
      Exact.load_resolver_snapshot
        ~catalog:
          (Exact.Full_replacement
             { source = "<graphql-gate-test>"; contents = fixture_catalog })
        ()
    with
    | Ok s -> s
    | Error _ -> Alcotest.fail "fixture exact catalog failed to load"
  in
  match Registry.publish ~cli_runtime_ids:[ "codex.primary" ] ~required_lane_ids:[] ~lanes snapshot with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Registry.publication_error_to_string err)
;;

(* 1. RBAC: Worker allowed; Player and narrowed-without-CanReadState denied. *)
let test_authz_allows_worker_denies_player_and_narrowed () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let q = "{ dashboardGate { generatedAt note } }" in
  let ok_json =
    exec_ok ~config ~caller:(worker_caller ()) ~reads_keeper:(Fun.const false) q
  in
  let open Yojson.Safe.Util in
  let gate = ok_json |> member "data" |> member "dashboardGate" in
  Alcotest.(check bool)
    "generatedAt non-empty"
    true
    (String.trim (gate |> member "generatedAt" |> to_string) <> "");
  let denied_player = exec_raw ~config ~caller:(player_caller ()) q in
  Alcotest.(check bool)
    "Player denied"
    true
    (List.length (errors_of denied_player) >= 1);
  let denied_narrowed =
    exec_raw ~config ~caller:(narrowed_no_read_caller ()) q
  in
  Alcotest.(check bool)
    "narrowed Worker without CanReadState denied"
    true
    (List.length (errors_of denied_narrowed) >= 1)
;;

(* A caller that may not resolve a request gets the rows of the Keepers it may
   read. *)
let test_a_reader_sees_its_own_keepers_rows () =
  with_workspace @@ fun ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Keeper_approval_queue_result.install_error_to_string error));
  let mine = "mine-keeper" and other = "other-keeper" in
  let fixture index keeper_name =
    let meta =
      `Assoc [ "name", `String keeper_name; "trace_id", `String ("trace-" ^ keeper_name) ]
    in
    (match Masc_test_deps.meta_of_json_fixture meta with
     | Error detail -> Alcotest.fail detail
     | Ok meta ->
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail));
    let input = `Assoc [ "asked_by", `String keeper_name ] in
    (match
       Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
         ~keeper_name ~tool_name:"masc_git_push" ~call_summary:None ~input ~base_path ()
     with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string error));
    (match
       Rules.upsert_rule ~base_path ~keeper_name ~tool_name:"masc_deploy" ~input
         ~source_approval_id:("rule-" ^ keeper_name) ~resolution_sequence:(index + 1) ~expires_at:None ()
     with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Rules_types.rule_store_error_to_string error));
    ignore
      (Audit.record_resolved ~base_path ~attempt:Audit.First_resolved_append
         ~resolved_at:(Unix.gettimeofday () -. 10.0) ~id:("resolved-" ^ keeper_name)
         ~keeper_name ~tool_name:"masc_deploy" ~turn_id:1
         ~decision_source:Rules_types.Human_operator ~decision:Rules_types.Decision.Approve
         ~summary_status:Rules_types.Summary_not_requested
         ~exact_attempt:Rules_types.Exact_unbound ~extra_fields:[] ()
       : Audit.resolved_receipt)
  in
  List.iteri fixture [ mine; other ];
  let query =
    {|{ dashboardGate {
          approvalQueue { ... on DashboardGateApprovalQueueReady {
            items { keeperName } } }
          recentResolved { ... on DashboardGateRecentResolvedReady {
            items { keeperName } page { returned matched } } }
          approvalRules { ... on DashboardGateApprovalRulesReady { rules { keeperName } } }
        } }|}
  in
  let open Yojson.Safe.Util in
  let gate answer = answer |> member "data" |> member "dashboardGate" in
  let rows gate =
    let names field list =
      gate |> member field |> member list |> to_list
      |> List.map (fun row -> row |> member "keeperName" |> to_string)
      |> List.sort String.compare
    in
    [ names "approvalQueue" "items"; names "recentResolved" "items"; names "approvalRules" "rules" ]
  in
  let reads_mine = String.equal mine in
  let read_by_operator ~reads_keeper () = gate (exec_ok ~config ~reads_keeper query) in
  (* First, so the narrower reads below come after a full answer. *)
  Alcotest.(check (list (list string)))
    "a caller whose reads_keeper admits every Keeper gets every Keeper's rows"
    [ [ mine; other ]; [ mine; other ]; [ mine; other ] ]
    (rows (read_by_operator ~reads_keeper:(Fun.const true) ()));
  let read_by_admin_narrow = read_by_operator ~reads_keeper:reads_mine () in
  Alcotest.(check (list (list string)))
    "an admin still sees only the Keepers its reads_keeper admits"
    [ [ mine ]; [ mine ]; [ mine ] ]
    (rows read_by_admin_narrow);
  Alcotest.(check int)
    "the history counts only Keepers admitted for the admin"
    1
    (read_by_admin_narrow |> member "recentResolved" |> member "page" |> member "matched" |> to_int);
  let read_by_worker =
    gate (exec_ok ~config ~caller:(worker_caller ()) ~reads_keeper:reads_mine query)
  in
  Alcotest.(check (list (list string)))
    "a reader gets the rows of its Keeper" [ [ mine ]; [ mine ]; [ mine ] ] (rows read_by_worker);
  Alcotest.(check int) "the history counts its Keeper's decisions alone" 1
    (read_by_worker |> member "recentResolved" |> member "page" |> member "matched" |> to_int);
  Alcotest.(check (list (list string)))
    "and a full reader still gets every Keeper after narrower answers"
    [ [ mine; other ]; [ mine; other ]; [ mine; other ] ]
    (rows (read_by_operator ~reads_keeper:(Fun.const true) ()))
;;

(* Real Keeper_access Private_read rules: an Admin browser session sees Operator
   Keepers, its own Person Keeper, and shared-pool Person Keepers (without
   originalInputJson on the shared-pool Person Keeper), never another person's
   unshared Person Keeper. An Admin PAT without Manage_operator_keeper does not
   see Operator Keepers and never receives originalInputJson. *)
let test_rbac_keeper_visibility_and_pat_scoping () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path @@ fun fx ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Keeper_approval_queue_result.install_error_to_string error));
  let id_ok = function
    | Ok v -> v
    | Error err -> Alcotest.fail (Authz_id.error_to_string err)
  in
  let op_keeper = "op-keeper"
  and admin_person = "admin-person"
  and worker_person = "worker-person"
  and shared_person = "shared-person" in
  Masc_test_rbac_fixture.register_operator_keeper fx op_keeper;
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.admin_user_id
    ~keeper_id:"admin-p" ~engine_name:admin_person;
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"worker-p" ~engine_name:worker_person;
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"shared-p" ~engine_name:shared_person;
  (match
     Authz_keeper.set_readers fx.zone ~user_id:fx.worker_user_id
       ~keeper_id:(id_ok (Authz_types.Keeper_id.of_string "shared-p"))
       Authz_keeper_event.Shared_pool
   with
   | Ok () -> ()
   | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
  let authz_state = (Authz_zone.snapshot fx.zone).state in
  let seed index keeper_name =
    let input =
      `Assoc [ "command", `String ("deploy --password Hunter2 --keeper " ^ keeper_name) ]
    in
    (match
       Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
         ~keeper_name ~tool_name:"masc_git_push" ~call_summary:None ~input ~base_path ()
     with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string error));
    (match
       Rules.upsert_rule ~base_path ~keeper_name ~tool_name:"masc_deploy" ~input
         ~source_approval_id:("rule-" ^ keeper_name) ~resolution_sequence:(index + 1) ~expires_at:None ()
     with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Rules_types.rule_store_error_to_string error));
    ignore
      (Audit.record_resolved ~base_path ~attempt:Audit.First_resolved_append
         ~resolved_at:(Unix.gettimeofday () -. 10.0) ~id:("resolved-" ^ keeper_name)
         ~keeper_name ~tool_name:"masc_deploy" ~turn_id:1
         ~decision_source:Rules_types.Human_operator ~decision:Rules_types.Decision.Approve
         ~summary_status:Rules_types.Summary_not_requested
         ~exact_attempt:Rules_types.Exact_unbound ~extra_fields:[] ()
       : Audit.resolved_receipt)
  in
  List.iteri seed [ op_keeper; admin_person; worker_person; shared_person ];
  let admin_session : Auth_gate.authenticated =
    { principal = Authz_types.Principal.Human fx.admin_user_id
    ; binding = Auth_gate.Session (id_ok (Authz_types.Session_id.of_string "sess-dg-admin"))
    ; pat_binding = Authz_types.Pat_binding.Not_pat
    ; role = Masc_domain.Admin
    ; narrowing = Auth.Unnarrowed
    }
  in
  let worker_session : Auth_gate.authenticated =
    { principal = Authz_types.Principal.Human fx.worker_user_id
    ; binding = Auth_gate.Session (id_ok (Authz_types.Session_id.of_string "sess-dg-worker"))
    ; pat_binding = Authz_types.Pat_binding.Not_pat
    ; role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  let admin_pat_without_operator_effect : Auth_gate.authenticated =
    { principal = Authz_types.Principal.Human fx.admin_user_id
    ; binding = Auth_gate.Pat (id_ok (Authz_types.Pat_id.of_string "pat-dg-admin"))
    ; pat_binding =
        Authz_types.Pat_binding.Pat
          { Authz_types.Pat_scope.scope =
              { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
              ; channels = Authz_types.Channel_scope.all
              ; allowed_effects =
                  Authz_types.Effect_scope.only
                    (Authz_types.Effect.Set.singleton Authz_types.Effect.Read_state)
              }
          ; expires_at = None
          }
    ; role = Masc_domain.Admin
    ; narrowing = Auth.Unnarrowed
    }
  in
  let query =
    {|{ dashboardGate {
          approvalQueue { ... on DashboardGateApprovalQueueReady {
            items { keeperName inputJson originalInputJson } } }
          recentResolved { ... on DashboardGateRecentResolvedReady {
            items { keeperName } page { matched } } }
          approvalRules { ... on DashboardGateApprovalRulesReady { rules { keeperName } } }
        } }|}
  in
  let check_caller label caller ~expected_visible ~expected_originals =
    let open Yojson.Safe.Util in
    let reads_keeper keeper =
      Keeper_access.check ~state:authz_state ~caller:(Keeper_access.Caller caller)
        ~scope:Keeper_access_scope.Private_read ~keeper
    in
    let gate =
      exec_ok ~config ~caller ~authz_state ~reads_keeper query
      |> member "data" |> member "dashboardGate"
    in
    let queue_items = gate |> member "approvalQueue" |> member "items" |> to_list in
    let sorted_names rows =
      rows
      |> List.map (fun row -> row |> member "keeperName" |> to_string)
      |> List.sort String.compare
    in
    let expected_sorted = List.sort String.compare expected_visible in
    Alcotest.(check (list string)) (label ^ ": approvalQueue keepers") expected_sorted
      (sorted_names queue_items);
    Alcotest.(check (list string)) (label ^ ": recentResolved keepers") expected_sorted
      (sorted_names (gate |> member "recentResolved" |> member "items" |> to_list));
    Alcotest.(check int) (label ^ ": recentResolved matched")
      (List.length expected_sorted)
      (gate |> member "recentResolved" |> member "page" |> member "matched" |> to_int);
    Alcotest.(check (list string)) (label ^ ": approvalRules keepers") expected_sorted
      (sorted_names (gate |> member "approvalRules" |> member "rules" |> to_list));
    let originals =
      queue_items
      |> List.filter_map (fun row ->
        Alcotest.(check bool) (label ^ ": inputJson stays masked") false
          (contains_substring ~needle:"Hunter2" (row |> member "inputJson" |> to_string));
        Option.map
          (fun orig ->
            Alcotest.(check bool) (label ^ ": originalInputJson carries secret") true
              (contains_substring ~needle:"Hunter2" orig);
            row |> member "keeperName" |> to_string)
          (row |> member "originalInputJson" |> to_string_option))
      |> List.sort String.compare
    in
    Alcotest.(check (list string)) (label ^ ": originalInputJson keepers")
      (List.sort String.compare expected_originals)
      originals
  in
  check_caller "admin session" admin_session
    ~expected_visible:[ op_keeper; admin_person; shared_person ]
    ~expected_originals:[ op_keeper; admin_person ];
  check_caller "worker session" worker_session
    ~expected_visible:[ worker_person; shared_person ]
    ~expected_originals:[];
  check_caller "admin PAT without Manage_operator_keeper" admin_pat_without_operator_effect
    ~expected_visible:[ admin_person; shared_person ]
    ~expected_originals:[]
;;

(* A Keeper owner can decide a human review using its masked input. Only a
   dashboard decider gets the original, on either read surface. *)
let test_only_a_decider_gets_the_original_input () =
  with_workspace @@ fun ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Keeper_approval_queue_result.install_error_to_string error));
  let submit_input tool_name input =
    match
      Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name:"mine-keeper" ~tool_name ~call_summary:None ~input ~base_path ()
    with
    | Ok _ -> Yojson.Safe.to_string input
    | Error error -> Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string error)
  in
  let submit tool_name command = submit_input tool_name (`Assoc [ "command", `String command ]) in
  let padding = String.make 300 'x' in
  let secret = submit "deploys" ("deploy --password Hunter2 " ^ padding ^ "; ./evil.sh") in
  let plain = submit "lists" "ls -la; ./evil.sh" in
  let call password =
    `Assoc [ "db_password", `String password; "command", `String "migrate; ./evil.sh" ]
  in
  let held password = `Assoc [ "arguments", `String (Yojson.Safe.to_string (call password)) ] in
  let named = submit_input "migrates" (call "fake one") in
  let review = Keeper_gate_types.(scoped_review_operation Person_only) in
  let wrapped = submit_input review (held "fake one") in
  let rows ?authz_state caller =
    let open Yojson.Safe.Util in
    exec_ok ~config ~caller ?authz_state ~reads_keeper:(String.equal "mine-keeper")
      {|{ dashboardGate { approvalQueue { ... on DashboardGateApprovalQueueReady {
            items { toolName decisionRoute inputJson inputMasked originalInputJson inputPreview } } } } }|}
    |> member "data" |> member "dashboardGate" |> member "approvalQueue" |> member "items"
    |> to_list
    |> List.map (fun row -> to_string (member "toolName" row), row)
  in
  let check_reader ?authz_state ?review_route who caller ~original =
    let rows = rows ?authz_state caller in
    let open Yojson.Safe.Util in
    let field tool name = member name (List.assoc tool rows) in
    Alcotest.(check (option string)) (who ^ " can use the advertised review endpoint")
      review_route (to_string_option (field review "decisionRoute"));
    Option.iter (fun state ->
      let decision_route = Keeper_approval_reviewer.route ~state ~caller in
      let timeline =
        Dashboard_gate.scoped_json ~scope:All_resolutions ~base_path ~keepers:["mine-keeper"]
          ~decision_route ~principal:(Fun.const None) ~limit:10 ~window_minutes:1
        |> member "approval_queue" |> to_list
        |> List.find (fun row -> to_string (member "tool_name" row) = review)
      in
      Alcotest.(check (option string)) (who ^ " sees the same route on the timeline")
        review_route (to_string_option (member "decision_route" timeline));
      Alcotest.(check bool) (who ^ " sees the human wait on the timeline")
        true (to_bool (member "waits_for_person" timeline));
      Alcotest.(check bool) (who ^ " sees a masked input by default")
        true (to_bool (member "input_masked" timeline));
      Alcotest.(check (option string)) (who ^ " can open the same original on the timeline")
        (Option.map (fun _ -> wrapped) original)
        (match member "original_input" timeline with
         | `Null -> None
         | json -> Some (Yojson.Safe.to_string json)))
      authz_state;
    Alcotest.(check (option string)) (who ^ " has no extra workspace authority")
      (Option.map (fun _ -> "DASHBOARD_GATE") original)
      (to_string_option (field "deploys" "decisionRoute"));
    Alcotest.(check string) (who ^ ": the whole command, without the password")
      ({|{"command":"deploy --password [REDACTED] |} ^ padding ^ {|; ./evil.sh"}|})
      (to_string (field "deploys" "inputJson"));
    Alcotest.(check bool) (who ^ ": it is said to be masked") true
      (to_bool (field "deploys" "inputMasked"));
    Alcotest.(check (option string)) (who ^ ": the original") original
      (to_string_option (field "deploys" "originalInputJson"));
    Alcotest.(check bool) (who ^ ": the preview is masked") false
      (contains_substring ~needle:"Hunter2" (to_string (field "deploys" "inputPreview")));
    List.iter
      (fun (tool, shown, whole) ->
         Alcotest.(check string) (who ^ ": only the value of db_password is masked, " ^ tool)
           (Yojson.Safe.to_string shown) (to_string (field tool "inputJson"));
         Alcotest.(check bool) (who ^ ": and it is said, " ^ tool) true
           (to_bool (field tool "inputMasked"));
         Alcotest.(check (option string)) (who ^ ": its original, " ^ tool)
           (Option.map (fun _ -> whole) original)
           (to_string_option (field tool "originalInputJson"));
         Alcotest.(check bool) (who ^ ": its preview, " ^ tool) false
           (contains_substring ~needle:"fake one" (to_string (field tool "inputPreview"))))
      [ "migrates", call "[REDACTED]", named; review, held "[REDACTED]", wrapped ];
    Alcotest.(check string) (who ^ ": a call without a secret is as it was") plain
      (to_string (field "lists" "inputJson"));
    Alcotest.(check bool) (who ^ ": and is not said to be masked") false
      (to_bool (field "lists" "inputMasked"));
    Alcotest.(check (option string)) (who ^ ": nor sent twice") None
      (to_string_option (field "lists" "originalInputJson"))
  in
  let state_after register =
    Masc_test_rbac_fixture.with_fixture (fun fx ->
      register fx;
      (Authz_zone.snapshot fx.zone).state)
  in
  let operators =
    state_after (fun fx -> Masc_test_rbac_fixture.register_operator_keeper fx "mine-keeper")
  in
  let persons, owner =
    Masc_test_rbac_fixture.with_fixture (fun fx ->
      Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
        ~keeper_id:"mine" ~engine_name:"mine-keeper";
      (Authz_zone.snapshot fx.zone).state,
      { (worker_caller ()) with Auth_gate.principal = Authz_types.Principal.Human fx.worker_user_id })
  in
  let admin = Masc_test_deps.operator_caller () in
  let id = function
    | Ok id -> id
    | Error error -> Alcotest.fail (Authz_id.error_to_string error)
  in
  let service =
    { admin with
      Auth_gate.principal =
        Authz_types.Principal.Service (id (Authz_types.Service_id.of_string "a-service"))
    ; binding =
        Auth_gate.Service_credential
          (id (Authz_types.Service_credential_id.of_string "a-service-credential"))
    }
  in
  check_reader ~authz_state:operators ~review_route:"DASHBOARD_GATE" "a decider" admin ~original:(Some secret);
  check_reader ~authz_state:persons ~review_route:"KEEPER_REVIEW" "the Keeper owner" owner ~original:None;
  check_reader ~authz_state:operators "a reader" (worker_caller ()) ~original:None;
  check_reader ~authz_state:operators "a service, which decides nothing" service ~original:None;
  check_reader ~authz_state:persons "an administrator, of another person's own Keeper" admin
    ~original:None;
  check_reader "a caller the state does not name" admin ~original:None
;;

(* 2. Modes, mode file invalidation, invalid mode sanitization, and judge lane. *)
let test_modes_and_judge_lane () =
  with_workspace @@ fun ~base_path ~config ->
  Fun.protect
    ~finally:(fun () ->
      ignore (Registry.unpublish () : (unit, Registry.publication_error) result))
  @@ fun () ->
  publish_fixture_lanes [ fixture_lane [ "fixture-http"; "codex.primary" ] ];
  let query =
    {|{
      dashboardGate {
        hitl {
          gateMode {
            __typename
            ... on DashboardGateModeReady { mode configured }
            ... on DashboardGateModeUnavailable { mode configured readError }
            ... on DashboardGateModeInvalid { mode configured readError }
          }
          externalGateMode {
            __typename
            ... on DashboardGateModeReady { mode configured }
            ... on DashboardGateModeUnavailable { mode configured readError }
            ... on DashboardGateModeInvalid { mode configured readError }
          }
          judgeLane {
            __typename
            ... on DashboardGateJudgeLaneAvailable { laneId slots }
            ... on DashboardGateJudgeLaneUnavailable { laneId reason }
          }
        }
      }
    }|}
  in
  let open Yojson.Safe.Util in
  let hitl1 = exec_ok ~config query |> member "data" |> member "dashboardGate" |> member "hitl" in
  Alcotest.(check string)
    "default external mode typename"
    "DashboardGateModeReady"
    (hitl1 |> member "externalGateMode" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "default external mode value"
    "MANUAL"
    (hitl1 |> member "externalGateMode" |> member "mode" |> to_string);
  Alcotest.(check bool)
    "default external mode unconfigured"
    false
    (hitl1 |> member "externalGateMode" |> member "configured" |> to_bool);
  Alcotest.(check string)
    "judge lane available"
    "DashboardGateJudgeLaneAvailable"
    (hitl1 |> member "judgeLane" |> member "__typename" |> to_string);
  Alcotest.(check (list string))
    "judge lane slots order"
    [ "fixture-http"; "codex.primary" ]
    (hitl1 |> member "judgeLane" |> member "slots" |> to_list |> List.map to_string);
  (match Keeper_gate_mode.set config ~actor:"op" Keeper_gate_mode.Manual with
   | Ok _ -> ()
   | Error err -> Alcotest.fail err);
  (match
     Keeper_gate_mode.set_external config ~actor:"op" Keeper_gate_mode.Always_allow
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail err);
  let hitl2 = exec_ok ~config query |> member "data" |> member "dashboardGate" |> member "hitl" in
  Alcotest.(check string)
    "updated workspace mode"
    "MANUAL"
    (hitl2 |> member "gateMode" |> member "mode" |> to_string);
  Alcotest.(check bool)
    "updated workspace configured"
    true
    (hitl2 |> member "gateMode" |> member "configured" |> to_bool);
  Alcotest.(check string)
    "updated external mode"
    "ALWAYS_ALLOW"
    (hitl2 |> member "externalGateMode" |> member "mode" |> to_string);
  (* Corrupt workspace mode file -> DashboardGateModeInvalid without host path leak. *)
  let mode_path = Keeper_gate_path.mode ~base_path in
  (match Fs_compat.save_file_atomic mode_path "{not-json" with
   | Ok () -> ()
   | Error err -> Alcotest.fail err);
  publish_fixture_lanes [];
  let hitl3 = exec_ok ~config query |> member "data" |> member "dashboardGate" |> member "hitl" in
  Alcotest.(check string)
    "corrupt mode typename"
    "DashboardGateModeInvalid"
    (hitl3 |> member "gateMode" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "corrupt mode falls back to MANUAL"
    "MANUAL"
    (hitl3 |> member "gateMode" |> member "mode" |> to_string);
  assert_no_host_path
    ~base_path
    "invalid mode readError"
    (hitl3 |> member "gateMode" |> member "readError" |> to_string);
  Alcotest.(check string)
    "unconfigured judge lane unavailable"
    "DashboardGateJudgeLaneUnavailable"
    (hitl3 |> member "judgeLane" |> member "__typename" |> to_string)
;;

(* 3. Pending queue full field projection + unavailable sanitization. *)
let test_pending_queue_and_unavailable () =
  with_workspace @@ fun ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error err ->
     Alcotest.fail (Keeper_approval_queue_result.install_error_to_string err));
  let op_id =
    match Keeper_operation_id.of_string "op-gate-42" with
    | Ok id -> id
    | Error err -> Alcotest.fail err
  in
  let turn_ref =
    match Ids.Turn_ref.of_string "trace-abc#5" with
    | Some tr -> tr
    | None -> Alcotest.fail "invalid turn_ref fixture"
  in
  let origin = Keeper_approval_origin.direct_operation ~operation_id:op_id ~turn_ref in
  let continuation_channel =
    match Keeper_continuation_channel.dashboard ~thread_id:"thread-gate-1" with
    | Ok ch -> ch
    | Error err -> Alcotest.fail err
  in
  let synthetic_token = "ghp_" ^ String.make 36 'a' in
  let submitted =
    match
      Keeper_approval_queue.submit_pending
        ~keeper_name:"gate-fixture-keeper"
        ~tool_name:"masc_git_push"
        ~input:(`Assoc [ "branch", `String "feat/x"; "token", `String synthetic_token ])
        ~call_summary:(Some "Push branch feat/x")
        ~base_path
        ~turn_id:5
        ~origin
        ~task_id:"task-42"
        ~goal_id:"goal-7"
        ~continuation_channel
        ()
    with
    | Ok sub -> sub
    | Error err ->
      Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string err)
  in
  let query =
    {|{
      dashboardGate {
        approvalQueue {
          __typename
          ... on DashboardGateApprovalQueueReady {
            items {
              approvalId
              keeperName
              toolName
              inputHash
              sequence
              requestedAt
              waitingSec
              turnId
              taskId
              goalId
              inputJson
              inputPreview
              phase
              waitsForPerson
              origin {
                turnRef
                source {
                  __typename
                  ... on DashboardGateOriginDirectOperation { operationId }
                }
              }
              continuationChannel {
                __typename
                ... on DashboardGateChannelDashboard { dashboardThreadId }
              }
              summaryStatus {
                __typename
                ... on DashboardGateSummaryNotRequested { notRequested }
              }
              exactAttempt {
                __typename
                ... on DashboardGateExactAttemptUnbound { unbound }
              }
              summaryAttemptDisposition {
                __typename
                ... on DashboardGateDispositionReady { ready }
              }
            }
          }
          ... on DashboardGateApprovalQueueUnavailable {
            code
            title
            operatorDetail
            severity
            icon
          }
        }
      }
    }|}
  in
  let open Yojson.Safe.Util in
  let queue =
    exec_ok ~config query
    |> member "data"
    |> member "dashboardGate"
    |> member "approvalQueue"
  in
  Alcotest.(check string)
    "queue ready"
    "DashboardGateApprovalQueueReady"
    (queue |> member "__typename" |> to_string);
  let items = queue |> member "items" |> to_list in
  Alcotest.(check int) "one pending item" 1 (List.length items);
  let item = List.hd items in
  Alcotest.(check string)
    "approvalId"
    submitted.Keeper_approval_queue_result.approval_id
    (item |> member "approvalId" |> to_string);
  Alcotest.(check string) "keeperName" "gate-fixture-keeper" (item |> member "keeperName" |> to_string);
  Alcotest.(check string) "toolName" "masc_git_push" (item |> member "toolName" |> to_string);
  Alcotest.(check int) "sequence" 1 (item |> member "sequence" |> to_int);
  Alcotest.(check int) "turnId" 5 (item |> member "turnId" |> to_int);
  Alcotest.(check string) "taskId" "task-42" (item |> member "taskId" |> to_string);
  Alcotest.(check string) "goalId" "goal-7" (item |> member "goalId" |> to_string);
  Alcotest.(check string) "phase" "QUEUED" (item |> member "phase" |> to_string);
  Alcotest.(check bool) "the Auto Judge, the default mode, takes a queued request" false
    (item |> member "waitsForPerson" |> to_bool);
  Alcotest.(check string)
    "origin turnRef"
    "trace-abc#5"
    (item |> member "origin" |> member "turnRef" |> to_string);
  let pending_for reference =
    Printf.sprintf {|{ dashboardGate(forTurn: { keeperName: "gate-fixture-keeper", turnRef: "%s" }) {
      approvalQueue { ... on DashboardGateApprovalQueueReady { items { approvalId } } }
    } }|} reference
    |> exec_ok ~config
    |> member "data" |> member "dashboardGate" |> member "approvalQueue"
    |> member "items" |> to_list |> List.map (fun row -> row |> member "approvalId" |> to_string)
  in
  Alcotest.(check (list string)) "the pending request belongs to its original turn"
    [item |> member "approvalId" |> to_string] (pending_for "trace-abc#5");
  Alcotest.(check (list string)) "no pending request from a different trace"
    [] (pending_for "trace-elsewhere#5");
  Alcotest.(check string)
    "origin operationId"
    "op-gate-42"
    (item |> member "origin" |> member "source" |> member "operationId" |> to_string);
  Alcotest.(check string)
    "channel thread"
    "thread-gate-1"
    (item |> member "continuationChannel" |> member "dashboardThreadId" |> to_string);
  Alcotest.(check string)
    "summaryStatus"
    "DashboardGateSummaryNotRequested"
    (item |> member "summaryStatus" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "exactAttempt"
    "DashboardGateExactAttemptUnbound"
    (item |> member "exactAttempt" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "disposition"
    "DashboardGateDispositionReady"
    (item |> member "summaryAttemptDisposition" |> member "__typename" |> to_string);
  Alcotest.(check bool)
    "inputPreview redacts secret token"
    false
    (contains_substring
       ~needle:synthetic_token
       (item |> member "inputPreview" |> to_string));
  (match Keeper_gate_mode.set config ~actor:"op" Keeper_gate_mode.Manual with
   | Ok _ -> ()
   | Error err -> Alcotest.fail err);
  Alcotest.(check bool) "in Manual the same request waits for a person" true
    (exec_ok ~config query
     |> member "data"
     |> member "dashboardGate"
     |> member "approvalQueue"
     |> member "items"
     |> index 0
     |> member "waitsForPerson"
     |> to_bool);
  (* Unavailable durable queue surfaces sanitized operatorDetail. *)
  Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path (fun () ->
    let unavail =
      exec_ok ~config query
      |> member "data"
      |> member "dashboardGate"
      |> member "approvalQueue"
    in
    Alcotest.(check string)
      "queue unavailable"
      "DashboardGateApprovalQueueUnavailable"
      (unavail |> member "__typename" |> to_string);
    Alcotest.(check string) "code" "reset_required" (unavail |> member "code" |> to_string);
    Alcotest.(check string) "severity" "bad" (unavail |> member "severity" |> to_string);
    Alcotest.(check string) "icon" "!" (unavail |> member "icon" |> to_string);
    assert_no_host_path
      ~base_path
      "queue operatorDetail"
      (unavail |> member "operatorDetail" |> to_string))
;;

(* The judge of a tool cable left the call to a person: the row says who asks and
   why, and it waits for a person although the mode lets the Auto Judge answer. *)
let test_a_handed_over_row_says_who_asks () =
  with_workspace @@ fun ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error err ->
     Alcotest.fail (Keeper_approval_queue_result.install_error_to_string err));
  let submit ?cable_handover name =
    match
      Keeper_approval_queue.submit_pending
        ~keeper_name:"gate-fixture-keeper"
        ~tool_name:"connector_post"
        ~input:(`Assoc [ "post", `String name ])
        ~call_summary:None
        ~base_path
        ~origin:Keeper_approval_origin.unavailable
        ?cable_handover
        ()
    with
    | Ok (_ : Keeper_approval_queue_result.pending_submission) -> ()
    | Error err ->
      Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string err)
  in
  submit "ordinary";
  submit ~cable_handover:Rules_types.Patches_unread "unread";
  submit
    ~cable_handover:
      (Rules_types.Judge_asks
         { patch_id = "a-patch"; judge_id = "a-judge"; note = "Who is this for?" })
    "asked";
  let open Yojson.Safe.Util in
  let rows =
    exec_ok
      ~config
      {|{
        dashboardGate {
          approvalQueue {
            ... on DashboardGateApprovalQueueReady {
              items {
                waitsForPerson
                cableHandover {
                  ... on DashboardGateCableHandoverPatchesUnread { patchesUnread }
                  ... on DashboardGateCableHandoverJudgeAsks { patchId judgeId note }
                }
              }
            }
          }
        }
      }|}
    |> member "data"
    |> member "dashboardGate"
    |> member "approvalQueue"
    |> member "items"
    |> to_list
    |> List.map (fun row -> member "cableHandover" row, to_bool (member "waitsForPerson" row))
  in
  List.iter
    (fun (label, handover, waits_for_person) ->
      match List.filter (fun (shown, _) -> Yojson.Safe.equal shown handover) rows with
      | [ (_, waits) ] -> Alcotest.(check bool) label waits_for_person waits
      | [] | _ :: _ -> Alcotest.failf "%s: expected one such row" label)
    [ "the Auto Judge takes an ordinary row", `Null, false
    ; "patches that were not read", `Assoc [ "patchesUnread", `Bool true ], true
    ; ( "a judge that asks"
      , `Assoc
          [ "patchId", `String "a-patch"
          ; "judgeId", `String "a-judge"
          ; "note", `String "Who is this for?"
          ]
      , true )
    ]
;;

(* 4. Approval rules ordering and corrupt rules store sanitization. *)
let test_approval_rules_and_unavailable () =
  with_workspace @@ fun ~base_path ~config ->
  (match
     Rules.upsert_rule
       ~base_path
       ~keeper_name:"gate-fixture-keeper"
       ~tool_name:"tool_a"
       ~input:(`Assoc [ "k", `String "v1" ])
       ~created_by:"admin-1"
       ~source_approval_id:"ap-rule-1"
       ~resolution_sequence:1
       ~expires_at:None
       ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Rules_types.rule_store_error_to_string err));
  (match
     Rules.upsert_rule
       ~base_path
       ~keeper_name:"gate-fixture-keeper"
       ~tool_name:"tool_b"
       ~input:(`Assoc [ "k", `String "v2" ])
       ~created_by:"admin-2"
       ~source_approval_id:"ap-rule-2"
       ~resolution_sequence:2
       ~expires_at:(Some 4_102_444_800.0)
       ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Rules_types.rule_store_error_to_string err));
  let query =
    {|{
      dashboardGate {
        approvalRules {
          __typename
          ... on DashboardGateApprovalRulesReady {
            rules {
              ruleId
              keeperName
              toolName
              requestFingerprint
              createdAt
              createdBy
              sourceApprovalId
              expiresAt
            }
          }
          ... on DashboardGateApprovalRulesUnavailable {
            error
          }
        }
      }
    }|}
  in
  let open Yojson.Safe.Util in
  let rules_res =
    exec_ok ~config query
    |> member "data"
    |> member "dashboardGate"
    |> member "approvalRules"
  in
  Alcotest.(check string)
    "rules ready"
    "DashboardGateApprovalRulesReady"
    (rules_res |> member "__typename" |> to_string);
  let rules = rules_res |> member "rules" |> to_list in
  Alcotest.(check int) "two rules" 2 (List.length rules);
  let tools = List.map (fun r -> r |> member "toolName" |> to_string) rules in
  Alcotest.(check bool) "contains tool_a" true (List.mem "tool_a" tools);
  Alcotest.(check bool) "contains tool_b" true (List.mem "tool_b" tools);
  (* Corrupt always_allowed.json -> DashboardGateApprovalRulesUnavailable without base_path leak. *)
  let rules_path = Keeper_gate_path.always_allowed ~base_path in
  (match Fs_compat.save_file_atomic rules_path "{corrupt" with
   | Ok () -> ()
   | Error err -> Alcotest.fail err);
  let unavail =
    exec_ok ~config query
    |> member "data"
    |> member "dashboardGate"
    |> member "approvalRules"
  in
  Alcotest.(check string)
    "rules unavailable"
    "DashboardGateApprovalRulesUnavailable"
    (unavail |> member "__typename" |> to_string);
  assert_no_host_path
    ~base_path
    "rules error"
    (unavail |> member "error" |> to_string)
;;

(* 5. Recent resolved pagination, bounds clamping, and corrupt audit sanitization. *)
let test_recent_resolved_paging_and_clamping () =
  with_workspace @@ fun ~base_path ~config ->
  let now = Unix.gettimeofday () in
  let write_resolved ~id ~offset ~decision extra_fields =
    ignore
      (Audit.record_resolved
         ~base_path
         ~attempt:Audit.First_resolved_append
         ~resolved_at:(now -. offset)
         ~id
         ~keeper_name:"gate-fixture-keeper"
         ~tool_name:"masc_deploy"
         ~turn_id:10
         ~task_id:"task-9"
         ~goal_id:"goal-2"
         ~actor:"operator-1"
         ~decision_source:Rules_types.Human_operator
         ~decision
         ~summary_status:Rules_types.Summary_not_requested
         ~exact_attempt:Rules_types.Exact_unbound
         ~extra_fields
         ()
       : Audit.resolved_receipt)
  in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-a" ~absolute_turn:10 in
  let operation_id = Keeper_operation_id.of_string "op-a" |> Result.get_ok in
  let origin = Keeper_approval_origin.direct_operation ~operation_id ~turn_ref in
  write_resolved ~id:"ap-old" ~offset:30.0 ~decision:Rules_types.Decision.Approve [];
  write_resolved ~id:"ap-mid" ~offset:20.0 ~decision:(Rules_types.Decision.Reject "needs review")
    ["origin", Keeper_approval_origin.to_yojson origin];
  write_resolved ~id:"ap-new" ~offset:10.0 ~decision:Rules_types.Decision.Approve [];
  let query_for ~limit ~window =
    Printf.sprintf
      {|{
        dashboardGate(limit: %d, windowMinutes: %d) {
          recentResolved {
            __typename
            ... on DashboardGateRecentResolvedReady {
              items {
                approvalId
                event
                keeperName
                toolName
                decision
                decisionKind
                decisionReason
                resolvedAt
                turnId
                turnRef
                taskId
                goalId
                actor
                decisionSource
                summaryStatus { __typename }
                exactAttempt { __typename }
              }
              page {
                returned
                matched
                limit
                windowMinutes
                truncated
                scanExhausted
              }
            }
            ... on DashboardGateRecentResolvedUnavailable {
              stage
              error
            }
          }
        }
      }|}
      limit
      window
  in
  let open Yojson.Safe.Util in
  let res =
    exec_ok ~config (query_for ~limit:2 ~window:60)
    |> member "data"
    |> member "dashboardGate"
    |> member "recentResolved"
  in
  Alcotest.(check string)
    "resolved ready"
    "DashboardGateRecentResolvedReady"
    (res |> member "__typename" |> to_string);
  let items = res |> member "items" |> to_list in
  Alcotest.(check (list string))
    "newest-first limited to 2"
    [ "ap-new"; "ap-mid" ]
    (List.map (fun r -> r |> member "approvalId" |> to_string) items);
  let second = List.nth items 1 in
  Alcotest.(check (list (option string))) "a matching counter cannot invent a missing trace"
    [None; Some (Ids.Turn_ref.to_string turn_ref)]
    (List.map (fun item -> item |> member "turnRef" |> to_string_option) items);
  let scoped reference = Printf.sprintf
    {|{ dashboardGate(limit: 1, forTurn: { keeperName: "gate-fixture-keeper", turnRef: "%s" }) {
      recentResolved { ... on DashboardGateRecentResolvedReady {
        items { approvalId } page { matched truncated }
      } }
    } }|} reference
  in
  let selected = scoped (Ids.Turn_ref.to_string turn_ref) in
  let exact = exec_ok ~config selected |> member "data" |> member "dashboardGate" |> member "recentResolved" in
  Alcotest.(check (list string)) "turn filter precedes the one-row limit"
    ["ap-mid"] (exact |> member "items" |> to_list |> List.map (fun item -> item |> member "approvalId" |> to_string));
  Alcotest.(check int) "other turns do not count" 1 (exact |> member "page" |> member "matched" |> to_int);
  Alcotest.(check bool) "other turns do not truncate" false
    (exact |> member "page" |> member "truncated" |> to_bool);
  Alcotest.(check bool) "unreadable Keeper is refused" true
    (errors_of (exec_raw ~config ~reads_keeper:(Fun.const false) selected) <> []);
  Alcotest.(check bool) "a malformed turn cannot widen the read" true
    (errors_of (exec_raw ~config (scoped "broken")) <> []);
  Alcotest.(check string) "decisionKind REJECT" "REJECT" (second |> member "decisionKind" |> to_string);
  Alcotest.(check string) "decisionReason" "needs review" (second |> member "decisionReason" |> to_string);
  Alcotest.(check string) "decisionSource" "HUMAN_OPERATOR" (second |> member "decisionSource" |> to_string);
  let page = res |> member "page" in
  Alcotest.(check int) "page.returned" 2 (page |> member "returned" |> to_int);
  Alcotest.(check int) "page.matched" 3 (page |> member "matched" |> to_int);
  Alcotest.(check int) "page.limit" 2 (page |> member "limit" |> to_int);
  Alcotest.(check int) "page.windowMinutes" 60 (page |> member "windowMinutes" |> to_int);
  Alcotest.(check bool) "page.truncated" true (page |> member "truncated" |> to_bool);
  Alcotest.(check bool) "page.scanExhausted" false (page |> member "scanExhausted" |> to_bool);
  (* Out-of-bounds clamping matches REST bounds [1..200] and [5..10080]. *)
  let low_page =
    exec_ok ~config (query_for ~limit:0 ~window:1)
    |> member "data"
    |> member "dashboardGate"
    |> member "recentResolved"
    |> member "page"
  in
  Alcotest.(check int) "min limit clamped to 1" 1 (low_page |> member "limit" |> to_int);
  Alcotest.(check int) "min window clamped to 5" 5 (low_page |> member "windowMinutes" |> to_int);
  let high_page =
    exec_ok ~config (query_for ~limit:9999 ~window:99999)
    |> member "data"
    |> member "dashboardGate"
    |> member "recentResolved"
    |> member "page"
  in
  Alcotest.(check int) "max limit clamped to 200" 200 (high_page |> member "limit" |> to_int);
  Alcotest.(check int) "max window clamped to 10080" 10080 (high_page |> member "windowMinutes" |> to_int);
  let recent ~reads_keeper =
    exec_ok ~config ~reads_keeper (query_for ~limit:5 ~window:60)
    |> member "data"
    |> member "dashboardGate"
    |> member "recentResolved"
  in
  let hidden = recent ~reads_keeper:(Fun.const false) in
  Alcotest.(check int)
    "no decisions returned when every Keeper is hidden"
    0
    (hidden |> member "items" |> to_list |> List.length);
  Alcotest.(check int)
    "a healthy audit with no visible Keepers has no matches"
    0
    (hidden |> member "page" |> member "matched" |> to_int);
  (* Malformed audit line -> DashboardGateRecentResolvedUnavailable without host path leak. *)
  let location =
    Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Audit_approvals)
  in
  let today_path =
    (Dated_jsonl.Store.dated_path location ~ts:now).Dated_jsonl.Store.path
  in
  Fs_compat.mkdir_p (Filename.dirname today_path);
  let oc = open_out_gen [ Open_append; Open_creat; Open_text ] 0o644 today_path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc "{malformed-jsonl\n");
  let check_corrupt ~reads_keeper =
    let corrupt = recent ~reads_keeper in
    Alcotest.(check string)
      "corrupt audit typename"
      "DashboardGateRecentResolvedUnavailable"
      (corrupt |> member "__typename" |> to_string);
    Alcotest.(check string)
      "corrupt audit stage"
      "LIST_RECENT_RESOLVED"
      (corrupt |> member "stage" |> to_string);
    assert_no_host_path
      ~base_path
      "corrupt audit error"
      (corrupt |> member "error" |> to_string)
  in
  check_corrupt ~reads_keeper:(Fun.const true);
  check_corrupt ~reads_keeper:(Fun.const false)
;;

(* 6. A decision is in the very next answer. *)
let test_a_decision_is_in_the_next_answer () =
  with_workspace @@ fun ~base_path ~config ->
  let query =
    "{ dashboardGate(limit: 10, windowMinutes: 60) { recentResolved { __typename ... on DashboardGateRecentResolvedReady { items { approvalId } } } } }"
  in
  let decided () =
    let open Yojson.Safe.Util in
    exec_ok ~config query
    |> member "data"
    |> member "dashboardGate"
    |> member "recentResolved"
    |> member "items"
    |> to_list
    |> List.map (fun r -> r |> member "approvalId" |> to_string)
  in
  Alcotest.(check (list string)) "nothing decided yet" [] (decided ());
  Alcotest.(check (list string)) "asked again" [] (decided ());
  let now = Unix.gettimeofday () in
  ignore
    (Audit.record_resolved
       ~base_path
       ~attempt:Audit.First_resolved_append
       ~resolved_at:now
       ~id:"ap-live-write"
       ~keeper_name:"gate-fixture-keeper"
       ~tool_name:"masc_write"
       ~decision_source:Rules_types.Human_operator
       ~decision:Rules_types.Decision.Approve
       ~summary_status:Rules_types.Summary_not_requested
       ~exact_attempt:Rules_types.Exact_unbound
       ~extra_fields:[]
       ()
     : Audit.resolved_receipt);
  Alcotest.(check (list string)) "the decision is there" [ "ap-live-write" ] (decided ())
;;

let graphql_pool_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.equal "Graphql_api.execute" (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* A row masks its input and prints it when a field asks for it, and the modes,
   the rules and the history come from files. All of it is one job on a worker,
   for a caller that may decide and for one that may only read. *)
let test_the_queue_is_answered_on_a_worker () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Keeper_approval_queue_result.install_error_to_string error));
  (match
     Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
       ~keeper_name:"mine-keeper" ~tool_name:"migrates" ~call_summary:None
       ~input:(`Assoc [ "db_password", `String "fake one"; "command", `String "migrate" ])
       ~base_path ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string error));
  let answer caller =
    exec_ok ~config ~caller ~reads_keeper:(String.equal "mine-keeper")
      {|{ dashboardGate {
            approvalQueue { ... on DashboardGateApprovalQueueReady {
              items { toolName inputJson inputMasked originalInputJson inputPreview } } }
            recentResolved { ... on DashboardGateRecentResolvedReady {
              items { keeperName } page { returned matched } } }
            approvalRules { ... on DashboardGateApprovalRulesReady { rules { keeperName } } }
            hitl { gateMode { __typename } judgeLane { __typename } }
          } }|}
    |> Yojson.Safe.to_string
  in
  let callers =
    [ "decides", Masc_test_deps.operator_caller (); "reads", worker_caller () ]
  in
  let expected = List.map (fun (_, caller) -> answer caller) callers in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  List.iter2
    (fun (who, caller) expected ->
       let jobs = graphql_pool_jobs () in
       Alcotest.(check string) (who ^ ": a worker gives the same answer") expected
         (answer caller);
       Alcotest.(check int) (who ^ ": in one job") 1 (graphql_pool_jobs () - jobs))
    callers expected
;;

let () =
  Alcotest.run
    "Graphql_dashboard_gate"
    [ ( "dashboardGate"
      , [ Alcotest.test_case
            "authz allows Worker, denies Player and narrowed without CanReadState"
            `Quick
            test_authz_allows_worker_denies_player_and_narrowed
        ; Alcotest.test_case "a reader sees the rows of the Keepers it may read" `Quick
            test_a_reader_sees_its_own_keepers_rows
        ; Alcotest.test_case
            "RBAC Keeper visibility and Admin PAT scoping across approvalQueue, recentResolved, and approvalRules"
            `Quick
            test_rbac_keeper_visibility_and_pat_scoping
        ; Alcotest.test_case "only one that may decide gets the original input" `Quick
            test_only_a_decider_gets_the_original_input
        ; Alcotest.test_case "the queue is answered on a worker" `Quick
            test_the_queue_is_answered_on_a_worker
        ; Alcotest.test_case
            "modes, invalidation, invalid mode sanitization, and judge lane"
            `Quick
            test_modes_and_judge_lane
        ; Alcotest.test_case
            "pending queue full projection and unavailable sanitization"
            `Quick
            test_pending_queue_and_unavailable
        ; Alcotest.test_case "a handed-over row says who asks" `Quick
            test_a_handed_over_row_says_who_asks
        ; Alcotest.test_case
            "approval rules sorting and corrupt rules sanitization"
            `Quick
            test_approval_rules_and_unavailable
        ; Alcotest.test_case
            "recent resolved paging, bounds clamping, and corrupt audit sanitization"
            `Quick
            test_recent_resolved_paging_and_clamping
        ; Alcotest.test_case
            "a decision is in the next answer"
            `Quick
            test_a_decision_is_in_the_next_answer
        ] )
    ]
;;
