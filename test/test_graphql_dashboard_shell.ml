(** Contract tests for [Query.dashboardShell] ([Graphql_dashboard_shell]) and
    [Query.hostDisk] ([Graphql_host_disk]).

    Covers:
    1. [field_permissions] declaration and RBAC enforcement (Worker allowed,
       narrowed Worker lacking [CanReadState] denied, Player denied).
    2. Each read of the Shell answers from its sources as they are then:
       Tasks, declared Keepers and their groups, counted turns, the stored
       24-hour cost, the paths and the build.
    3. A Task backlog that cannot be read leaves the Task numbers null and
       every other member answered.
    4. [Query.hostDisk] answers the judgement of the disk and its used share. *)

module Graphql_field_permissions = Masc.Graphql_field_permissions
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_dashboard_shell_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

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

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ()) query =
  let response =
    Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" response.body);
  Yojson.Safe.from_string response.body

let shell_query =
  {|{
    dashboardShell {
      generatedAt
      status {
        project
        version
      }
      paths {
        effectiveBasePath
        effectiveMascRoot
      }
      counts {
        agents
        tasks
        keepers
        configuredKeepers
      }
      scorecard24h {
        tasksDone24h
        tasksDone24hByAssignee {
          assigneeName
          done24h
        }
        tasksDoneTotal
        tasksInProgress
        tasksClaimed
        tasksAwaitingVerification
        tasksTodo
        tasksCancelled
        unansweredRejections
        oldestUnansweredRejectionAt
        turns24h
        turns24hCoverage {
          asOf windowStart targetKeepers invalidDeclarations observedKeepers
          completeKeepers latestKnownSince observedTurns slotTurns
        }
        verificationsPassed24h
        verificationsRejected24h
        boardPosts24h
        cost24hUsd
      }
      groups {
        group
        keeperCount
        keepers
      }
      keeperDirectory {
        configuredKeepers
        groups { group keeperCount keepers }
      }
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
         && gate = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let worker =
    make_caller ~role:Masc_domain.Worker ~narrowing:Auth.Unnarrowed ()
  in
  let ok_resp = exec_ok ~config ~caller:worker "{ dashboardShell { generatedAt } }" in
  Alcotest.(check bool) "worker allowed" true
    (ok_resp |> member "errors" = `Null);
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
    exec_ok ~config ~caller:narrowed "{ dashboardShell { generatedAt } }"
  in
  Alcotest.(check bool) "narrowed worker denied" true
    (List.length (narrowed_resp |> member "errors" |> to_list) >= 1);
  let player =
    make_caller ~role:Masc_domain.Player ~narrowing:Auth.Unnarrowed ()
  in
  let player_resp =
    exec_ok ~config ~caller:player "{ dashboardShell { generatedAt } }"
  in
  Alcotest.(check bool) "player denied" true
    (List.length (player_resp |> member "errors" |> to_list) >= 1)

let declare_keeper ~base_path ?group name =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out ->
    Printf.fprintf out "[keeper]\ninstructions = \"Test keeper.\"\n%s"
      (match group with
       | None -> ""
       | Some id -> Printf.sprintf "group = %S\n" id))

let read_shell ~config =
  let open Yojson.Safe.Util in
  let resp = exec_ok ~config shell_query in
  Alcotest.(check bool) "no errors" true (resp |> member "errors" = `Null);
  resp |> member "data" |> member "dashboardShell"

let test_each_read_answers_from_its_sources () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let file = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "alpha" in
  Fs_compat.mkdir_p (Filename.dirname file);
  let first = read_shell ~config in
  Alcotest.(check bool) "a readable empty directory has no groups" true
    (first |> member "groups" = `List []);
  Alcotest.(check string) "status version is the running build's"
    (Masc.Build_identity.current ()).release_version
    (first |> member "status" |> member "version" |> to_string);
  Alcotest.(check string) "paths effectiveBasePath" config.base_path
    (first |> member "paths" |> member "effectiveBasePath" |> to_string);
  Alcotest.(check string) "paths effectiveMascRoot" (Workspace.masc_dir config)
    (first |> member "paths" |> member "effectiveMascRoot" |> to_string);
  let count shell name = shell |> member "counts" |> member name |> to_int in
  let card shell name = shell |> member "scorecard24h" |> member name in
  Alcotest.(check int) "no Tasks yet" 0 (count first "tasks");
  Alcotest.(check int) "no Keepers yet" 0 (count first "configuredKeepers");
  Alcotest.(check bool) "turns nobody counted are not zero turns" true
    (card first "turns24h" = `Null);
  Alcotest.(check bool) "a cost nobody read is not a zero cost" true
    (card first "cost24hUsd" = `Null);
  ignore
    (Masc_test_deps.add_task config ~title:"Shown" ~priority:1
       ~description:"counted by the next read");
  declare_keeper ~base_path ~group:"ops" "alpha";
  declare_keeper ~base_path "solo";
  let now = Time_compat.now () in
  Masc.Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name:"alpha"
    ~at:now Turn_ok;
  Cost_24h_cache.store ~base_path:config.base_path ~now (Some 1.25);
  let next = read_shell ~config in
  Alcotest.(check int) "the next read counts the new Task" 1 (count next "tasks");
  Alcotest.(check int) "and shows it as unclaimed" 1
    (card next "tasksTodo" |> to_int);
  Alcotest.(check int) "it counts the declared Keepers" 2
    (count next "configuredKeepers");
  let directory = member "keeperDirectory" next in
  Alcotest.(check int) "configured count shares the same directory" 2
    (directory |> member "configuredKeepers" |> to_int);
  Alcotest.(check bool) "both selections report the same groups" true
    (member "groups" directory = member "groups" next);
  Alcotest.(check int) "none of them runs" 0 (count next "keepers");
  let coverage = card next "turns24hCoverage" in
  Alcotest.(check (option int)) "a partial roster has no total" None
    (card next "turns24h" |> to_int_option);
  Alcotest.(check int) "retains the recorded turn" 1 (coverage |> member "observedTurns" |> to_int);
  Alcotest.(check int) "roster size" 2 (coverage |> member "targetKeepers" |> to_int);
  Alcotest.(check int) "one reading" 1 (coverage |> member "observedKeepers" |> to_int);
  Alcotest.(check int) "no complete day" 0 (coverage |> member "completeKeepers" |> to_int);
  Alcotest.(check (float 0.001)) "history starts now" now
    (coverage |> member "latestKnownSince" |> to_float);
  Alcotest.(check (float 0.001)) "it shows the stored cost" 1.25
    (card next "cost24hUsd" |> to_float);
  Alcotest.(check (list (pair (option string) (list string))))
    "it lists the groups with their Keepers"
    [ Some "ops", [ "alpha" ]; None, [ "solo" ] ]
    (next |> member "groups" |> to_list
     |> List.map (fun group ->
       Alcotest.(check int) "keeperCount counts the names it lists"
         (List.length (group |> member "keepers" |> to_list))
         (group |> member "keeperCount" |> to_int);
       ( group |> member "group" |> to_string_option
       , group |> member "keepers" |> to_list |> List.map to_string )))

let test_complete_and_refused_declarations () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let card () = read_shell ~config |> member "scorecard24h" in
  let now = Time_compat.now () in
  List.iter (fun name ->
    declare_keeper ~base_path name;
    Masc.Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name:name
      ~at:(now -. 86400.) Turn_rested)
    [ "alpha"; "beta" ];
  Alcotest.(check (option int)) "complete, quiet" (Some 0)
    (card () |> member "turns24h" |> to_int_option);
  Masc.Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name:"alpha" ~at:now Turn_ok;
  let complete = card () in
  Alcotest.(check (option int)) "complete activity" (Some 1)
    (complete |> member "turns24h" |> to_int_option);
  let measured = member "turns24hCoverage" complete in
  let trend = member "slotTurns" measured |> to_list in
  let first = member "windowStart" measured |> to_number |> int_of_float in
  let slot = (Masc.Keeper_turn_pulse.slot_start now - first) / Masc.Keeper_turn_pulse.slot_seconds in
  Alcotest.(check (list int)) "trend and total count one executed turn in the same window"
    (List.init 48 (fun i -> if i = slot then 1 else 0)) (List.map to_int trend);
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "alpha" in
  Out_channel.with_open_bin path (fun out -> output_string out "[");
  let partial = card () in
  let coverage = member "turns24hCoverage" partial in
  Alcotest.(check (option int)) "invalid profile no longer contributes" None
    (partial |> member "turns24h" |> to_int_option);
  Alcotest.(check int) "refusal is visible" 1 (coverage |> member "invalidDeclarations" |> to_int);
  Alcotest.(check int) "old pulse excluded" 0 (coverage |> member "observedTurns" |> to_int);
  Alcotest.(check bool) "no fleet trend for partial data" true (member "slotTurns" coverage = `Null);
  let dir = Filename.dirname path in
  Sys.rename dir (dir ^ ".moved");
  Out_channel.with_open_bin dir (fun out -> output_string out "no directory");
  List.iter (fun selection ->
    let response = exec_ok ~config ("{ dashboardShell { " ^ selection ^ " } }") in
    Alcotest.(check bool) "required declarations produce a field error" true
      (response |> member "errors" |> to_list <> []))
    [ "groups { group }"; "counts { configuredKeepers }" ];
  let response = exec_ok ~config
    {|{ dashboardShell {
          keeperDirectory { configuredKeepers groups { keepers } }
          counts { tasks }
          scorecard24h { turns24h turns24hCoverage { observedKeepers } }
        } }|} in
  Alcotest.(check bool) "optional directory doesn't suppress other measurements" true
    (member "errors" response = `Null);
  let shell = response |> member "data" |> member "dashboardShell" in
  Alcotest.(check bool) "unreadable directory has no snapshot" true
    (member "keeperDirectory" shell = `Null);
  let counts = member "counts" shell in
  Alcotest.(check int) "independent count retained" 0 (member "tasks" counts |> to_int);
  let unavailable = member "scorecard24h" shell in
  Alcotest.(check bool) "an unreadable roster has no coverage" true
    (member "turns24hCoverage" unavailable = `Null && member "turns24h" unavailable = `Null)

let test_an_unreadable_backlog_hides_only_the_tasks () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  declare_keeper ~base_path "solo";
  ignore (Masc_test_deps.add_task config ~title:"Lost" ~priority:1 ~description:"");
  (* The recovery copy answers for a damaged primary, so both are damaged. *)
  List.iter
    (fun path ->
      Out_channel.with_open_bin path (fun out -> output_string out "{"))
    [ Workspace_backlog.backlog_path config
    ; Workspace_backlog.backlog_recovery_path config
    ];
  Workspace_backlog.invalidate_backlog_cache config;
  (* Both clients refuse an answer that carries an error, so there is none. *)
  let shell = read_shell ~config in
  let counts = shell |> member "counts" in
  let card = shell |> member "scorecard24h" in
  Alcotest.(check bool) "Tasks nobody counted are not zero Tasks" true
    (counts |> member "tasks" = `Null);
  List.iter
    (fun name ->
      Alcotest.(check bool) (name ^ " is null") true (card |> member name = `Null))
    [ "tasksDone24h"
    ; "tasksDone24hByAssignee"
    ; "tasksTodo"
    ; "unansweredRejections"
    ; "oldestUnansweredRejectionAt"
    ];
  Alcotest.(check int) "the Keepers do not need the backlog" 1
    (counts |> member "configuredKeepers" |> to_int);
  Alcotest.(check int) "nor do the verdicts" 0
    (card |> member "verificationsPassed24h" |> to_int);
  Alcotest.(check string) "nor does the status"
    (Masc.Build_identity.current ()).release_version
    (shell |> member "status" |> member "version" |> to_string)

let host_disk_query =
  {|{
    hostDisk {
      status
      healthStatus
      exhaustionTotal
      filesystem {
        __typename
        ... on DashboardShellDiskFilesystemMeasured { capacityPercent }
        ... on DashboardShellDiskFilesystemProbeError { error }
      }
    }
  }|}

let test_host_disk_says_how_full_the_disk_is () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  Alcotest.(check bool)
    "field_permissions declares Query.hostDisk as CanReadState" true
    (List.exists
       (fun (parent, field, gate) ->
         String.equal parent "Query"
         && String.equal field "hostDisk"
         && gate = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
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
  Alcotest.(check bool) "a measurement is not judged unavailable" false
    (String.equal health "PROBE_UNAVAILABLE");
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
        ; Alcotest.test_case "each read answers from its sources" `Quick
            test_each_read_answers_from_its_sources
        ; Alcotest.test_case "turn coverage follows the declared roster" `Quick
            test_complete_and_refused_declarations
        ; Alcotest.test_case "an unreadable backlog hides only the Tasks" `Quick
            test_an_unreadable_backlog_hides_only_the_tasks
        ; Alcotest.test_case "hostDisk says how full the disk is" `Quick
            test_host_disk_says_how_full_the_disk_is
        ] )
    ]
