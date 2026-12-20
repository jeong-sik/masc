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

let test_cursor_roundtrip_and_invalid () =
  let sample : Graphql_merged_activity.entry =
    { mae_entry_id = "conn:abc:123"
    ; mae_source = Mas_connector
    ; mae_severity = Mal_info
    ; mae_observed_at = 1_760_000_000.25
    ; mae_keeper = Some "sangsu"
    ; mae_title = "discord · general (message/received)"
    ; mae_detail_code = None
    ; mae_correlation_id = None
    ; mae_route_href = Some "#/keepers/sangsu"
    ; mae_fields_json = "{}"
    }
  in
  let encoded = Graphql_merged_activity.encode_cursor sample in
  (match Graphql_merged_activity.decode_cursor encoded with
   | Ok c ->
       Alcotest.(check string) "entry id preserved" "conn:abc:123" c.c_entry_id;
       Alcotest.(check int) "rank preserved" 0 c.c_source_rank;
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
    ]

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
          pageInfo { hasNextPage endCursor }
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
  let no_authz_degraded =
    no_authz_forks |> member "data" |> member "mergedActivityConnection"
    |> member "degradedSources" |> to_list |> List.map to_string
  in
  Alcotest.(check bool) "missing authz_state degrades FORK_WALK" true
    (List.mem "fork_walk:authz_state_unavailable" no_authz_degraded);
  Alcotest.(check bool) "missing authz_state fails keeperForksFleet" true
    (List.length (error_list no_authz_forks) >= 1);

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
      ; ( "tool_inventory"
        , `Assoc
            [ ( "tools"
              , `List
                  [ `Assoc
                      [ ("name", `String "core_only_tool")
                      ; ("description", `String "Internal")
                      ; ("surfaces", `List [])
                      ]
                  ; `Assoc
                      [ ("name", `String "public_tool")
                      ; ("description", `String "Public")
                      ; ("surfaces", `List [ `String "public_mcp" ])
                      ]
                  ; `Assoc
                      [ ("name", `String "spawned_tool")
                      ; ("description", `String "Spawned")
                      ; ("surfaces", `List [ `String "spawned_agent_mcp" ])
                      ]
                  ; `Assoc
                      [ ("name", `String "addon_custom_tool")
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
        ; Alcotest.test_case "empty workspace and authz boundaries" `Quick
            test_empty_workspace_creates_no_store_and_reports_authz
        ; Alcotest.test_case "authoritative tool boundary classification"
            `Quick test_tool_boundary_uses_authoritative_addon_reader
        ] )
    ]
