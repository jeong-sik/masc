module Input = Server_observation_input
module Commit = Dashboard_observation_commit

type component = Tools | Cost_24h

let components_of_topic : Sse_event.Types.dashboard_observation_topic -> component list = function
  | `Runtime_resolved | `Runtime_probe | `Tools | `Tool_metrics | `Skill_usage -> [Tools]
  | `Model_metrics -> [Cost_24h]
  (* [Query.hostDisk] and [Query.dashboardShell] read their sources when asked. *)
  | `Host_disk | `Shell | `Ide_presence | `Telemetry
  | `Logs | `Attribution | `Keeper_row | `Keeper_runtime_trace
  | `Keeper_sandbox | `Keeper_turns | `Keeper_memory_health
  | `Runtime_observables | `Scheduled_automation | `Skills | `Async_requests
  | `Skill_activations | `Published_artifacts | `Artifact_checks | `Artifact_draft
  | `Verification_requests | `Verification_rocq | `Activity
  | `Ide_events | `Tool_approval_waits | `Tool_approval_mode | `Keeper_asks | `Keeper_queue
  | `Gate_queue | `Gate_policy | `Installation_asks | `Gate_connector
  | `Gate_tool_events | `Chat_operation | `Discord_reply | `Connector_inputs
  | `Provider_accounts -> []
;;

let components_of_input input =
  let extra = match input with
    | Input.Keeper {change = Asks | Tool_approval_waits | Tool_approval_mode
        | Event_queue | Waiting_inventory _; _}
    | Gate _ | Connector _ -> [Tools]
    | Every_keeper_row
    | Keeper {change = Phase _ | Composite | Row | Turn | Turn_preview | Chat
        | Native_tasks | Child_content | Memory_journal | Async_requests; _}
    | Dataset (Repositories | Backlog | Candle_ledger | Candle_shop_receipts | Verification_requests | Harness_verdicts | Goals
        | Keeper_metrics _
        | Clients | Account_emails | Provider_usage | Provider_standing
        | Keeper_costs | Runtime_config | Runtime_probe | Runtime_metrics
        | Lanes | Machine_live _ | Play_room _ | Lane_addons _
        | Browser_observation _ | Keeper_oauth_attempts _ | Memory_health _
        | World_memory | Play_seats | Patchbay | Runtime_alerts | Dashboard_observation _)
    | Chat_operation _ | Store (Schedule | Runtime_config | Tools | Goals
        | Skill_catalog | Lane_addon_exports)
    | Agent_core _ | Telemetry_sample | Telemetry_gap | Keeper_tool_call _
    | Keeper_approval_audit _ | Workspace_agent_signal _ -> []
  in
  Server_dashboard_observation_broadcast.observations input
  |> List.concat_map (fun payload -> components_of_topic payload.Sse_event.Types.topic)
  |> List.append extra |> List.sort_uniq Stdlib.compare
;;

type readers = {
  tools : Workspace.config -> Dashboard_snapshot.tools_result;
  cost_24h : now:float -> Workspace.config -> Server_model_metrics_stream.cost_24h_observation;
}

let custom_readers = Atomic.make false

let readers = ref {
  tools = (fun config -> Server_dashboard_http_runtime_info.dashboard_tools_http_result
    ~read_policy:Dashboard_projection_read.Current config);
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

let shell_cost_changed
    (previous : Server_model_metrics_stream.cost_24h_observation option)
    (obs : Server_model_metrics_stream.cost_24h_observation) =
  (* A Shell read after the cached cost expired answered [null], even if the
     value this read restored is the same as before. *)
  (obs.cache_was_absent && Option.is_some obs.cost_usd)
  || not (Option.equal Float.equal
       (Option.bind previous (fun prev -> prev.cost_usd)) obs.cost_usd)

let cost_24h_next_deadline ~now (obs : Server_model_metrics_stream.cost_24h_observation) =
  let keepalive = now +. cost_24h_keepalive_interval_s in
  match obs.cost_usd, obs.next_change_at with
  | None, None -> None
  | _, Some edge -> Some (Float.min edge keepalive)
  | Some _, None -> Some keepalive

module Commit_changes = Server_workspace_invalidation.Make (struct
  type t = Commit.change
  let compare = Stdlib.compare
end)

exception Tools_read_failed
exception Cost_24h_read_failed
type tools_read =
  | Awaiting_tools
  | Failed_tools
  | Read_tools of Dashboard_snapshot.tools_update

(* [Pool_wait] attributes time to the submitting function. Keep each
   component's name stable and take the clock sample on the worker. *)
let read_tools config publisher () =
  Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
    match (!readers).tools config with
    | Dashboard_snapshot.Tools_ready json ->
        Read_tools (Dashboard_snapshot.prepare_tools publisher json)
    | Tools_pending _ -> Awaiting_tools
    | Tools_error _ -> Failed_tools))

let read_cost_24h config clock () =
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

let install ~state ~sw ~clock ~mono_clock =
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let config = scope.Mcp_server.config in
      let base_path = config.base_path in
      let publisher = Dashboard_snapshot.activate ~config ~is_current in
      Eio.Switch.on_release sw (fun () -> Dashboard_snapshot.retire publisher);
      let mutex = Stdlib.Mutex.create () in
      let tools_changes = Eio.Stream.create 1
      and cost_24h_changes = Eio.Stream.create 1 in
      let signal component =
        let changes = match component with
          | Tools -> tools_changes
          | Cost_24h -> cost_24h_changes in
        Stdlib.Mutex.protect mutex (fun () ->
          if Eio.Stream.is_empty changes then Eio.Stream.add changes ())
      in
      let enqueue_commit = Commit_changes.start ~sw ~mono_clock ~publish:(function
        | Commit.Process topic ->
          if is_current () then List.iter signal (components_of_topic topic)
        | Commit.Workspace {base_path = owner; payload} ->
          if is_current () && Fs_compat.same_path owner base_path
          then if is_current () then List.iter signal (components_of_topic payload.topic)) in
      let unsubscribe_commits = Commit.subscribe (fun change ->
        let topic = match change with Commit.Process topic -> topic
          | Commit.Workspace {payload; _} -> payload.topic in
        if components_of_topic topic <> [] then enqueue_commit change) in
      let unsubscribe_metrics = Tool_metrics.subscribe_written (fun () ->
        enqueue_commit (Commit.Process `Tool_metrics)) in
      Eio.Switch.on_release sw (fun () ->
        unsubscribe_commits (); unsubscribe_metrics ());
      Input.subscribe ~sw ~base_path
        ~observer_instance_id:(Server_observer_scope.instance_id scope)
        (fun input -> List.iter signal (components_of_input input));
      let announce topic = if is_current () then
        Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace topic in
      (* Every tool call invalidates Tools, so a burst of calls is read once. *)
      let tools_change_read_spacing_s = 3.0 in
      let worker_config label ?spacing_s timeout_s =
        let interval_s = Server_observation_retry.initial_delay_s in
        let change_read_spacing_s = Option.value spacing_s ~default:interval_s in
        { (Proactive_refresh.default_config ~label ~interval_s) with
          timeout_s; change_read_spacing_s } in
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
      let last_cost_24h = ref None in
      let cost_24h_config =
        { (worker_config "dashboard 24h cost sources" cost_24h_refresh_timeout_s) with
          change_read_spacing_s = cost_24h_change_read_spacing_s;
          live_deadline = Some (fun () -> Mcp_server.observe_model_metrics_24h_deadline scope) } in
      Proactive_refresh.start_on_change_or_deadline ~sw ~clock ~changes:cost_24h_changes
        ~config:cost_24h_config
        ~compute:(read_cost_24h config clock)
        ~next_deadline:(fun (_, obs) -> cost_24h_next_deadline ~now:(Eio.Time.now clock) obs)
        ~on_result:(fun (observed_at, obs) -> if is_current () then (
          if obs.Server_model_metrics_stream.read_failed then raise Cost_24h_read_failed;
          let previous = !last_cost_24h in
          last_cost_24h := Some obs;
          if shell_cost_changed previous obs then announce `Shell;
          (* The read must have sampled the window at or past the previous
             edge. A read that finished past it may still include the old row. *)
          let previous_warmer_deadline = Option.bind previous (fun prev -> prev.next_change_at) in
          if Mcp_server.settle_model_metrics_24h_deadlines scope
               ~now:observed_at ~previous_warmer_deadline
          then announce `Model_metrics)))
;;

module For_testing = struct
  type nonrec readers = readers = {
    tools : Workspace.config -> Dashboard_snapshot.tools_result;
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
