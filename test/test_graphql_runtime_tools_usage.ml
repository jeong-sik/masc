(** Tests for standalone [Graphql_runtime_tools_usage]
    ([Query.dashboardTools], [Query.providerUsageHistory]). *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_runtime_tools_usage_" "" in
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

let id_or_fail label = function
  | Ok v -> v
  | Error err -> Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let with_workspace f =
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Graphql_runtime_tools_usage.For_testing.reset_caches ();
  Fun.protect
    ~finally:(fun () ->
      Graphql_runtime_tools_usage.For_testing.reset_caches ();
      ignore (Workspace.reset config);
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () -> f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ()) ?authz_state
    ?variables_json query =
  let resp =
    Graphql_api.handle_query ~config ~caller ?authz_state ?variables_json
      ~allow_mutations:false ~query ()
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

let make_worker_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let make_player_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let make_narrowed_worker_no_read () =
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-rtu-no-read")
  in
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing =
      Auth.Narrowed_by
        { permission_set_id = ps_id
        ; name = "broadcast-only"
        ; permissions =
            Authz_permission_set_event.Permissions.of_list
              [ Masc_domain.CanBroadcast ]
        }
  }

(* 1. RBAC parity, per-Keeper Sandbox_or_stop gate, and FORBIDDEN vs Failed. *)
let test_authz_and_keeper_surface_access () =
  with_workspace @@ fun ~base_path ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.dashboardTools as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "dashboardTools"
         && perm = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.providerUsageHistory as CanAdmin" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "providerUsageHistory"
         && perm = Graphql_api.Holds Masc_domain.CanAdmin)
       Graphql_api.field_permissions);
  let worker = make_worker_caller () in
  let player = make_player_caller () in
  let narrowed = make_narrowed_worker_no_read () in
  let tools_q = "{ dashboardTools { __typename } }" in
  let history_q = "{ providerUsageHistory { __typename } }" in
  let open Yojson.Safe.Util in
  (* Worker is allowed on dashboardTools (CanReadState), denied on providerUsageHistory (CanAdmin). *)
  let worker_tools = exec_ok ~config ~caller:worker tools_q in
  Alcotest.(check int) "worker allowed on dashboardTools" 0
    (List.length (error_list worker_tools));
  let check_forbidden label ?authz_state caller query =
    let json = exec_ok ~config ~caller ?authz_state query in
    match error_list json with
    | err :: _ ->
        Alcotest.(check (option string))
          (label ^ " carries FORBIDDEN") (Some "FORBIDDEN") (extension_code err)
    | [] -> Alcotest.failf "%s: expected FORBIDDEN error" label
  in
  check_forbidden "worker on CanAdmin providerUsageHistory" worker history_q;
  check_forbidden "player on dashboardTools" player tools_q;
  check_forbidden "player on providerUsageHistory" player history_q;
  check_forbidden "narrowed worker on dashboardTools" narrowed tools_q;
  check_forbidden "narrowed worker on providerUsageHistory" narrowed history_q;
  (* dashboardTools(keeper:) fails closed when authz_state is absent. *)
  let keeper_q =
    {|{ dashboardTools(keeper: "alpha") { __typename ... on DashboardToolsReady { effectiveKeeperSurface { __typename } } } }|}
  in
  check_forbidden "admin without authz_state on dashboardTools(keeper:)"
    (Masc_test_deps.operator_caller ()) keeper_q;
  (* With Authz_zone: Worker cannot inspect Operator Keeper alpha; Admin session can. *)
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "alpha" ]
  @@ fun fx ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  check_forbidden "worker denied Sandbox_or_stop on operator keeper alpha"
    ~authz_state worker keeper_q;
  let admin_resp =
    exec_ok ~config ~caller:(Masc_test_deps.operator_caller ()) ~authz_state
      keeper_q
  in
  Alcotest.(check int) "admin session allowed on operator keeper alpha" 0
    (List.length (error_list admin_resp));
  Alcotest.(check string) "keeper surface resolved as union"
    "DashboardEffectiveKeeperSurfaceUnavailable"
    (admin_resp |> member "data" |> member "dashboardTools"
   |> member "effectiveKeeperSurface" |> member "__typename" |> to_string);
  (* Invalid days returns Failed (no extensions). *)
  let bad_days =
    exec_ok ~config "{ providerUsageHistory(days: 30) { __typename } }"
  in
  match error_list bad_days with
  | err :: _ ->
      Alcotest.(check (option string))
        "invalid days omits extensions" None (extension_code err)
  | [] -> Alcotest.fail "invalid days=30 must return a field error"

(* 2. dashboardTools warming snapshot, published ready snapshot, and standalone fallback. *)
let test_dashboard_tools_warming_ready_and_standalone () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|{
      dashboardTools {
        __typename
        ... on DashboardToolsWarming {
          generatedAt
          staleReason
        }
        ... on DashboardToolsReady {
          generatedAt
          totalCalls
          distinctToolsCalled
          registeredCount
          neverCalledCount
          toolDistribution { total publicCount visible hidden }
          catalogUsage {
            visibleTotal
            visibleCalled
            visibleWithoutObservedCall
            hiddenCalled
            outsideCatalogCalled
          }
          tools {
            name
            description
            registeredSchema
            dispatchRegistered
            directCallAllowed
            visibility
            requiredPermission
            domain
            family
            surfaces
            docRefs
            promptHints
          }
          usageByTool {
            name
            publicNames
            callCount
            successCount
            deferredCount
            failureCount
            p50Ms
            p95Ms
            p99Ms
            meanMs
          }
          neverCalled { name publicNames }
          volumeGcSummary
          keeperCleanupSummary
        }
      }
    }|}
  in
  (* Standalone cold fallback reads live catalog without server hook. *)
  let standalone = exec_ok ~config query in
  Alcotest.(check int) "standalone dashboardTools has no errors" 0
    (List.length (error_list standalone));
  let s_data = standalone |> member "data" |> member "dashboardTools" in
  Alcotest.(check string) "standalone typename" "DashboardToolsReady"
    (s_data |> member "__typename" |> to_string);
  Alcotest.(check bool) "standalone returns non-empty tool inventory" true
    (List.length (s_data |> member "tools" |> to_list) > 0);
  (* Warming published snapshot -> DashboardToolsWarming. *)
  let warming_json =
    `Assoc
      [ ("generated_at", `String "2026-12-15T00:00:00Z")
      ; ("is_warming", `Bool true)
      ; ("stale_reason", `String "warming")
      ]
  in
  Graphql_runtime_tools_usage.For_testing.with_published_tools_reader
    (Some (fun _ -> Some warming_json))
    (fun () ->
      let resp = exec_ok ~config query |> member "data" |> member "dashboardTools" in
      Alcotest.(check string) "warming typename" "DashboardToolsWarming"
        (resp |> member "__typename" |> to_string);
      Alcotest.(check string) "warming staleReason" "warming"
        (resp |> member "staleReason" |> to_string));
  (* Ready published snapshot -> full field parity + volumeGc/keeperCleanup summaries. *)
  let ready_json =
    `Assoc
      [ ("generated_at", `String "2026-12-15T01:00:00Z")
      ; ( "tool_inventory"
        , `Assoc
            [ ( "tools"
              , `List
                  [ `Assoc
                      [ ("name", `String "masc_board_list")
                      ; ("description", `String "List board posts")
                      ; ("registered_schema", `Bool true)
                      ; ("dispatch_registered", `Bool true)
                      ; ("direct_call_allowed", `Bool true)
                      ; ("visibility", `String "default")
                      ; ("requiredPermission", `String "can_read_state")
                      ; ("domain", `String "board")
                      ; ("family", `String "board")
                      ; ("surfaces", `List [ `String "public_mcp" ])
                      ; ("doc_refs", `List [ `String "docs/board.md" ])
                      ; ("prompt_hints", `List [ `String "prefer pagination" ])
                      ]
                  ] )
            ] )
      ; ( "tool_usage"
        , `Assoc
            [ ("total_calls", `Int 42)
            ; ("distinct_tools_called", `Int 1)
            ; ("registered_count", `Int 10)
            ; ("never_called_count", `Int 1)
            ; ( "tool_distribution"
              , `Assoc
                  [ ("total", `Int 10)
                  ; ("public", `Int 4)
                  ; ("visible", `Int 8)
                  ; ("hidden", `Int 2)
                  ] )
            ; ( "catalog_usage"
              , `Assoc
                  [ ("visible_total", `Int 8)
                  ; ("visible_called", `Int 1)
                  ; ("visible_without_observed_call", `Int 7)
                  ; ("hidden_called", `Int 0)
                  ; ("outside_catalog_called", `Int 0)
                  ] )
            ; ( "by_tool"
              , `List
                  [ `Assoc
                      [ ("name", `String "masc_board_list")
                      ; ("public_names", `List [ `String "BoardList" ])
                      ; ("call_count", `Int 42)
                      ; ("success_count", `Int 40)
                      ; ("deferred_count", `Int 1)
                      ; ("failure_count", `Int 1)
                      ; ("p50_ms", `Float 12.5)
                      ; ("p95_ms", `Float 48.0)
                      ; ("p99_ms", `Float 90.0)
                      ; ("mean_ms", `Float 18.2)
                      ]
                  ] )
            ; ( "never_called"
              , `List
                  [ `Assoc
                      [ ("name", `String "masc_unused")
                      ; ("public_names", `List [])
                      ]
                  ] )
            ] )
      ; ("sandbox_volume_gc_report", `Assoc [ ("outcome", `String "pruned_2") ])
      ; ("keeper_cleanup", `Assoc [ ("status", `String "idle") ])
      ]
  in
  Graphql_runtime_tools_usage.For_testing.with_published_tools_reader
    (Some (fun _ -> Some ready_json))
    (fun () ->
      let resp = exec_ok ~config query |> member "data" |> member "dashboardTools" in
      Alcotest.(check string) "ready typename" "DashboardToolsReady"
        (resp |> member "__typename" |> to_string);
      Alcotest.(check int) "totalCalls" 42 (resp |> member "totalCalls" |> to_int);
      Alcotest.(check (option string)) "volumeGcSummary" (Some "pruned_2")
        (resp |> member "volumeGcSummary" |> to_string_option);
      Alcotest.(check (option string)) "keeperCleanupSummary" (Some "idle")
        (resp |> member "keeperCleanupSummary" |> to_string_option);
      let row = List.hd (resp |> member "usageByTool" |> to_list) in
      Alcotest.(check (list string)) "publicNames" [ "BoardList" ]
        (row |> member "publicNames" |> to_list |> List.map to_string);
      Alcotest.(check int) "deferredCount" 1
        (row |> member "deferredCount" |> to_int))

(* 3. providerUsageHistory standalone journal fold (all 6 units + retracted +
      reported_no_windows) and server-hook Unavailable projection. *)
let test_provider_usage_history_journal_and_unavailable () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let query days =
    Printf.sprintf
      {|{
        providerUsageHistory(days: %d) {
          __typename
          ... on ProviderUsageHistoryReady {
            days
            sampling
            unreadableReports
            reportedNoWindows { scopeId observedAt }
            points {
              scopeId
              source
              kind
              limitId
              observedAt
              resetsAt
              unit
              value
              limit
              currency
              total
              remaining
              inUse
            }
          }
          ... on ProviderUsageHistoryUnavailable {
            reason
          }
        }
      }|}
      days
  in
  (* Empty store returns ready with 0 points. *)
  let empty_resp =
    exec_ok ~config (query 14) |> member "data" |> member "providerUsageHistory"
  in
  Alcotest.(check string) "empty store is Ready" "ProviderUsageHistoryReady"
    (empty_resp |> member "__typename" |> to_string);
  Alcotest.(check int) "empty store days=14" 14
    (empty_resp |> member "days" |> to_int);
  Alcotest.(check int) "empty store 0 points" 0
    (List.length (empty_resp |> member "points" |> to_list));
  (* Write real journal lines covering all 6 utilization units + credit_retracted + reported_no_windows. *)
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at
         (Workspace.dated_store_root config)
         Dated_jsonl.Store.Root.Provider_usage_history)
  in
  let now = Time_compat.now () in
  let obs = now -. 60.0 in
  let report_items =
    `List
      [ `Assoc
          [ ("scope_id", `String "scope-a")
          ; ("source", `String "claude_code_rate_limit_event")
          ; ("kind", `String "five_hour")
          ; ("limit_id", `Null)
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Int 1800000000)
          ; ("unit", `String "fraction")
          ; ("value", `Float 0.42)
          ]
      ; `Assoc
          [ ("scope_id", `String "scope-a")
          ; ("source", `String "codex_account_rate_limits_read")
          ; ("kind", `String "seven_day")
          ; ("limit_id", `String "codex-primary")
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Null)
          ; ("unit", `String "percent")
          ; ("value", `Int 65)
          ]
      ; `Assoc
          [ ("scope_id", `String "scope-b")
          ; ("source", `String "openrouter_key_read")
          ; ("kind", `String "provider:API key credit limit")
          ; ("limit_id", `Null)
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Null)
          ; ("unit", `String "usd")
          ; ("value", `Float 12.5)
          ; ("limit", `Float 50.0)
          ]
      ; `Assoc
          [ ("scope_id", `String "scope-b")
          ; ("source", `String "deepseek_balance_read")
          ; ("kind", `String "provider:balance")
          ; ("limit_id", `Null)
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Null)
          ; ("unit", `String "credit_balance")
          ; ("currency", `String "USD")
          ; ("total", `Float 100.0)
          ; ("remaining", `Float 77.5)
          ]
      ; `Assoc
          [ ("scope_id", `String "scope-c")
          ; ("source", `String "openrouter_credits_read")
          ; ("kind", `String "provider:unlimited")
          ; ("limit_id", `Null)
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Null)
          ; ("unit", `String "credit_unlimited")
          ]
      ; `Assoc
          [ ("scope_id", `String "scope-c")
          ; ("source", `String "claude_code_rate_limit_event")
          ; ("kind", `String "provider:overage")
          ; ("limit_id", `Null)
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Null)
          ; ("unit", `String "credit_overage")
          ; ("in_use", `Bool true)
          ]
      ; `Assoc
          [ ("scope_id", `String "scope-c")
          ; ("source", `String "claude_code_rate_limit_event")
          ; ("kind", `String "provider:retracted")
          ; ("limit_id", `Null)
          ; ("observed_at", `Float obs)
          ; ("resets_at", `Null)
          ; ("unit", `String "credit_retracted")
          ]
      ; `Assoc
          [ ("record", `String "complete_snapshot")
          ; ("scope_id", `String "scope-empty")
          ; ("source", `String "codex_account_rate_limits_read")
          ; ("state", `String "reported_no_windows")
          ; ("observed_at", `Float obs)
          ]
      ]
  in
  Dated_jsonl.append store report_items;
  let populated =
    exec_ok ~config (query 7) |> member "data" |> member "providerUsageHistory"
  in
  Alcotest.(check string) "populated typename" "ProviderUsageHistoryReady"
    (populated |> member "__typename" |> to_string);
  Alcotest.(check int) "days=7" 7 (populated |> member "days" |> to_int);
  Alcotest.(check string) "sampling" "latest_provider_report_per_utc_day"
    (populated |> member "sampling" |> to_string);
  let points = populated |> member "points" |> to_list in
  Alcotest.(check int) "6 points (credit_retracted filtered out)" 6
    (List.length points);
  let units =
    List.map (fun p -> p |> member "unit" |> to_string) points
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "all 6 utilization units projected"
    [ "CREDIT_BALANCE"
    ; "CREDIT_OVERAGE"
    ; "CREDIT_UNLIMITED"
    ; "FRACTION"
    ; "PERCENT"
    ; "USD"
    ]
    units;
  let empty_scopes = populated |> member "reportedNoWindows" |> to_list in
  Alcotest.(check int) "1 reportedNoWindows entry" 1 (List.length empty_scopes);
  Alcotest.(check string) "reportedNoWindows scopeId" "scope-empty"
    (List.hd empty_scopes |> member "scopeId" |> to_string);
  (* Server-hook Error projects as ProviderUsageHistoryUnavailable. *)
  Graphql_runtime_tools_usage.For_testing.with_provider_usage_history_reader
    (Some
       (fun _ ~now:_ ~days:_ ->
         Error "provider usage history incomplete: a report could not be stored"))
    (fun () ->
      let unavail =
        exec_ok ~config (query 1)
        |> member "data" |> member "providerUsageHistory"
      in
      Alcotest.(check string) "unavailable typename"
        "ProviderUsageHistoryUnavailable"
        (unavail |> member "__typename" |> to_string);
      Alcotest.(check string) "unavailable reason"
        "provider usage history incomplete: a report could not be stored"
        (unavail |> member "reason" |> to_string))

let test_journal_parity () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config)
         Dated_jsonl.Store.Root.Provider_usage_history)
  in
  let now = Time_compat.now () in
  let row ~scope ~source ~kind ~observed_at extra =
    `Assoc
      ([ "scope_id", `String scope; "source", `String source
       ; "kind", `String kind; "limit_id", `Null; "resets_at", `Null
       ; "observed_at", `Float observed_at ] @ extra)
  in
  let read () =
    exec_ok ~config
      {|{ providerUsageHistory(days: 7) {
            ... on ProviderUsageHistoryReady {
              unreadableReports points { kind value }
            }
          }}|}
    |> member "data" |> member "providerUsageHistory"
  in
  let kinds h = h |> member "points" |> to_list |> List.map (fun p -> member "kind" p |> to_string) in
  Dated_jsonl.append store
    (`List [row ~scope:"key" ~source:"openrouter.key" ~kind:"provider:credit limit"
             ~observed_at:now ["unit", `String "usd"; "value", `Float 1.; "limit", `Null]]);
  let initial = read () in
  let codex kind =
    row ~scope:"account" ~source:"codex.account_rate_limits_read" ~kind ~observed_at:now
      [ "unit", `String "percent"; "value", `Int 55 ]
  in
  Dated_jsonl.append store
    (`List [codex "duration_240m"; codex "five_hour"; codex "duration_60m"]);
  Dated_jsonl.append store
    (`List [row ~scope:"account" ~source:"codex.account_rate_limits_read"
              ~kind:"seven_day" ~observed_at:now
              ["unit", `String "percent"; "value", `Int 12; "role", `String "unknown"]]);
  let updated = read () in
  Alcotest.(check (list string)) "legacy label normalized"
    [ "provider:API key credit limit" ] (kinds initial);
  Alcotest.(check (list string)) "valid windows in server order"
    [ "five_hour"; "duration_60m"; "duration_240m"; "provider:API key credit limit" ]
    (kinds updated);
  Alcotest.(check int) "invalid role reported"
    1 (updated |> member "unreadableReports" |> to_int)

let test_request_aliases () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let tools_reads = ref 0 and history_reads = ref 0 in
  let tools _ =
    incr tools_reads;
    Some (`Assoc ["is_warming", `Bool (!tools_reads = 1)])
  in
  let history _ ~now ~days =
    incr history_reads;
    if !history_reads = 1 then
      Ok (`Assoc ["generated_at", `Float now; "days", `Int days; "points", `List []])
    else Error "store unavailable"
  in
  Graphql_runtime_tools_usage.For_testing.with_published_tools_reader (Some tools) @@ fun () ->
  Graphql_runtime_tools_usage.For_testing.with_provider_usage_history_reader (Some history) @@ fun () ->
  let read () =
    exec_ok ~config
      {|{ t1: dashboardTools { __typename } t2: dashboardTools { __typename }
          h1: providerUsageHistory { __typename } h2: providerUsageHistory(days: 14) { __typename } }|}
    |> member "data"
  in
  let first = read () in
  let second = read () in
  let check data key typename =
    Alcotest.(check string) key typename (data |> member key |> member "__typename" |> to_string)
  in
  List.iter (fun key -> check first key "DashboardToolsWarming"; check second key "DashboardToolsReady")
    ["t1"; "t2"];
  List.iter (fun key -> check first key "ProviderUsageHistoryReady"; check second key "ProviderUsageHistoryUnavailable")
    ["h1"; "h2"];
  Alcotest.(check int) "two tool reads" 2 !tools_reads;
  Alcotest.(check int) "two history reads" 2 !history_reads

let () =
  let open Alcotest in
  run "Graphql_runtime_tools_usage"
    [ ( "authz"
      , [ test_case
            "RBAC parity, Sandbox_or_stop keeper access, and FORBIDDEN vs Failed"
            `Quick test_authz_and_keeper_surface_access
        ] )
    ; ( "dashboardTools"
      , [ test_case "warming snapshot, ready snapshot, and standalone catalog"
            `Quick test_dashboard_tools_warming_ready_and_standalone
        ; test_case "same-operation aliases and fresh next operation"
            `Quick test_request_aliases
        ] )
    ; ( "providerUsageHistory"
      , [ test_case
            "incremental journal fold across all 6 utilization units and unavailable arm"
            `Quick test_provider_usage_history_journal_and_unavailable
        ; test_case "legacy labels, invalid items and server ordering"
            `Quick test_journal_parity
        ] )
    ]
