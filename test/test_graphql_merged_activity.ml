(** Tests for [Graphql_merged_activity] and
    [DashboardToolInventoryEntry.boundary]. *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_merged_activity_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let cleanup_dir dir =
  let rec rm path =
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR ->
        Array.iter
          (fun name -> rm (Filename.concat path name))
          (Sys.readdir path);
        Unix.rmdir path
    | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO
    | Unix.S_SOCK ->
        Unix.unlink path
  in
  try rm dir with Unix.Unix_error _ | Sys_error _ -> ()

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
    Graphql_api.handle_query ~config ~caller ?reads_keeper ?authz_state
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
    ; "v1:0_0:0:conn:1"
    ; "v1:+1:0:conn:1"
    ; "v1:0x1:0:conn:1"
    ; "v1:ABCDEF:0:conn:1"
    ; "v1:00:0:conn:1"
    ; "v1:0:+1:conn:1"
    ; "v1:0:00:conn:1"
    ; "v1:0:0:"
    ; "v1:0:5:conn:1"
    ; "v1:0:0:log:1"
    ; "v1:0:4:log:+1"
    ; "v1:0:4:log:01"
    ; "v1:0:4:log:-1"
    ; "v1:7ff0000000000000:0:conn:1"
    ; Base64.encode_string "mergedActivity:8000000000000000:1:fork:1"
    ; Base64.encode_string "mergedActivity:0000000000000000:01:fork:1"
    ; Base64.encode_string "other:0000000000000000:1:fork:1"
    ; Base64.encode_string "mergedActivity:v3:0000000000000000:4:log:99"
    ; Base64.encode_string "mergedActivity:v2:0000000000000000:4:log:01"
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
  List.iter
    (fun after ->
      List.iter
        (fun rows ->
          let next = select ~after 1 rows in
          Alcotest.(check int) "total before slicing" (List.length rows) next.total_count;
          Alcotest.(check (list string)) "tied timestamp survives anchor eviction"
            [ entry_id fork.mae_identity ]
            (List.map (fun e -> entry_id e.Graphql_relay_connection.node.mae_identity) next.edges);
          Alcotest.(check bool) "page before" true next.page_info.has_previous_page;
          Alcotest.(check bool) "page after" true next.page_info.has_next_page)
        [ items; [ head; fork; older ] ])
    [ encode_cursor anchor; "v1:0:0:conn:abc:123" ]

let test_log_sequence_order () =
  let open Graphql_merged_activity in
  let log seq = { sample with mae_observed_at = 0.; mae_identity = Log_sequence seq } in
  let snapshot = List.map log [ 100; 9; 12; 99; 2; 101 ] in
  let read ?after n rows =
    match prepare_page ~first:n ?after () with
    | Ok select -> select rows
    | Error msg -> Alcotest.fail msg
  in
  let ids (page : entry Graphql_relay_connection.connection) =
    List.map (fun edge -> entry_id edge.Graphql_relay_connection.node.mae_identity) page.edges
  in
  let first = read 2 snapshot in
  Alcotest.(check (list string)) "log sequence, newest first"
    [ "log:101"; "log:100" ] (ids first);
  let evicted = List.map log [ 101; 9; 12; 99; 2 ] in
  let after = Option.get first.page_info.end_cursor in
  Alcotest.(check (list string)) "numeric anchor evicted"
    [ "log:99"; "log:12"; "log:9"; "log:2" ] (ids (read ~after 6 evicted));
  let tagged_anchor = "v1:0:4:log:99" in
  let initial_relay = Base64.encode_string "mergedActivity:0000000000000000:4:log:99" in
  let legacy = read ~after:tagged_anchor 2 snapshot in
  Alcotest.(check (list string)) "untagged Relay anchors keep lexical order"
    (ids legacy) (ids (read ~after:initial_relay 2 snapshot));
  Alcotest.(check (list string)) "in-flight lexical page"
    [ "log:9"; "log:2" ] (ids legacy);
  let after = Option.get legacy.page_info.end_cursor in
  let changed = List.map log [ 9; 101; 99; 100; 12 ] in
  Alcotest.(check (list string)) "opaque continuation keeps the legacy order"
    [ "log:12"; "log:101"; "log:100" ] (ids (read ~after 6 changed))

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

  (* Worker cannot read SYSTEM_LOG -> degradedSources reports system_log:admin_required *)
  let worker_caller =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  let worker_res =
    exec_ok ~config ~caller:worker_caller ~reads_keeper:(fun _ -> false)
      {|
      {
        mergedActivityConnection(first: 10, sources: [SYSTEM_LOG]) {
          totalLoaded
          degradedSources
        }
      }
      |}
  in
  let degraded =
    worker_res |> member "data" |> member "mergedActivityConnection"
    |> member "degradedSources" |> to_list |> List.map to_string
  in
  Alcotest.(check bool) "admin required marker present" true
    (List.mem "system_log:admin_required" degraded);

  (* Missing authz_state fails closed for both FORK_WALK and keeperForksFleet *)
  let no_authz_forks =
    exec_ok ~config ~reads_keeper:(fun _ -> true)
      {|
      {
        mergedActivityConnection(first: 10, sources: [FORK_WALK]) {
          totalLoaded
          degradedSources
        }
        keeperForksFleet {
          totalOccupied
        }
      }
      |}
  in
  (* A failing non-null root nulls the whole data object. Read the degraded
     connection alone as well, so the two assertions test different paths. *)
  Alcotest.(check bool) "non-null root failure bubbles" true
    (List.assoc_opt "data" (to_assoc no_authz_forks) = Some `Null);
  Alcotest.(check bool) "missing authz_state fails keeperForksFleet" true
    (List.exists
       (fun error -> member "path" error = `List [ `String "keeperForksFleet" ])
       (error_list no_authz_forks));
  let only_feed =
    exec_ok ~config ~reads_keeper:(fun _ -> true)
      "{ mergedActivityConnection(sources: [FORK_WALK]) { degradedSources } }"
  in
  let no_authz_degraded =
    only_feed |> member "data" |> member "mergedActivityConnection"
    |> member "degradedSources" |> to_list |> List.map to_string
  in
  Alcotest.(check bool) "missing authz_state degrades FORK_WALK" true
    (List.mem "fork_walk:authz_state_unavailable" no_authz_degraded);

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
  let fake_tools_json =
    `Assoc
      [ ("generated_at", `String "2026-12-20T00:00:00Z")
      ; ("tool_usage", Tool_unified.summary_report ())
      ; ( "tool_inventory"
        , `Assoc
            [ ( "tools"
              , `List
                  [ `Assoc
                      [ ("name", `String "core_only_tool")
                      ; ("backend_tool_name", `String "core_only_tool")
                      ; ("description", `String "Internal")
                      ; ("surfaces", `List [])
                      ]
                  ; `Assoc
                      [ ("name", `String "public_tool")
                      ; ("backend_tool_name", `String "public_tool")
                      ; ("description", `String "Public")
                      ; ("surfaces", `List [ `String "public_mcp" ])
                      ]
                  ; `Assoc
                      [ ("name", `String "spawned_tool")
                      ; ("backend_tool_name", `String "spawned_tool")
                      ; ("description", `String "Spawned")
                      ; ("surfaces", `List [ `String "spawned_agent_mcp" ])
                      ]
                  ; `Assoc
                      [ ("name", `String "addon_custom_tool")
                      ; ("backend_tool_name", `String "addon_custom_tool")
                      ; ("description", `String "Addon")
                      ; ("surfaces", `List [ `String "public_mcp" ])
                      ]
                  ] )
            ] )
      ]
  in
  Graphql_runtime_tools_usage.For_testing.with_published_tools_reader
    (Some (fun _ -> Some fake_tools_json))
  @@ fun () ->
  Graphql_runtime_tools_usage.For_testing.with_lane_addon_exported_tools_reader
    (Some (fun _ -> [ "addon_custom_tool" ]))
  @@ fun () ->
  let res =
    exec_ok ~config
      {|
      {
        dashboardTools {
          __typename
          ... on DashboardToolsReady {
            tools { name boundary }
          }
        }
      }
      |}
  in
  let open Yojson.Safe.Util in
  let boundaries =
    res |> member "data" |> member "dashboardTools" |> member "tools"
    |> to_list
    |> List.map (fun row ->
           ( row |> member "name" |> to_string
           , row |> member "boundary" |> to_string ))
  in
  Alcotest.(check (list (pair string string)))
    "authoritative boundaries"
    [ ("core_only_tool", "INTERNAL_CORE")
    ; ("public_tool", "PUBLIC_MCP")
    ; ("spawned_tool", "SPAWNED_AGENT_MCP")
    ; ("addon_custom_tool", "LANE_ADDON_EXPORT")
    ]
    boundaries

let () =
  Alcotest.run "Graphql_merged_activity"
    [ ( "merged_activity"
      , [ Alcotest.test_case "cursor roundtrip and invalid" `Quick
            test_cursor_roundtrip_and_invalid
        ; Alcotest.test_case "tied and evicted anchors, old cursors, zero pages" `Quick
            test_page_anchor_and_zero
        ; Alcotest.test_case "log order through fresh and v1 continuations" `Quick
            test_log_sequence_order
        ; Alcotest.test_case "empty workspace and authz boundaries" `Quick
            test_empty_workspace_creates_no_store_and_reports_authz
        ; Alcotest.test_case "authoritative tool boundary classification"
            `Quick test_tool_boundary_uses_authoritative_addon_reader
        ] )
    ]
