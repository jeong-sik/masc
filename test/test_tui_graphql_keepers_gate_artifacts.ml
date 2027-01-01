(** End-to-end TUI GraphQL contract tests for [Query.keeperTurns],
    [Query.dashboardGate], [Query.publishedArtifacts], and
    [Query.publishedArtifact].

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_keeper_turns.keepers_turns_path], [Wire_gate.gate_path],
    [Wire_artifacts.published_artifacts_path], and
    [Wire_artifacts.published_artifact_detail_path] against live
    [Graphql_api.handle_query_http] and decodes the server's JSON responses
    through the TUI ATD decoders. *)

open Masc
module Audit = Keeper_approval.Audit
module Rules_types = Keeper_approval_queue_rules_types
module A = Published_artifact
module S = Published_artifact_store
module Wire_keeper_turns = Masc_tui_protocol.Wire_keeper_turns
module Wire_gate = Masc_tui_protocol.Wire_gate
module Wire_artifacts = Masc_tui_protocol.Wire_artifacts
module Turns_query = Masc_tui_protocol.Keeper_turns_graphql_query
module Gate_query = Masc_tui_protocol.Dashboard_gate_graphql_query
module Artifacts_query = Masc_tui_protocol.Published_artifacts_graphql_query
module Artifact_query = Masc_tui_protocol.Published_artifact_graphql_query

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_kga_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let with_pending_confirm_read_result value f =
  let previous = Atomic.get Workspace_hooks.operator_pending_confirm_read_result_fn in
  Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn (fun _ -> value);
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn previous)
    f

let with_workspace f =
  Config_dir_resolver.reset ();
  Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  Audit.For_testing.reset_store ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None : string);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      Keeper_runtime.reset_test_state base_path;
      Keeper_approval_queue.For_testing.reset_runtime_state ();
      Audit.For_testing.reset_store ();
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> f ~base_path ~config)

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let exec_get_path ~config ?(caller = Masc_test_deps.operator_caller ())
    ?reads_keeper ?observer_instance_id ?(legacy = false) path =
  Alcotest.(check bool)
    "GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool)
    "GET path fits 7500B URL budget" true
    (String.length path <= 7500);
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let operation_name = Uri.get_query_param uri "operationName" in
  let variables_json =
    Option.map Yojson.Safe.from_string (Uri.get_query_param uri "variables")
  in
  let sources = Masc_test_graphql.sources ?reads_keeper ?observer_instance_id () in
  let sources =
    if legacy then sources
    else
      { sources with include_addon_start_wait =
          Server_routes_http_pages.accepts_addon_start_wait (Httpun.Request.create `GET path) }
  in
  let resp =
    Graphql_api.handle_query_http ~config ~caller ~sources
      ~allow_mutations:false ?operation_name ?variables_json ~query ()
    |> Masc_test_graphql.response_of_http
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let is_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false

let contains_name ~name text =
  let n = String.length name and len = String.length text in
  let rec at i =
    i + n <= len
    && ((String.equal (String.sub text i n) name
         && (i = 0 || not (is_name_char text.[i - 1]))
         && (i + n = len || not (is_name_char text.[i + n])))
        || at (i + 1))
  in
  n > 0 && at 0

let test_generated_queries_and_get_paths () =
  List.iter
    (fun (label, query) ->
      Alcotest.(check bool)
        (label ^ " selects zero bare id fields on non-Node types")
        false (contains_name ~name:"id" query))
    [ ("keeperTurns", Turns_query.query)
    ; ("dashboardGate", Gate_query.query)
    ; ("publishedArtifacts", Artifacts_query.query)
    ; ("publishedArtifact", Artifact_query.query)
    ];
  let detail_latest =
    Wire_artifacts.published_artifact_detail_path ~id:"art-1" ()
  in
  let detail_nonpos =
    Wire_artifacts.published_artifact_detail_path ~id:"art-1" ~revision:0 ()
  in
  let detail_rev2 =
    Wire_artifacts.published_artifact_detail_path ~id:"art-1" ~revision:2 ()
  in
  Alcotest.(check string) "non-positive revision omits revision variable"
    detail_latest detail_nonpos;
  Alcotest.(check bool) "positive revision differs from latest" true
    (not (String.equal detail_latest detail_rev2));
  List.iter
    (fun (label, path) ->
      Alcotest.(check bool) (label ^ " uses /graphql?query=") true
        (String.starts_with ~prefix:"/graphql?query=" path);
      Alcotest.(check bool) (label ^ " fits 7500B URL budget") true
        (String.length path <= 7500))
    [ ("keepers_turns_path", Wire_keeper_turns.keepers_turns_path)
    ; ("gate_path", Wire_gate.gate_path)
    ; ("published_artifacts_path", Wire_artifacts.published_artifacts_path)
    ; ("published_artifact_detail_path (latest)", detail_latest)
    ; ("published_artifact_detail_path (rev 2)", detail_rev2)
    ]

let seed_persisted_keeper ~base_path ~config name =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  write_file path
    "[keeper]\n\
     activation_mode = \"manual\"\n\
     sandbox_profile = \"docker\"\n\
     sandbox_image = \"base\"\n\
     instructions = \"Test keeper.\"\n";
  let meta =
    ok_or_fail ("meta fixture " ^ name)
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String name) ]))
  in
  ok_or_fail ("replace_snapshot " ^ name)
    (Keeper_meta_store.replace_snapshot config meta)

(* One real Owner, one idle peer. Exercise both generations of the HTTP
   route with the TUI's actual document and decode the whole snapshot. *)
let check_preparation_versions ~base_path ~config =
  let keeper_name = "alpha" in
  let owner = match Keeper_owner_registry.get ~base_path ~keeper_name with
    | Ok owner -> owner
    | Error e -> Alcotest.fail (Keeper_owner_registry.lookup_error_to_string e)
  in
  let current = Wire_keeper_turns.keepers_turns_path in
  let original = Turns_query.get_path in
  let read ?legacy path =
    let open Wire_keeper_turns in
    exec_get_path ~config ~reads_keeper:(fun _ -> true) ?legacy path
    |> Wire_keeper_turns.decode_keeper_turns |> ok_or_fail "decode both Keepers"
    |> function
    | [ { keeper_name = "alpha"; state = Turn_active { preview = Some p; _ }; _ };
        { keeper_name = "beta"; state = Turn_idle; _ } ] ->
      Alcotest.(check bool) "visible preparing activity" true
        (equal_turn_preview_activity p.activity Preview_preparing);
      Option.map (fun (prep : Wire_keeper_turns.turn_preparation) -> prep.phase) p.preparation
    | _ -> Alcotest.fail "waiting or idle Keeper is missing"
  in
  let inspect phase f =
    let writer = Keeper_turn_preview.reset ~base_path ~keeper_name ~execution_scope:None
        ~turn_ref:None ~now:1. ~redaction:Keeper_secret_redaction.empty in
    Keeper_turn_preview.with_preparation ~writer:(Some writer) ~turn_ref:None ~phase f
  in
  let run () =
    let wait = inspect Addon_start_wait (fun () ->
      read original, read ~legacy:true current, read current,
      read (current ^ "&keeperTurnPreparation=other")) in
    let step = inspect Context_preparation (fun () -> read original, read current) in
    wait, step
  in
  let open Wire_keeper_turns in
  match Keeper_owner.run_autonomous_turn owner run with
  | Ok (`Ran ((old_reader, old_route, detail, conflict), (a, b))) ->
    Alcotest.(check bool) "old readers, old servers and duplicate options retain the basic activity"
      true (Option.is_none old_reader && Option.is_none old_route && Option.is_none conflict);
    Alcotest.(check bool) "only a capable reader and server return the wait" true
      (Option.equal equal_turn_preparation_phase detail (Some Prep_addon_start_wait));
    Alcotest.(check bool) "ordinary preparations stay visible on both paths" true
      (Option.equal equal_turn_preparation_phase a (Some Prep_context)
       && Option.equal equal_turn_preparation_phase b a)
  | Ok (`Busy _ | `Interrupted) | Error _ -> Alcotest.fail "could not hold a turn"

let test_keeper_turns_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  seed_persisted_keeper ~base_path ~config "alpha";
  seed_persisted_keeper ~base_path ~config "beta";
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  (* Before owners are installed: visible keeper decodes as Turn_unavailable
     and reads_keeper filters unreadable keepers. *)
  let before_json =
    exec_get_path ~config ~reads_keeper:(fun k -> String.equal k "alpha")
      ~observer_instance_id:"inst-tui-turns.7" Wire_keeper_turns.keepers_turns_path
  in
  Alcotest.(check (option string)) "observerInstanceId decoded"
    (Some "inst-tui-turns.7")
    (Wire_keeper_turns.keeper_turns_observer_instance_id before_json);
  (match ok_or_fail "decode_keeper_turns before owners"
           (Wire_keeper_turns.decode_keeper_turns before_json)
   with
   | [ { keeper_name = "alpha"; chat_control_token = None; state = Wire_keeper_turns.Turn_unavailable detail } ] ->
       Alcotest.(check bool) "unavailable detail non-empty" true
         (String.length (String.trim detail) > 0)
   | _ -> Alcotest.fail "expected single Turn_unavailable row for alpha");
  (* After owners are installed: both keepers decode as Turn_idle with tokens. *)
  Eio.Switch.run @@ fun sw ->
  (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok count -> Alcotest.(check int) "installed 2 owners" 2 count
   | Error err ->
       Alcotest.fail (Keeper_owner_registry.install_error_to_string err));
  let after_json =
    exec_get_path ~config ~reads_keeper:(fun _ -> true)
      ~observer_instance_id:"inst-tui-turns.8" Wire_keeper_turns.keepers_turns_path
  in
  let rows =
    ok_or_fail "decode_keeper_turns after owners"
      (Wire_keeper_turns.decode_keeper_turns after_json)
  in
  Alcotest.(check (list string)) "sorted keeper names" [ "alpha"; "beta" ]
    (List.map (fun (r : Wire_keeper_turns.keeper_turn_row) -> r.keeper_name) rows);
  List.iter
    (fun (r : Wire_keeper_turns.keeper_turn_row) ->
      Alcotest.(check bool) (r.keeper_name ^ " has chat_control_token") true
        (Option.is_some r.chat_control_token);
      match r.state with
      | Wire_keeper_turns.Turn_idle -> ()
      | Wire_keeper_turns.Turn_active _ | Wire_keeper_turns.Turn_unavailable _ ->
          Alcotest.failf "expected Turn_idle for %s" r.keeper_name)
    rows;
  check_preparation_versions ~base_path ~config;
  (* Player caller without CanReadState fails closed. *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ())
      ~reads_keeper:(fun _ -> true) Wire_keeper_turns.keepers_turns_path
  in
  ignore (expect_err "player denied keeperTurns" (Wire_keeper_turns.decode_keeper_turns denied_json))

let test_dashboard_gate_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error err ->
       Alcotest.fail (Keeper_approval_queue_result.install_error_to_string err));
  let op_id = ok_or_fail "op_id" (Keeper_operation_id.of_string "op-tui-gate-1") in
  let turn_ref =
    match Ids.Turn_ref.of_string "trace-tui#3" with
    | Some tr -> tr
    | None -> Alcotest.fail "invalid turn_ref fixture"
  in
  let origin = Keeper_approval_origin.direct_operation ~operation_id:op_id ~turn_ref in
  let continuation_channel =
    ok_or_fail "continuation_channel"
      (Keeper_continuation_channel.dashboard ~thread_id:"thread-tui-1")
  in
  let submitted =
    match
      Keeper_approval_queue.submit_pending
        ~keeper_name:"gate-tui-keeper"
        ~tool_name:"masc_git_push"
        ~input:(`Assoc [ ("branch", `String "feat/tui-test") ])
        ~call_summary:(Some "Push feat/tui-test")
        ~base_path
        ~turn_id:3
        ~origin
        ~task_id:"task-99"
        ~goal_id:"goal-11"
        ~continuation_channel
        ()
    with
    | Ok sub -> sub
    | Error err ->
        Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string err)
  in
  ignore
    (ok_or_fail "set gate mode"
       (Keeper_gate_mode.set config ~actor:"op" Keeper_gate_mode.Auto_judge));
  let json = exec_get_path ~config ~reads_keeper:(Fun.const true) Wire_gate.gate_path in
  let snap = ok_or_fail "decode_gate_snapshot" (Wire_gate.decode_gate_snapshot json) in
  Alcotest.(check (option string)) "no pending_error" None snap.pending_error;
  Alcotest.(check int) "1 pending item" 1 (List.length snap.pending);
  let p0 = List.hd snap.pending in
  Alcotest.(check string) "approval id"
    submitted.Keeper_approval_queue_result.approval_id p0.id;
  Alcotest.(check string) "keeper" "gate-tui-keeper" p0.keeper;
  Alcotest.(check string) "tool_name" "masc_git_push" p0.tool_name;
  Alcotest.(check string) "phase" "queued" p0.phase;
  (* Retry metadata reconstructed from GraphQL unions must parse back through
     the authoritative server decoders used by POST /api/v1/dashboard/gate/retry. *)
  Alcotest.(check int) "1 retry_meta entry" 1 (List.length snap.retry_meta);
  let rm = List.hd snap.retry_meta in
  Alcotest.(check string) "retry_meta id" p0.id rm.id;
  ignore
    (ok_or_fail "exact_attempt roundtrip"
       (Rules_types.exact_attempt_state_of_yojson_with_error rm.exact_attempt));
  ignore
    (ok_or_fail "summary_attempt_disposition roundtrip"
       (Rules_types.summary_attempt_disposition_of_yojson_with_error
          rm.summary_attempt_disposition));
  (* An operator waits for the judge only while it is at work. *)
  let summary () =
    let json = exec_get_path ~config ~reads_keeper:(Fun.const true) Wire_gate.gate_path in
    let snap = ok_or_fail "decode_gate_snapshot" (Wire_gate.decode_gate_snapshot json) in
    match snap.retry_meta with
    | [ meta ] -> meta.summary
    | rows -> Alcotest.failf "expected one waiting call, got %d" (List.length rows)
  in
  Alcotest.(check bool) "the judge was not asked" true
    (rm.summary = Wire_gate.Summary_not_requested);
  (match Keeper_approval_queue.mark_summary_pending ~id:p0.id with
   | Ok marked -> Alcotest.(check bool) "the judge took the call" true marked
   | Error err ->
       Alcotest.fail (Keeper_approval_queue_result.summary_transition_error_to_string err));
  Alcotest.(check bool) "the judge is at work" true (summary () = Wire_gate.Summary_pending);
  (match
     Keeper_approval_queue.retire_summary_owner ~base_path
       ~keeper_name:"gate-tui-keeper" ~reason:"the Keeper stopped"
   with
   | Ok ids -> Alcotest.(check (list string)) "the judge gave the call up" [ p0.id ] ids
   | Error err ->
       Alcotest.fail
         (Keeper_approval_queue_result.summary_owner_retirement_error_to_string err));
  Alcotest.(check bool) "the judge failed, and why" true
    (summary () = Wire_gate.Summary_failed (Some "the Keeper stopped"));
  (match snap.hitl with
   | Some h ->
       Alcotest.(check bool) "gate_mode = Auto_judge" true
         (h.gate_mode.mode = Wire_gate.Gate_auto_judge);
       Alcotest.(check bool) "gate_mode configured" true h.gate_mode.configured;
       Alcotest.(check string) "auto judge without a lane is unavailable"
         "unavailable" h.gate_mode.state
   | None -> Alcotest.fail "expected hitl status in GraphQL dashboardGate");
  (* Player caller without CanReadState fails closed. *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ()) ~reads_keeper:(Fun.const true)
      Wire_gate.gate_path
  in
  ignore (expect_err "player denied dashboardGate" (Wire_gate.decode_gate_snapshot denied_json))

(* A review is stored under an operation of its own. The terminal lists the
   tools whose calls the reviews hold, before and after the answer. *)
let test_dashboard_gate_names_held_tools () =
  with_workspace @@ fun ~base_path ~config ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error err ->
       Alcotest.fail (Keeper_approval_queue_result.install_error_to_string err));
  let hold tool =
    match
      Keeper_approval_queue.submit_pending ~keeper_name:"gate-tui-keeper"
        ~tool_name:Keeper_gate_types.(scoped_review_operation Judge_first)
        ~input:(`Assoc [ (Keeper_gate_types.held_tool_key, `String tool) ])
        ~call_summary:None ~base_path ~origin:Keeper_approval_origin.unavailable ()
    with
    | Ok (submission : Keeper_approval_queue_result.pending_submission) ->
        submission.approval_id
    | Error err ->
        Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string err)
  in
  let answered = hold "WebFetch" in
  (match
     Keeper_approval_queue.resolve_with_policy ~base_path ~id:answered
       ~decision:Rules_types.Decision.Approve ~source:Rules_types.Auto_judge
       ~created_by:"auto_judge:run" ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Keeper_approval_queue.resolve_error_to_string err));
  let waiting = hold "WebSearch" in
  let snap =
    ok_or_fail "decode_gate_snapshot"
      (Wire_gate.decode_gate_snapshot
         (exec_get_path ~config ~reads_keeper:(Fun.const true) Wire_gate.gate_path))
  in
  let rows = Alcotest.(list (pair string string)) in
  Alcotest.check rows "the call that waits" [ (waiting, "WebSearch") ]
    (List.map (fun (row : Wire_gate.gate_pending) -> (row.id, row.tool_name)) snap.pending);
  Alcotest.check rows "the call that was answered" [ (answered, "WebFetch") ]
    (List.map
       (fun (row : Wire_gate.gate_resolved_row) -> (row.id, row.tool))
       snap.recent_resolved)

let publish_fixture ~base_path ?id ?expected_revision ~format ~title ~summary content =
  let update =
    match (id, expected_revision) with
    | None, None -> []
    | Some id, Some rev ->
        [ ("id", `String id); ("expected_revision", `Int rev) ]
    | Some _, None | None, Some _ ->
        Alcotest.fail "publish_fixture requires id and expected_revision together"
  in
  let req =
    ok_or_fail "request_of_json"
      (A.request_of_json
         (`Assoc
            (update
             @ [ ("title", `String title)
               ; ("summary", `String summary)
               ; ("format", `String format)
               ; ("content", `String content)
               ; ("task_id", `String "task-42")
               ; ("goal_id", `String "goal-7")
               ])))
  in
  match S.publish ~base_path ~author:"keeper-doc" req with
  | Ok v -> v
  | Error err -> Alcotest.failf "publish %s: %s" title (S.error_message err)

let test_published_artifacts_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let v1, _ =
    publish_fixture ~base_path ~format:"markdown" ~title:"Sprint Brief"
      ~summary:"Draft v1" "# Sprint v1\n"
  in
  let id = v1.A.id in
  let _, _ =
    publish_fixture ~base_path ~id ~expected_revision:1 ~format:"markdown"
      ~title:"Sprint Brief v2" ~summary:"Final v2" "# Sprint v2\n"
  in
  (match S.set_shared ~base_path ~id ~shared:true with
   | Ok true -> ()
   | Ok false -> Alcotest.fail "expected set_shared true"
   | Error err -> Alcotest.fail (S.error_message err));
  (* 1. List read via Query.publishedArtifacts *)
  let list_json = exec_get_path ~config Wire_artifacts.published_artifacts_path in
  let entries =
    ok_or_fail "decode_artifacts_list"
      (Wire_artifacts.decode_artifacts_list list_json)
  in
  Alcotest.(check int) "1 listed artifact" 1 (List.length entries);
  let e0 = List.hd entries in
  Alcotest.(check string) "listed id" id e0.id;
  Alcotest.(check int) "listed revision = 2" 2 e0.revision;
  Alcotest.(check string) "listed title" "Sprint Brief v2" e0.title;
  Alcotest.(check string) "listed summary" "Final v2" e0.summary;
  Alcotest.(check string) "listed author" "keeper-doc" e0.author;
  Alcotest.(check string) "listed mime" "text/markdown" e0.body.mime;
  (* 2. Latest detail read via Query.publishedArtifact *)
  let origin = "https://reports.example.test:9443" in
  let detail_json =
    Masc_test_deps.with_http_base_url (Some origin) @@ fun () ->
    exec_get_path ~config (Wire_artifacts.published_artifact_detail_path ~id ())
  in
  let detail =
    ok_or_fail "decode_published_artifact_detail latest"
      (Wire_artifacts.decode_published_artifact_detail detail_json)
  in
  Alcotest.(check string) "latest content" "# Sprint v2\n" detail.content;
  Alcotest.(check int) "2 revisions" 2 (List.length detail.revisions);
  (match detail.sharing with
   | Some { access = Wire_artifacts.Shared_at url; version } ->
       Alcotest.(check int) "version of the shared link" 1 version;
       Alcotest.(check string) "terminal receives the configured anonymous view"
         (origin ^ "/shared/artifacts/" ^ id) (url :> string)
   | Some { access = (Private | Shared_without_address); _ } | None ->
       Alcotest.fail "expected a shared link from the server");
  (* 3. Pinned revision 1 read via Query.publishedArtifact(revision: 1) *)
  let rev1_json =
    exec_get_path ~config
      (Wire_artifacts.published_artifact_detail_path ~id ~revision:1 ())
  in
  let rev1 =
    ok_or_fail "decode_published_artifact_detail rev 1"
      (Wire_artifacts.decode_published_artifact_detail rev1_json)
  in
  Alcotest.(check int) "pinned revision = 1" 1 rev1.artifact.revision;
  Alcotest.(check string) "rev 1 content" "# Sprint v1\n" rev1.content;
  (* 4. Missing artifact union arm fails closed *)
  let missing_json =
    exec_get_path ~config
      (Wire_artifacts.published_artifact_detail_path
         ~id:"artifact-00000000000000000000000000000000" ())
  in
  ignore
    (expect_err "missing artifact decodes as Error"
       (Wire_artifacts.decode_published_artifact_detail missing_json));
  (* 5. Player caller denied on both list and detail *)
  let denied_list =
    exec_get_path ~config ~caller:(player_caller ())
      Wire_artifacts.published_artifacts_path
  in
  ignore
    (expect_err "player denied publishedArtifacts"
       (Wire_artifacts.decode_artifacts_list denied_list));
  let denied_detail =
    exec_get_path ~config ~caller:(player_caller ())
      (Wire_artifacts.published_artifact_detail_path ~id ())
  in
  ignore
    (expect_err "player denied publishedArtifact"
       (Wire_artifacts.decode_published_artifact_detail denied_detail))

let () =
  Alcotest.run "tui_graphql_keepers_gate_artifacts"
    [ ( "contract"
      , [ Alcotest.test_case "generated queries, URL budgets, and 0 bare id" `Quick
            test_generated_queries_and_get_paths
        ; Alcotest.test_case "keeperTurns GET /graphql roundtrip" `Quick
            test_keeper_turns_roundtrip
        ; Alcotest.test_case "dashboardGate GET /graphql roundtrip" `Quick
            test_dashboard_gate_roundtrip
        ; Alcotest.test_case "dashboardGate names the tools that reviews hold" `Quick
            test_dashboard_gate_names_held_tools
        ; Alcotest.test_case "publishedArtifacts + publishedArtifact GET /graphql roundtrip" `Quick
            test_published_artifacts_roundtrip
        ] )
    ]
