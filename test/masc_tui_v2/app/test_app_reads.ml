open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app
open Test_app_fixture

let with_loopback_executor ?stream_capacity ~respond run =
  let exchange ~meth ~path ~request_body:_ = Some (respond ~meth ~path) in
  with_loopback_exchange ?stream_capacity ~exchange run

(* The editor is a script. Given the form alone, it also rewrites the Keeper
   file, as the server may while an editor is open. Given a draft beside the
   form, it copies the draft. *)
let test_keeper_toml_changed_under_the_editor_is_kept () =
  let tmp = make_temp_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) @@ fun () ->
  let target = Cmd.Edit_keeper_toml "alpha" in
  let keeper_path =
    Option.get (Terminal_handoff.editor_file_path ~base_path:tmp target)
  in
  let script = Filename.concat tmp "editor.sh" in
  let draft_copy = Filename.concat tmp "draft" in
  let write path text =
    Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)
  in
  let read path = In_channel.with_open_bin path In_channel.input_all in
  Fs_compat.mkdir_p (Filename.dirname keeper_path);
  write keeper_path "opened";
  write script
    (Printf.sprintf
       {|if [ -z "$2" ]
then printf 'from the server' > %s; printf 'my draft' > "$1"
else cp "$2" %s; printf 'both' > "$1"
fi
|}
       (Filename.quote keeper_path) (Filename.quote draft_copy));
  let editor = Option.value (Sys.getenv_opt "EDITOR") ~default:"" in
  Unix.putenv "EDITOR" ("sh " ^ Filename.quote script);
  Fun.protect ~finally:(fun () -> Unix.putenv "EDITOR" editor) @@ fun () ->
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 503, `Null)
  @@ fun _clock _bus exec ->
  let exec =
    {
      exec with
      Executor_state.cli =
        { exec.Executor_state.cli with Cli_args.base_path = Ok tmp };
    }
  in
  let edit () =
    Cmd_executor.execute exec (Cmd.Open_editor_escape_hatch target)
  in
  edit ();
  Alcotest.(check string) "the change made while the editor was open stays"
    "from the server" (read keeper_path);
  edit ();
  Alcotest.(check string) "the next launch brings the draft" "my draft"
    (read draft_copy);
  Alcotest.(check string) "and the text saved there is written" "both"
    (read keeper_path)

let test_rocq_refresh_keeps_the_request_generation () =
  let module Wire_verification = Masc_tui_protocol.Wire_verification in
  let first, started = Eio.Promise.create () in
  let wait, release = Eio.Promise.create () in
  let followup, next = Eio.Promise.create () in
  let waiting, finish = Eio.Promise.create () in
  let sent = ref false in
  let respond ~meth ~path =
    Alcotest.(check string) "verification request" "GET" meth;
    Alcotest.(check string) "query from the protocol" Wire_verification.verification_rocq_path path;
    (if !sent then (Eio.Promise.resolve next (); Eio.Promise.await waiting)
     else (sent := true; Eio.Promise.resolve started (); Eio.Promise.await wait));
    200, Yojson.Safe.from_string
      {|{"data":{"verificationRocq":{"generatedAt":"2026-12-01T00:00:00Z",
        "status":"UNAVAILABLE","problem":"NO_REGISTRY","suites":[],
        "verifiedAt":null,"prover":null,"ocaml":null,"inputsSha256":null}}}|}
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let epoch = (Model.initial ~auth_session:Rbac.admin_session ()).epoch in
  let fetch generation =
    Cmd_executor.execute exec
      (Cmd.Http_get { epoch; req = Cmd.Get_verification_rocq { generation } })
  in
  let rec received () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; received ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply {
          reply = Msg.Reply_verification_rocq { generation; result = Ok {
            rocq = Wire_verification.Rocq.Unavailable NO_REGISTRY; _ } }; _ }) ] -> generation
    | _ -> Alcotest.fail "expected one typed verification observation"
  in
  fetch 1;
  Eio.Promise.await first;
  fetch 2;
  Eio.Promise.resolve release ();
  Eio.Promise.await followup;
  Alcotest.(check int) "first response keeps its original generation" 1 (received ());
  Eio.Promise.resolve finish ();
  Alcotest.(check int) "queued refresh carries its own generation" 2 (received ())

let test_artifact_store_outages_are_retryable () =
  let answer = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !answer)
  @@ fun clock bus exec ->
  let rec next_error () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_error ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_artifacts { result = Error e; _ }; _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_artifact_detail { result = Error e; _ }; _ }) ] ->
        e
    | _ -> Alcotest.fail "expected an artifact read error"
  in
  let check label req body retry =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    Alcotest.(check bool) label retry (Msg.http_error_retryable (next_error ()))
  in
  let list = Cmd.Get_artifacts { generation = 0 } in
  let detail = Cmd.Get_artifact_detail { id = "report"; revision = Some 1 } in
  check "unavailable list" list
    {|{"data":{"publishedArtifacts":{"__typename":"PublishedArtifactsUnavailable","message":"busy"}}}|} true;
  check "unavailable detail" detail
    {|{"data":{"publishedArtifact":{"__typename":"PublishedArtifactUnavailable","message":"busy"}}}|} true;
  check "missing revision" detail
    {|{"data":{"publishedArtifact":{"__typename":"PublishedArtifactNotFound","artifactId":"report"}}}|} false;
  check "malformed list" list
    {|{"data":{"publishedArtifacts":{"__typename":"PublishedArtifactsUnavailable"}}}|} false;
  check "forbidden" detail
    {|{"errors":[{"message":"denied","extensions":{"code":"FORBIDDEN"}}]}|} false

let test_memory_journal_read_errors_are_retryable () =
  let answer = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !answer)
  @@ fun clock bus exec ->
  let rec next_error () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_error ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_keeper_memory_journal { result = Error e; _ }; _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_keeper_memory_activity { result = Error e; _ }; _ }) ] ->
        e
    | _ -> Alcotest.fail "expected a memory journal/activity read error"
  in
  let check_read_error label req body =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    let err = next_error () in
    Alcotest.(check bool) (label ^ " maps to HTTP 500") true
      (match err with
       | Msg.Http_error { status = 500; _ } -> true
       | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
       | Msg.Decode_error _ ->
           false);
    Alcotest.(check bool) (label ^ " is retryable") true
      (Msg.http_error_retryable err)
  in
  let check_non_retryable label req body =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    Alcotest.(check bool) (label ^ " is not retryable") false
      (Msg.http_error_retryable (next_error ()))
  in
  let journal = Cmd.Get_keeper_memory_journal { keeper = "alpha"; limit = Some 50 } in
  let activity = Cmd.Get_keeper_memory_activity { keeper = "alpha"; limit = 50 } in
  let read_err =
    {|{"data":{"keeperMemoryJournal":{"__typename":"KeeperMemoryJournalReadError","keeper":"alpha","readError":"disk busy"}}}|}
  in
  check_read_error "journal read error" journal read_err;
  check_read_error "activity read error" activity read_err;
  check_non_retryable "malformed journal" journal
    {|{"data":{"keeperMemoryJournal":{"__typename":"KeeperMemoryJournalReadError"}}}|};
  check_non_retryable "missing activity" activity
    {|{"data":{"keeperMemoryJournal":{"__typename":"KeeperMemoryJournalSnapshot","keeper":"alpha","returned":0,"undecodableLines":0,"activity":null}}}|};
  check_non_retryable "forbidden journal" journal
    {|{"errors":[{"message":"denied","extensions":{"code":"FORBIDDEN"}}]}|}

let test_lane_addons_and_declaration_graphql_error_policy () =
  let answer = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !answer)
  @@ fun clock bus exec ->
  let rec next_error () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_error ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_lane_addons (Error e); _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_addon_history (Error e); _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_lane_addon_declaration { result = Error e; _ }; _ }) ] ->
        e
    | _ -> Alcotest.fail "expected a lane addons or declaration read error"
  in
  let check_status label req body expected_status retry =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    let err = next_error () in
    Alcotest.(check bool) (label ^ " status") true
      (match err with
       | Msg.Http_error { status; _ } -> status = expected_status
       | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
           false);
    Alcotest.(check bool) (label ^ " retryable") retry
      (Msg.http_error_retryable err)
  in
  let unavailable =
    {|{"data":{"laneAddons":{"__typename":"LaneAddonsUnavailable","detail":"runtime busy"}}}|}
  in
  check_status "laneAddons unavailable" Cmd.Get_lane_addons unavailable 503 true;
  check_status "addonHistory unavailable" Cmd.Get_addon_history unavailable 503 true;
  let decl_req =
    Cmd.Get_lane_addon_declaration
      { source_path = ".masc/config/addons/demo.toml"; read_id = 1 }
  in
  let decl_err code =
    Printf.sprintf
      {|{"data":{"laneAddonDeclaration":{"__typename":"LaneAddonDeclarationError","code":"%s","message":"err"}}}|}
      code
  in
  check_status "declaration IO_ERROR" decl_req (decl_err "IO_ERROR") 500 true;
  check_status "declaration NOT_FOUND" decl_req (decl_err "NOT_FOUND") 404 false;
  check_status "declaration INVALID_REQUEST" decl_req (decl_err "INVALID_REQUEST") 400 false;
  check_status "declaration INVALID_DECLARATION" decl_req (decl_err "INVALID_DECLARATION") 400 false;
  check_status "declaration REVISION_CONFLICT" decl_req (decl_err "REVISION_CONFLICT") 409 false;
  answer := Yojson.Safe.from_string {|{"data":{"laneAddonDeclaration":{"__typename":"LaneAddonDeclarationError"}}}|};
  Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req = decl_req });
  Alcotest.(check bool) "malformed declaration is not retryable" false
    (Msg.http_error_retryable (next_error ()))

let test_global_search_graphql_error_retryability () =
  let module W = Masc_tui_protocol.Wire_global_search in
  let answer = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !answer)
  @@ fun clock bus exec ->
  let rec next_reply () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_reply ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_global_search { result; _ }; _ }) ] ->
        result
    | _ -> Alcotest.fail "expected Reply_global_search"
  in
  let req =
    Cmd.Get_global_search
      {
        scope = W.Filter_all;
        query = "aurora";
        limit_per_bucket = 8;
        generation = 1;
      }
  in
  let run body =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    next_reply ()
  in
  (match
     run
       {|{"errors":[{"message":"search backend unavailable","extensions":{"code":"UNAVAILABLE"}}],"data":null}|}
   with
  | Error (Msg.Http_error { status = 503; _ } as err) ->
      Alcotest.(check bool) "UNAVAILABLE maps to retryable HTTP 503" true
        (Msg.http_error_retryable err)
  | Ok _ | Error _ -> Alcotest.fail "expected HTTP 503 for UNAVAILABLE");
  (match
     run {|{"errors":[{"message":"denied","extensions":{"code":"FORBIDDEN"}}],"data":null}|}
   with
  | Error (Msg.Http_error { status = 403; _ } as err) ->
      Alcotest.(check bool) "FORBIDDEN maps to non-retryable HTTP 403" false
        (Msg.http_error_retryable err)
  | Ok _ | Error _ -> Alcotest.fail "expected HTTP 403 for FORBIDDEN");
  (match run {|{"errors":[{"message":"query must not be blank"}],"data":null}|} with
  | Error (Msg.Http_error { status = 400; _ } as err) ->
      Alcotest.(check bool) "validation error maps to non-retryable HTTP 400" false
        (Msg.http_error_retryable err)
  | Ok _ | Error _ -> Alcotest.fail "expected HTTP 400 for validation error");
  (match run {|{"data":{"globalSearch":{"query":"aurora"}}}|} with
  | Error (Msg.Decode_error _ as err) ->
      Alcotest.(check bool) "malformed payload maps to non-retryable Decode_error" false
        (Msg.http_error_retryable err)
  | Ok _ | Error _ -> Alcotest.fail "expected Decode_error for malformed payload");
  match
    run
      {|{"data":{"globalSearch":{"query":"aurora","limitPerBucket":8,"scopes":["FILES"],"totalHitCount":0,"buckets":[{"scope":"FILES","status":"UNSEARCHED","hitCount":0,"truncated":false,"searchedRootCount":0,"unsearchedSandboxCount":1,"hits":[]}],"degradedBuckets":[],"unsearchedSandboxes":[{"keeper":"vm-1","backend":"MICRO_VM","reason":"STOPPED_VM_NOT_BOOTED","message":"not booted"}]}}}|}
  with
  | Ok res ->
      Alcotest.(check string) "query decoded" "aurora" res.W.query;
      Alcotest.(check int) "unsearched sandbox preserved" 1
        (List.length res.W.unsearched_sandboxes)
  | Error err ->
      Alcotest.fail ("expected Ok globalSearch: " ^ Msg.http_error_detail err)
let test_artifact_list_respects_invalidation_during_read () =
  let module Wire_artifacts = Masc_tui_protocol.Wire_artifacts in
  let first, first_started = Eio.Promise.create () in
  let release_first, finish_first = Eio.Promise.create () in
  let second, second_started = Eio.Promise.create () in
  let release_second, finish_second = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth ~path =
    Alcotest.(check string) "artifact GET" "GET" meth;
    Alcotest.(check string) "artifact list endpoint" Wire_artifacts.published_artifacts_path path;
    incr calls;
    let revision = !calls in
    (match revision with
    | 1 -> Eio.Promise.resolve first_started (); Eio.Promise.await release_first
    | 2 -> Eio.Promise.resolve second_started (); Eio.Promise.await release_second
    | _ -> Alcotest.fail "unexpected additional artifact list read");
    200, Yojson.Safe.from_string (Printf.sprintf
      {|{"data":{"publishedArtifacts":{"__typename":"PublishedArtifactsListing",
         "publishedArtifacts":[{"artifactId":"report","latestRevision":{"revision":%d,"title":"Report","summary":"Draft",
         "author":"test","createdAt":"1970-01-01T00:00:01Z",
         "body":{"sha256":"abc","bytes":3,"mime":"text/plain"}}}]}}}|}
      revision)
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let reads cmds =
    List.filter (function
      | Cmd.Http_get { req; _ } -> String.equal (Cmd.get_request_path req) Wire_artifacts.published_artifacts_path
      | _ -> false) cmds
  in
  let dispatch cmds =
    match reads cmds with
    | [ cmd ] -> Cmd_executor.execute exec cmd
    | _ -> Alcotest.fail "expected one artifact list read"
  in
  let rec next_reply () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_reply ()
    | [ Ui_bus.Snapshot (_, (Msg.Http_reply { reply = Msg.Reply_artifacts _; _ } as msg)) ] -> msg
    | _ -> Alcotest.fail "expected one artifact list reply"
  in
  let now = Clock.Mono.zero in
  let switch m ws = Update.execute_action ~now m (Masc_tui_keymap.Keymap.Switch_workspace ws) in
  let changed (m : Model.t) =
    let change = Masc_tui_protocol.Wire_observer.Observation_changed
      { topic = `Published_artifacts; scope = `Workspace } in
    let event = Msg.Sse_observer_delivery
      { cursor = None; decoded = Masc_tui_protocol.Wire_observer.Event change } in
    Update.step ~now m (Msg.Sse_event { epoch = m.epoch; event })
  in
  let list_state (m : Model.t) =
    match m.knowledge.artifacts with
    | Observed.Value { data = [ (row : Wire_artifacts.artifact_entry) ]; _ } as obs ->
        Some (row.revision, Observed.is_stale obs)
    | _ -> None
  in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let initial = { initial with
    knowledge = Knowledge_store.set_tab Nav.Knowledge_artifacts initial.knowledge } in
  let visible, cmd = switch initial Nav.Knowledge in
  dispatch cmd;
  Eio.Promise.await first;
  let away, _ = switch visible Nav.Work in
  let away, idle = changed away in
  let visible, corrective = changed visible in
  dispatch corrective;
  Eio.Promise.resolve finish_first ();
  let prior = next_reply () in
  let visible, _ = Update.step ~now visible prior in
  let away, _ = Update.step ~now away prior in
  let reopened, reopen = switch away Nav.Knowledge in
  Eio.Promise.await second;
  Eio.Promise.resolve finish_second ();
  let current = next_reply () in
  let fresh, _ = Update.step ~now reopened current in
  let late, _ = Update.step ~now fresh prior in
  let next_workspace, _ = Update.step ~now initial (Msg.Server_start_result (Ok ())) in
  let fenced, _ = Update.step ~now next_workspace current in
  Alcotest.(check int) "off-view change does not fetch" 0 (List.length (reads idle));
  Alcotest.(check int) "reopening requests the invalidated list" 1 (List.length (reads reopen));
  let check = Alcotest.(check (option (pair int bool))) in
  check "pre-change reply stays stale on screen" (Some (1, true)) (list_state visible);
  check "pre-change reply stays stale off screen" (Some (1, true)) (list_state away);
  check "post-change read settles fresh" (Some (2, false)) (list_state fresh);
  check "late prior reply preserves the fresh list" (Some (2, false)) (list_state late);
  check "a workspace change rejects the entire old read" None (list_state fenced)

(* The transport decodes the percent-escapes that may travel raw in a request
   target, so the wire form of a GraphQL GET differs from
   [Cmd.get_request_path]. Compare request targets after decoding. *)
let percent_decoded s =
  let len = String.length s in
  let buf = Buffer.create len in
  let hex c =
    match c with
    | '0' .. '9' -> Some (Char.code c - Char.code '0')
    | 'a' .. 'f' -> Some (10 + Char.code c - Char.code 'a')
    | 'A' .. 'F' -> Some (10 + Char.code c - Char.code 'A')
    | _ -> None
  in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else if i + 2 < len && s.[i] = '%' then (
      match hex s.[i + 1], hex s.[i + 2] with
      | Some hi, Some lo ->
        Buffer.add_char buf (Char.chr ((hi lsl 4) lor lo));
        loop (i + 3)
      | _ ->
        Buffer.add_char buf s.[i];
        loop (i + 1))
    else (
      Buffer.add_char buf s.[i];
      loop (i + 1))
  in
  loop 0

let test_tool_series_receipts_share_stream_order () =
  let daily = Cmd.Get_tool_series Tool_usage.daily in
  let weekly = Tool_usage.cycle Tool_usage.empty in
  let named = Option.get (Tool_usage.for_tool weekly "tool_execute") in
  let summary = Cmd.Get_tool_series named in
  let day_path = Cmd.get_request_path daily and summary_path = Cmd.get_request_path summary in
  let decoded_day_path = percent_decoded day_path
  and decoded_summary_path = percent_decoded summary_path in
  Alcotest.(check string) "Pulse and the daily aggregate issue the same GET"
    day_path (Cmd.get_request_path (Cmd.Get_tool_series (Tool_usage.selected Tool_usage.empty)));
  Alcotest.(check string) "the inspected tool and period reach the query"
    (Masc_tui_protocol.Wire_tool_series.path ~bucket:`Day ~since_hours:168 ~tool:"tool_execute" ())
    summary_path;
  let first, first_arrived = Eio.Promise.create () and second, second_arrived = Eio.Promise.create () in
  let release_daily, finish_daily = Eio.Promise.create () and release_summary, finish_summary = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth ~path:received =
    Alcotest.(check string) "GET" "GET" meth;
    incr calls;
    let generation = !calls in
    (match generation with
     | 1 -> Eio.Promise.resolve first_arrived (); Eio.Promise.await release_daily
     | 2 -> Eio.Promise.resolve second_arrived (); Eio.Promise.await release_summary
     | _ -> ());
    let generated_at = `Float (Float.of_int generation) in
    let decoded_received = percent_decoded received in
    if String.equal decoded_received decoded_day_path
       || String.equal decoded_received decoded_summary_path then
      (200, `Assoc [ "data", `Assoc [ "toolSeries", `Assoc [
        "generatedAt", generated_at;
        "total", `Assoc [
          "callCount", `Int 0;
          "failureCount", `Int 0;
          "failureClasses", `Assoc [
            "dependencyUnavailable", `Int 0;
            "policyRejection", `Int 0;
            "runtimeFailure", `Int 0;
            "workflowRejection", `Int 0;
            "operatorCancelled", `Int 0;
          ];
          "failureUnclassifiedCount", `Int 0;
          "deferredCount", `Int 0;
          "p50Ms", `Null;
          "p95Ms", `Null;
        ];
        "buckets", `List [`Assoc [ "start", `Float 0.; "callCount", `Int 0; "failureCount", `Int 0;
                                   "deferredCount", `Int 0; "p95Ms", `Null ]] ] ] ])
    else Alcotest.failf "unexpected request %s" received in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let get req = Cmd_executor.execute exec (Cmd.Http_get {epoch = Epoch.initial; req}) in
  let rec wait_for_publications n =
    let stats = Ui_bus.stats bus in
    if stats.queued_stream_events + stats.queued_snapshots + stats.total_coalesced_snapshots < n then
      (Eio.Time.sleep clock 0.001; wait_for_publications n) in
  get daily; Eio.Promise.await first;
  get summary; Eio.Promise.await second;
  List.iter get [daily; daily; summary; summary];
  Eio.Promise.resolve finish_daily (); wait_for_publications 2;
  Eio.Promise.resolve finish_summary (); wait_for_publications 4;
  Alcotest.(check int) "one original and one follow-up per query" 4 !calls;
  let replies = Ui_bus.drain bus |> List.filter_map (function
    | Ui_bus.Stream_event (Msg.Http_reply {reply = Msg.Reply_tool_series {result = Ok s; _}; _}) ->
      Some (Option.value ~default:"all" s.tool_filter, s.series.generated_at_unix)
    | _ -> None) in
  Alcotest.(check (list (pair string (float 0.)))) "deliver originals and follow-ups in order before one UI drain"
    ["all", 1.; "all", 3.; "tool_execute", 2.; "tool_execute", 4.] replies

let test_planning_retains_completed_tasks_across_refresh () =
  let module Wire_tasks = Masc_tui_protocol.Wire_tasks in
  let module Wire_goals = Masc_tui_protocol.Wire_goals in
  let first_started, start_first = Eio.Promise.create () in
  let first_released, release_first = Eio.Promise.create () in
  let second_started, start_second = Eio.Promise.create () in
  let second_released, release_second = Eio.Promise.create () in
  let planning_calls = ref 0 in
  let execution_calls = ref 0 in
  let respond ~meth ~path =
    Alcotest.(check string) "request method" "GET" meth;
    if String.equal path (Cmd.get_request_path Cmd.Get_planning) then begin
      incr planning_calls;
      let id = Printf.sprintf "g-%d" !planning_calls in
      let module Pg_t = Masc_tui_protocol.Planning_graphql_t in
      let module Pg_j = Masc_tui_protocol.Planning_graphql_j in
      let module Pg_norm = Masc_tui_protocol.Planning_graphql_normalize in
      let root : Pg_t.query_root =
        {
          Pg_t.planning =
            Pg_t.PlanningSnapshot
              {
                Pg_t.goals =
                  [
                    {
                      Pg_t.id = "node-" ^ id;
                      goal_id = id;
                      criterion_revision = "rev-1";
                      measurement = Pg_t.GoalMeasurementNotRecorded { criterion_revision = "rev-1" };
                      title = "Goal";
                      measure =
                        Pg_t.GoalDoneWhenMeasure
                          { Pg_t.condition = "One task" };
                      procedure = "Read the task";
                      due_date = None;
                      priority = 1;
                      phase = { Pg_t.kind = Pg_t.EXECUTING; resume_phase = None };
                      last_review_note = None;
                      last_review_at = None;
                      created_at = "2026-11-20T00:00:00Z";
                      updated_at = "2026-11-20T00:00:00Z";
                      criterion_review =
                        Pg_t.GoalCriterionReviewUnchecked
                          { Pg_t.unchecked = true };
                      verification =
                        Pg_t.GoalVerificationRecord
                          { Pg_t.completion =
                              Pg_t.GoalCompletionIdle { Pg_t.idle = true } };
                    };
                  ];
                task_backlog =
                  {
                    Pg_t.todo = 1;
                    claimed = 0;
                    in_progress = 0;
                    awaiting_verification = 0;
                    done_count = 0;
                    cancelled = 0;
                  };
              };
        }
      in
      ( 200
      , Pg_j.string_of_query_root root
        |> Yojson.Safe.from_string
        |> Pg_norm.wrap_graphql_data )
    end
    else if String.equal path Wire_tasks.execution_tasks_path then begin
      incr execution_calls;
      if !execution_calls = 1 then begin
        Eio.Promise.resolve start_first ();
        Eio.Promise.await first_released;
        let module Tg_t = Masc_tui_protocol.Tasks_graphql_t in
        let module Tg_j = Masc_tui_protocol.Tasks_graphql_j in
        let module Tg_norm = Masc_tui_protocol.Planning_graphql_normalize in
        let root : Tg_t.query_root =
          {
            Tg_t.tasks =
              Tg_t.TasksSnapshot
                {
                  Tg_t.current_tasks =
                    [
                      {
                        Tg_t.task_id = "t-1";
                        title = "Task";
                        description = "";
                        priority = 1;
                        created_at = "2026-11-20T00:00:00Z";
                        last_transition_at = "2026-11-20T00:00:00Z";
                        goal_id = Some "g-1";
                        contract = None;
                        lifecycle = Tg_t.TaskTodo { Tg_t.todo = true };
                        unanswered_rejection = None;
                      };
                    ];
                };
            goals = Tg_t.GoalsSnapshot { Tg_t.goals = [] };
          }
        in
        ( 200
        , Tg_j.string_of_query_root root
          |> Yojson.Safe.from_string
          |> Tg_norm.wrap_graphql_data )
      end
      else begin
        Eio.Promise.resolve start_second ();
        Eio.Promise.await second_released;
        503, Yojson.Safe.from_string {|{"error":"Execution unavailable"}|}
      end
    end
    else Alcotest.failf "unexpected read %s" path
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let model = ref (Model.initial ~auth_session:Rbac.admin_session ()) in
  let terminal_reads = ref 0 in
  let get () =
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_planning })
  in
  let drain () =
    let apply msg = model := fst (Update.step ~now:(Clock.Mono.now ()) !model msg) in
    Ui_bus.drain bus
    |> List.iter (function
           | Ui_bus.Snapshot (_, msg) | Ui_bus.Stream_event msg ->
               (match msg with
               | Msg.Http_reply { reply = Msg.Reply_planning _; _ } ->
                   incr terminal_reads
               | _ -> ()) [@warning "-4"];
               apply msg
           | Ui_bus.Stream_gap _ -> ())
  in
  let goals () =
    Work_store.goals (!model).work |> List.map (fun (goal : Wire_goals.goal) -> goal.id)
  in
  let tasks () =
    Work_store.tasks (!model).work |> List.map (fun (task : Wire_tasks.task) -> task.id)
  in
  get ();
  Eio.Promise.await first_started;
  drain ();
  Alcotest.(check (list string)) "Goals arrive before the delayed Execution" ["g-1"] (goals ());
  get ();
  Eio.Promise.resolve release_first ();
  Eio.Promise.await second_started;
  drain ();
  Alcotest.(check (list string)) "the next Goals read survives the same drain" ["g-2"] (goals ());
  Alcotest.(check (list string)) "the previous terminal Task success survives" ["t-1"] (tasks ());
  (* RFC #55665 3.2: a re-read with no notice keeps the answer's freshness
     and records the call that is out. *)
  Alcotest.(check bool) "the previous Task stays as it was while the next Tasks call is out" true
    (match (!model).work.planning with
     | Observed.Value
         { freshness = Observed.Fresh; reading = Observed.Reading _; data = _; observed_at = _ } ->
         true
     | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
     | Observed.Failed _ ->
         false);
  Eio.Promise.resolve release_second ();
  let rec await_failure () =
    drain ();
    if !terminal_reads < 2 then begin
      Eio.Time.sleep clock 0.001;
      await_failure ()
    end
  in
  await_failure ();
  Alcotest.(check (list string)) "failed refresh retains the last Task read" ["t-1"] (tasks ());
  Alcotest.(check bool) "the failed refresh marks the Task stale and keeps the failure" true
    (match (!model).work.planning with
     | Observed.Value
         { freshness = Observed.Stale; reading = Observed.Read_failed _; data = _; observed_at = _ } ->
         true
     | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
     | Observed.Failed _ ->
         false);
  Alcotest.(check (list string)) "failed Execution leaves latest Goals intact" ["g-2"] (goals ())

let settle_sandbox_after_late_reply ~req ~current_response (model : Model.t) =
  let first, started = Eio.Promise.create () in
  let release, finish = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth ~path =
    Alcotest.(check string) "sandbox GET" "GET" meth;
    Alcotest.(check string) "sandbox path" (Cmd.get_request_path req) path;
    incr calls;
    if !calls = 1 then begin
      Eio.Promise.resolve started ();
      Eio.Promise.await release;
      503, `Assoc ["error", `String "old workspace"]
    end else current_response
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let old = Epoch.initial and current = Epoch.next Epoch.initial in
  let get epoch = Cmd_executor.execute exec (Cmd.Http_get { epoch; req }) in
  let rec published n =
    let stats = Ui_bus.stats bus in
    if stats.queued_snapshots + stats.total_coalesced_snapshots < n then
      (Eio.Time.sleep clock 0.001; published n)
  in
  get old;
  Eio.Promise.await first;
  get current;
  published 1;
  Eio.Promise.resolve finish ();
  published 2;
  List.fold_left (fun m -> function
    | Ui_bus.Snapshot (_, msg) -> fst (Update.step ~now:Clock.Mono.zero m msg)
    | Ui_bus.Stream_event _ | Ui_bus.Stream_gap _ -> m)
    { model with epoch = current } (Ui_bus.drain bus)

let sandbox_outcome ~requested ~returned typename =
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let now = Clock.Mono.zero in
  let infra = Infra_store.request_keeper_sandbox ~now ~keeper:requested model.infra in
  let body =
    `Assoc [
      "data", `Assoc [
        "keeperSandbox", `Assoc [
          "__typename", `String typename;
          "keeper", `String returned;
          "message", `String "fixture";
        ];
      ];
    ]
  in
  let settled =
    settle_sandbox_after_late_reply ~req:(Cmd.Get_keeper_sandbox { keeper = requested })
      ~current_response:(200, body) { model with infra }
  in
  let read = Infra_store.keeper_sandbox_read_for ~keeper:requested settled.infra in
  Alcotest.(check bool) "request settled" true (Option.is_none read.pending);
  read.observation

let test_sandbox_probe_responses () =
  let open Masc_tui_protocol.Wire_sandbox_probe in
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let request target =
    Cmd.Post_sandbox_probe { target; expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" } }
  in
  let named = request (Keeper "alpha") and all = request Fleet in
  Alcotest.(check string) "no named POST to a fleet-only server"
    "/api/v1/infra/sandboxes/keeper-probe" (Cmd.post_request_path named);
  let sent = Cmd.post_request_body named in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "named measurement" "alpha" (sent |> member "keeper" |> to_string);
  Alcotest.(check string) "capture the selected workspace" "/repo/.masc"
    (sent |> member "expected_workspace" |> member "masc_root" |> to_string);
  Alcotest.(check string) "explicit full refresh" "all"
    (Cmd.post_request_body all |> member "scope" |> to_string);
  let envelope data =
    `Assoc ["schema_version", `Int 1; "instance_id", `String "instance";
            "generated_at_unix", `Float 101.; "data", `Assoc data]
  in
  let measured keeper = envelope [ "keeper", `String keeper; "status", `String "observed";
                                   "measured_at_unix", `Float 100. ] in
  let inventory started = envelope [ "scope", `String "all"; "accepted", `Bool true;
                                     "refresh_started", `Bool started ] in
  Test_app_writes.with_writes (fun post ->
    let reply, _, _ = post m named (measured "alpha") in
    Alcotest.(check bool) "keeper and measurement time survive the write" true
      (match reply with
       | Msg.Reply_sandbox_probe (Ok (Keeper_observed { keeper = "alpha"; measured_at })) ->
           Float.equal measured_at 100.
       | _ -> false);
    List.iter (fun response ->
      let _, next, reads = post m named response in
      Alcotest.(check bool) "no expansion of a missing or mismatched observation" true
        (not (Cmd.reads Cmd.Get_sandboxes reads)
         && Option.exists (fun (toast : Model.toast) -> toast.level = Model.Toast_warning) next.toast))
      [ `Assoc ["ok", `Bool true]; measured "another"; inventory true;
        envelope ["keeper", `String "alpha"; "status", `String "observed"] ]);
  Test_app_writes.with_writes ~status:202 (fun post ->
    List.iter (fun (body, expected) ->
      let reply, _, commands = post m all body in
      Alcotest.(check bool) "distinguish starting a measurement from joining a running one" true
        (Cmd.reads Cmd.Get_sandboxes commands && match reply with
         | Msg.Reply_sandbox_probe (Ok receipt) -> receipt = expected
         | _ -> false))
      [inventory true, Fleet_started; inventory false, Fleet_in_progress])

let test_keeper_sandbox_typed_outcomes () =
  let read = sandbox_outcome ~requested:"alpha" ~returned:"alpha" in
  Alcotest.(check bool) "Pending leaves the first observation open for a retry"
    true (read "KeeperSandboxPending" = Observed.unreported);
  Alcotest.(check bool) "NotFound confirms absence until invalidated"
    true (read "KeeperSandboxNotFound" = Observed.absent);
  List.iter
    (fun (typename, retryable) ->
      match read typename with
      | Observed.Failed failure ->
          Alcotest.(check bool) typename retryable failure.retryable
      | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          Alcotest.failf "%s did not report its failure" typename)
    [ "KeeperSandboxInvalidName", false; "KeeperSandboxUnavailable", true ];
  List.iter
    (fun typename ->
      match sandbox_outcome ~requested:"alpha" ~returned:"beta" typename with
      | Observed.Failed _ -> ()
      | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          Alcotest.failf "%s settled another Keeper's observation" typename)
    [ "KeeperSandboxPending"; "KeeperSandboxNotFound" ]

let test_keeper_sandbox_current_epoch_survives_late_reply () =
  let keeper = "alpha" and model = Model.initial ~auth_session:Rbac.admin_session () in
  let pending = { model with infra = Infra_store.request_keeper_sandbox ~now:Clock.Mono.zero ~keeper model.infra } in
  let zero_metrics =
    `Assoc
      [ "__typename", `String "SandboxToolMeasurement"; "coverage", `String "ALL_RECORDED"
      ; "stats", `Assoc
          [ "callCount", `Int 0; "failureCount", `Int 0; "deferredCount", `Int 0
          ; "failureUnclassifiedCount", `Int 0
          ; "p50Ms", `Null; "p95Ms", `Null; "maxMs", `Null
          ; ( "failureClasses"
            , `Assoc
                [ "dependencyUnavailable", `Int 0; "runtimeFailure", `Int 0
                ; "policyRejection", `Int 0; "workflowRejection", `Int 0
                ; "operatorCancelled", `Int 0 ] )
          ]
      ]
  in
  let body =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keeperSandbox"
              , `Assoc
                  [ "__typename", `String "KeeperSandboxFound"
                  ; "keeper", `String keeper
                  ; "probeState", `Null
                  ; ( "sandbox"
                    , `Assoc
                        [ "__typename", `String "SandboxSshUnboundKeeper"
                        ; "keeper", `String keeper
                        ; "backend", `String "remote_ssh"
                        ; "bindingState", `String "UNBOUND"
                        ; "remoteEndpoint", `Null
                        ; "toolMetrics24h", zero_metrics
                        ] )
                  ] )
            ] )
      ]
  in
  let settled = settle_sandbox_after_late_reply ~req:(Cmd.Get_keeper_sandbox { keeper }) ~current_response:(200, body) pending in
  let read = Infra_store.keeper_sandbox_read_for ~keeper settled.infra in
  Alcotest.(check bool) "the late old failure cannot strand the new read" true
    (Option.is_none read.pending
     && Option.exists (fun (detail : Masc_tui_protocol.Wire_infra.keeper_sandbox_response) ->
         String.equal detail.keeper keeper) (Observed.to_option read.observation))

let test_fleet_sandbox_current_denial_survives_late_reply () =
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let now = Clock.Mono.zero in
  let infra = Infra_store.apply_sandboxes ~observed_at:now
      (Tui_sandbox_fixture.fleet ["previous"]) model.infra in
  Alcotest.(check (option int)) "previous fleet row is present" (Some 1)
    (Option.map (fun (snapshot : Masc_tui_protocol.Wire_infra.sandboxes_snapshot) ->
         snapshot.docker_keepers_count) (Infra_store.sandbox_snapshot infra));
  let settled = settle_sandbox_after_late_reply ~req:Cmd.Get_sandboxes
      ~current_response:(403, `Assoc ["error", `String "current access denied"]) { model with infra } in
  Alcotest.(check bool) "current fleet denial clears the last inspected rows" true
    (match settled.infra.sandboxes with
     | Observed.Failed { retryable; _ } -> not retryable
     | Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Unreported -> false)

let test_roster_replies_survive_an_older_epoch_finishing_last () =
  let older_read, accept_older = Eio.Promise.create () in
  let finish_older, release_older = Eio.Promise.create () in
  let calls = ref 0 in
  let req = Cmd.Get_keepers_roster in
  let respond ~meth ~path =
    Alcotest.(check string) "method" "GET" meth;
    Alcotest.(check string) "roster path" (Cmd.get_request_path req) path;
    incr calls;
    let total = !calls in
    if total = 1 then begin
      Eio.Promise.resolve accept_older ();
      Eio.Promise.await finish_older
    end;
    200,
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keepers"
              , `Assoc
                  [ "observerInstanceId", `String "obs-1"
                  ; "members", `List []
                  ; "total", `Int total
                  ; "truncated", `Bool false
                  ; "name", `Null
                  ; "candle", `Null
                  ] )
            ] )
      ]
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let older = Epoch.initial in
  let current = Epoch.next older in
  let read epoch = Cmd_executor.execute exec (Cmd.Http_get { epoch; req }) in
  let rec wait_for_publications n =
    let stats = Ui_bus.stats bus in
    if stats.queued_snapshots + stats.total_coalesced_snapshots < n then begin
      Eio.Time.sleep clock 0.001;
      wait_for_publications n
    end
  in
  read older;
  Eio.Promise.await older_read;
  read current;
  wait_for_publications 1;
  Eio.Promise.resolve release_older ();
  wait_for_publications 2;
  let replies = Ui_bus.drain bus |> List.filter_map (function
    | Ui_bus.Snapshot (_, Msg.Http_reply { epoch;
        reply = Msg.Reply_keepers_roster { result = Ok (_, Some extras, _); _ } }) ->
        Some (Epoch.to_int epoch, extras.roster_total)
    | _ -> None) in
  Alcotest.(check (list (pair int (option int)))) "roster and extras keep their epoch"
    [ Epoch.to_int older, Some 1; Epoch.to_int current, Some 2 ]
    (List.sort Stdlib.compare replies)

let test_queue_drawer_walks_all_http_pages () =
  let alpha = "alpha" and beta = "beta" and stalled = "stalled" in
  let start keeper = "/api/v1/keepers/" ^ keeper ^ "/chat/operations?state=queued" in
  let after keeper sequence = start keeper ^ "&after_sequence=" ^ string_of_int sequence in
  let operation prefix number sequence =
    `Assoc ["operation_id", `String (Printf.sprintf "%s-%d" prefix number);
            "sequence", `String (string_of_int sequence); "state", `String "Queued";
            "input", `Assoc ["message", `String "queued input"]] in
  let page ?(running_batch = `Null) rows =
    `Assoc ["schema", `String "masc.keeper_chat_operations.list.v1"; "state", `String "Queued";
            "operations", `List rows; "running_batch", running_batch] in
  let running_batch = `Assoc ["execution_id", `String "alpha-batch"; "member_count", `Int 2] in
  let first_page = List.init 100 (fun n -> operation alpha (n + 1) (n + 1)) in
  (* Operation 2 moves to the tail after the first page was read. *)
  let next_page = [operation alpha 101 101; operation alpha 102 102; operation alpha 103 103;
                   operation alpha 2 104] in
  let expected_first = List.init 100 (fun i -> Printf.sprintf "alpha-%d" (i + 1)) in
  let expected_all =
    List.filter ((<>) "alpha-2") expected_first @ ["alpha-101"; "alpha-102"; "alpha-103"; "alpha-2"] in
  let beta_size = 5_001 in
  let rec beta_pages_from sequence =
    let path = if sequence = 0 then start beta else after beta sequence in
    let count = min 100 (beta_size - sequence) in
    if count = 0 then [path, page []]
    else
      let rows = List.init count (fun i ->
        let n = sequence + i + 1 in operation beta n n) in
      (path, page rows) :: beta_pages_from (sequence + count) in
  let beta_pages = beta_pages_from 0 in
  let expected_beta = List.init beta_size (fun i -> Printf.sprintf "beta-%d" (i + 1)) in
  let seen = ref [] and alpha_reads = ref 0 in
  let held, hold = Eio.Promise.create () and release, resume = Eio.Promise.create () in
  let respond ~meth ~path =
    if meth <> "GET" then Alcotest.failf "unexpected HTTP method %s" meth;
    seen := path :: !seen;
    if path = start alpha then (incr alpha_reads; 200, page ~running_batch first_page)
    else if path = after alpha 100 then
      (match !alpha_reads with
       | 1 -> 503, `Assoc []
       | 2 -> Eio.Promise.resolve hold (); Eio.Promise.await release; 503, `Assoc []
       | _ -> 200, page next_page)
    else if path = after alpha 104 then 200, page []
    else if path = start stalled || path = after stalled 1 then
      200, page [operation stalled 1 1]
    else match List.assoc_opt path beta_pages with
      | Some body -> 200, body
      | None -> Alcotest.failf "unexpected queue path %s" path in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let model = ref (Model.initial ~auth_session:Rbac.admin_session ()) in
  let dispatch keeper action =
    let m = { !model with drafts = Drafts.set_active_keeper keeper !model.drafts } in
    let next, cmds = Update.execute_action ~now:(Clock.Mono.now ()) m action in
    model := next;
    match List.filter (function Cmd.Http_get { req = Cmd.Get_chat_queue { keeper = k }; _ } ->
               String.equal k keeper | _ -> false) cmds with
    | [cmd] -> Cmd_executor.execute exec cmd
    | _ -> Alcotest.fail "expected the drawer to issue one queue read" in
  let rec await_reply keeper accept =
    let found = List.fold_left (fun found -> function
      | Ui_bus.Snapshot (_, (Msg.Http_reply { reply = Msg.Reply_chat_queue r; _ } as msg)) ->
          let next, _ = Update.step ~now:(Clock.Mono.now ()) !model msg in
          model := next; (String.equal keeper r.keeper && accept r.result) || found
      | _ -> found) false (Ui_bus.drain bus) in
    if not found then (Eio.Time.sleep clock 0.001; await_reply keeper accept) in
  let queue keeper = fst (Model.drawer_queue ~keeper !model) in
  let ids keeper = List.map (fun (row : Masc_tui_protocol.Wire_chat_operations.chat_operation) ->
      Keeper_chat_operation.Operation_id.to_string row.id) (queue keeper).operations in
  let complete = function Some (Ok ()) -> true | _ -> false in
  let failed = function Some (Error (Msg.Http_error {status=503; _})) -> true | _ -> false in
  dispatch alpha Masc_tui_keymap.Keymap.Open_queue_context;
  await_reply alpha failed;
  Alcotest.(check (list string)) "a second-page error retains every first-page id" expected_first (ids alpha);
  let batch keeper =
    Option.map (fun (batch : Masc_tui_protocol.Wire_chat_operations.running_chat_batch) ->
        (Keeper_chat_operation.Operation_id.to_string batch.execution_id, batch.member_count))
      (queue keeper).running_batch
  in
  Alcotest.(check (option (pair string int))) "a partial reply retains the first-page execution"
    (Some ("alpha-batch", 2)) (batch alpha);
  Alcotest.(check bool) "the partial inventory remains explicitly failed" true
    (match (queue alpha).read with Observed.Failed { retryable = true; _ } -> true | _ -> false);
  dispatch alpha Masc_tui_keymap.Keymap.Refresh;
  Eio.Promise.await held;
  await_reply alpha Option.is_none;
  dispatch beta Masc_tui_keymap.Keymap.Refresh;
  await_reply beta complete;
  Alcotest.(check bool) "another Keeper receives all 5,001 ordered operation IDs" true
    (ids beta = expected_beta);
  dispatch alpha Masc_tui_keymap.Keymap.Refresh;
  await_reply alpha complete;
  Alcotest.(check (list string)) "all 103 durable ids include the operation moved across pages once"
    expected_all (ids alpha);
  Alcotest.(check (option (pair string int))) "later pages preserve the first-page execution"
    (Some ("alpha-batch", 2)) (batch alpha);
  Alcotest.(check (option (pair string int))) "running batch belongs to the requested Keeper"
    None (batch beta);
  Eio.Promise.resolve resume ();
  await_reply alpha failed;
  Alcotest.(check bool) "an older deferred failure leaves the newer complete read intact" true
    (Observed.to_option (queue alpha).read = Some () && ids alpha = expected_all);
  Alcotest.(check bool) "refreshing alpha preserves beta" true (ids beta = expected_beta);
  dispatch stalled Masc_tui_keymap.Keymap.Refresh;
  await_reply stalled (function Some (Error (Msg.Decode_error _)) -> true | _ -> false);
  Alcotest.(check (list string)) "a repeated cursor stops with the last valid inventory"
    ["stalled-1"] (ids stalled);
  Alcotest.(check (list string)) "the actual HTTP requests advance by returned sequence and refresh from the beginning"
    ([start alpha; after alpha 100; start alpha; after alpha 100] @ List.map fst beta_pages
     @ [start alpha; after alpha 100; after alpha 104; start stalled; after stalled 1])
    (List.rev !seen)

let publish_hub bus event =
  Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
    ~observed_at:Clock.Mono.zero event
  |> Hub_messages.publish_hub_messages bus

(* How many notices a screen that comes back finds let go, and what it knows
   once it took all that waited. *)
let take_waiting bus =
  List.fold_left
    (fun (dropped, m) item ->
      let dropped, msg =
        match item with
        | Ui_bus.Snapshot (_, msg) | Ui_bus.Stream_event msg -> dropped, msg
        | Ui_bus.Stream_gap n -> dropped + n, Msg.Stream_gap n
      in
      dropped, fst (Update.step ~now:Clock.Mono.zero m msg))
    (0, Model.initial ~auth_session:Rbac.admin_session ())
    (Ui_bus.drain bus)

(* Nothing says again which server a handshake named, nor what the fleet's
   stream told. More notices than the bus holds must not push them out. *)
let test_what_is_told_once_outlives_a_burst () =
  let module Fleet = Masc_tui_protocol.Wire_fleet_stream in
  let module Observer = Masc_tui_protocol.Wire_observer in
  let bus = Executor_bus.create_bus ~stream_capacity:1 () in
  let publish = publish_hub bus in
  let notice =
    Sse_hub.Observer_delivery
      { cursor = None;
        decoded = Observer.Event (Observer.Dataset_changed { dataset = `Goals; keeper = None }) }
  in
  publish (Sse_hub.Observer_handshake
    { handshake = { instance_id = "new-owner"; replay = Sse_wire.Fresh };
      identity = None; needs_cold_resync = true });
  publish (Sse_hub.Fleet_event
    (Fleet.Fleet_degraded
       { revision = 1; degradation = { since_unix = 0.; reason = "no reading" } }));
  publish notice;
  publish notice;
  let dropped, after = take_waiting bus in
  Alcotest.(check int) "only a notice is let go" 1 dropped;
  Alcotest.(check (option string)) "the server the handshake named is known"
    (Some "new-owner") after.server_identity.observer_instance_id;
  Alcotest.(check bool) "what the fleet's stream told is known" true
    (Option.is_some after.fleet.fleet_degradation)

(* While the screen is away, its queue holds what the fleet's stream told and
   what became of that stream. *)
let test_a_waiting_reading_is_as_old_as_its_stream () =
  let module Fleet = Masc_tui_protocol.Wire_fleet_stream in
  let reading : Fleet.fleet_stream_reading =
    { status = "ok"; operator_action_required = false; bootable_count = 1;
      running_count = 1; executable_count = 1; failing_count = 0;
      recovering_count = 0; paused_count = 0; proactive_interval_sec = None }
  in
  let told =
    Sse_hub.Fleet_event
      (Fleet.Fleet_snapshot
         { schema = 1; revision = 1; measured_at_unix = 0.; reading; degraded = None })
  in
  let stream_is freshness =
    Sse_hub.Freshness { stream = Sse_hub.Stream_spec.Fleet; freshness }
  in
  let live = stream_is (Health.Live { last_event_ns = Clock.Mono.zero; revision = 1 }) in
  let lost =
    stream_is
      (Health.Reconnecting
         { last_live_ns = Some Clock.Mono.zero; attempt = 1; reason = Health.Stream_eof })
  in
  List.iter
    (fun (while_, events, old) ->
      let bus = Executor_bus.create_bus () in
      List.iter (publish_hub bus) events;
      let _, m = take_waiting bus in
      Alcotest.(check bool) ("the reading is old: " ^ while_) old
        (Observed.is_stale m.fleet.fleet_reading))
    [
      ("its connection holds", [ live; told ], false);
      ("its connection was lost", [ live; told; lost ], true);
      ("the next one has told nothing yet", [ live; told; lost; live ], true);
      ("the next one told", [ live; told; lost; live; told ], false);
    ]

let test_bus_key_hash_and_stream_frames () =
  (* Logs cursors coalesce within their subscription generation. *)
  let older = Epoch.initial in
  let current = Epoch.next older in
  let freshness_key epoch since_seq =
    Executor_bus.Key_freshness (epoch, Subscriptions.Stream_logs { since_seq })
  in
  let k1 = freshness_key current None in
  let k2 = freshness_key current (Some 42) in
  Alcotest.(check bool) "Stream_logs keys equal" true
    (Executor_bus.equal_bus_key k1 k2);
  Alcotest.(check int) "Stream_logs hashes equal"
    (Executor_bus.hash_bus_key k1)
    (Executor_bus.hash_bus_key k2);
  let bus = Executor_bus.create_bus () in
  Ui_bus.publish_snapshot bus ~key:k1
    (Msg.Sse_freshness
       {
         epoch = current;
         stream = Subscriptions.Stream_logs { since_seq = None };
         freshness = Health.Connecting;
       });
  Ui_bus.publish_snapshot bus ~key:k2
    (Msg.Sse_freshness
       {
         epoch = current;
         stream = Subscriptions.Stream_logs { since_seq = Some 42 };
         freshness = Health.Live { last_event_ns = Clock.Mono.zero; revision = 5 };
       });
  Ui_bus.publish_snapshot bus ~key:(freshness_key older None)
    (Msg.Sse_freshness
       {
         epoch = older;
         stream = Subscriptions.Stream_logs { since_seq = None };
         freshness = Health.Connecting;
       });
  let revisions =
    Ui_bus.drain bus
    |> List.filter_map (function
      | Ui_bus.Snapshot (_, Msg.Sse_freshness
          { epoch; freshness = Health.Live { revision; _ }; _ })
        when Epoch.equal epoch current -> Some revision
      | _ -> None)
  in
  Alcotest.(check int) "only the current generation's keys coalesced" 1
    (Ui_bus.stats bus).total_coalesced_snapshots;
  Alcotest.(check (list int)) "later old connection state cannot replace Live"
    [ 5 ] revisions;

  let bus = Executor_bus.create_bus ~stream_capacity:1 () in
  let publish_freshness ~epoch freshness =
    Hub_messages.decode_hub_event_msgs ~epoch
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Freshness { stream = Sse_hub.Stream_spec.Logs { since_seq = None }; freshness })
    |> Hub_messages.publish_hub_messages bus
  in
  let mismatch =
    Health.Workspace_mismatch { expected_instance = "expected"; observed_instance = "other" }
  in
  publish_freshness ~epoch:current mismatch;
  publish_freshness ~epoch:current Health.Connecting;
  Ui_bus.publish_stream bus (Msg.Stream_gap 1);
  let receipt =
    List.find_map (function
      | Ui_bus.Stream_event (Msg.Sse_freshness
          { epoch; freshness = Health.Workspace_mismatch _; _ } as msg)
        when Epoch.equal epoch current -> Some msg
      | _ -> None) (Ui_bus.drain bus)
  in
  let model = { (Model.initial ~auth_session:Rbac.admin_session ()) with epoch = current } in
  let receive = Update.step ~now:Clock.Mono.zero model in
  (match receipt with
  | None -> Alcotest.fail "a new status and a stream burst erased the workspace mismatch"
  | Some msg ->
      let next, commands = receive msg in
      Alcotest.(check bool) "a current rejection from an inactive view starts a handshake"
        true (List.mem (Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_health })
                commands));
  let _, old_commands =
    receive (Msg.Sse_freshness
      { epoch = older; stream = Subscriptions.Stream_logs { since_seq = None };
        freshness = mismatch })
  in
  Alcotest.(check int) "the older workspace rejection starts no handshake" 0
    (List.length old_commands);

  let module Machine = Masc_tui_protocol.Wire_machine_stream in
  let subscription = { Machine.source = Machine.Dos; id = 1 } in
  let stream = (Sse_hub.Stream_spec.machine subscription).kind in
  Alcotest.(check string) "the DOS view opens the shared machine endpoint"
    "/api/v1/machines/stream?machine=dos" (Sse_hub.Stream_spec.path stream);
  let publish_machine event =
    Hub_messages.decode_hub_event_msgs ~epoch:current ~observed_at:Clock.Mono.zero event
    |> Hub_messages.publish_hub_messages bus
  in
  let publish_frame_data data =
    publish_machine (Sse_hub.Raw_frame
       { stream; name = Some "machine_frame"; frame = { Sse_wire.id = None; data } })
  in
  (* #49804: a frame names its PNG blob; the picture is read from the screen
     route. *)
  let publish_frame count =
    let data =
      Printf.sprintf
        {|{"source_kind":"dos_capture","state":"changed","incarnation":"worker","change_count":%d,"screen":{"format":"png","width":1,"height":1,"png":{"uri":"lane-png:%d","sha256":"%d"}}}|}
        count count count
    in
    publish_frame_data data
  in
  publish_frame 1;
  publish_frame 2;
  let latest_frames =
    Ui_bus.drain bus
    |> List.filter_map (function
      | Ui_bus.Snapshot (_, Msg.Sse_event
          { event = Msg.Sse_machine_publication (_, Machine.Frame frame); _ }) ->
          Some frame.change_count
      | _ -> None)
  in
  Alcotest.(check (list int))
    "queued machine frames coalesce to the most recent announcement" [ 2 ] latest_frames;
  Alcotest.(check string) "the screen route path names the capture source"
    "/api/v1/lane-addons/live/screen.png?source_kind=dos_capture" (Machine.screen_path Machine.Dos);
  let green_png = "\137\080\078\071\013\010\026\010\000\000\000\013\073\072\068\082\000\000\000\001\000\000\000\001\008\002\000\000\000\144\119\083\222\000\000\000\012\073\068\065\084\120\156\099\096\248\207\000\000\002\002\001\000\123\009\129\120\000\000\000\000\073\069\078\068\174\066\096\130" in
  Alcotest.(check (result string string)) "the screen route's PNG decodes to its RGBA pixels"
    (Ok "\000\255\000\255")
    (Result.map (fun (image : Masc_tui_term.Png_decode.rgba_image) -> Bytes.to_string image.rgba)
       (Machine.decode_screen green_png));
  let check_unavailable message invalidate =
    publish_frame 3;
    invalidate ();
    let pending_machine_states =
      Ui_bus.drain bus
      |> List.filter_map (function
        | Ui_bus.Snapshot (_, Msg.Sse_event
            { event = Msg.Sse_machine_publication (_, latest); _ }) -> Some latest
        | _ -> None)
    in
    Alcotest.(check bool) message true (pending_machine_states = [Machine.Unavailable])
  in
  check_unavailable "a reconnect refusal clears an undrained frame" (fun () ->
    publish_machine (Sse_hub.Freshness
      { stream; freshness = Health.Reconnecting
          { last_live_ns = None; attempt = 1; reason = Health.Http_status 403 } }));
  check_unavailable "a scope conflict clears an undrained frame" (fun () ->
    publish_machine (Sse_hub.Freshness
      { stream; freshness = Health.Disconnected
          { since_ns = Clock.Mono.zero; reason = Health.Http_status 409 } }));
  check_unavailable "a malformed refreshed frame clears an undrained frame" (fun () ->
    publish_frame_data {|{"state":"changed"}|});
  check_unavailable "a frame that carries pixels instead of naming its PNG is refused" (fun () ->
    publish_frame_data
      {|{"source_kind":"dos_capture","state":"changed","incarnation":"worker","change_count":4,"screen":{"format":"png","width":1,"height":1,"png_base64":"iVBORw0KGgo="}}|});

  (* /api/v1/dashboard/logs/stream sends newest-first batch frames
     {"reset": true, "entries": [seq=2, seq=1]}; the frame reaches the store
     whole, reset flag included. *)
  let batch_json =
    {|{"reset":true,"entries":[{"seq":2,"ts":"2026-11-22T00:00:02Z","level":"WARN","source":"server","module":"Http","message":"second"},{"seq":1,"ts":"2026-11-22T00:00:01Z","level":"INFO","source":"server","module":"Http","message":"first"}]}|}
  in
  let log_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Logs { since_seq = None };
           name = None;
           frame = { Sse_wire.id = None; data = batch_json };
         })
  in
  let seqs =
    List.filter_map
      (fun (delivery, msg) ->
        match delivery, msg with
        | ( Hub_messages.Hub_event
          , Msg.Sse_event
              { event = Msg.Sse_log_frame { reset = true; entries }; _ } ) ->
            Some
              (List.map
                 (fun (e : Masc_tui_protocol.Wire_infra.system_log_entry) -> e.seq)
                 entries)
        | Hub_messages.Hub_event, Msg.Sse_event { event = Msg.Sse_log_frame { reset = false; _ }; _ }
          ->
            None
        | (Hub_messages.Hub_snapshot _ | Hub_messages.Hub_receipt), _ -> None
        | ( Hub_messages.Hub_event
          , ( Msg.Sse_event
                {
                  event =
                    ( Msg.Sse_observer_handshake _
                    | Msg.Sse_observer_delivery _
                    | Msg.Sse_fleet _
                    | Msg.Sse_models_metrics_snapshot _
                    | Msg.Sse_tool_series _
                    | Msg.Sse_machine_publication _ );
                  _;
                }
            | Msg.Boot
            | Msg.Key_event _
            | Msg.Paste_text _
            | Msg.Mouse_event _
            | Msg.Terminal_focus _
            | Msg.Resize _
            | Msg.Tick _
            | Msg.Server_health_result _
            | Msg.Server_start_result _
            | Msg.Http_reply _
            | Msg.Sse_freshness _
            | Msg.Chat_stream_chunk _
            | Msg.Chat_stream_done _
            | Msg.Chat_stream_decode_warning _
            | Msg.Memory_diagram_progressed _
            | Msg.Memory_diagram_rendered _
            | Msg.Github_login_chunk _
            | Msg.Github_login_done _
            | Msg.Setup_login_output _
            | Msg.Setup_login_input_ready _
            | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
            | Msg.Voice_event _
            | Msg.Stream_gap _ ) ) ->
            None)
      log_msgs
  in
  Alcotest.(check (list (list int))) "one reset frame, newest first" [ [ 2; 1 ] ]
    seqs;

  (* A model metrics frame for another window (the server's unbucketed
     30-minute default) never replaces the 24h chart and is reported as a
     skipped frame instead of vanishing. *)
  let model_metrics_agg =
    {|{"window_minutes":30,"bucket_minutes":0,"total_entries":0,"total_error_entries":0,"models":[]}|}
  in
  let agg_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Model_metrics;
           name = None;
           frame = { Sse_wire.id = None; data = model_metrics_agg };
         })
  in
  Alcotest.(check bool) "other-window model metrics frame is reported, not applied" true
    (match agg_msgs with
    | [ ( Hub_messages.Hub_event
        , Msg.Sse_event
            {
              event =
                Msg.Sse_observer_delivery
                  { decoded = Masc_tui_protocol.Wire_observer.Undecodable _; _ };
              _;
            } ) ] ->
        true
    | _ -> false);

  (* The tool series stream answers a failed read with {"error": detail} and
     ends; the skipped frame names the server's detail. *)
  let tool_error_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Tool_metrics_series;
           name = None;
           frame =
             { Sse_wire.id = None; data = {|{"error":"metrics store locked"}|} };
         })
  in
  Alcotest.(check bool) "tool series error frame names the server's detail" true
    (match tool_error_msgs with
    | [ ( Hub_messages.Hub_event
        , Msg.Sse_event
            {
              event =
                Msg.Sse_observer_delivery
                  { decoded = Masc_tui_protocol.Wire_observer.Undecodable reason; _ };
              _;
            } ) ] ->
        String.equal reason "tool series stream: metrics store locked"
    | _ -> false);

  (* v2.5: bucketed model metrics SSE frame decodes into Sse_models_metrics_snapshot *)
  let model_metrics_bucketed =
    {|{"window_minutes":1440,"bucket_minutes":60,"total_entries":10,"total_error_entries":0,"models":[]}|}
  in
  let bucket_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Model_metrics;
           name = None;
           frame = { Sse_wire.id = None; data = model_metrics_bucketed };
         })
  in
  Alcotest.(check int) "bucketed model metrics frame emits 1 msg" 1
    (List.length bucket_msgs);
  (match snd (List.hd bucket_msgs) with
  | Msg.Sse_event
      {
        event =
          Msg.Sse_models_metrics_snapshot
            { window_minutes = 1440; bucket_minutes = 60; _ };
        _;
      } ->
      ()
  | Msg.Sse_event
      {
        event =
          ( Msg.Sse_models_metrics_snapshot _
          | Msg.Sse_observer_handshake _
          | Msg.Sse_observer_delivery _
          | Msg.Sse_fleet _
          | Msg.Sse_tool_series _
          | Msg.Sse_machine_publication _
          | Msg.Sse_log_frame _ );
        _;
      }
  | Msg.Boot
  | Msg.Key_event _
  | Msg.Paste_text _
  | Msg.Mouse_event _
  | Msg.Terminal_focus _
  | Msg.Resize _
  | Msg.Tick _
  | Msg.Server_health_result _
  | Msg.Server_start_result _
  | Msg.Http_reply _
  | Msg.Sse_freshness _
  | Msg.Chat_stream_chunk _
  | Msg.Chat_stream_done _
  | Msg.Chat_stream_decode_warning _
  | Msg.Memory_diagram_progressed _
  | Msg.Memory_diagram_rendered _
  | Msg.Github_login_chunk _
  | Msg.Github_login_done _
  | Msg.Setup_login_output _
  | Msg.Setup_login_input_ready _
  | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
  | Msg.Voice_event _
  | Msg.Stream_gap _ ->
      Alcotest.fail "expected Sse_models_metrics_snapshot")

let test_local_server_readiness () =
  let module W = Masc_tui_protocol.Wire_common in
  let public =
    [ "server", `String "masc"; "version", `String "0.1.0";
      "account_mode", `String "Multi_account" ]
  in
  let ready = `Assoc [ "ready", `Bool true ] in
  let readiness = ref (200, ready) and identity = ref (200, `Assoc public) in
  let requests = ref [] in
  let on_headers headers =
    let private_header header =
      let key = String.lowercase_ascii (List.hd (String.split_on_char ':' header)) in
      List.mem key [ "authorization"; "cookie" ]
    in
    Alcotest.(check bool) "both probes are public" false (List.exists private_header headers)
  in
  let exchange ~meth ~path ~request_body:_ =
    Alcotest.(check string) "probe method" "GET" meth;
    requests := path :: !requests;
    if String.equal path W.readiness_path then Some !readiness
    else if String.equal path W.health_path then Some !identity
    else Alcotest.failf "unexpected probe %s" path
  in
  with_loopback_exchange ~on_headers ~exchange @@ fun _ _ (exec : Executor_state.t) ->
  Account_connection.set_credential exec.account
    (Credential_explicit (Bearer_token "unused-in-probes"));
  let check label ~paths verdict =
    requests := [];
    let actual =
      match Owned_local_server.probe exec with
      | Some (Ok ()) -> "started"
      | Some (Error _) -> "refused"
      | None -> "starting"
    in
    Alcotest.(check string) label verdict actual;
    Alcotest.(check (list string)) "probe sequence" paths (List.rev !requests)
  in
  let first = [ W.readiness_path ] and both = [ W.readiness_path; W.health_path ] in
  List.iter
    (fun (status, body, verdict) ->
      readiness := (status, body);
      check "identity cannot make a server ready" ~paths:first verdict)
    [ 503, ready, "starting";
      200, `Assoc [ "ready", `Bool false ], "starting";
      202, ready, "refused";
      403, ready, "refused";
      200, `Assoc public, "refused";
      200, `Assoc [ "live", `Bool true ], "refused";
      200, `Assoc [ "status", `String "ready" ], "refused";
      200, `Assoc [ "ready", `String "true" ], "refused";
      200, `Assoc [ "ready", `Bool true; "ready", `Bool false ], "refused";
      200, `Assoc [ "ready", `Bool true; "error", `String "failed" ], "refused" ];
  readiness := (200, ready);
  List.iter
    (fun (status, fields, verdict) ->
      identity := (status, `Assoc fields);
      check "confirm the server after readiness" ~paths:both verdict)
    [ 200, public, "started";
      200, ("ok", `Bool true) :: ("ready", `Bool false) :: public, "starting";
      200, ("ok", `Bool false) :: ("ready", `Bool true) :: public, "starting";
      200, ("live", `Bool false) :: public, "starting";
      200, ("ready", `Bool true) :: ("startup", `Assoc [ "ready", `Bool false ]) :: public, "starting";
      200, ("server", `String "other") :: List.remove_assoc "server" public, "refused";
      200, List.remove_assoc "account_mode" public, "refused";
      200, ("error", `String "failure") :: public, "refused";
      200, ("ready", `Null) :: public, "refused";
      200, ("ok", `Bool true) :: ("ok", `Bool false) :: public, "refused";
      202, public, "refused";
      503, public, "starting" ];
  readiness := (200, `Assoc [ "ready", `Bool true; "phase", `String "ready" ]);
  identity := (200, `Assoc (("live", `Bool true) :: ("ready", `Bool true) :: public));
  check "the startup phase and public flags agree" ~paths:both "started"

(* A chat stream that drops while the server reports its operation queued or
   running is posted again with its last journal seq, and only to the server
   instance that accepted it; anything else ends the submit. *)
let test_harness_followup_preserves_undrained_sample () =
  let first, first_started = Eio.Promise.create () in
  let second, second_started = Eio.Promise.create () in
  let first_release, finish_first = Eio.Promise.create () in
  let second_release, finish_second = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth:_ ~path:_ =
    incr calls;
    if !calls = 1 then (
      Eio.Promise.resolve first_started ();
      Eio.Promise.await first_release;
      (* The TUI reads harnessHealth over GraphQL (#57836), so the first
         reply carries a typed [Harness_health_graphql_t.query_root] encoded
         with [atdgen] inside the GraphQL [data] envelope. *)
      let module Hh_t = Masc_tui_protocol.Harness_health_graphql_t in
      let module Hh_j = Masc_tui_protocol.Harness_health_graphql_j in
      let stub_root : Hh_t.query_root =
        Hh_t.
          {
            harness_health =
              {
                generated_at = 1.0;
                scope_note = "";
                overview = { last_signal_at = None };
                calibration =
                  {
                    total_verdicts = 1;
                    approve_count = 1;
                    reject_count = 0;
                    labeled_count = 0;
                    false_positive_count = 0;
                    false_negative_count = 0;
                    agreement_rate = Some 0.0;
                    distinct_runtime_count = 0;
                    verdicts_with_generator_runtime = 0;
                    distinct_runtime_rate = None;
                    unreadable_record_count = 0;
                  };
                recent_verdicts =
                  [
                    {
                      timestamp = 1.0;
                      task_id = "first-verdict";
                      task_title = "";
                      agent_name = "";
                      decision = APPROVE;
                      reason = "";
                      evaluator_runtime = "";
                      notes_hash = "";
                      verification_id = None;
                    };
                  ];
                recent_verdicts_unreadable_count = 0;
              };
          }
      in
      ( 200
      , `Assoc
          [ ( "data"
            , Yojson.Safe.from_string (Hh_j.string_of_query_root stub_root) )
          ] ))
    else (
      Eio.Promise.resolve second_started ();
      Eio.Promise.await second_release;
      (503, `Assoc [ "error", `String "retry later" ]))
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let get () =
    Cmd_executor.execute exec
      (Cmd.Http_get { epoch = initial.epoch; req = Cmd.Get_harness_health })
  in
  let apply model =
    List.fold_left
      (fun m -> function
        | Ui_bus.Snapshot (_, msg) ->
            fst (Update.step ~now:(Clock.Mono.now ()) m msg)
        | Ui_bus.Stream_event _ | Ui_bus.Stream_gap _ -> m)
      model (Ui_bus.drain bus)
  in
  let sampled_tasks (m : Model.t) =
    Work_store.harness_verdicts_list m.work
    |> List.map (fun (row : Masc_tui_protocol.Wire_verification.harness_verdict_row) -> row.task_id)
  in
  get ();
  Eio.Promise.await first;
  get ();
  Eio.Promise.resolve finish_first ();
  Eio.Promise.await second;
  let reading = apply initial in
  Alcotest.(check (list string)) "first result survives before the follow-up starts"
    ["first-verdict"] (sampled_tasks reading);
  Alcotest.(check bool) "actual second read is pending" true
    (Observed.is_loading reading.work.harness_read);
  Eio.Promise.resolve finish_second ();
  let rec await_terminal () =
    if (Ui_bus.stats bus).queued_snapshots = 0 then (
      Eio.Time.sleep clock 0.001;
      await_terminal ())
  in
  await_terminal ();
  let failed = apply reading in
  Alcotest.(check bool) "second failure retains the earlier sample" true
    (Observed.is_failed failed.work.harness_read
     && sampled_tasks failed = ["first-verdict"]);
  Alcotest.(check int) "original read and one coalesced follow-up" 2 !calls

let test_timeout_budgets_and_reattach_on_timeout_detail () =
  let ws_scope = Masc_tui_protocol.Wire_infra.Ws_project in
  let heavy_gets =
    [
      ("Get_tools_catalog", Cmd.Get_tools_catalog { keeper = None });
      ("Get_sandboxes", Cmd.Get_sandboxes);
      ( "Get_workspace_search"
      , Cmd.Get_workspace_search { scope = ws_scope; query = "timeout"; generation = 1 } );
      ( "Get_global_search"
      , Cmd.Get_global_search
          {
            scope = Masc_tui_protocol.Wire_global_search.Filter_all;
            query = "aurora";
            limit_per_bucket = 8;
            generation = 1;
          } );
      ("Get_workspace_files", Cmd.Get_workspace_files { scope = ws_scope });
      ( "Get_workspace_file"
      , Cmd.Get_workspace_file { scope = ws_scope; path = "dune" } );
      ("Get_git_status", Cmd.Get_git_status { scope = ws_scope });
      ( "Get_git_diff"
      , Cmd.Get_git_diff { scope = ws_scope; path = "dune" } );
      ("Get_dashboard_shell", Cmd.Get_dashboard_shell);
      ("Get_keepers_roster", Cmd.Get_keepers_roster);
      ("Get_planning", Cmd.Get_planning);
      ("Get_candle_ledger", Cmd.Get_candle_ledger { limit = Some 50 });
      ("Get_world_memory", Cmd.Get_world_memory);
      ( "Get_keeper_memory_journal"
      , Cmd.Get_keeper_memory_journal { keeper = "alpha"; limit = Some 20 } );
      ( "Get_keeper_tool_calls"
      , Cmd.Get_keeper_tool_calls
          {
            keeper = "alpha";
            limit = Some 50;
            execution_ids = None;
            turn_ref = None;
          } );
      ("Get_artifacts", Cmd.Get_artifacts { generation = 0 });
      ( "Get_artifact_detail"
      , Cmd.Get_artifact_detail { id = "art-1"; revision = None } );
      ( "Get_board_feed"
      , Cmd.Get_board_feed
          {
            filter =
              { Masc_tui_protocol.Wire_board.Feed_filter.sort_by =
                  Masc_tui_protocol.Wire_board.Sort_recent;
                hearth = None; signal_only = false };
          } );
      ("Get_efficiency", Cmd.Get_efficiency);
      ("Get_harness_health", Cmd.Get_harness_health);
      ( "Get_verification_evidence"
      , Cmd.Get_verification_evidence
          { task_id = "t-1"; verification_id = "v-1" } );
      ( "Get_keeper_sandbox_logs"
      , Cmd.Get_keeper_sandbox_logs { keeper = "alpha"; tail = Some 100 } );
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (float 0.001)) ("heavy GET: " ^ label) Cmd.heavy_timeout_sec
        (Cmd.timeout_sec_for_get req))
    heavy_gets;

  let fast_gets =
    [
      ("Get_health", Cmd.Get_health);
      ("Get_keeper_turns", Cmd.Get_keeper_turns);
      ( "Get_asks"
      , Cmd.Get_asks { keeper = None; include_resolved = false } );
      ("Get_tool_approvals", Cmd.Get_tool_approvals);
      ("Get_gate_pending", Cmd.Get_gate_pending);
      ("Get_board_hearths", Cmd.Get_board_hearths);
      ("Get_wiki_page", Cmd.Get_wiki_page { page = "home" });
      ("Get_tui_preferences", Cmd.Get_tui_preferences 0);
      ("Get_chat_queue", Cmd.Get_chat_queue { keeper = "alpha" });
      ( "Get_chat_status"
      , Cmd.Get_chat_status { keeper = "alpha"; operation_id = "op-1" } );
      ("Get_mcp_clients", Cmd.Get_mcp_clients);
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (float 0.001)) ("fast GET: " ^ label) Cmd.standard_timeout_sec
        (Cmd.timeout_sec_for_get req))
    fast_gets;

  let window_of_post req =
    match Cmd.wait_for_post req with
    | Cmd.Within seconds -> Some seconds
    | Cmd.Until_answer -> None
  in
  let heavy_posts =
    [
      ("Post_sandbox_probe", Cmd.Post_sandbox_probe {
         target = Fleet; expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" } });
      ( "Post_config_patch"
      , Cmd.Post_config_patch
          {
            preview_generation = 1;
            patch = {
              target = Masc_tui_protocol.Wire_config.Target_runtime;
              keeper_name = None;
              expected_sha256 = None;
              dry_run = true;
              ops = [];
            };
          } );
      ( "Post_memory_act"
      , Cmd.Post_memory_act
          {
            keeper = "alpha";
            act = Masc_tui_protocol.Wire_world_memory.Act_resume;
            submission_id = 1;
          } );
      ( "Post_oauth_identity_refresh"
      , Cmd.Post_oauth_identity_refresh
          { keeper = "alpha"; provider = "github"; account = "default" } );
      ("Post_browser_tabs", Cmd.Post_browser_tabs { client_id = "c-1"; generation = 1 });
      ( "Post_repo_add"
      , Cmd.Post_repo_add { url = "https://example.com/r.git"; modal_submission_id = 1 } );
      ( "Post_keeper_lifecycle(boot)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_boot;
            expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
            req_seq = 1;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(shutdown)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_shutdown;
            expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
            req_seq = 2;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(reset)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_reset;
            expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
            req_seq = 3;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(resume)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op =
              Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_resume
                { operator_operation_id = "op-1" };
            expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
            req_seq = 4;
            modal_submission_id = None;
          } );
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (option (float 0.001))) ("heavy POST: " ^ label) (Some Cmd.heavy_timeout_sec)
        (window_of_post req))
    heavy_posts;

  let fast_posts =
    [
      ( "Post_ask_answer"
      , Cmd.Post_ask_answer
          { keeper = "alpha"; expected_actor = "operator"; expected_workspace = None;
            ask_id = "ask-1"; answers = [ "q", Masc_tui_protocol.Wire_approvals.Ask_skipped ] } );
      ( "Post_tool_approval"
      , Cmd.Post_tool_approval
          {
            keeper = "alpha";
            expected_actor = "operator";
            tool_call_id = "tc-1";
            approval_id = "ap-1";
            decision = Masc_tui_protocol.Wire_approvals.Tool_approve;
            expected_workspace = None;
          } );
      ( "Post_board_vote"
      , Cmd.Post_board_vote { post_id = "p-1"; direction = `Up } );
      ( "Post_task_cancel"
      , Cmd.Post_task_cancel
          {
            task_id = "task-1";
            reason = None;
            expected_workspace =
              { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
          } );
      ( "Post_gate_resolution"
      , Cmd.Post_gate_resolution
          { id = "g-1"; via = Dashboard_gate; approved = true; reason = None } );
      ( "Post_keeper_lifecycle(wakeup)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_wakeup;
            expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
            req_seq = 5;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(pause)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_pause;
            expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
            req_seq = 6;
            modal_submission_id = None;
          } );
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (option (float 0.001))) ("fast POST: " ^ label) (Some Cmd.standard_timeout_sec)
        (window_of_post req))
    fast_posts;

  (* Chat stream reattach treats Timeout_detail identically to retryable Timeout/Stream_eof *)
  let running = Some Keeper_chat_operation.State_name.Running in
  let stream_hdr_timeout =
    Error
      (Msg.Transport
         (Health.Timeout_detail
            {
              phase = Health.Timeout_stream_header;
              after_sec = Some 45.0;
              path = Some "/api/v1/keepers/chat/stream";
            }))
  in
  let stream_idle_timeout =
    Error
      (Msg.Transport
         (Health.Timeout_detail
            {
              phase = Health.Timeout_stream_idle;
              after_sec = Some 120.0;
              path = Some "/api/v1/keepers/chat/stream";
            }))
  in
  Alcotest.(check (option (float 0.001)))
    "Timeout_stream_header reattaches on running op" (Some 1.0)
    (Cmd_streams.chat_reattach_delay ~acceptance:running ~terminal_seen:false
       ~reattaches:0 stream_hdr_timeout);
  Alcotest.(check (option (float 0.001)))
    "Timeout_stream_idle reattaches on running op" (Some 2.0)
    (Cmd_streams.chat_reattach_delay ~acceptance:running ~terminal_seen:false
       ~reattaches:1 stream_idle_timeout)

let test_ambiguous_direct_http_reads () =
  let respond ~meth:_ ~path =
    match path with
    | "/bad" -> 200, `Assoc [ "result", `Assoc [ "ok", `Bool true; "ok", `Bool false ] ]
    | "/good" -> 200, `Assoc [ "result", `Assoc [ "ok", `Bool true ] ]
    | _ ->
        let extra = if String.equal path "/ambiguous" then [ "kind", `String "busy" ] else [] in
        503, `Assoc
          [ "code", `String "document_renderer_unavailable"; "error", `String "image missing"
          ; "unavailable", `Assoc (("kind", `String "image_missing") :: extra) ]
  in
  with_loopback_executor ~respond @@ fun clock _ exec ->
  let ep = Executor_state.current_endpoint exec in
  let seen = ref 0 in
  let decode _ = incr seen; Ok () in
  let get path = Http_client.get_json ~io:exec.io ~clock ep ~path ~decode in
  (match get "/bad" with
   | Error (Http_client.Decode_error _) -> ()
   | Error _ | Ok () -> Alcotest.fail "expected a rejected response");
  Alcotest.(check int) "not delivered to the caller" 0 !seen;
  Alcotest.(check bool) "unambiguous body decoded" true (Result.is_ok (get "/good"));
  Alcotest.(check int) "delivered once" 1 !seen;
  let page path = Http_client.get_raw_limited ~io:exec.io ~clock ~max_body_bytes:1024 ep ~path in
  (match page "/ambiguous" with
   | Error (Http_client.Retry_after _) -> ()
   | Error _ | Ok _ -> Alcotest.fail "a repeated renderer decision cannot stop retries");
  match page "/permanent" with
  | Error (Http_client.Unavailable_reason _) -> ()
  | Error _ | Ok _ -> Alcotest.fail "a confirmed missing image should stop retries"

let test_ambiguous_http_responses () =
  let calls = ref 0 in
  let decode _ = incr calls; Ok () in
  let rejected label = function
    | Error (Msg.Decode_error _) when !calls = 0 -> ()
    | Error _ | Ok () -> Alcotest.fail (label ^ " reached a decoder")
  in
  List.iter (fun (label, is_graphql, raw) ->
    rejected label (Executor_http.decode_raw_json_body ~is_graphql ~decode raw))
    [ "empty body", false, ""
    ; "truncated", false, {|{"ok":true|}
    ; "opposite outcomes", false, {|{"ok":true,"\u006fk":false}|}
    ; "two copies of the same field", false, {|{"r":{"id":"a","id":"a"}}|}
    ; "nested list", true, {|{"data":{"rows":[{"id":1},{"id":2,"id":3}]}}|}
    ; "invalid number", false, {|{"records":[1e999]}|}
    ];
  let response =
    `Assoc [ "jsonrpc", `String "2.0"; "id", `Int 1;
             "result", `Assoc [ "isError", `Bool false; "isError", `Bool true ] ]
  in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, response) (fun _ _ exec ->
    rejected "ambiguous tool reply"
      (Executor_http.post_mcp_and_decode ~wait:(Cmd.Within 5.) exec
         ~method_:"tools/call" ~tool_name:(Some "test") ~path:"/mcp"
         ~body:(`Assoc [ "id", `Int 1 ]) ~decode));
  let raw = {|{"rows":[{"id":1},{"id":2}],"comment":"\"id\":3","ID":true,"id":4}|} in
  match Executor_http.decode_raw_json_body ~decode raw with
  | Ok () when !calls = 1 -> ()
  | Error _ | Ok () -> Alcotest.fail "different objects may reuse the same name"

let test_graphql_forbidden_code_maps_to_403_and_latches () =
  (* 1. Path predicate covers /graphql and /graphql?... only. *)
  Alcotest.(check bool) "/graphql is graphql" true
    (Executor_http.is_graphql_path "/graphql");
  Alcotest.(check bool) "/graphql?query=... is graphql" true
    (Executor_http.is_graphql_path "/graphql?query=%7B__typename%7D");
  Alcotest.(check bool) "/graphql2 is not graphql" false
    (Executor_http.is_graphql_path "/graphql2");
  Alcotest.(check bool) "REST path is not graphql" false
    (Executor_http.is_graphql_path "/api/v1/keepers/alpha/checkpoints");
  let keeper = "unshared-alpha" in
  let decode = Masc_tui_protocol.Wire_keeper_checkpoints.decode_keeper_checkpoints in
  (* 2. GraphQL FORBIDDEN error (even with partial data) maps to HTTP 403 and
        triggers the checkpoints_auth_denied latch in Update.step. *)
  let forbidden_body =
    {|{"data":{"keeperCheckpoints":{"keeper":"unshared-alpha"}},"errors":[{"message":"caller is not authorized for this Keeper","extensions":{"code":"FORBIDDEN"}}]}|}
  in
  let forbidden_res =
    Executor_http.decode_raw_json_body ~is_graphql:true ~decode forbidden_body
  in
  (match forbidden_res with
  | Error (Msg.Http_error { status = 403; body; api_error = None }) ->
      Alcotest.(check string) "FORBIDDEN message preserved"
        "caller is not authorized for this Keeper" body
  | Ok _ | Error _ ->
      Alcotest.fail "expected Http_error { status = 403 } for FORBIDDEN code");
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let m_denied, _ =
    Update.step ~now:Clock.Mono.zero base
      (Msg.Http_reply
         {
           epoch = base.epoch;
           reply =
             Msg.Reply_keeper_checkpoints { keeper; result = forbidden_res };
         })
  in
  Alcotest.(check bool) "FORBIDDEN sets checkpoints_auth_denied latch" true
    (Keeper_context_store.get_keeper ~keeper m_denied.keeper_context)
      .checkpoints_auth_denied;
  (* 3. GraphQL error without extensions.code = "FORBIDDEN" stays Decode_error
        and does not latch auth_denied. *)
  let failed_body =
    {|{"data":null,"errors":[{"message":"keeper \"unshared-alpha\" not found"}]}|}
  in
  let failed_res =
    Executor_http.decode_raw_json_body ~is_graphql:true ~decode failed_body
  in
  (match failed_res with
  | Error (Msg.Decode_error _) -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "expected Decode_error when extensions.code is absent");
  let m_not_denied, _ =
    Update.step ~now:Clock.Mono.zero base
      (Msg.Http_reply
         {
           epoch = base.epoch;
           reply = Msg.Reply_keeper_checkpoints { keeper; result = failed_res };
         })
  in
  Alcotest.(check bool) "non-FORBIDDEN error leaves checkpoints_auth_denied false"
    false
    (Keeper_context_store.get_keeper ~keeper m_not_denied.keeper_context)
      .checkpoints_auth_denied;
  (* 4. Non-GraphQL path does not apply GraphQL FORBIDDEN envelope check. *)
  let rest_decode _ = Ok "rest-ok" in
  match
    Executor_http.decode_raw_json_body ~is_graphql:false ~decode:rest_decode
      forbidden_body
  with
  | Ok "rest-ok" -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "REST path must not be intercepted by GraphQL FORBIDDEN"

let test_keeper_prompt_read_identity () =
  let module W = Masc_tui_protocol.Wire_turn_records in
  let body = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !body)
  @@ fun _clock _bus exec ->
  let decoded = function
    | Ok _ -> true
    | Error (Msg.Decode_error _) -> false
    | Error err -> Alcotest.fail (Msg.http_error_detail err) in
  let reply req json =
    body := json;
    match Cmd_read_answer.answer exec ~epoch:Epoch.initial ~path:(Cmd.get_request_path req)
        ~requested_at:(Clock.Mono.now ()) ~show:(fun _ -> Alcotest.fail "partial read") req with
    | Msg.Http_reply {reply; _} -> reply
    | _ -> Alcotest.fail "missing HTTP reply" in
  let check label req expected json =
    let accepted =
      match reply req json with
      | Msg.Reply_keeper_context_turn_records {result; _} -> decoded result
      | Msg.Reply_keeper_prompt_capture {generation; result; _} ->
          Alcotest.(check int) "capture retains the read generation" 37 generation;
          decoded result
      | Msg.Reply_keeper_prompt_diff {generation; result; _} ->
          Alcotest.(check int) "comparison retains the read generation" 38 generation;
          decoded result
      | Msg.Reply_keeper_cache_outcome {result; _} -> decoded result
      | Msg.Reply_keeper_next_request {result; _} -> decoded result
      | Msg.Reply_keeper_provider_input {result; _} -> decoded result
      | Msg.Reply_keeper_provider_input_part {result; _} -> decoded result
      | Msg.Reply_keeper_turn_transcript {result; _} -> decoded result
      | _ -> Alcotest.fail "unexpected command reply" in
    Alcotest.(check bool) label expected accepted in
  let keeper = "alpha" and turn_ref = "trace-1#2" and other = "trace-1#1" in
  let diag_envelope ~owner ~turn field value =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keeperTurnDiagnostics"
              , `Assoc
                  [ ("keeper", `String owner)
                  ; ("turnRef", `String turn)
                  ; (field, value)
                  ] )
            ] )
      ]
  in
  let compare_owners req make =
    check "the selected Keeper" req true (make keeper);
    check "same response from another Keeper" req false (make "beta") in
  let compare_turns req make =
    compare_owners req (fun owner -> make owner turn_ref 2);
    check "another turn of this Keeper" req false (make keeper other 1) in
  let records = Cmd.Get_keeper_context_turn_records {keeper; limit = Some 10; turn_ref = None} in
  compare_owners records (fun owner -> `Assoc ["keeper", `String owner; "entries", `List []]);
  compare_owners (Cmd.Get_keeper_next_request {keeper}) (fun owner -> `Assoc [
    "keeper", `String owner; "trace_id", `String "trace-1"; "checkpoint_messages", `Int 0;
    "wake_line_bytes", `Int 14; "walk", `Assoc ["refusal", `String "unavailable"]]);
  compare_turns (Cmd.Get_keeper_cache_outcome {keeper;turn_ref}) (fun owner turn _ ->
    let payload = `Assoc [
      "schema", `String "masc.keeper-cache-outcome.v1"; "keeper", `String owner;
      "turn_ref", `String turn; "unattributed_rows", `Int 0;
      "outcome", `Assoc ["kind", `String "turn_not_in_ledger"]] in
    diag_envelope ~owner ~turn "cacheOutcome"
      (`Assoc [ "__typename", `String "KeeperCacheOutcomeReady"
              ; "readingJson", `String (Yojson.Safe.to_string payload) ]));
  compare_turns (Cmd.Get_keeper_turn_transcript {keeper; turn_ref}) (fun owner turn _ ->
    diag_envelope ~owner ~turn "turnTranscript"
      (`Assoc [ "__typename", `String "KeeperTurnTranscriptReady"
              ; "found", `Bool true
              ; "user", `List [ `Assoc [ "role", `String "USER"; "content", `String "hi"; "ts", `Float 1. ] ]
              ; "assistant", `List [] ]));
  let identity owner turn number =
    ["keeper", `String owner; "turn_ref", `String turn; "trace_id", `String "trace-1";
     "absolute_turn", `Int number; "captured_at", `Float 1.] in
  compare_turns (Cmd.Get_keeper_prompt_capture {keeper; turn_ref; generation = 37}) (fun owner turn number ->
    `Assoc (identity owner turn number @ [
      "schema", `String "masc.prompt-capture.v1"; "blocks", `List [];
      "system_prompt", `Null; "system_prompt_partition", `Null;
      "assembled", `Null; "assembled_bytes", `Int 0]));
  let absent = `Assoc ["status", `String "both_absent"] in
  let diff owner from_ref to_ref = `Assoc [
    "schema", `String "masc.prompt-diff.v1"; "keeper", `String owner;
    "from_turn_ref", `String from_ref; "to_turn_ref", `String to_ref;
    "from_captured_at", `Float 1.; "to_captured_at", `Float 2.;
    "summary", `Assoc (List.map (fun key -> key, `Int 0)
      ["from_total_bytes";"to_total_bytes";"delta_bytes";"blocks_added";"blocks_removed";
       "blocks_changed";"blocks_unchanged"]);
    "system_prompt", absent; "assembled", absent; "blocks", `List []] in
  let comparison = Cmd.Get_keeper_prompt_diff {keeper; from_ref = other; to_ref = turn_ref; generation = 38} in
  compare_owners comparison (fun owner -> diff owner other turn_ref);
  check "a different comparison base" comparison false (diff keeper "trace-2#1" turn_ref);
  check "a different target" comparison false (diff keeper other "trace-2#2");
  let text = "첨부" and digest = "353b76cf0280ba31ff54960b2d7829bfc0d9906b1d0274d2863e7c1568f4cdb9" in
  let meta ?(index=0) ?(role="user") ?(bytes=String.length text) ?(sha=digest) () =
    `Assoc ["index", `Int index; "kind", `String "message"; "role", `String role;
            "bytes", `Int bytes; "sha256", `String sha] in
  let manifest_raw parts owner turn number =
    `Assoc (identity owner turn number @ [
      "schema", `String "masc.provider-input-manifest.v1"; "parts", `List parts;
      "runtime_profile", `String "test"]) in
  let manifest parts owner turn number =
    diag_envelope ~owner ~turn "providerInputManifest"
      (`Assoc [ "__typename", `String "KeeperProviderInputManifestReady"
              ; "manifestJson", `String (Yojson.Safe.to_string (manifest_raw parts owner turn number)) ]) in
  let request = Cmd.Get_keeper_provider_input {keeper;turn_ref} in
  let selected = manifest [meta ()] in
  compare_turns request selected;
  check "inconsistent turn number" request false (selected keeper turn_ref 3);
  check "duplicate part number" request false (manifest [meta ();meta ()] keeper turn_ref 2);
  let part = match W.decode_provider_input_manifest (manifest_raw [meta ()] keeper turn_ref 2) with
    | Ok {parts=[part];_} -> part
    | Ok _ | Error _ -> Alcotest.fail "missing part" in
  let content item payload owner turn _ =
    let raw = `Assoc [
      "schema", `String "masc.provider-input-part.v1"; "keeper", `String owner;
      "turn_ref", `String turn; "part", item; "text", `String payload] in
    diag_envelope ~owner ~turn "providerInputPart"
      (`Assoc [ "__typename", `String "KeeperProviderInputPartReady"
              ; "partJson", `String (Yojson.Safe.to_string raw) ]) in
  let request = Cmd.Get_keeper_provider_input_part {keeper;turn_ref;part} in
  compare_turns request (content (meta ()) text);
  List.iter (fun (item,payload) ->
    check "body must match its metadata and the selected part" request false
      (content item payload keeper turn_ref 2))
    [meta ~index:1 (), text; meta ~role:"assistant" (), text; meta ~bytes:2 (), text;
     meta (), "다름"; meta ~sha:"88664882bd6c94940f6094540b103ca61c77cb80261c836b0beb01e18c8ad08f" (), "다름"]

let test_turn_diagnostics_graphql_error_policy () =
  let module W = Masc_tui_protocol.Wire_turn_records in
  let answer = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !answer)
  @@ fun clock bus exec ->
  let rec next_error () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_error ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_keeper_provider_input { result = Error e; _ }; _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_keeper_provider_input_part { result = Error e; _ }; _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_keeper_cache_outcome { result = Error e; _ }; _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_keeper_turn_transcript { result = Error e; _ }; _ }) ] ->
        e
    | _ -> Alcotest.fail "expected a turn diagnostics read error"
  in
  let check_status label req body expected_status retry =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    let err = next_error () in
    Alcotest.(check bool) (label ^ " status") true
      (match err with
       | Msg.Http_error { status; _ } -> status = expected_status
       | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
           false);
    Alcotest.(check bool) (label ^ " retryable") retry
      (Msg.http_error_retryable err)
  in
  let keeper = "alpha" and turn_ref = "trace-1#2" in
  let part : W.provider_input_part =
    { part_index = 0
    ; part_kind = W.Part_system_prompt
    ; part_bytes = 2
    ; part_sha256 = Agent_core_sha256.digest_string "ok"
    }
  in
  check_status "providerInputManifest not_found"
    (Cmd.Get_keeper_provider_input { keeper; turn_ref })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","providerInputManifest":{"__typename":"KeeperProviderInputManifestNotFound","notFoundDetail":"absent"}}}}|}
    404 false;
  check_status "providerInputManifest unavailable"
    (Cmd.Get_keeper_provider_input { keeper; turn_ref })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","providerInputManifest":{"__typename":"KeeperProviderInputManifestUnavailable","unavailableDetail":"io error"}}}}|}
    503 true;
  check_status "providerInputPart invalid_index"
    (Cmd.Get_keeper_provider_input_part { keeper; turn_ref; part })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","providerInputPart":{"__typename":"KeeperProviderInputPartInvalidIndex","invalidDetail":"invalid index: -1"}}}}|}
    400 false;
  check_status "providerInputPart not_found"
    (Cmd.Get_keeper_provider_input_part { keeper; turn_ref; part })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","providerInputPart":{"__typename":"KeeperProviderInputPartNotFound","notFoundDetail":"part absent"}}}}|}
    404 false;
  check_status "providerInputPart unavailable"
    (Cmd.Get_keeper_provider_input_part { keeper; turn_ref; part })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","providerInputPart":{"__typename":"KeeperProviderInputPartUnavailable","unavailableDetail":"blob unreadable"}}}}|}
    503 true;
  check_status "cacheOutcome UNKNOWN_KEEPER"
    (Cmd.Get_keeper_cache_outcome { keeper; turn_ref })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","cacheOutcome":{"__typename":"KeeperCacheOutcomeError","code":"UNKNOWN_KEEPER","message":"unknown keeper"}}}}|}
    404 false;
  check_status "cacheOutcome META_UNAVAILABLE"
    (Cmd.Get_keeper_cache_outcome { keeper; turn_ref })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","cacheOutcome":{"__typename":"KeeperCacheOutcomeError","code":"META_UNAVAILABLE","message":"meta busy"}}}}|}
    503 true;
  check_status "cacheOutcome LEDGER_UNREADABLE"
    (Cmd.Get_keeper_cache_outcome { keeper; turn_ref })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","cacheOutcome":{"__typename":"KeeperCacheOutcomeError","code":"LEDGER_UNREADABLE","message":"ledger broken"}}}}|}
    503 true;
  check_status "turnTranscript unavailable"
    (Cmd.Get_keeper_turn_transcript { keeper; turn_ref })
    {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#2","turnTranscript":{"__typename":"KeeperTurnTranscriptUnavailable","detail":"chat io"}}}}|}
    503 true

let suites =
  [ ( "reads_across_refreshes"
    , [ Alcotest.test_case "bus_key hash invariant, batch log stream & health readiness"
            `Quick test_bus_key_hash_and_stream_frames
      ; Alcotest.test_case "what is told once outlives a burst of notices"
            `Quick test_what_is_told_once_outlives_a_burst
      ; Alcotest.test_case "a waiting reading is as old as its stream"
            `Quick test_a_waiting_reading_is_as_old_as_its_stream
      ; Alcotest.test_case "ordered daily and named tool series receipts before drain"
            `Quick test_tool_series_receipts_share_stream_order
      ; Alcotest.test_case "Planning keeps ordered Goal and Task receipts across refreshes"
            `Quick test_planning_retains_completed_tasks_across_refresh
      ; Alcotest.test_case "Keeper prompt reads bind the actual owner, turn and selected input"
            `Quick test_keeper_prompt_read_identity
      ; Alcotest.test_case "individual and fleet measurement use their own scope"
            `Quick test_sandbox_probe_responses
      ; Alcotest.test_case "Keeper sandbox GraphQL outcomes survive the command boundary"
            `Quick test_keeper_sandbox_typed_outcomes
      ; Alcotest.test_case "a Keeper sandbox reply survives a late previous workspace reply"
            `Quick test_keeper_sandbox_current_epoch_survives_late_reply
      ; Alcotest.test_case "a current Fleet sandbox denial survives a late previous workspace reply"
            `Quick test_fleet_sandbox_current_denial_survives_late_reply
      ; Alcotest.test_case "Rocq revalidation keeps both request generations"
            `Quick test_rocq_refresh_keeps_the_request_generation
      ; Alcotest.test_case "Artifact reads retain the store outage retry policy"
            `Quick test_artifact_store_outages_are_retryable
      ; Alcotest.test_case "Keeper memory journal/activity read errors map to retryable HTTP 500"
            `Quick test_memory_journal_read_errors_are_retryable
      ; Alcotest.test_case "Lane Add-ons and declaration GraphQL error unions preserve HTTP retry policy"
            `Quick test_lane_addons_and_declaration_graphql_error_policy
      ; Alcotest.test_case "Global search GraphQL errors preserve HTTP retryability"
            `Quick test_global_search_graphql_error_retryability
      ; Alcotest.test_case "Keeper turn diagnostics GraphQL error unions preserve HTTP retry policy"
            `Quick test_turn_diagnostics_graphql_error_policy
      ; Alcotest.test_case "Artifact list keeps invalidations during an admitted GET"
            `Quick test_artifact_list_respects_invalidation_during_read
      ; Alcotest.test_case "queue drawer follows HTTP keysets across overlapping refreshes"
            `Quick test_queue_drawer_walks_all_http_pages
      ; Alcotest.test_case "roster replies survive an older generation finishing last"
            `Quick test_roster_replies_survive_an_older_epoch_finishing_last
      ; Alcotest.test_case "local startup needs both readiness and a server identity"
            `Quick test_local_server_readiness
      ; Alcotest.test_case "Harness follow-up keeps the last settled read"
            `Quick test_harness_followup_preserves_undrained_sample
      ; Alcotest.test_case "direct JSON reads and renderer retries ignore ambiguous replies"
            `Quick test_ambiguous_direct_http_reads
      ; Alcotest.test_case "ambiguous HTTP responses never reach the operation decoder"
            `Quick test_ambiguous_http_responses
      ; Alcotest.test_case "GraphQL FORBIDDEN extensions.code maps to HTTP 403 and latches auth_denied"
            `Quick test_graphql_forbidden_code_maps_to_403_and_latches
      ; Alcotest.test_case "exhaustive per-endpoint timeout budgets & Timeout_detail chat reattach"
            `Quick test_timeout_budgets_and_reattach_on_timeout_detail
      ] )
  ; ( "editor"
    , [ Alcotest.test_case
            "a Keeper TOML changed while the editor was open is not overwritten"
            `Quick test_keeper_toml_changed_under_the_editor_is_kept
      ] )
  ]
