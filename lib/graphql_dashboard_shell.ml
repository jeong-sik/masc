module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module String_map = Set_util.StringMap

type backlog =
  { tasks : Masc_domain.task list
  ; rejections : Workspace.unanswered_rejection list
  }

(* One answer. [backlog] and [declared] are read when the first member that
   needs them is selected, and at most once. *)
type shell =
  { config : Workspace.config
  ; now : float
  ; backlog : backlog option Eio.Lazy.t
  ; declared : Keeper_types_profile.keeper_profile_snapshot option Eio.Lazy.t
  }

(* [None] leaves the Task numbers null, as any number here that was not counted.
   A field error would take the whole answer away: both clients refuse an
   answer that carries one. *)
let read_backlog config =
  match Workspace.get_tasks_with_unanswered_rejections_safe config with
  | tasks, rejections -> Some { tasks; rejections }
  | exception Workspace_backlog.Backlog_read_failed detail ->
      Log.Dashboard.warn "Shell: the Tasks were not counted: %s" detail;
      None

let shell_of_config (config : Workspace.config) =
  { config
  ; now = Time_compat.now ()
  ; backlog = Eio.Lazy.from_fun ~cancel:`Restart (fun () -> read_backlog config)
  ; declared =
      Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        match Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path:config.base_path with
        | Ok snapshot -> Some snapshot
        | Error detail ->
            Log.Dashboard.warn "Shell could not read Keeper declarations: %s" detail;
            None)
  }

let declared_names snapshot =
  (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list)

let day_start shell = shell.now -. Masc_time_constants.day

(* A row stamped by a clock slightly ahead of this one still counts. *)
let clock_skew_allowance_s = 300.0
let window_end shell = shell.now +. clock_skew_allowance_s

(* ── status ─────────────────────────────────────────────────── *)

type status =
  { project : string
  ; version : string
  }

let read_status shell =
  { project = (Workspace.read_state shell.config).project
  ; version = (Build_identity.current ()).release_version
  }

(* ── paths ──────────────────────────────────────────────────── *)

(* The base path and the [.masc] directory. A request that names the workspace
   it expects is compared with this pair. *)
let read_paths shell =
  Server_base_path_diagnostics.served_paths
    ~cwd:(Config_dir_resolver.current_working_dir ())
    ~effective_base_path:shell.config.base_path
    ~effective_masc_root:(Workspace.masc_dir shell.config)

(* ── tasks ──────────────────────────────────────────────────── *)

type task_counts =
  { done_24h : int
  ; done_24h_by_assignee : int String_map.t
  ; done_total : int
  ; in_progress : int
  ; claimed : int
  ; awaiting_verification : int
  ; todo : int
  ; cancelled : int
  }

let no_tasks =
  { done_24h = 0
  ; done_24h_by_assignee = String_map.empty
  ; done_total = 0
  ; in_progress = 0
  ; claimed = 0
  ; awaiting_verification = 0
  ; todo = 0
  ; cancelled = 0
  }

let count_tasks shell tasks =
  let completed_today at =
    match Masc_domain.parse_iso8601_opt at with
    | Some at -> at >= day_start shell && at <= window_end shell
    | None -> false
  in
  List.fold_left
    (fun counts (task : Masc_domain.task) ->
      match task.task_status with
      | Masc_domain.Todo -> { counts with todo = counts.todo + 1 }
      | Claimed _ -> { counts with claimed = counts.claimed + 1 }
      | InProgress _ -> { counts with in_progress = counts.in_progress + 1 }
      | AwaitingVerification _ ->
          { counts with awaiting_verification = counts.awaiting_verification + 1 }
      | Cancelled _ -> { counts with cancelled = counts.cancelled + 1 }
      | Done { assignee; completed_at; _ } ->
          let counts = { counts with done_total = counts.done_total + 1 } in
          if completed_today completed_at then
            { counts with
              done_24h = counts.done_24h + 1
            ; done_24h_by_assignee =
                String_map.update assignee
                  (fun count -> Some (1 + Option.value ~default:0 count))
                  counts.done_24h_by_assignee
            }
          else counts)
    no_tasks tasks

let oldest_rejection_at rejections =
  List.fold_left
    (fun oldest rejection ->
      let at = (Workspace.rejection_of_unanswered rejection).committed_at in
      match Masc_domain.parse_iso8601_opt at, oldest with
      | None, _ -> oldest
      | Some time, Some (earliest, _) when Float.compare earliest time <= 0 -> oldest
      | Some time, (Some _ | None) -> Some (time, at))
    None rejections
  |> Option.map snd

(* ── counts ─────────────────────────────────────────────────── *)

type counts =
  { agents : int
  ; tasks : int option
  ; keepers : int
  ; configured_keepers : int option
  }

(* Agent records other than those a Keeper writes for itself. *)
let count_agents config =
  Workspace.get_active_agents config
  |> List.filter (fun (agent : Masc_domain.agent) ->
       not (String.equal (String.lowercase_ascii (String.trim agent.agent_type)) "keeper"))
  |> List.length

let read_counts shell =
  { agents = count_agents shell.config
  ; tasks =
      Option.map
        (fun (backlog : backlog) -> List.length backlog.tasks)
        (Eio.Lazy.force shell.backlog)
  ; keepers = Keeper_registry.count_running ~base_path:shell.config.base_path ()
  ; configured_keepers =
      Option.map (fun snapshot -> List.length (declared_names snapshot)) (Eio.Lazy.force shell.declared)
  }

(* ── scorecard ──────────────────────────────────────────────── *)

type scorecard =
  { tasks : task_counts option
  ; rejections : Workspace.unanswered_rejection list option
  ; turns_24h : Keeper_turn_pulse.coverage option
  ; verdicts_24h : Dashboard_task_loop.t option
  ; board_posts_24h : int option
  ; cost_24h_usd : float option
  }

(* Count each declaration file once. A mismatched name can produce two
   refused identities but cannot supply a second seat or a previous pulse. *)
let turns_24h (shell : shell) =
  let module Profile = Keeper_types_profile in
  Eio.Lazy.force shell.declared
  |> Option.map (fun snapshot ->
       let keepers, invalid_declarations =
         List.fold_left
           (fun ((keepers, invalid) as acc) (name, declaration) ->
             if not (Profile.snapshot_has_file snapshot name) then acc
             else
               match declaration with
               | Ok _ -> name :: keepers, invalid
               | Error _ -> keepers, invalid + 1)
           ([], List.length (Profile.snapshot_invalid_file_names snapshot))
           (Profile.snapshot_declarations snapshot)
       in
       Keeper_turn_pulse.coverage ~base_path:shell.config.base_path ~now:shell.now
         ~keepers ~invalid_declarations)

(* A log with a row that does not read would count short, so it counts as not
   measured. *)
let verdicts_24h shell =
  match
    Dashboard_task_loop.read shell.config
      ~window_start:(day_start shell) ~window_end:(window_end shell)
  with
  | Ok { loop; unreadable_rows = 0 } -> Some loop
  | Ok { loop = _; unreadable_rows } ->
      Log.Dashboard.warn
        "Shell: the verdicts were not counted: %d row(s) of the task event log did not read"
        unreadable_rows;
      None
  | Error error ->
      Log.Dashboard.warn "Shell: the verdicts were not counted: %s"
        (Dated_jsonl.read_error_to_string error);
      None

(* Only a complete post source in this workspace can supply a count. *)
let board_posts_24h shell =
  Option.bind (Board_dispatch.started ()) (fun store ->
    match Board_dispatch.check_store_workspace ~base_path:shell.config.base_path store with
    | Error _ -> None
    | Ok () -> Board.count_posts_in_window store ~since:(day_start shell) ~until:(window_end shell))

let read_scorecard shell =
  let backlog = Eio.Lazy.force shell.backlog in
  { tasks = Option.map (fun (backlog : backlog) -> count_tasks shell backlog.tasks) backlog
  ; rejections = Option.map (fun (backlog : backlog) -> backlog.rejections) backlog
  ; turns_24h = turns_24h shell
  ; verdicts_24h = verdicts_24h shell
  ; board_posts_24h = board_posts_24h shell
  ; cost_24h_usd = Cost_24h_cache.peek ~base_path:shell.config.base_path ~now:shell.now
  }

(* ── groups ─────────────────────────────────────────────────── *)

let read_directory shell =
  Option.map
    (fun snapshot ->
      let names = declared_names snapshot in
      List.length names, Keeper_types_profile.snapshot_keeper_groups snapshot names)
    (Eio.Lazy.force shell.declared)

(* [groups] and [configuredKeepers] are non-null in deployed queries.
   When they are selected their answer must be a measurement or an error.
   A reader needing independent counts can select [keeperDirectory]. *)
let require_declarations value =
  Option.to_result ~none:(Gql_field_error.failed "Keeper declarations unavailable") value

(* ── GraphQL types ──────────────────────────────────────────── *)

let field name typ read =
  Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ value -> read value)

let required name typ read = field name (Schema.non_null typ) read

let status_typ () =
  Schema.obj "DashboardShellStatus"
    ~fields:
      [ required "project" Schema.string (fun (status : status) -> status.project)
      ; field "version" Schema.string (fun (status : status) -> Some status.version)
      ]

let paths_typ () =
  Schema.obj "DashboardShellPaths"
    ~fields:
      [ required "effectiveBasePath" Schema.string (fun (base_path, _) -> base_path)
      ; required "effectiveMascRoot" Schema.string (fun (_, masc_root) -> masc_root)
      ]

let counts_typ () =
  let required name (read : counts -> int) = required name Schema.int read in
  Schema.obj "DashboardShellCounts"
    ~fields:
      [ required "agents" (fun counts -> counts.agents)
      ; field "tasks" Schema.int (fun (counts : counts) -> counts.tasks)
      ; required "keepers" (fun counts -> counts.keepers)
      ; Schema.io_field "configuredKeepers" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (counts : counts) -> require_declarations counts.configured_keepers)
      ]

let assignee_tasks_typ () =
  Schema.obj "DashboardShellAssigneeTasks"
    ~fields:
      [ required "assigneeName" Schema.string (fun (assignee, _) -> assignee)
      ; required "done24h" Schema.int (fun (_, count) -> count)
      ]

let turn_coverage_typ () =
  let field name typ (read : Keeper_turn_pulse.coverage -> _) = field name typ read in
  let count name read = field name (Schema.non_null Schema.int) read in
  Schema.obj "DashboardShellTurnCoverage"
    ~fields:
      [ field "asOf" (Schema.non_null Schema.float) (fun c -> c.as_of)
      ; field "windowStart" (Schema.non_null Schema.float) (fun c -> c.window_start)
      ; count "targetKeepers" (fun c -> c.target_keepers)
      ; count "invalidDeclarations" (fun c -> c.invalid_declarations)
      ; count "observedKeepers" (fun c -> c.observed_keepers)
      ; count "completeKeepers" (fun c -> c.complete_keepers)
      ; field "latestKnownSince" Schema.float (fun c -> c.latest_known_since)
      ; field "observedTurns" Schema.int (fun c -> c.observed_turns)
      ; field "slotTurns" (Schema.list (Schema.non_null Schema.int)) (fun c -> c.slot_turns)
      ]

let scorecard_typ () =
  let field name typ (read : scorecard -> _) = field name typ read in
  let tasks name (read : task_counts -> int) =
    field name Schema.int (fun card -> Option.map read card.tasks)
  in
  let verdicts name (read : Dashboard_task_loop.t -> int) =
    field name Schema.int (fun card -> Option.map read card.verdicts_24h)
  in
  Schema.obj "DashboardShellScorecard"
    ~fields:
      [ tasks "tasksDone24h" (fun tasks -> tasks.done_24h)
      ; field "tasksDone24hByAssignee"
          (Schema.list (Schema.non_null (assignee_tasks_typ ())))
          (fun card ->
            Option.map
              (fun tasks -> String_map.bindings tasks.done_24h_by_assignee)
              card.tasks)
      ; tasks "tasksDoneTotal" (fun tasks -> tasks.done_total)
      ; tasks "tasksInProgress" (fun tasks -> tasks.in_progress)
      ; tasks "tasksClaimed" (fun tasks -> tasks.claimed)
      ; tasks "tasksAwaitingVerification" (fun tasks -> tasks.awaiting_verification)
      ; tasks "tasksTodo" (fun tasks -> tasks.todo)
      ; tasks "tasksCancelled" (fun tasks -> tasks.cancelled)
      ; field "unansweredRejections" Schema.int (fun card ->
          Option.map List.length card.rejections)
      ; field "oldestUnansweredRejectionAt" Schema.string (fun card ->
          Option.bind card.rejections oldest_rejection_at)
      ; field "turns24h" Schema.int (fun card ->
          Option.bind card.turns_24h Keeper_turn_pulse.complete_turns)
      ; field "turns24hCoverage" (turn_coverage_typ ()) (fun card -> card.turns_24h)
      ; verdicts "verificationsPassed24h" (fun loop -> loop.approved)
      ; verdicts "verificationsRejected24h" (fun loop -> loop.rejected)
      ; field "boardPosts24h" Schema.int (fun card -> card.board_posts_24h)
      ; field "cost24hUsd" Schema.float (fun card -> card.cost_24h_usd)
      ]

let group_typ () =
  let field name typ (read : Keeper_types_profile.keeper_group -> _) =
    field name typ read
  in
  Schema.obj "DashboardShellGroup"
    ~fields:
      [ field "group" Schema.string (fun group -> group.group_name)
      ; field "keeperCount" (Schema.non_null Schema.int) (fun group ->
          List.length group.keepers)
      ; field "keepers"
          (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          (fun group -> group.keepers)
      ]

let shell_typ () =
  (* Every member reads files, so it reads them on a pool worker. *)
  let read_field name typ read =
    let pool_name = "Graphql_dashboard_shell." ^ name in
    Schema.io_field name ~typ ~args:Arg.[]
      ~resolve:(fun _ (shell : shell) ->
        Domain_pool_ref.submit_io_or_inline ~name:pool_name (fun () -> read shell))
  in
  let member name typ read =
    read_field name (Schema.non_null typ) (fun shell -> Ok (read shell))
  in
  let group_list = Schema.list (Schema.non_null (group_typ ())) in
  let directory =
    Schema.obj "DashboardShellKeeperDirectory"
      ~fields:
        [ required "configuredKeepers" Schema.int fst
        ; required "groups" group_list snd
        ]
  in
  Schema.obj "DashboardShell"
    ~fields:
      [ required "generatedAt" Schema.string (fun shell ->
          Masc_domain.iso8601_of_unix_seconds shell.now)
      ; member "status" (status_typ ()) read_status
      ; member "paths" (paths_typ ()) read_paths
      ; member "counts" (counts_typ ()) read_counts
      ; member "scorecard24h" (scorecard_typ ()) read_scorecard
      ; read_field "groups" (Schema.non_null group_list) (fun shell ->
          require_declarations (Option.map snd (read_directory shell)))
      ; read_field "keeperDirectory" directory (fun shell -> Ok (read_directory shell))
      ]

let make_field ~authorize =
  Schema.io_field "dashboardShell"
    ~typ:(Schema.non_null (shell_typ ()))
    ~args:Arg.[]
    ~resolve:(fun info () ->
      authorize info.Schema.ctx |> Result.map shell_of_config)
