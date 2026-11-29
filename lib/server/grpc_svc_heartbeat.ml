(** Heartbeat bidirectional-streaming handler. *)

open Grpc_svc_common

module T = Masc_grpc_types

(** Active heartbeat stream count (atomic for signal safety). *)
let active_heartbeat_streams = Atomic.make 0

type task_directive_decision =
  | No_task_directive
  | Assign_task of Keeper_id.Task_id.t
  | Invalid_task_id of
      { task_id : string
      ; error : string
      }

type heartbeat_workspace_view =
  { keeper_paused : bool
  ; active_agent_count : int
  ; pending_task_count : int
  ; task_directive : task_directive_decision
  }

let task_is_pending (task : Masc_domain.task) =
  match task.task_status with
  | Masc_domain.Todo
  | Masc_domain.Claimed _
  | Masc_domain.InProgress _
  | Masc_domain.AwaitingVerification _ -> true
  | Masc_domain.Done _ | Masc_domain.Cancelled _ -> false
;;

let decide_task_directive tasks =
  let rec first_todo = function
    | [] -> No_task_directive
    | (task : Masc_domain.task) :: rest ->
      (match task.task_status with
       | Masc_domain.Todo ->
         (match Keeper_id.Task_id.of_string task.id with
          | Ok task_id -> Assign_task task_id
          | Error error -> Invalid_task_id { task_id = task.id; error })
       | Masc_domain.Claimed _
       | Masc_domain.InProgress _
       | Masc_domain.AwaitingVerification _
       | Masc_domain.Done _
       | Masc_domain.Cancelled _ ->
         first_todo rest)
  in
  first_todo tasks
;;

(** Pure projection from authoritative Workspace and Keeper snapshots. *)
let heartbeat_workspace_view ~keeper_paused ~task_directive ~active_agents ~tasks =
  { keeper_paused
  ; active_agent_count = List.length active_agents
  ; pending_task_count =
      List.fold_left
        (fun count task -> if task_is_pending task then count + 1 else count)
        0
        tasks
  ; task_directive
  }
;;

(** Durable Keeper pause for one heartbeat ping, read from the live registry
    only.

    Scope: this answers "does a Keeper lane in this base_path currently hold a
    durable pause", so a Keeper that exists only in persisted metadata is
    [false] — it owns no lane to park. [Keeper_identity_binding.resolve] is the
    authority for name resolution and does consult persisted metadata, but its
    fallback lists every persisted Keeper and reads each meta file; the
    heartbeat runs every 30s per connected agent and most pings come from
    agents that are not Keepers at all, so that scan does not belong here.

    The multi-entry branch is unreachable defence, not a policy choice.
    [Keeper_identity.keeper_agent_name] makes agent_name a bijection of the
    Keeper name ("keeper-<name>-agent"); the parse boundary rejects metadata
    that breaks it, and [Keeper_registry.all] re-validates every entry on read
    and drops the ones that fail, so two entries sharing one agent_name cannot
    reach this scan. It still resolves to no directive rather than picking a
    lane: a Pause the client accepts commits
    [Keeper_latched_reason.Operator_paused], which only the receipt-first
    [Resume_owner] transaction can clear, so a misaddressed pause is durable
    while a skipped one is retried on the next ping. *)
let keeper_paused_for_heartbeat ~base_path ~agent_name =
  match Keeper_registry_lookup.find_by_name_in_base_path ~base_path agent_name with
  | None -> false
  | Some entry -> entry.meta.paused
;;

let directives_of_view ~agent_name view =
  let task_directives =
    match view.task_directive with
    | No_task_directive -> []
    | Assign_task task_id -> [ Keeper_directive.Assign_task task_id ]
    | Invalid_task_id { task_id; error } ->
      Log.Transport.error
        "gRPC heartbeat: invalid task id %S for keeper %s: %s"
        task_id
        agent_name
        error;
      []
  in
  if view.keeper_paused
  then Keeper_directive.Pause :: task_directives
  else task_directives
;;

(** Poll the addressed Keeper's pause state between pings. *)
let push_interval_sec = 1.0

(** Heartbeat bidi handler: respond to pings and push pause-state changes. *)
let handle_heartbeat
      (workspace_config : Workspace_utils_backend_setup.config)
      ~(clock : [> float Eio.Time.clock_ty] Eio.Resource.t)
      ~(sw : Eio.Switch.t)
      (request_stream : string Grpc_eio.Stream.t)
  : string Grpc_eio.Stream.t
  =
  let response_stream = Grpc_eio.Stream.create 16 in
  Atomic.incr active_heartbeat_streams;
  Transport_metrics.set_grpc_active_streams (Atomic.get active_heartbeat_streams);
  (* Address and pause state published by the most recent ACK. *)
  let last_observation = Atomic.make None in
  let ack_bytes_for ~agent_name (view : heartbeat_workspace_view) =
    let ack =
      T.HeartbeatAck.
        { timestamp_ms = now_ms ()
        ; active_agent_count = view.active_agent_count
        ; pending_task_count = view.pending_task_count
        ; directives = directives_of_view ~agent_name view
        }
    in
    let ack_bytes = T.HeartbeatAck.to_bytes ack in
    Transport_metrics.inc_grpc_bytes_sent ~bytes:(String.length ack_bytes);
    ack_bytes
  in
  Eio.Fiber.fork ~sw (fun () ->
    let cleanup () =
      Atomic.decr active_heartbeat_streams;
      Transport_metrics.set_grpc_active_streams (Atomic.get active_heartbeat_streams);
      (* Called from [End_of_file] at line 360 and the generic-[exn] handler
         at line 371 — neither is a cancel handler. [with _ -> ()] would (* cancel-guard-ok: prose; the code below re-raises *)
         swallow [Eio.Cancel.Cancelled] racing with [Stream.close], leaving
         the fiber to fall past the cancel boundary. The counters above are
         decremented first, so re-raising here is safe. *)
      try Grpc_eio.Stream.close response_stream with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn ->
        Log.Transport.warn
          "masc_grpc_service: stream close failed: %s"
          (Printexc.to_string exn)
    in
    let rec loop () =
      match Grpc_eio.Stream.take request_stream with
      | bytes ->
        (match T.HeartbeatPing.of_bytes_result bytes with
         | Error msg -> Log.Transport.warn "gRPC Heartbeat decode failed: %s" msg
         | Ok ping ->
           (try
              let t0 = Unix.gettimeofday () in
              if Workspace.is_initialized workspace_config
              then (
                match Workspace.heartbeat workspace_config ~agent_name:ping.agent_name with
                | Workspace.Heartbeat_updated _ | Workspace.Agent_not_found _ -> ()
                | Workspace.Agent_file_invalid actual_name ->
                  Log.Transport.warn
                    ~diagnostic_kind:Log.Agent_decode_failure
                    "gRPC heartbeat: invalid agent JSON for %s"
                    actual_name);
              let active_agents = Workspace.get_active_agents workspace_config in
              let tasks = Workspace.get_tasks_safe workspace_config in
              let view =
                heartbeat_workspace_view
                  ~keeper_paused:
                    (keeper_paused_for_heartbeat
                       ~base_path:workspace_config.base_path
                       ~agent_name:ping.agent_name)
                  ~task_directive:(decide_task_directive tasks)
                  ~active_agents
                  ~tasks
              in
              Atomic.set last_observation (Some (ping.agent_name, view.keeper_paused));
              let ack_bytes = ack_bytes_for ~agent_name:ping.agent_name view in
              Grpc_eio.Stream.add response_stream ack_bytes;
              (* Record heartbeat latency *)
              let latency = Unix.gettimeofday () -. t0 in
              Transport_metrics.observe_grpc_heartbeat_latency latency
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Transport.error
                "gRPC heartbeat iteration crashed: %s"
                (Printexc.to_string exn)));
        loop ()
      | exception End_of_file -> cleanup ()
    in
    try loop () with
    | Eio.Cancel.Cancelled _ as e ->
      cleanup ();
      raise e
    | exn ->
      Log.Transport.error
        "gRPC heartbeat fiber died outside iteration: %s"
        (Printexc.to_string exn);
      cleanup ());
  (* Task offers name the first global Todo, with no assignee. Keep them
     on the existing ping cadence. A pause is already scoped to one Keeper
     and can be delivered between pings without broadcasting a task. *)
  Eio.Fiber.fork ~sw (fun () ->
    let rec push_loop () =
      Eio.Time.sleep clock push_interval_sec;
      if not (Grpc_eio.Stream.is_closed response_stream)
      then (
        (match Atomic.get last_observation with
         | None -> ()
         | Some (agent_name, was_paused) as previous ->
           (try
              let keeper_paused =
                keeper_paused_for_heartbeat ~base_path:workspace_config.base_path ~agent_name
              in
              if keeper_paused <> was_paused
              then (
                let active_agents = Workspace.get_active_agents workspace_config in
                let tasks = Workspace.get_tasks_safe workspace_config in
                let view =
                  heartbeat_workspace_view
                    ~keeper_paused
                    ~task_directive:No_task_directive
                    ~active_agents
                    ~tasks
                in
                (* Leave a newer ping observation in place if one arrived
                   while the push gathered the counts. *)
                let current = Some (agent_name, keeper_paused) in
                if Atomic.compare_and_set last_observation previous current
                then Grpc_eio.Stream.add response_stream (ack_bytes_for ~agent_name view))
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Transport.error
                "gRPC heartbeat push crashed: %s" (Printexc.to_string exn)));
        push_loop ())
    in
    (try push_loop () with
     | Eio.Cancel.Cancelled _ -> ()
     | exn ->
       Log.Transport.error
         "gRPC heartbeat push fiber died: %s" (Printexc.to_string exn)));
  response_stream
;;
