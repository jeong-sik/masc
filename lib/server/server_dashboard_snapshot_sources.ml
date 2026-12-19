module Input = Server_observation_input
module Commit = Dashboard_observation_commit

type component = Shell | Tools | Telemetry | Cost_24h

let components_of_topic : Sse_event.Types.dashboard_observation_topic -> component list = function
  | `Runtime_resolved | `Runtime_probe -> [Shell; Tools]
  | `Ide_presence -> [Shell]
  | `Tools | `Tool_metrics | `Skill_usage -> [Tools; Telemetry]
  | `Telemetry -> [Telemetry]
  | `Model_metrics -> [Cost_24h]
  (* The disk has its own read ([Query.hostDisk]); no read model carries it. *)
  | `Host_disk
  | `Logs | `Health | `Attribution | `Keeper_row | `Keeper_runtime_trace
  | `Keeper_sandbox | `Keeper_turns | `Keeper_memory_health
  | `Runtime_observables | `Scheduled_automation | `Skills | `Async_requests
  | `Skill_activations | `Published_artifacts | `Artifact_checks | `Artifact_draft
  | `Verification_requests | `Verification_rocq | `Activity
  | `Ide_events | `Tool_approval_waits | `Tool_approval_mode | `Keeper_asks | `Keeper_queue
  | `Gate_queue | `Gate_policy | `Installation_asks | `Gate_connector
  | `Gate_tool_events | `Chat_operation | `Discord_reply | `Connector_inputs
  | `Provider_accounts | `Shell -> []
;;

let components_of_input input =
  let extra = match input with
    | Input.Keeper {change = Asks | Tool_approval_waits | Tool_approval_mode
        | Event_queue | Waiting_inventory _; _}
    | Gate _ | Connector _ -> [Tools]
    | Execution_invalidated -> [Shell; Telemetry]
    | Keeper {change = Phase _ | Composite | Row; _} -> [Telemetry]
    | Every_keeper_row -> [Shell; Telemetry]
    | Store Runtime_config | Dataset Runtime_config -> [Telemetry]
    (* Both Shell views consume task counts and unanswered rejections.
       Announce [shell] only after publishing their replacement. *)
    | Dataset Backlog -> [Shell]
    | Keeper {change = Turn | Turn_preview | Chat
        | Native_tasks | Child_content | Memory_journal | Async_requests; _}
    | Dataset (Repositories | Candle_ledger | Candle_shop_receipts | Verification_requests | Harness_verdicts | Goals
        | Keeper_metrics _
        | Clients | Account_emails | Provider_usage | Provider_standing
        | Keeper_costs | Runtime_probe | Runtime_metrics
        | Lanes | Machine_live _ | Play_room _ | Lane_addons _
        | Browser_observation _ | Keeper_oauth_attempts _ | Memory_health _
        | World_memory | Play_seats | Patchbay | Runtime_alerts | Dashboard_observation _)
    | Chat_operation _ | Store (Schedule | Pending_confirms | Tools | Goals
        | Skill_catalog | Lane_addon_exports) | Board
    | Agent_core _ | Telemetry_sample | Telemetry_gap _ | Keeper_tool_call _
    | Keeper_approval_audit _ | Workspace_agent_signal _ | Workspace_messages _
    | Board_attention _ | Transport_state | Operator_judgment _ -> []
  in
  Server_dashboard_observation_broadcast.observations input
  |> List.concat_map (fun payload -> components_of_topic payload.Sse_event.Types.topic)
  |> List.append extra |> List.sort_uniq Stdlib.compare
;;

type readers = {
  shell : Workspace.config -> Server_dashboard_http_core.shell_payloads;
  tools : Workspace.config -> Dashboard_snapshot.tools_result;
  telemetry : now:float -> Workspace.config -> Telemetry_unified.summary_observation;
  cost_24h : now:float -> Workspace.config -> Server_model_metrics_stream.cost_24h_observation;
}

let custom_readers = Atomic.make false

let readers = ref {
  shell = Server_dashboard_http_core.dashboard_shell_payloads;
  tools = (fun config -> Server_dashboard_http_runtime_info.dashboard_tools_http_result
    ~read_policy:Dashboard_projection_read.Current config);
  telemetry = (fun ~now config ->
    let base_path = config.Workspace.base_path in
    Telemetry_unified.observe_summary ~now ~masc_root:(Workspace.masc_dir config)
      ~keeper_keepalive_interval_s:(Runtime_params.get Runtime_settings.keeper_keepalive_interval_sec |> float_of_int)
      ~keeper_metric_producer_active:(Keeper_status_runtime.keeper_metric_producer_active ~base_path) ());
  cost_24h = (fun ~now config ->
    Server_model_metrics_stream.observe_cost_24h_usd
      ~base_path:config.Workspace.base_path ~now);
}

(* Cold 24h model-metrics scans can read tens to hundreds of MB of keeper
   decisions.jsonl and dated cost logs once before the append cursor is stored.
   Keep the background warmer on a generous timeout so the first cursor build
   completes, space incremental change reads so high-frequency turns coalesce,
   and refresh active workspaces before [max_cached_staleness_s] can evict the
   cursor. *)
let cost_24h_refresh_timeout_s = 120.0
let cost_24h_change_read_spacing_s = 30.0
let cost_24h_keepalive_interval_s =
  Server_model_metrics_stream.max_cached_staleness_s *. 0.5

let cost_24h_needs_shell_refresh
    (previous : Server_model_metrics_stream.cost_24h_observation option)
    (obs : Server_model_metrics_stream.cost_24h_observation) =
  (* Shell may have published [null] after cache eviction, even if the value
     restored by this refresh is the same as before. *)
  (obs.cache_was_absent && Option.is_some obs.cost_usd)
  || not (Option.equal Float.equal
       (Option.bind previous (fun prev -> prev.cost_usd)) obs.cost_usd)

let cost_24h_next_deadline ~now (obs : Server_model_metrics_stream.cost_24h_observation) =
  let keepalive = now +. cost_24h_keepalive_interval_s in
  match obs.cost_usd, obs.next_change_at with
  | None, None -> None
  | _, Some edge -> Some (Float.min edge keepalive)
  | Some _, None -> Some keepalive

module Source_change = struct
  type t =
    | Projection_commit of Commit.change
    | Trajectory_write of Trajectory_write_observation.owner
  let compare = Stdlib.compare
end

module Commit_changes = Server_workspace_invalidation.Make (Source_change)

exception Tools_read_failed
exception Telemetry_read_failed
exception Cost_24h_read_failed
type tools_read =
  | Awaiting_tools
  | Failed_tools
  | Read_tools of Dashboard_snapshot.tools_update

(* [Pool_wait] attributes time to the submitting function. Keep each
   component's name stable and take the clock sample on the worker. *)
let read_shell config () =
  Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () -> (!readers).shell config))

let read_tools config publisher () =
  Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
    match (!readers).tools config with
    | Dashboard_snapshot.Tools_ready json ->
        Read_tools (Dashboard_snapshot.prepare_tools publisher json)
    | Tools_pending _ -> Awaiting_tools
    | Tools_error _ -> Failed_tools))

let read_telemetry config publisher clock () =
  Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
    let observation = (!readers).telemetry ~now:(Eio.Time.now clock) config in
    let prepared = Dashboard_snapshot.prepare_telemetry publisher observation.json in
    observation, prepared))

let read_cost_24h config clock ~shell_settled () =
  (* Wait outside the pool so even a single worker can still run Shell. *)
  Eio.Promise.await shell_settled;
  if not (Atomic.get custom_readers)
  then
    (* Coalesce outside the pool with concurrent live 24h REST/GraphQL/SSE
       reads so cold startup runs one scan and never holds a background worker
       while waiting. *)
    Server_model_metrics_stream.observe_cost_24h_usd_now ~name:__FUNCTION__
      ~base_path:config.Workspace.base_path ()
  else
    Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      let observed_at = Eio.Time.now clock in
      observed_at, (!readers).cost_24h ~now:observed_at config))

let install ~state ~sw ~clock ~mono_clock ~on_shell_published =
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let config = scope.Mcp_server.config in
      let base_path = config.base_path in
      let publisher = Dashboard_snapshot.activate ~config ~is_current in
      Eio.Switch.on_release sw (fun () -> Dashboard_snapshot.retire publisher);
      let mutex = Stdlib.Mutex.create () in
      let shell_changes = Eio.Stream.create 1
      and tools_changes = Eio.Stream.create 1
      and telemetry_changes = Eio.Stream.create 1
      and cost_24h_changes = Eio.Stream.create 1 in
      let signal component =
        let changes = match component with
          | Shell -> shell_changes
          | Tools -> tools_changes
          | Telemetry -> telemetry_changes
          | Cost_24h -> cost_24h_changes in
        Stdlib.Mutex.protect mutex (fun () ->
          if Eio.Stream.is_empty changes then Eio.Stream.add changes ())
      in
      let enqueue_source = Commit_changes.start ~sw ~mono_clock ~publish:(function
        | Source_change.Projection_commit (Commit.Process topic) ->
          if is_current () then List.iter signal (components_of_topic topic)
        | Projection_commit (Commit.Workspace {base_path = owner; payload}) ->
          if is_current () && String.equal (Fs_compat.realpath_lenient owner)
              (Fs_compat.realpath_lenient base_path)
          then if is_current () then List.iter signal (components_of_topic payload.topic)
        | Trajectory_write owner ->
          if is_current () && String.equal (Fs_compat.realpath_lenient owner.masc_root)
              (Fs_compat.realpath_lenient (Workspace.masc_dir config))
          then if is_current () then signal Telemetry) in
      let enqueue_commit change = enqueue_source (Source_change.Projection_commit change) in
      let unsubscribe_commits = Commit.subscribe (fun change ->
        let topic = match change with Commit.Process topic -> topic
          | Commit.Workspace {payload; _} -> payload.topic in
        if components_of_topic topic <> [] then enqueue_commit change) in
      let unsubscribe_metrics = Tool_metrics.subscribe_written (fun () ->
        enqueue_commit (Commit.Process `Tool_metrics)) in
      let unsubscribe_goals = Goal_event_observation.subscribe (fun ~base_path ->
        enqueue_commit (Commit.Workspace {base_path;
          payload = {Sse_event.Types.topic = `Telemetry; scope = `Workspace}})) in
      let unsubscribe_trajectories = Trajectory_write_observation.subscribe (fun owner ->
        enqueue_source (Source_change.Trajectory_write owner)) in
      Eio.Switch.on_release sw (fun () ->
        unsubscribe_commits (); unsubscribe_metrics ();
        unsubscribe_goals (); unsubscribe_trajectories ());
      Input.subscribe ~sw ~base_path
        ~observer_instance_id:(Server_observer_scope.instance_id scope)
        (fun input -> List.iter signal (components_of_input input));
      let announce topic = if is_current () then
        Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace topic in
      (* Shell reacts quickly to agent/runtime presence changes; Tools and
         Telemetry receive per-tool-call / per-trajectory invalidations and
         coalesce bursts over a wider spacing so high-frequency tool activity
         does not flood the shared CPU pool every second. *)
      let tools_change_read_spacing_s = 3.0 in
      let telemetry_change_read_spacing_s = 5.0 in
      let worker_config label ?spacing_s timeout_s =
        let interval_s = Server_observation_retry.initial_delay_s in
        let change_read_spacing_s = Option.value spacing_s ~default:interval_s in
        { (Proactive_refresh.default_config ~label ~interval_s) with
          timeout_s; change_read_spacing_s } in
      (* Let the first Shell attempt settle before the cold 24h cost scan claims
         a background pool worker, so a 1-domain pool never queues Shell behind
         a multi-second JSONL scan on startup. *)
      let shell_settled, resolve_shell_settled = Eio.Promise.create () in
      let shell_settled_once = Atomic.make false in
      let mark_shell_settled () =
        if Atomic.compare_and_set shell_settled_once false true
        then Eio.Promise.resolve resolve_shell_settled ()
      in
      let shell_config =
        { (worker_config "dashboard Shell sources" (Env_config_runtime.Dashboard.shell_timeout_sec ())) with
          on_failure = Some (fun _ -> mark_shell_settled ()) } in
      (* A Shell built again says nothing new more often than not: its JSON
         carries the build time and the runtime's open file counts, but what
         [Query.dashboardShell] answers from it stays the same. Only a Shell
         whose answer differs is announced. From its publication until its
         notice goes out there is no last answer, so a publication or a
         notice that fails is announced by the next Shell. A scope installed
         again starts empty and announces its first Shell. *)
      let shell_notice =
        Last_announced.create ~equal:Graphql_dashboard_shell.equal_answers () in
      Proactive_refresh.start_on_change ~sw ~clock ~changes:shell_changes
        ~config:shell_config
        ~compute:(read_shell config)
        ~on_result:(fun { Server_dashboard_http_core.shell; shell_light } ->
          mark_shell_settled ();
          if is_current () then (
            match
              Last_announced.offer shell_notice
                (Graphql_dashboard_shell.answers ~config ~shell ~shell_light)
                ~publish:(fun () ->
                  Dashboard_snapshot.publish_shell publisher ~shell ~shell_light;
                  on_shell_published ~scope ~shell ~shell_light)
                ~announce:(fun () ->
                  Workspace_dataset_event.try_announce_dashboard_observation
                    ~scope:`Workspace `Shell)
            with
            | Last_announced.Announced | Unchanged | Not_sent _ -> ()));
      Proactive_refresh.start_on_change ~sw ~clock ~changes:tools_changes
        ~config:(worker_config "dashboard Tools sources" ~spacing_s:tools_change_read_spacing_s
          Server_dashboard_http_core_cache.dashboard_request_timeout_s)
        ~compute:(read_tools config publisher)
        ~on_result:(function
          | Read_tools update -> if is_current () then (
              Dashboard_snapshot.publish_tools update;
              Server_dashboard_http_runtime_info.invalidate_dashboard_tools ~base_path;
              announce `Tools)
          | Awaiting_tools -> ()
          | Failed_tools -> if is_current () then raise Tools_read_failed);
      Proactive_refresh.start_on_change_or_deadline ~sw ~clock ~changes:telemetry_changes
        ~config:(worker_config "dashboard telemetry sources" ~spacing_s:telemetry_change_read_spacing_s
          Server_dashboard_http_core_cache.dashboard_request_timeout_s)
        ~compute:(read_telemetry config publisher clock)
        ~next_deadline:(fun (observation, _) -> observation.Telemetry_unified.next_change_at_unix)
        ~on_result:(fun (observation, prepared) -> if is_current () then (
          Dashboard_snapshot.publish_telemetry_prepared prepared;
          announce `Telemetry;
          if observation.read_failed then raise Telemetry_read_failed));
      let last_cost_24h = ref None in
      let cost_24h_config =
        { (worker_config "dashboard 24h cost sources" cost_24h_refresh_timeout_s) with
          change_read_spacing_s = cost_24h_change_read_spacing_s;
          live_deadline = Some (fun () -> Mcp_server.observe_model_metrics_24h_deadline scope) } in
      Proactive_refresh.start_on_change_or_deadline ~sw ~clock ~changes:cost_24h_changes
        ~config:cost_24h_config
        ~compute:(read_cost_24h config clock ~shell_settled)
        ~next_deadline:(fun (_, obs) -> cost_24h_next_deadline ~now:(Eio.Time.now clock) obs)
        ~on_result:(fun (observed_at, obs) -> if is_current () then (
          if obs.Server_model_metrics_stream.read_failed then raise Cost_24h_read_failed;
          let previous = !last_cost_24h in
          last_cost_24h := Some obs;
          if cost_24h_needs_shell_refresh previous obs then signal Shell;
          (* The read must have sampled the window at or past the previous
             edge. A read that finished past it may still include the old row. *)
          let previous_warmer_deadline = Option.bind previous (fun prev -> prev.next_change_at) in
          if Mcp_server.settle_model_metrics_24h_deadlines scope
               ~now:observed_at ~previous_warmer_deadline
          then announce `Model_metrics)))
;;

module For_testing = struct
  type nonrec readers = readers = {
    shell : Workspace.config -> Server_dashboard_http_core.shell_payloads;
    tools : Workspace.config -> Dashboard_snapshot.tools_result;
    telemetry : now:float -> Workspace.config -> Telemetry_unified.summary_observation;
    cost_24h : now:float -> Workspace.config -> Server_model_metrics_stream.cost_24h_observation;
  }
  let with_readers replacement f =
    let previous = !readers in
    let previous_custom = Atomic.exchange custom_readers true in
    readers := replacement;
    Fun.protect
      ~finally:(fun () ->
        readers := previous;
        Atomic.set custom_readers previous_custom)
      f
end
