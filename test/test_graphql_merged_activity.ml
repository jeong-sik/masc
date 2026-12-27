(** Tests for [Graphql_merged_activity] and
    [DashboardToolInventoryEntry.boundary]. *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_merged_activity_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

let with_workspace f =
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () -> f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?reads_keeper ?authz_state ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ?reads_keeper ?authz_state
      ?variables_json ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_list json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with `Null -> [] | errs -> to_list errs

let extension_code err =
  let open Yojson.Safe.Util in
  match err |> member "extensions" with
  | `Assoc _ as ext -> ext |> member "code" |> to_string_option
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      None

let sample : Graphql_merged_activity.entry =
    { mae_identity = Connector_receipt "abc:123"
    ; mae_severity = Mal_info
    ; mae_observed_at = 1_760_000_000.25
    ; mae_keeper = Some "sangsu"
    ; mae_title = "discord · general (message/received)"
    ; mae_detail_code = None
    ; mae_correlation_id = None
    ; mae_route_href = Some "#/keepers/sangsu"
    ; mae_fields_json = "{}"
    }

let test_cursor_roundtrip_and_invalid () =
  let encoded = Graphql_merged_activity.encode_cursor sample in
  (match Graphql_merged_activity.decode_cursor encoded with
   | Ok c ->
       Alcotest.(check string) "entry id preserved" "conn:abc:123"
         (Graphql_merged_activity.entry_id c.c_identity);
       Alcotest.(check bool) "source preserved" true (c.c_identity = sample.mae_identity);
       Alcotest.(check (float 0.0001))
         "timestamp preserved" 1_760_000_000.25 c.c_observed_at
   | Error msg -> Alcotest.failf "expected valid cursor, got error: %s" msg);
  List.iter
    (fun bad ->
      match Graphql_merged_activity.decode_cursor bad with
      | Error _ -> ()
      | Ok _ -> Alcotest.failf "expected invalid cursor error for %S" bad)
    [ "not-a-cursor"
    ; Base64.encode_string "mergedActivity:8000000000000000:1:fork:1"
    ; Base64.encode_string "mergedActivity:0000000000000000:01:fork:1"
    ; Base64.encode_string "other:0000000000000000:1:fork:1"
    ; Base64.encode_string "mergedActivity:v2:0000000000000000:0:conn:1"
    ; Base64.encode_string "mergedActivity:0000000000000000:4:log:99"
    ; Base64.encode_string "mergedActivity:0000000000000000:0:conn:"
    ; Base64.encode_string "mergedActivity:0000000000000000:4:conn:1"
    ; Base64.encode_string "mergedActivity:0000000000000000:0:fork:1"
    ; Base64.encode_string "mergedActivity:7ff0000000000000:0:conn:1"
    ]

let test_page_anchor_and_zero () =
  let open Graphql_merged_activity in
  let head = { sample with mae_observed_at = 0.; mae_identity = Connector_receipt "z" } in
  let anchor = { sample with mae_observed_at = 0. } in
  let fork = { anchor with mae_identity = Fork_id "k:a" } in
  let older = { head with mae_observed_at = -1.; mae_identity = Connector_receipt "older" } in
  let items = List.sort compare_entry_desc [ older; anchor; head; fork ] in
  let select ?after first rows =
    match prepare_page ~first ?after () with
    | Ok select_page -> select_page rows
    | Error msg -> Alcotest.fail msg
  in
  let empty = select 0 items in
  Alcotest.(check int) "no edges requested" 0 (List.length empty.edges);
  Alcotest.(check bool) "zero still has next page" true empty.page_info.has_next_page;
  Alcotest.(check (option string)) "empty page has no start" None empty.page_info.start_cursor;
  Alcotest.(check bool) "negative refused" true (Result.is_error (prepare_page ~first:(-1) ()));
  let start = select 2 items in
  Alcotest.(check (option string)) "first tied id" (Some (encode_cursor head))
    start.page_info.start_cursor;
  Alcotest.(check (option string)) "last tied id" (Some (encode_cursor anchor))
    start.page_info.end_cursor;
  let after = encode_cursor anchor in
  List.iter
    (fun rows ->
      let next = select ~after 1 rows in
      Alcotest.(check int) "total before slicing" (List.length rows) next.total_count;
      Alcotest.(check (list string)) "tied timestamp survives anchor eviction"
        [ entry_id fork.mae_identity ]
        (List.map (fun e -> entry_id e.Graphql_relay_connection.node.mae_identity) next.edges);
      Alcotest.(check bool) "page before" true next.page_info.has_previous_page;
      Alcotest.(check bool) "page after" true next.page_info.has_next_page)
    [ items; [ head; fork; older ] ]

let test_webhook_row_says_each_fact_once () =
  with_workspace @@ fun ~base_path ~config ->
  External_activity.observe ~base_path ~owner:External_activity.Installation
    ~key:"delivery-1" ~at:1_760_000_000.
    ~detail:External_activity.Signature_invalid
    (External_activity.Webhook
       { installation = "github-pr"
       ; binding = "pushes"
       ; delivery = External_activity.Rejected 401
       });
  let res =
    exec_ok ~config ~reads_keeper:(fun _ -> true) ~authz_state:Authz_state.empty
      {|
      {
        mergedActivityConnection(first: 5, sources: [PATCHBAY_ADDON]) {
          edges { node { source severity title detailCode routeHref } }
        }
      }
      |}
  in
  let open Yojson.Safe.Util in
  let nodes =
    res |> member "data" |> member "mergedActivityConnection" |> member "edges"
    |> to_list |> List.map (member "node")
  in
  Alcotest.(check (list string)) "the kind and the detail stay out of the title"
    [ {|{"source":"PATCHBAY_ADDON","severity":"WARN","title":"github-pr (webhook_rejected/rejected)","detailCode":"signature_invalid","routeHref":"#/lanes/addons/github-pr"}|} ]
    (List.map Yojson.Safe.to_string nodes)

let test_only_an_approved_settlement_is_info () =
  with_workspace @@ fun ~base_path ~config ->
  let keeper = "asks-first" in
  let authz_state =
    Masc_test_rbac_fixture.with_fixture ~operator_keepers:[ keeper ] (fun fx ->
        (Authz_zone.snapshot fx.zone).state)
  in
  let principal =
    match Keeper_connection_subject.subject_in ~state:authz_state keeper with
    | Some principal -> principal
    | None -> Alcotest.fail "the registered Keeper has no owner"
  in
  let word = Keeper_chat_events.approval_settlement_to_string in
  let expected =
    Keeper_chat_events.
      [ (Answered_approve, "INFO")
      ; (Remembered_approve, "INFO")
      ; (Answered_deny, "WARN")
      ; (Remembered_deny, "WARN")
      ; (Remembered_withheld, "WARN")
      ; (Stopped_after_approval (Live_answer, Recheck_denied), "WARN")
      ; (Stopped_after_approval (Stored_answer, Recheck_timed_out), "WARN")
      ; (Stopped_after_approval (Live_answer, Recheck_cancelled), "WARN")
      ; (Stopped_after_approval (Stored_answer, Recheck_failed), "WARN")
      ; (Timed_out, "WARN")
      ; (Displaced, "WARN")
      ; (Cancelled, "WARN")
      ; (Failed, "WARN")
      ]
  in
  let observe ?(asked_at = 1.) ?(tool = "github_get_pr_info") for_request outcome =
    External_activity.observe_settlement ~base_path
      ~owner:(External_activity.Keeper { name = keeper; principal })
      ~approval_id:(word for_request) ~tool ~asked_at ~at:2. outcome
  in
  List.iter (fun (settlement, _) -> observe settlement settlement) expected;
  (* The log can replay out of order. A stale answer may not undo a
     stop, and a mismatched correction may not change an approval. *)
  let stop = Keeper_chat_events.Stopped_after_approval (Live_answer, Recheck_denied) in
  observe stop Answered_approve;
  observe Remembered_approve stop;
  observe Answered_deny stop;
  observe ~asked_at:0. Answered_approve stop;
  observe ~tool:"other" Answered_approve stop;
  let res =
    exec_ok ~config ~reads_keeper:(fun _ -> true) ~authz_state
      (Printf.sprintf
         {|
      {
        mergedActivityConnection(keeper: %S, sources: [HITL]) {
          edges { node { severity detailCode } }
        }
      }
      |}
         keeper)
  in
  let open Yojson.Safe.Util in
  let severities =
    res |> member "data" |> member "mergedActivityConnection" |> member "edges"
    |> to_list
    |> List.map (fun edge ->
           let node = member "node" edge in
           ( node |> member "detailCode" |> to_string
           , node |> member "severity" |> to_string ))
  in
  Alcotest.(check (list (pair string string)))
    "a call that was not approved stands out"
    (List.sort compare (List.map (fun (s, level) -> (word s, level)) expected))
    (List.sort compare severities)

let test_empty_workspace_creates_no_store_and_reports_authz () =
  with_workspace @@ fun ~base_path ~config ->
  let activity_db =
    Filename.concat (Common.masc_dir_from_base_path ~base_path)
      "external-activity.sqlite3"
  in
  Alcotest.(check bool) "no db before query" false (Sys.file_exists activity_db);
  let res =
    exec_ok ~config ~reads_keeper:(fun _ -> true) ~authz_state:Authz_state.empty
      {|
      {
        mergedActivityConnection(first: 20, sources: [CONNECTOR, PATCHBAY_ADDON, FORK_WALK, HITL]) {
          totalLoaded
          edges { cursor node { entryId source severity observedAt title fieldsJson } }
          pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
          sourceCounts { source count }
          degradedSources
        }
        keeperForksFleet {
          totalOccupied
          totalWaiting
          totalAwaitingHandoff
          totalHeldDestinations
          keepers { keeper journal }
          degradedKeepers
        }
      }
      |}
  in
  Alcotest.(check bool) "still no db after empty query" false
    (Sys.file_exists activity_db);
  let open Yojson.Safe.Util in
  let data = res |> member "data" in
  Alcotest.(check int) "empty merged total" 0
    (data |> member "mergedActivityConnection" |> member "totalLoaded" |> to_int);
  Alcotest.(check int) "empty forks occupied" 0
    (data |> member "keeperForksFleet" |> member "totalOccupied" |> to_int);

  let worker_caller =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  (* Explicit keeper without Operator_admin fails closed even if reads_keeper returns true *)
  let denied =
    exec_ok ~config ~caller:worker_caller ~reads_keeper:(fun _ -> true)
      ~authz_state:Authz_state.empty
      {|
      {
        keeperForksFleet(keeper: "private-keeper") {
          totalOccupied
        }
      }
      |}
  in
  let errs = error_list denied in
  Alcotest.(check bool) "forbidden keeper returns error" true
    (List.length errs >= 1);
  Alcotest.(check (option string)) "FORBIDDEN code" (Some "FORBIDDEN")
    (extension_code (List.hd errs))

let test_tool_boundary_uses_authoritative_addon_reader () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let addon = "masc_status" in
  Graphql_runtime_tools_usage.For_testing.with_lane_addon_exported_tools_reader
    (Some (fun _ -> [ addon ]))
  @@ fun () ->
  let rows =
    exec_ok ~config "{ dashboardTools { tools { name surfaces boundary } } }"
    |> member "data" |> member "dashboardTools" |> member "tools" |> to_list
  in
  let boundary_of row =
    let on surface = List.mem (`String surface) (row |> member "surfaces" |> to_list) in
    if row |> member "name" |> to_string = addon then "LANE_ADDON_EXPORT"
    else if on "public_mcp" then "PUBLIC_MCP"
    else if on "spawned_agent_mcp" then "SPAWNED_AGENT_MCP"
    else "INTERNAL_CORE"
  in
  List.iter
    (fun row ->
      Alcotest.(check string)
        (row |> member "name" |> to_string) (boundary_of row)
        (row |> member "boundary" |> to_string))
    rows;
  List.iter
    (fun boundary ->
      Alcotest.(check bool) ("the list has a tool at " ^ boundary) true
        (List.exists (fun row -> member "boundary" row = `String boundary) rows))
    [ "LANE_ADDON_EXPORT"; "PUBLIC_MCP"; "INTERNAL_CORE" ]

let () =
  Alcotest.run "Graphql_merged_activity"
    [ ( "merged_activity"
      , [ Alcotest.test_case "cursor roundtrip and invalid" `Quick
            test_cursor_roundtrip_and_invalid
        ; Alcotest.test_case "tied and evicted anchors, zero pages" `Quick
            test_page_anchor_and_zero
        ; Alcotest.test_case "a webhook row says each fact once" `Quick
            test_webhook_row_says_each_fact_once
        ; Alcotest.test_case "only an approved settlement is info" `Quick
            test_only_an_approved_settlement_is_info
        ; Alcotest.test_case "empty workspace and authz boundaries" `Quick
            test_empty_workspace_creates_no_store_and_reports_authz
        ; Alcotest.test_case "authoritative tool boundary classification"
            `Quick test_tool_boundary_uses_authoritative_addon_reader
        ] )
    ]
