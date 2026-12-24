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
  ; declared : Keeper_types_profile.keeper_profile_snapshot Eio.Lazy.t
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
        Keeper_types_profile.read_keeper_profile_snapshot ~base_path:config.base_path)
  }

let declared_names shell =
  (Keeper_types_profile.snapshot_configured_keeper_names (Eio.Lazy.force shell.declared)
    :> string list)

let day_start shell = shell.now -. Masc_time_constants.day

(* A row stamped by a clock slightly ahead of this one still counts. *)
let clock_skew_allowance_s = 300.0
let window_end shell = shell.now +. clock_skew_allowance_s

(* ── status ─────────────────────────────────────────────────── *)

type status =
  { project : string
  ; tempo_interval_s : float
  ; version : string
  }

let read_status shell =
  { project = (Workspace.read_state shell.config).project
  ; tempo_interval_s = (Tempo.get_tempo ()).current_interval_s
  ; version = (Build_identity.current ()).release_version
  }

(* ── paths ──────────────────────────────────────────────────── *)

let read_paths shell =
  Server_base_path_diagnostics.detect
    ?input_base_path:(Server_startup_state.input_base_path ())
    ~effective_base_path:shell.config.base_path
    ~effective_masc_root:(Workspace.masc_dir shell.config)
    ()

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
  ; configured_keepers : int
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
  ; configured_keepers = List.length (declared_names shell)
  }

(* ── scorecard ──────────────────────────────────────────────── *)

type scorecard =
  { tasks : task_counts option
  ; rejections : Workspace.unanswered_rejection list option
  ; turns_24h : int option
  ; verdicts_24h : Dashboard_task_loop.t option
  ; board_posts_24h : int option
  ; cost_24h_usd : float option
  }

(* [None] while no Keeper's turns have been counted. *)
let turns_24h shell =
  declared_names shell
  |> List.filter_map (fun keeper_name ->
       Keeper_turn_pulse.get ~base_path:shell.config.base_path ~keeper_name
       |> Option.map (Keeper_turn_pulse.turns_in_window ~now:shell.now))
  |> function
  | [] -> None
  | turns -> Some (List.fold_left ( + ) 0 turns)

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

(* Counted from the posts in memory. [None] while the Board has not started, or
   while it holds another workspace's posts. *)
let board_posts_24h shell =
  Option.bind (Board_dispatch.started ()) (fun store ->
    Board_dispatch.check_store_workspace ~base_path:shell.config.base_path store
    |> Result.to_option
    |> Option.map (fun () ->
         Board.count_posts_in_window store ~since:(day_start shell)
           ~until:(window_end shell)))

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

let read_groups shell =
  Keeper_types_profile.snapshot_keeper_groups
    (Eio.Lazy.force shell.declared)
    (declared_names shell)

(* ── GraphQL types ──────────────────────────────────────────── *)

let field name typ read =
  Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ value -> read value)

let required name typ read = field name (Schema.non_null typ) read

let status_typ () =
  let required name typ (read : shell * status -> _) = required name typ read in
  Schema.obj "DashboardShellStatus"
    ~fields:
      [ required "basePath" Schema.string (fun (shell, _) -> shell.config.base_path)
      ; required "workspaceRoot" Schema.string (fun (shell, _) -> shell.config.base_path)
      ; required "workspacePath" Schema.string (fun (shell, _) ->
          shell.config.workspace_path)
      ; required "workspaceDiffers" Schema.bool (fun (shell, _) ->
          not (String.equal shell.config.workspace_path shell.config.base_path))
      ; required "project" Schema.string (fun (_, status) -> status.project)
      ; field "tempoIntervalS" Schema.float (fun (_, status) ->
          Some status.tempo_interval_s)
      ; field "version" Schema.string (fun (_, status) -> Some status.version)
      ]

let paths_typ () =
  let field name typ (read : Server_base_path_diagnostics.t -> _) = field name typ read in
  let required name typ read = field name (Schema.non_null typ) read in
  Schema.obj "DashboardShellPaths"
    ~fields:
      [ required "processCwd" Schema.string (fun paths -> paths.process_cwd)
      ; required "effectiveBasePath" Schema.string (fun paths ->
          paths.effective_base_path)
      ; required "effectiveMascRoot" Schema.string (fun paths ->
          paths.effective_masc_root)
      ; required "currentTaskPath" Schema.string (fun paths -> paths.current_task_path)
      ; required "currentTaskShape" Schema.string (fun paths -> paths.current_task_shape)
      ; field "currentTaskError" Schema.string (fun paths -> paths.current_task_error)
      ; field "inputBasePath" Schema.string (fun paths -> paths.input_base_path)
      ; field "resolutionSource" Schema.string (fun paths -> paths.resolution_source)
      ; required "effectiveHasMascDir" Schema.bool (fun paths ->
          paths.effective_has_masc_dir)
      ; required "rootsDiverge" Schema.bool (fun paths -> paths.roots_diverge)
      ; required "startupRejected" Schema.bool (fun paths -> paths.startup_rejected)
      ; required "startupAbortEligible" Schema.bool (fun paths ->
          paths.startup_abort_eligible)
      ; field "warning" Schema.string (fun paths -> paths.warning)
      ]

let counts_typ () =
  let required name (read : counts -> int) = required name Schema.int read in
  Schema.obj "DashboardShellCounts"
    ~fields:
      [ required "agents" (fun counts -> counts.agents)
      ; field "tasks" Schema.int (fun (counts : counts) -> counts.tasks)
      ; required "keepers" (fun counts -> counts.keepers)
      ; required "configuredKeepers" (fun counts -> counts.configured_keepers)
      ]

let assignee_tasks_typ () =
  Schema.obj "DashboardShellAssigneeTasks"
    ~fields:
      [ required "assigneeName" Schema.string (fun (assignee, _) -> assignee)
      ; required "done24h" Schema.int (fun (_, count) -> count)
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
      ; field "turns24h" Schema.int (fun card -> card.turns_24h)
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
  let member name typ read =
    let pool_name = "Graphql_dashboard_shell." ^ name in
    Schema.io_field name ~typ:(Schema.non_null typ) ~args:Arg.[]
      ~resolve:(fun _ (shell : shell) ->
        Ok (Domain_pool_ref.submit_io_or_inline ~name:pool_name (fun () -> read shell)))
  in
  Schema.obj "DashboardShell"
    ~fields:
      [ required "generatedAt" Schema.string (fun shell ->
          Masc_domain.iso8601_of_unix_seconds shell.now)
      ; member "status" (status_typ ()) (fun shell -> shell, read_status shell)
      ; member "paths" (paths_typ ()) read_paths
      ; member "counts" (counts_typ ()) read_counts
      ; member "scorecard24h" (scorecard_typ ()) read_scorecard
      ; member "groups" (Schema.list (Schema.non_null (group_typ ()))) read_groups
      ]

let make_field ~authorize =
  Schema.io_field "dashboardShell"
    ~typ:(Schema.non_null (shell_typ ()))
    ~args:Arg.[]
    ~resolve:(fun info () ->
      authorize info.Schema.ctx |> Result.map shell_of_config)
