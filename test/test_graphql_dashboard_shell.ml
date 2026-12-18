(** Contract tests for [Query.dashboardShell] and [Query.hostDisk]
    ([Graphql_dashboard_shell]).

    Covers:
    1. [field_permissions] declaration and RBAC enforcement (Worker allowed,
       narrowed Worker lacking [CanReadState] denied, Player denied).
    2. Live fallback path when [Dashboard_snapshot] has not published yet
       (both full and [light: true] modes, task counts, paths, and config
       resolution).
    3. Published [Dashboard_snapshot] wait-free fast path with
       physical-identity decode caching (zero re-decode on repeated reads,
       immediate update on new snapshot publication, full vs light isolation,
       and bootstrap initializing payload handling).
    4. [Query.hostDisk] measures the workspace's [.masc] directory, the path
       the host disk observer measures, on each read rather than from the
       probe cache. *)

module Graphql_api = Masc.Graphql_api
module Graphql_dashboard_shell = Masc.Graphql_dashboard_shell
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_dashboard_shell_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end
      else Unix.unlink path
  in
  try rm dir with Unix.Unix_error _ | Sys_error _ -> ()

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let make_caller ~role ~narrowing () : Auth_gate.authenticated =
  let user_id =
    id_or_fail "user_id" (Authz_types.User_id.of_string "user-shell-1")
  in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-shell-1")
  in
  { principal = Authz_types.Principal.Human user_id
  ; binding = Auth_gate.Session session_id
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role
  ; narrowing
  }

let with_workspace ?(before_config = fun ~base_path:_ -> ()) f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Dashboard_snapshot.reset_for_test ();
  Graphql_dashboard_shell.For_testing.reset_decode_cache ();
  Fun.protect
    ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Graphql_dashboard_shell.For_testing.reset_decode_cache ();
      cleanup_dir base_path)
    (fun () ->
      before_config ~base_path;
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ()) query =
  let response =
    Graphql_api.handle_query ~config ~caller ~allow_mutations:false ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" response.body);
  Yojson.Safe.from_string response.body

let full_shell_query =
  {|{
    dashboardShell {
      generatedAt
      light
      source
      status {
        basePath
        workspaceRoot
        workspacePath
        workspaceDiffers
        project
        tempoIntervalS
        version
      }
      paths {
        processCwd
        effectiveBasePath
        effectiveMascRoot
        currentTaskPath
        currentTaskShape
        currentTaskError
        inputBasePath
        resolutionSource
        effectiveHasMascDir
        rootsDiverge
        startupRejected
        startupAbortEligible
        warning
      }
      counts {
        agents
        tasks
        tasksDone24h
        keepers
        persistedKeepers
        configuredKeepers
        totalRuntimes
      }
      scorecard24h {
        tasksDone24h
        tasksDoneTotal
        tasksInProgress
        tasksClaimed
        tasksAwaitingVerification
        tasksTodo
        tasksCancelled
        unansweredRejections
        oldestUnansweredRejectionAt
        turns24h
        verificationsPassed24h
        verificationsRejected24h
        boardPosts24h
        cost24hUsd
        goalsCompleted24h
      }
      groups {
        group
        keeperCount
        keepers
      }
      capabilities
      configResolution {
        status
        warnings
        configRoot { path exists source }
        prompts { path exists source }
        keepers { path exists source }
      }
    }
  }|}

let light_shell_query =
  {|{
    dashboardShell(light: true) {
      generatedAt
      light
      source
      status { project version }
      paths { effectiveBasePath effectiveMascRoot }
      counts { agents tasks tasksDone24h keepers persistedKeepers configuredKeepers totalRuntimes }
      scorecard24h {
        tasksTodo
        verificationsPassed24h
        boardPosts24h
      }
      configResolution { status }
    }
  }|}

let test_authz_and_field_permissions () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  Alcotest.(check bool)
    "field_permissions declares Query.dashboardShell as CanReadState" true
    (List.exists
       (fun (parent, field, gate) ->
         String.equal parent "Query"
         && String.equal field "dashboardShell"
         && gate = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  let worker =
    make_caller ~role:Masc_domain.Worker ~narrowing:Auth.Unnarrowed ()
  in
  let ok_resp = exec_ok ~config ~caller:worker "{ dashboardShell { source } }" in
  Alcotest.(check string) "worker allowed" "LIVE_FALLBACK"
    (ok_resp |> member "data" |> member "dashboardShell" |> member "source"
     |> to_string);
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-shell-no-read")
  in
  let narrowed =
    make_caller ~role:Masc_domain.Worker
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "no-read-state"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  let narrowed_resp =
    exec_ok ~config ~caller:narrowed "{ dashboardShell { source } }"
  in
  Alcotest.(check bool) "narrowed worker denied" true
    (List.length (narrowed_resp |> member "errors" |> to_list) >= 1);
  let player =
    make_caller ~role:Masc_domain.Player ~narrowing:Auth.Unnarrowed ()
  in
  let player_resp =
    exec_ok ~config ~caller:player "{ dashboardShell { source } }"
  in
  Alcotest.(check bool) "player denied" true
    (List.length (player_resp |> member "errors" |> to_list) >= 1)

let test_live_fallback_full_and_light () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  ignore
    (Workspace.add_task config ~title:"Shell fallback task" ~priority:1
       ~description:"check live fallback");
  let full_resp = exec_ok ~config full_shell_query in
  Alcotest.(check bool) "no errors on full live fallback" true
    (match full_resp |> member "errors" with `Null -> true | _ -> false);
  let shell = full_resp |> member "data" |> member "dashboardShell" in
  Alcotest.(check string) "full source" "LIVE_FALLBACK"
    (shell |> member "source" |> to_string);
  Alcotest.(check bool) "full light=false" false
    (shell |> member "light" |> to_bool);
  Alcotest.(check string) "status basePath" config.base_path
    (shell |> member "status" |> member "basePath" |> to_string);
  Alcotest.(check bool) "status version non-null" true
    (match shell |> member "status" |> member "version" with
     | `String s -> String.length s > 0
     | _ -> false);
  Alcotest.(check string) "paths effectiveBasePath" config.base_path
    (shell |> member "paths" |> member "effectiveBasePath" |> to_string);
  Alcotest.(check string) "paths effectiveMascRoot" (Workspace.masc_dir config)
    (shell |> member "paths" |> member "effectiveMascRoot" |> to_string);
  Alcotest.(check int) "counts.tasks sees added task" 1
    (shell |> member "counts" |> member "tasks" |> to_int);
  Alcotest.(check int) "scorecard.tasksTodo" 1
    (shell |> member "scorecard24h" |> member "tasksTodo" |> to_int);
  Alcotest.(check bool) "full configResolution present" true
    (match shell |> member "configResolution" with
     | `Assoc _ -> true
     | _ -> false);
  let light_resp = exec_ok ~config light_shell_query in
  let light_shell = light_resp |> member "data" |> member "dashboardShell" in
  Alcotest.(check string) "light source" "LIVE_FALLBACK"
    (light_shell |> member "source" |> to_string);
  Alcotest.(check bool) "light flag true" true
    (light_shell |> member "light" |> to_bool);
  Alcotest.(check int) "light counts.tasks" 1
    (light_shell |> member "counts" |> member "tasks" |> to_int);
  Alcotest.(check bool) "light configResolution omitted" true
    (light_shell |> member "configResolution" = `Null);
  Alcotest.(check bool) "light verificationsPassed24h omitted" true
    (light_shell |> member "scorecard24h" |> member "verificationsPassed24h"
     = `Null)

let make_published_shell_json ~config ~keepers_count =
  `Assoc
    [ "generated_at", `String "2026-12-15T00:00:00Z"
    ; ( "status"
      , `Assoc
          [ "base_path", `String config.Workspace.base_path
          ; "workspace_root", `String config.base_path
          ; "workspace_path", `String config.workspace_path
          ; "workspace_differs", `Bool false
          ; "project", `String "masc-prod"
          ; "tempo_interval_s", `Float 45.0
          ; "version", `String "0.83.66"
          ] )
    ; ( "paths"
      , `Assoc
          [ "cwd", `String config.base_path
          ; "effective_base_path", `String config.base_path
          ; "effective_masc_root", `String (Workspace.masc_dir config)
          ; "current_task_path", `String (Filename.concat (Workspace.masc_dir config) "tasks")
          ; "current_task_shape", `String "directory"
          ; "effective_has_masc_dir", `Bool true
          ; "roots_diverge", `Bool false
          ; "startup_rejected", `Bool false
          ; "startup_abort_eligible", `Bool false
          ; "resolution_source", `String "explicit_cli"
          ] )
    ; ( "counts"
      , `Assoc
          [ "agents", `Int 2
          ; "tasks", `Int 14
          ; "tasks_done_24h", `Int 6
          ; "keepers", `Int keepers_count
          ; "persisted_keepers", `Int 9
          ; "total_runtimes", `Int (2 + keepers_count)
          ] )
    ; "configured_keepers", `Int 11
    ; ( "scorecard_24h"
      , `Assoc
          [ "tasks_done_24h", `Int 6
          ; "tasks_done_total", `Int 42
          ; "tasks_in_progress", `Int 3
          ; "tasks_claimed", `Int 1
          ; "tasks_awaiting_verification", `Int 2
          ; "tasks_todo", `Int 2
          ; "tasks_cancelled", `Int 0
          ; "unanswered_rejections", `Int 1
          ; "oldest_unanswered_rejection_at", `String "2026-12-14T22:00:00Z"
          ; "turns_24h", `Int 312
          ; "verifications_passed_24h", `Int 5
          ; "verifications_rejected_24h", `Int 1
          ; "board_posts_24h", `Int 18
          ; "cost_24h_usd", `Float 1.25
          ; "goals_completed_24h", `Int 2
          ] )
    ; ( "groups"
      , `List
          [ `Assoc
              [ "group", `String "ops"
              ; "keeper_count", `Int 2
              ; "keepers", `List [ `String "alpha"; `String "beta" ]
              ]
          ; `Assoc
              [ "group", `Null
              ; "keeper_count", `Int 1
              ; "keepers", `List [ `String "solo" ]
              ]
          ] )
    ; "capabilities", `List [ `String "graphql"; `String "board" ]
    ; ( "config_resolution"
      , `Assoc
          [ "status", `String "ready"
          ; "warnings", `List []
          ; ( "config_root"
            , `Assoc
                [ "path", `String "/tmp/cfg"
                ; "exists", `Bool true
                ; "source", `String "local_masc"
                ] )
          ; ( "prompts"
            , `Assoc
                [ "path", `String "/tmp/cfg/prompts"
                ; "exists", `Bool true
                ; "source", `String "local_masc"
                ] )
          ; ( "keepers"
            , `Assoc
                [ "path", `String "/tmp/cfg/keepers"
                ; "exists", `Bool true
                ; "source", `String "local_masc"
                ] )
          ] )
    ]

let make_published_light_json () =
  `Assoc
    [ "generated_at", `String "2026-12-15T00:00:01Z"
    ; ( "status"
      , `Assoc
          [ "project", `String "masc-prod"
          ; "version", `String "0.83.66"
          ] )
    ; ( "counts"
      , `Assoc
          [ "agents", `Int 2
          ; "tasks", `Int 14
          ; "tasks_done_24h", `Int 6
          ; "keepers", `Int 4
          ; "persisted_keepers", `Int 9
          ; "total_runtimes", `Int 6
          ] )
    ; "configured_keepers", `Int 11
    ; ( "scorecard_24h"
      , `Assoc
          [ "tasks_done_24h", `Int 6
          ; "tasks_done_total", `Int 42
          ; "tasks_in_progress", `Int 3
          ; "tasks_claimed", `Int 1
          ; "tasks_awaiting_verification", `Int 2
          ; "tasks_todo", `Int 2
          ; "tasks_cancelled", `Int 0
          ; "unanswered_rejections", `Int 0
          ; "verifications_passed_24h", `Null
          ; "board_posts_24h", `Null
          ] )
    ; "config_resolution", `Null
    ]

let test_published_snapshot_fast_path_and_cache () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let snap1 =
    Dashboard_snapshot.make_for_test ~config
      ~shell:(make_published_shell_json ~config ~keepers_count:4)
      ~shell_light:(make_published_light_json ())
      ~tools:(`Assoc []) ~telemetry_summary:(`Assoc []) ()
  in
  Dashboard_snapshot.publish_for_test snap1;
  Graphql_dashboard_shell.For_testing.reset_decode_cache ();
  let r1 = exec_ok ~config full_shell_query in
  Alcotest.(check int) "first full snapshot decodes once" 1
    (Graphql_dashboard_shell.For_testing.snapshot_decode_misses ());
  Alcotest.(check int) "first full snapshot has 0 hits" 0
    (Graphql_dashboard_shell.For_testing.snapshot_decode_hits ());
  let shell = r1 |> member "data" |> member "dashboardShell" in
  Alcotest.(check string) "source is SNAPSHOT" "SNAPSHOT"
    (shell |> member "source" |> to_string);
  Alcotest.(check string) "status.project" "masc-prod"
    (shell |> member "status" |> member "project" |> to_string);
  Alcotest.(check int) "counts.keepers" 4
    (shell |> member "counts" |> member "keepers" |> to_int);
  Alcotest.(check int) "counts.persistedKeepers" 9
    (shell |> member "counts" |> member "persistedKeepers" |> to_int);
  Alcotest.(check int) "counts.configuredKeepers" 11
    (shell |> member "counts" |> member "configuredKeepers" |> to_int);
  Alcotest.(check int) "scorecard.turns24h" 312
    (shell |> member "scorecard24h" |> member "turns24h" |> to_int);
  Alcotest.(check (float 0.001)) "scorecard.cost24hUsd" 1.25
    (shell |> member "scorecard24h" |> member "cost24hUsd" |> to_float);
  Alcotest.(check int) "scorecard.goalsCompleted24h" 2
    (shell |> member "scorecard24h" |> member "goalsCompleted24h" |> to_int);
  let groups = shell |> member "groups" |> to_list in
  Alcotest.(check int) "2 groups" 2 (List.length groups);
  Alcotest.(check (option string)) "first group named ops" (Some "ops")
    (List.nth groups 0 |> member "group" |> to_string_option);
  Alcotest.(check (option string)) "second group ungrouped" None
    (List.nth groups 1 |> member "group" |> to_string_option);
  Alcotest.(check (list string)) "capabilities" [ "graphql"; "board" ]
    (shell |> member "capabilities" |> to_list |> List.map to_string);
  Alcotest.(check string) "configResolution.status" "READY"
    (shell |> member "configResolution" |> member "status" |> to_string);
  (* Second query hits physical-identity cache without re-decoding. *)
  ignore (exec_ok ~config full_shell_query);
  Alcotest.(check int) "repeat full query does not re-decode" 1
    (Graphql_dashboard_shell.For_testing.snapshot_decode_misses ());
  Alcotest.(check int) "repeat full query hits cache" 1
    (Graphql_dashboard_shell.For_testing.snapshot_decode_hits ());
  (* Light query decodes shell_light independently. *)
  let l1 = exec_ok ~config light_shell_query in
  let lshell = l1 |> member "data" |> member "dashboardShell" in
  Alcotest.(check string) "light snapshot source" "SNAPSHOT"
    (lshell |> member "source" |> to_string);
  Alcotest.(check bool) "light snapshot flag" true
    (lshell |> member "light" |> to_bool);
  ignore (exec_ok ~config light_shell_query);
  Alcotest.(check int) "repeat light query hits cache" 2
    (Graphql_dashboard_shell.For_testing.snapshot_decode_hits ());
  (* Publishing a new snapshot invalidates the physical-identity cache immediately. *)
  let snap2 =
    Dashboard_snapshot.make_for_test ~config
      ~shell:(make_published_shell_json ~config ~keepers_count:7)
      ~shell_light:(make_published_light_json ())
      ~tools:(`Assoc []) ~telemetry_summary:(`Assoc []) ()
  in
  Dashboard_snapshot.publish_for_test snap2;
  let r2 = exec_ok ~config "{ dashboardShell { counts { keepers } } }" in
  Alcotest.(check int) "new publication observed immediately" 7
    (r2 |> member "data" |> member "dashboardShell" |> member "counts"
     |> member "keepers" |> to_int);
  Alcotest.(check int) "new publication triggered 3rd decode" 3
    (Graphql_dashboard_shell.For_testing.snapshot_decode_misses ())

let test_bootstrap_initializing_snapshot () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let bootstrap =
    `Assoc
      [ "generated_at", `String "2026-12-15T00:00:00Z"
      ; "status", `Assoc [ "project", `String "initializing" ]
      ; ( "counts"
        , `Assoc
            [ "agents", `Int 0
            ; "tasks", `Int 0
            ; "keepers", `Int 0
            ; "total_runtimes", `Int 0
            ] )
      ; "configured_keepers", `Int 0
      ; "config_resolution", `Null
      ; "runtime_resolution", `Null
      ]
  in
  let snap =
    Dashboard_snapshot.make_for_test ~config ~shell:bootstrap
      ~shell_light:bootstrap ~tools:(`Assoc []) ~telemetry_summary:(`Assoc []) ()
  in
  Dashboard_snapshot.publish_for_test snap;
  let resp = exec_ok ~config full_shell_query in
  let shell = resp |> member "data" |> member "dashboardShell" in
  Alcotest.(check string) "bootstrap source" "SNAPSHOT"
    (shell |> member "source" |> to_string);
  Alcotest.(check string) "bootstrap project" "initializing"
    (shell |> member "status" |> member "project" |> to_string);
  Alcotest.(check bool) "bootstrap version null" true
    (shell |> member "status" |> member "version" = `Null);
  Alcotest.(check bool) "bootstrap scorecard null" true
    (shell |> member "scorecard24h" = `Null);
  Alcotest.(check bool) "bootstrap configResolution null" true
    (shell |> member "configResolution" = `Null)

let host_disk_query =
  {|{
    hostDisk {
      status
      healthStatus
      exhaustionTotal
      filesystem {
        __typename
        ... on DashboardShellDiskFilesystemMeasured {
          path
          totalBytes
          capacityPercent
        }
        ... on DashboardShellDiskFilesystemProbeError { error }
      }
    }
  }|}

(* The observer measures [Workspace.masc_dir], and a reader that follows its
   notice has to get a measurement taken after it, so [hostDisk] measures on
   each read instead of answering from the probe cache. The cache is filled
   before the workspace config is built, because building it creates [.masc].
   Until then the probe measures the directory that will hold [.masc]. An
   answer from the cache would name that directory; a new measurement names
   [.masc]. *)
let fill_the_probe_cache_before_masc_exists ~base_path =
  let open Yojson.Safe.Util in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let filesystem =
    Keeper_disk_pressure.snapshot_json ~masc_root () |> member "filesystem"
  in
  match filesystem |> member "path" with
  | `String path ->
      Alcotest.(check string) "the cached probe measured the workspace"
        (Filename.dirname masc_root) path
  | _ ->
      Alcotest.failf "the probe did not measure: %s"
        (Yojson.Safe.to_string filesystem)

let test_host_disk_measures_on_each_read () =
  with_workspace ~before_config:fill_the_probe_cache_before_masc_exists
  @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the cache was filled for the directory hostDisk reads"
    (Common.masc_dir_from_base_path ~base_path)
    (Workspace.masc_dir config);
  Alcotest.(check bool)
    "field_permissions declares Query.hostDisk as CanReadState" true
    (List.exists
       (fun (parent, field, gate) ->
         String.equal parent "Query"
         && String.equal field "hostDisk"
         && gate = Graphql_api.Holds Masc_domain.CanReadState)
       Graphql_api.field_permissions);
  let resp = exec_ok ~config host_disk_query in
  Alcotest.(check bool) "no errors" true (resp |> member "errors" = `Null);
  let disk = resp |> member "data" |> member "hostDisk" in
  let health = disk |> member "healthStatus" |> to_string in
  Alcotest.(check string) "the status the judgement rolls up to"
    (match health with
     | "HEALTHY" -> "OK"
     | "LOW_SPACE" -> "WARNING"
     | "CRITICAL_SPACE" -> "CRITICAL"
     | "EXHAUSTED_ENOSPC" -> "ERROR"
     | "PROBE_UNAVAILABLE" -> "UNAVAILABLE"
     | other -> Alcotest.failf "unknown healthStatus %s" other)
    (disk |> member "status" |> to_string);
  let filesystem = disk |> member "filesystem" in
  Alcotest.(check string) "the directory is measured"
    "DashboardShellDiskFilesystemMeasured"
    (filesystem |> member "__typename" |> to_string);
  Alcotest.(check string) "measured at the read, in the observed directory"
    (Workspace.masc_dir config)
    (filesystem |> member "path" |> to_string);
  Alcotest.(check bool) "a measurement is not judged unavailable" false
    (String.equal health "PROBE_UNAVAILABLE");
  Alcotest.(check bool) "the total is a positive decimal byte count" true
    (Int64.compare
       (Int64.of_string (filesystem |> member "totalBytes" |> to_string))
       0L
     > 0);
  let percent = filesystem |> member "capacityPercent" |> to_number in
  Alcotest.(check bool) "the used share is a percentage" true
    (percent >= 0.0 && percent <= 100.0);
  let player =
    make_caller ~role:Masc_domain.Player ~narrowing:Auth.Unnarrowed ()
  in
  let denied = exec_ok ~config ~caller:player "{ hostDisk { status } }" in
  Alcotest.(check bool) "player denied" true
    (List.length (denied |> member "errors" |> to_list) >= 1)

let () =
  Alcotest.run "graphql_dashboard_shell"
    [ ( "dashboard_shell"
      , [ Alcotest.test_case "authz and field_permissions" `Quick
            test_authz_and_field_permissions
        ; Alcotest.test_case "live fallback full and light" `Quick
            test_live_fallback_full_and_light
        ; Alcotest.test_case "published snapshot fast path and cache" `Quick
            test_published_snapshot_fast_path_and_cache
        ; Alcotest.test_case "bootstrap initializing snapshot" `Quick
            test_bootstrap_initializing_snapshot
        ; Alcotest.test_case "hostDisk measures on each read" `Quick
            test_host_disk_measures_on_each_read
        ] )
    ]
