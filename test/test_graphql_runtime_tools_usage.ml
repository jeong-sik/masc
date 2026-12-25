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
    Masc_test_graphql.handle_query ~config ~caller ?authz_state ?variables_json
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
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.providerUsageHistory as CanAdmin" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "providerUsageHistory"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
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
  (* An authorization state that names no Keeper lets nobody read one. *)
  let keeper_q =
    {|{ dashboardTools(keeper: "alpha") { effectiveKeeperSurface { __typename } } }|}
  in
  check_forbidden "admin over an empty authorization state on dashboardTools(keeper:)"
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

(* 2. dashboardTools joins the live tool list with the live measurements. *)
let seed_metrics calls =
  match
    Tool_metrics.replace_samples (fun record ->
      List.iter
        (fun (tool_name, disposition, duration_ms) ->
          record { Tool_metrics.tool_name; disposition; duration_ms })
        calls;
      Ok ())
  with
  | Ok () -> ()
  | Error () -> Alcotest.fail "the metrics refused their samples"

let read_tools ~config fields =
  let open Yojson.Safe.Util in
  let answer = exec_ok ~config (Printf.sprintf "{ dashboardTools { %s } }" fields) in
  Alcotest.(check int) "no errors" 0 (List.length (error_list answer));
  answer |> member "data" |> member "dashboardTools"

let named name rows =
  let open Yojson.Safe.Util in
  match List.find_opt (fun row -> member "name" row = `String name) (to_list rows) with
  | Some row -> row
  | None -> Alcotest.failf "no row named %s" name

(* [WebSearch] is the name a model sees for [masc_web_search]. *)
let backend = "masc_web_search"
let alias = "WebSearch"

let test_dashboard_tools_joins_list_and_usage () =
  with_workspace @@ fun ~base_path:_ ~config ->
  Fun.protect ~finally:Tool_metrics.clear @@ fun () ->
  let open Yojson.Safe.Util in
  seed_metrics
    [ backend, Completed, 0.
    ; backend, Deferred, 48.
    ; backend, Failed, Float.nan
    ; alias, Completed, 900.
    ; "outside_the_catalog", Failed, -1.
    ];
  let view =
    read_tools ~config
      {|generatedAt totalCalls distinctToolsCalled registeredCount neverCalledCount
        toolDistribution { total publicCount visible hidden }
        catalogUsage {
          visibleTotal visibleCalled visibleWithoutObservedCall hiddenCalled outsideCatalogCalled
        }
        tools {
          name backendToolName description dispatchRegistered directCallAllowed visibility
          requiredPermission domain family surfaces docRefs promptHints
          usage { name callCount failureCount deferredCount p95Ms durationObservedCount }
        }
        usageByTool {
          name publicNames callCount successCount deferredCount failureCount
          durationObservedCount p50Ms p95Ms p99Ms meanMs
        }
        neverCalled { name publicNames }|}
  in
  let tools = view |> member "tools" in
  Alcotest.(check int) "an alias does not inflate the total" 5
    (view |> member "totalCalls" |> to_int);
  let shown = named alias tools |> member "usage" in
  Alcotest.(check string) "the alias names its backend" backend
    (named alias tools |> member "backendToolName" |> to_string);
  Alcotest.(check bool) "both names show one observation" true
    (Yojson.Safe.equal shown (named backend tools |> member "usage"));
  let counted = named backend (view |> member "usageByTool") in
  Alcotest.(check bool) "the count names the alias a model calls" true
    (List.mem (`String alias) (counted |> member "publicNames" |> to_list));
  Alcotest.(check int) "every outcome is a call" 3 (shown |> member "callCount" |> to_int);
  Alcotest.(check int) "only timed calls rank" 2
    (shown |> member "durationObservedCount" |> to_int);
  Alcotest.(check (float 0.)) "a call recorded under the alias cannot supply the p95" 48.
    (shown |> member "p95Ms" |> to_float);
  let uncalled visibility =
    to_list tools
    |> List.filter (fun row ->
      member "visibility" row = `String visibility
      && not (List.mem (row |> member "backendToolName") [ `String backend; `String alias ]))
    |> List.map (member "usage")
  in
  let listed = uncalled "default" and hidden = uncalled "hidden" in
  Alcotest.(check bool) "a visible tool nobody called shows zero calls and no percentile" true
    (listed <> []
     && List.for_all
          (fun usage -> member "callCount" usage = `Int 0 && member "p95Ms" usage = `Null)
          listed);
  Alcotest.(check bool) "a hidden tool nobody called has no observation" true
    (hidden <> [] && List.for_all (( = ) `Null) hidden)

let test_dashboard_tools_reads_again_each_operation () =
  with_workspace @@ fun ~base_path:_ ~config ->
  Fun.protect ~finally:Tool_metrics.clear @@ fun () ->
  let open Yojson.Safe.Util in
  let exported = ref [] in
  Graphql_runtime_tools_usage.For_testing.with_lane_addon_exported_tools_reader
    (Some (fun _ -> !exported)) @@ fun () ->
  let check label ~calls ~addon =
    let row =
      read_tools ~config "tools { name boundary usage { callCount } }"
      |> member "tools" |> named backend
    in
    Alcotest.(check int) (label ^ ": calls") calls
      (row |> member "usage" |> member "callCount" |> to_int);
    Alcotest.(check bool) (label ^ ": served by an add-on") addon
      (member "boundary" row = `String "LANE_ADDON_EXPORT")
  in
  seed_metrics [ backend, Completed, 1. ];
  check "first" ~calls:1 ~addon:false;
  seed_metrics [ backend, Completed, 1.; backend, Completed, 1. ];
  check "after a call" ~calls:2 ~addon:false;
  exported := [ backend ];
  check "after an add-on exports the name" ~calls:2 ~addon:true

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
              kind { __typename ... on UsageWindowKindNamed { name } ... on UsageWindowKindMinutes { minutes } ... on UsageWindowKindLabel { label limit } }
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
              unreadableReports points {
                kind { __typename ... on UsageWindowKindNamed { name } ... on UsageWindowKindMinutes { minutes } ... on UsageWindowKindLabel { label limit } }
                value
              }
            }
          }}|}
    |> member "data" |> member "providerUsageHistory"
  in
  let kinds h =
    h |> member "points" |> to_list |> List.map (fun p ->
      let kind = member "kind" p in
      match kind |> member "__typename" |> to_string with
      | "UsageWindowKindNamed" -> kind |> member "name" |> to_string
      | "UsageWindowKindMinutes" -> string_of_int (kind |> member "minutes" |> to_int)
      | _ -> kind |> member "limit" |> to_string)
  in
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
    [ "KEY_CREDIT" ] (kinds initial);
  Alcotest.(check (list string)) "valid windows in server order"
    [ "FIVE_HOUR"; "60"; "240"; "KEY_CREDIT" ]
    (kinds updated);
  Alcotest.(check int) "invalid role reported"
    1 (updated |> member "unreadableReports" |> to_int)

let test_request_aliases () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let tools_reads = ref 0 and history_reads = ref 0 in
  let exported _ = incr tools_reads; [] in
  let history _ ~now ~days =
    incr history_reads;
    if !history_reads = 1 then
      Ok
        { Runtime_provider_usage_history_projection.days
        ; generated_at = now
        ; sampling = "latest_provider_report_per_utc_day"
        ; unreadable_reports = 0
        ; reported_no_windows = []
        ; points = []
        }
    else Error "store unavailable"
  in
  Graphql_runtime_tools_usage.For_testing.with_lane_addon_exported_tools_reader (Some exported) @@ fun () ->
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
  List.iter (fun key -> check first key "DashboardTools"; check second key "DashboardTools")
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
      , [ test_case "the list joins the measurements of each backend"
            `Quick test_dashboard_tools_joins_list_and_usage
        ; test_case "every operation reads usage and add-on exports again"
            `Quick test_dashboard_tools_reads_again_each_operation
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
