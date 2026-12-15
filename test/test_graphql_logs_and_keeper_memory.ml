(** Contract tests for standalone [Graphql_logs_and_keeper_memory]:
    - [Query.dashboardLogs]
    - [Query.keeperSandboxLogs]
    - [Query.keeperMemoryFacts]
    - [Query.keeperMemoryJournal]
    - [Query.keeperMemoryOsInternals]
    - [Query.keeperPersonalMemory]
    - [Query.keeperMemoryHealth] *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_logs_and_keeper_memory_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else (
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      (match Sys.readdir path with
       | entries ->
           Array.iter
             (fun name -> remove_tree (Filename.concat path name))
             entries
       | exception Sys_error _ -> ());
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | { Unix.st_kind = Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ }
    -> (
      try Unix.unlink path with Unix.Unix_error _ -> ())

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let with_workspace f =
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" None @@ fun () ->
  Config_dir_resolver.reset ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      remove_tree base_path)
    (fun () ->
      Graphql_logs_and_keeper_memory.For_testing.with_server_memory_health_reader
        None (fun () ->
          Graphql_logs_and_keeper_memory.For_testing.with_sandbox_logs_reader
            None (fun () -> f ~base_path ~config)))

let make_worker_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ()) ?reads_keeper
    ?authz_state query =
  let resp =
    Graphql_api.handle_query ~config ~caller ?reads_keeper ?authz_state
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

let only_error json =
  match error_list json with
  | [ err ] -> err
  | _ ->
      Alcotest.failf "expected single GraphQL error, got %s"
        (Yojson.Safe.to_string json)

let error_code err =
  let open Yojson.Safe.Util in
  match err |> member "extensions" with
  | `Assoc _ as ext -> ext |> member "code" |> to_string_option
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      None

let check_forbidden label json =
  Alcotest.(check (option string))
    label (Some "FORBIDDEN")
    (error_code (only_error json))

let check_failed_not_forbidden label json =
  let err = only_error json in
  Alcotest.(check bool)
    (label ^ " must not be FORBIDDEN")
    true
    (error_code err <> Some "FORBIDDEN")

let test_dashboard_logs_rbac_and_validation () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    "{ dashboardLogs(limit: 5, level: \"INFO\") { dashboardSurface source \
     returned total ring { startSeq total droppedBefore } retention { scope \
     buffer keepDays } query { limit level appliedLevel minLevel } entries { \
     seq ts level source module keeperName message detailsJson \
     diagnosticRecorded } } }"
  in
  (* Non-admin Worker is FORBIDDEN *)
  let denied = exec_ok ~config ~caller:(make_worker_caller ()) query in
  check_forbidden "worker dashboardLogs forbidden" denied;
  (* Admin succeeds *)
  let ok_json = exec_ok ~config query in
  Alcotest.(check int) "admin dashboardLogs no errors" 0
    (List.length (error_list ok_json));
  let open Yojson.Safe.Util in
  let logs = ok_json |> member "data" |> member "dashboardLogs" in
  Alcotest.(check string) "dashboardSurface" "/api/v1/dashboard/logs"
    (logs |> member "dashboardSurface" |> to_string);
  Alcotest.(check string) "source" "MASC_LOG_RING"
    (logs |> member "source" |> to_string);
  Alcotest.(check int) "query.limit" 5
    (logs |> member "query" |> member "limit" |> to_int);
  Alcotest.(check string) "query.appliedLevel" "INFO"
    (logs |> member "query" |> member "appliedLevel" |> to_string);
  (* Invalid level rejected *)
  let bad_level =
    exec_ok ~config "{ dashboardLogs(level: \"TRACE\") { returned } }"
  in
  check_failed_not_forbidden "invalid log level" bad_level;
  (* Invalid category rejected *)
  let bad_cat =
    exec_ok ~config "{ dashboardLogs(category: [\"no_such_cat\"]) { returned } }"
  in
  check_failed_not_forbidden "invalid log category" bad_cat;
  (* Installation conflict rejected *)
  let conflict =
    exec_ok ~config
      "{ dashboardLogs(installation: \"ego\", module: \"Server\") { returned } }"
  in
  check_failed_not_forbidden "installation conflict" conflict

let test_dashboard_logs_installation_daily_files () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let logs_dir = Filename.concat (Workspace.masc_dir config) Common.logs_dirname in
  let today_path =
    Log.Ring.log_file_path logs_dir (Log.format_utc_date_of (Time_compat.now ()))
  in
  let valid_row =
    Yojson.Safe.to_string
      (`Assoc
         [ ("seq", `Int 42)
         ; ("ts", `String "2026-12-15T04:00:00Z")
         ; ("level", `String "INFO")
         ; ("source", `String "structured")
         ; ("module", `String "Addon")
         ; ("keeper_name", `String "system")
         ; ("turn_id", `Null)
         ; ("message", `String "worker ready")
         ; ("details", `Assoc [ ("installation_id", `String "browser-ego") ])
         ; ("category", `Null)
         ; ("diagnostic_kind", `Null)
         ])
  in
  let torn_row = "{\"installation_id\":\"browser-ego\",\"truncated\":" in
  write_file today_path (valid_row ^ "\n" ^ torn_row ^ "\n");
  let res =
    exec_ok ~config
      "{ dashboardLogs(limit: 10, level: \"INFO\", installation: \"browser-ego\") \
       { source returned query { installation unreadableRows } entries { seq \
       message detailsJson } } }"
  in
  Alcotest.(check int) "installation logs no errors" 0
    (List.length (error_list res));
  let open Yojson.Safe.Util in
  let logs = res |> member "data" |> member "dashboardLogs" in
  Alcotest.(check string) "source daily files" "SYSTEM_LOG_DAILY_FILES"
    (logs |> member "source" |> to_string);
  Alcotest.(check int) "returned 1 row" 1 (logs |> member "returned" |> to_int);
  Alcotest.(check (option string)) "query.installation" (Some "browser-ego")
    (logs |> member "query" |> member "installation" |> to_string_option);
  Alcotest.(check (option int)) "query.unreadableRows" (Some 1)
    (logs |> member "query" |> member "unreadableRows" |> to_int_option)

let auth_session_caller ~trusted ~(fx : Masc_test_rbac_fixture.t) cookie =
  let req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value cookie ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match
    Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req
  with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
      Alcotest.fail "fixture session cookie refused by Auth_gate"

let auth_pat_caller ~trusted ~(fx : Masc_test_rbac_fixture.t) pat =
  let req : Auth_gate.request =
    { credentials =
        { authorization =
            [ "Bearer " ^ Authz_credential_token.Pat.to_string pat ]
        ; internal_token = []
        ; session_cookies = []
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match
    Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req
  with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
      Alcotest.fail "fixture PAT refused by Auth_gate"

let test_keeper_sandbox_logs_authz_and_variants () =
  with_workspace @@ fun ~base_path ~config ->
  let query =
    "{ keeperSandboxLogs(keeper: \"alpha\", tail: 100) { __typename ... on \
     KeeperSandboxLogsSnapshot { keeper backend state reason reasonCode \
     kataHostEnvironmentAlignment tail instances { instanceId instanceName \
     running stdout stderr error } } ... on KeeperSandboxLogsNotFound { keeper \
     message } ... on KeeperSandboxLogsBackendFailed { keeper message } } }"
  in
  (* Fail closed when authz_state is absent *)
  let no_state = exec_ok ~config query in
  check_failed_not_forbidden "missing authz_state fails closed" no_state;
  (* Blank keeper name rejected *)
  let blank =
    exec_ok ~config "{ keeperSandboxLogs(keeper: \"   \") { __typename } }"
  in
  check_failed_not_forbidden "blank keeper name fails" blank;
  (* Authorized admin session + RBAC fixture + injected sandbox logs reader *)
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "alpha" ]
  @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"worker-keeper" ~engine_name:"worker-keeper";
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let admin_session = auth_session_caller ~trusted ~fx fx.admin_session in
  let worker_session = auth_session_caller ~trusted ~fx fx.worker_session in
  let worker_pat = auth_pat_caller ~trusted ~fx fx.worker_pat in
  let read_only_worker_pat =
    { worker_pat with
      Auth_gate.pat_binding =
        Authz_types.Pat_binding.Pat
          { Authz_types.Pat_scope.scope =
              { Authz_types.Authorization_scope.runtimes =
                  Authz_types.Runtime_scope.all
              ; channels = Authz_types.Channel_scope.all
              ; allowed_effects =
                  Authz_types.Effect_scope.only
                    (Authz_types.Effect.Set.singleton
                       Authz_types.Effect.Read_state)
              }
          ; expires_at = None
          }
    }
  in
  let sample_snapshot =
    `Assoc
      [ ("keeper", `String "alpha")
      ; ("backend", `String "docker")
      ; ("state", `String "available")
      ; ("reason", `Null)
      ; ("reason_code", `Null)
      ; ("kata_host_environment_alignment", `String "selectors_match")
      ; ("tail", `Int 100)
      ; ( "instances"
        , `List
            [ `Assoc
                [ ("instance_id", `String "cid-1")
                ; ("instance_name", `String "masc-alpha-1")
                ; ("running", `Bool true)
                ; ("stdout", `String "hello\n")
                ; ("stderr", `String "")
                ; ("error", `Null)
                ]
            ] )
      ]
  in
  Graphql_logs_and_keeper_memory.For_testing.with_sandbox_logs_reader
    (Some
       (fun ~config:_ ~keeper_name:_ ~timeout_sec:_ ~tail:_ ->
         Ok sample_snapshot))
    (fun () ->
      let ok_json = exec_ok ~config ~caller:admin_session ~authz_state query in
      Alcotest.(check int) "sandbox logs snapshot no errors" 0
        (List.length (error_list ok_json));
      let open Yojson.Safe.Util in
      let node = ok_json |> member "data" |> member "keeperSandboxLogs" in
      Alcotest.(check string) "typename" "KeeperSandboxLogsSnapshot"
        (node |> member "__typename" |> to_string);
      Alcotest.(check string) "state" "AVAILABLE"
        (node |> member "state" |> to_string);
      Alcotest.(check (option string)) "kata alignment" (Some "SELECTORS_MATCH")
        (node |> member "kataHostEnvironmentAlignment" |> to_string_option);
      Alcotest.(check int) "instance count" 1
        (node |> member "instances" |> to_list |> List.length);
      (* Non-owner worker is FORBIDDEN on operator keeper *)
      let worker_denied =
        exec_ok ~config ~caller:worker_session ~authz_state query
      in
      check_forbidden "worker sandbox logs forbidden" worker_denied;
      (* Read-only PAT lacking own_keeper is FORBIDDEN even on own keeper *)
      let ro_pat_denied =
        exec_ok ~config ~caller:read_only_worker_pat ~authz_state
          "{ keeperSandboxLogs(keeper: \"worker-keeper\") { __typename } }"
      in
      check_forbidden "read-only PAT sandbox logs forbidden" ro_pat_denied);
  (* Not found & backend failed variants *)
  Graphql_logs_and_keeper_memory.For_testing.with_sandbox_logs_reader
    (Some
       (fun ~config:_ ~keeper_name:_ ~timeout_sec:_ ~tail:_ ->
         Error Keeper_sandbox_control.Sandbox_logs_keeper_not_found))
    (fun () ->
      let nf = exec_ok ~config ~caller:admin_session ~authz_state query in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "not found typename" "KeeperSandboxLogsNotFound"
        (nf |> member "data" |> member "keeperSandboxLogs"
        |> member "__typename" |> to_string));
  Graphql_logs_and_keeper_memory.For_testing.with_sandbox_logs_reader
    (Some
       (fun ~config:_ ~keeper_name:_ ~timeout_sec:_ ~tail:_ ->
         Error
           (Keeper_sandbox_control.Sandbox_logs_backend_failed "daemon down")))
    (fun () ->
      let bf = exec_ok ~config ~caller:admin_session ~authz_state query in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "backend failed typename"
        "KeeperSandboxLogsBackendFailed"
        (bf |> member "data" |> member "keeperSandboxLogs"
        |> member "__typename" |> to_string))

let test_keeper_memory_reads_privacy_and_absent () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let facts_q =
    "{ keeperMemoryFacts(keeper: \"alpha\") { keeper dashboardSurface ordinary \
     { __typename ... on KeeperMemoryOrdinaryAbsent { present } } sourceBound \
     { __typename ... on KeeperMemorySourceBoundAbsent { present } } \
     searchHistory { source scope status unreadableRows unlinkedSearches } \
     eventsUnreadableLines eventsReadError } }"
  in
  let journal_q =
    "{ keeperMemoryJournal(keeper: \"alpha\", limit: 10, includeActivity: true) \
     { __typename ... on KeeperMemoryJournalSnapshot { keeper dashboardSurface \
     returned undecodableLines entries { __typename } activity { limit \
     journalLines events { identity } notes } } } }"
  in
  let internals_q =
    "{ keeperMemoryOsInternals(keeper: \"alpha\") { keeper dashboardSurface \
     compaction { present epochCount archivedTurnsCount anchorBytes \
     observationsCount readError } canonicalTurns { present turnCount \
     historyResetsCount readError } memoryDigest { present bytes factCount \
     derivedCount } librarianMolt { writerKind writerState pendingMoltJson \
     pendingMoltCategories availableActs } } }"
  in
  let personal_q =
    "{ keeperPersonalMemory(keeper: \"alpha\") { __typename ... on \
     KeeperPersonalMemoryAbsent { keeper present } } }"
  in
  (* A Worker holds CanReadState, so only the per-Keeper read judge decides:
     the Worker that may read the Keeper gets its facts and journal (as over
     REST), and a Keeper the judge refuses stays FORBIDDEN. *)
  let allow_all _ = true in
  List.iter
    (fun (label, q) ->
      Alcotest.(check int)
        (label ^ " worker reads when the judge allows")
        0
        (List.length
           (error_list
              (exec_ok ~config ~caller:(make_worker_caller ())
                 ~reads_keeper:allow_all q))))
    [ ("facts", facts_q); ("journal", journal_q) ];
  List.iter
    (fun (label, q) ->
      check_forbidden
        (label ^ " worker denied when the judge denies")
        (exec_ok ~config ~caller:(make_worker_caller ())
           ~reads_keeper:(fun _ -> false) q))
    [ ("facts", facts_q); ("journal", journal_q) ];
  (* Fail closed when reads_keeper judge is missing *)
  List.iter
    (fun (label, q) ->
      check_failed_not_forbidden (label ^ " missing judge") (exec_ok ~config q))
    [ ("facts", facts_q)
    ; ("journal", journal_q)
    ; ("internals", internals_q)
    ; ("personal", personal_q)
    ];
  (* FORBIDDEN when reads_keeper denies keeper *)
  let deny_all _ = false in
  List.iter
    (fun (label, q) ->
      check_forbidden (label ^ " denied")
        (exec_ok ~config ~reads_keeper:deny_all q))
    [ ("facts", facts_q)
    ; ("journal", journal_q)
    ; ("internals", internals_q)
    ; ("personal", personal_q)
    ];
  (* Allowed reader gets clean absent/empty snapshots *)
  let allow_alpha k = String.equal k "alpha" in
  let open Yojson.Safe.Util in
  let facts_res = exec_ok ~config ~reads_keeper:allow_alpha facts_q in
  Alcotest.(check int) "facts ok" 0 (List.length (error_list facts_res));
  Alcotest.(check string) "ordinary absent" "KeeperMemoryOrdinaryAbsent"
    (facts_res |> member "data" |> member "keeperMemoryFacts"
    |> member "ordinary" |> member "__typename" |> to_string);
  Alcotest.(check string) "searchHistory ABSENT" "ABSENT"
    (facts_res |> member "data" |> member "keeperMemoryFacts"
    |> member "searchHistory" |> member "status" |> to_string);
  let journal_res = exec_ok ~config ~reads_keeper:allow_alpha journal_q in
  Alcotest.(check int) "journal ok" 0 (List.length (error_list journal_res));
  Alcotest.(check string) "journal snapshot" "KeeperMemoryJournalSnapshot"
    (journal_res |> member "data" |> member "keeperMemoryJournal"
    |> member "__typename" |> to_string);
  Alcotest.(check int) "activity limit" 10
    (journal_res |> member "data" |> member "keeperMemoryJournal"
    |> member "activity" |> member "limit" |> to_int);
  let internals_res = exec_ok ~config ~reads_keeper:allow_alpha internals_q in
  Alcotest.(check int) "internals ok" 0 (List.length (error_list internals_res));
  Alcotest.(check string) "writerKind none_in_process" "none_in_process"
    (internals_res |> member "data" |> member "keeperMemoryOsInternals"
    |> member "librarianMolt" |> member "writerKind" |> to_string);
  let personal_res = exec_ok ~config ~reads_keeper:allow_alpha personal_q in
  Alcotest.(check int) "personal ok" 0 (List.length (error_list personal_res));
  Alcotest.(check string) "personal absent" "KeeperPersonalMemoryAbsent"
    (personal_res |> member "data" |> member "keeperPersonalMemory"
    |> member "__typename" |> to_string)

let sample_health_row_json ~keeper_id ~facts ~alerts =
  let zero_pass =
    `Assoc
      [ ("added", `Int 0)
      ; ("absorbed", `Int 0)
      ; ("superseded", `Int 0)
      ; ("dropped", `Int 0)
      ]
  in
  `Assoc
    [ ("keeper_id", `String keeper_id)
    ; ("revision", `Int 3)
    ; ("updated_at", `Float 1_700_000_000.0)
    ; ("facts", `Int facts)
    ; ("observed_facts", `Int facts)
    ; ("derived_facts", `Int 0)
    ; ("support_invalidations", `Int 0)
    ; ("snapshot_bytes", `Int (facts * 64))
    ; ("added", `Int 1)
    ; ("removed", `Int 0)
    ; ("snapshot_present", `Bool true)
    ; ("age_bins", `Null)
    ; ("facts_by_hour", `List [])
    ; ( "changes_since_start"
      , `Assoc
          [ ("admission", zero_pass)
          ; ("durable", zero_pass)
          ; ("continuity", zero_pass)
          ; ("cleanup", zero_pass)
          ; ("keeper_write", zero_pass)
          ; ("keeper_delete", zero_pass)
          ; ("operator_delete", zero_pass)
          ] )
    ; ("writer", `Assoc [ ("kind", `String "none_in_process") ])
    ; ("librarian_failures", `Int 0)
    ; ("vision_ingest_errors", `Int 0)
    ; ("vision_ingest_error_reasons", `List [])
    ; ("read_error", `Null)
    ; ("source_revision", `Int 0)
    ; ("source_facts", `Int 0)
    ; ("source_invalidations", `Int 0)
    ; ("source_snapshot_bytes", `Int 0)
    ; ("source_snapshot_present", `Bool false)
    ; ("source_read_error", `Null)
    ; ("alerts", `List alerts)
    ]

let test_keeper_memory_health_filtering_and_totals () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let fleet_q =
    "{ keeperMemoryHealth { schema generatedAt keepers { keeperId facts \
     writerKind alerts { code severity } } keeper { keeperId } totals { facts \
     observedFacts snapshotBytes } alertSummary { totalAlerts warnAlerts \
     errorAlerts keepersWithAlerts } } }"
  in
  (* Fail closed when reads_keeper is missing *)
  check_failed_not_forbidden "health missing judge" (exec_ok ~config fleet_q);
  (* Empty keeper string rejected *)
  let empty_k =
    exec_ok ~config ~reads_keeper:(fun _ -> true)
      "{ keeperMemoryHealth(keeper: \"  \") { schema } }"
  in
  check_failed_not_forbidden "empty keeper param" empty_k;
  (* Server-cached fleet reader filtered by reads_keeper with recomputed totals *)
  let alpha_row =
    sample_health_row_json ~keeper_id:"alpha" ~facts:5 ~alerts:[]
  in
  let secret_alert =
    `Assoc
      [ ("code", `String "librarian_starvation")
      ; ("severity", `String "error")
      ; ("target", `String "librarian_starvation")
      ; ("label", `String "Librarian")
      ; ("message", `String "secret alert")
      ]
  in
  let secret_row =
    sample_health_row_json ~keeper_id:"secret-k" ~facts:100
      ~alerts:[ secret_alert ]
  in
  let server_reader :
      Graphql_logs_and_keeper_memory.server_memory_health_reader =
    { read_fleet =
        (fun ~base_path:_ ->
          `Assoc
            [ ("schema", `String "keeper.memory_os.current_health.v19")
            ; ("generated_at", `Float 1_700_000_123.0)
            ; ("keepers", `List [ secret_row; alpha_row ])
            ])
    ; read_row =
        (fun ~base_path:_ ~keeper ->
          let row =
            if String.equal keeper "alpha" then alpha_row else `Null
          in
          `Assoc
            [ ("schema", `String "keeper.memory_os.current_health.v19")
            ; ("generated_at", `Float 1_700_000_123.0)
            ; ("keeper", row)
            ])
    }
  in
  Graphql_logs_and_keeper_memory.For_testing.with_server_memory_health_reader
    (Some server_reader) (fun () ->
      let only_alpha k = String.equal k "alpha" in
      let open Yojson.Safe.Util in
      let fleet = exec_ok ~config ~reads_keeper:only_alpha fleet_q in
      Alcotest.(check int) "fleet no errors" 0 (List.length (error_list fleet));
      let mh = fleet |> member "data" |> member "keeperMemoryHealth" in
      let ids =
        mh |> member "keepers" |> to_list
        |> List.map (fun r -> r |> member "keeperId" |> to_string)
      in
      Alcotest.(check (list string)) "hidden keeper filtered out" [ "alpha" ] ids;
      Alcotest.(check int) "totals.facts excludes hidden keeper" 5
        (mh |> member "totals" |> member "facts" |> to_int);
      Alcotest.(check int) "alertSummary.totalAlerts excludes hidden keeper" 0
        (mh |> member "alertSummary" |> member "totalAlerts" |> to_int);
      (* Explicit hidden keeper returns FORBIDDEN *)
      let denied =
        exec_ok ~config ~reads_keeper:only_alpha
          "{ keeperMemoryHealth(keeper: \"secret-k\") { schema } }"
      in
      check_forbidden "explicit hidden keeper health forbidden" denied;
      (* Explicit readable keeper populates both keeper and keepers *)
      let single =
        exec_ok ~config ~reads_keeper:only_alpha
          "{ keeperMemoryHealth(keeper: \"alpha\") { keeper { keeperId facts } \
           keepers { keeperId } totals { facts } } }"
      in
      Alcotest.(check int) "single no errors" 0 (List.length (error_list single));
      let smh = single |> member "data" |> member "keeperMemoryHealth" in
      Alcotest.(check string) "single keeperId" "alpha"
        (smh |> member "keeper" |> member "keeperId" |> to_string);
      Alcotest.(check int) "single totals.facts" 5
        (smh |> member "totals" |> member "facts" |> to_int))

let test_standalone_polymorphic_ctx () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Schema = Gql_field_error.Schema in
  let schema =
    Schema.schema
      (Graphql_logs_and_keeper_memory.make_fields
         ~authorize:(fun ctx ~parent:_ ~field:_ -> Ok ctx))
  in
  let ctx : Graphql_logs_and_keeper_memory.authorized =
    { config
    ; caller = Masc_test_deps.operator_caller ()
    ; reads_keeper = Some (fun _ -> true)
    ; authz_state = None
    }
  in
  let q =
    "{ dashboardLogs(limit: 1) { source } keeperMemoryHealth { schema keepers \
     { keeperId } } }"
  in
  match Graphql_parser.parse q with
  | Error err -> Alcotest.failf "parse failed: %s" err
  | Ok doc -> (
      match Schema.execute schema ctx doc with
      | Ok (`Response json) ->
          let parsed = Yojson.Safe.from_string (Yojson.Basic.to_string json) in
          Alcotest.(check int) "standalone schema zero errors" 0
            (List.length (error_list parsed))
      | Ok (`Stream _) -> Alcotest.fail "unexpected stream"
      | Error err ->
          Alcotest.failf "execute failed: %s" (Yojson.Basic.to_string err))

let () =
  Alcotest.run "graphql_logs_and_keeper_memory"
    [ ( "dashboardLogs"
      , [ Alcotest.test_case "rbac and validation" `Quick
            test_dashboard_logs_rbac_and_validation
        ; Alcotest.test_case "installation daily files" `Quick
            test_dashboard_logs_installation_daily_files
        ] )
    ; ( "keeperSandboxLogs"
      , [ Alcotest.test_case "authz and typed variants" `Quick
            test_keeper_sandbox_logs_authz_and_variants
        ] )
    ; ( "keeperMemoryReads"
      , [ Alcotest.test_case "privacy and absent stores" `Quick
            test_keeper_memory_reads_privacy_and_absent
        ] )
    ; ( "keeperMemoryHealth"
      , [ Alcotest.test_case "reads_keeper filtering and totals" `Quick
            test_keeper_memory_health_filtering_and_totals
        ] )
    ; ( "standalone"
      , [ Alcotest.test_case "polymorphic ctx execution" `Quick
            test_standalone_polymorphic_ctx
        ] )
    ]
