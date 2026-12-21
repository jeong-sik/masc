(** Session Management - Track connected agents and rate limiting *)

open Masc_domain

module AgentMap = Set_util.StringMap

(* Separate from the actor's cached state: callers admit/release discoveries
   without its mutex. CAS callbacks only transform immutable scope records. *)
module Restore_scopes = struct
  type token = unit ref
  type scope = {
    token : token;
    retired : Set_util.StringSet.t;
  }
  type t = scope list Atomic.t

  let create () : t = Atomic.make []

  let open_ (scopes : t) =
    let token = ref () in
    Atomic_util.update scopes (fun active ->
      { token; retired = Set_util.StringSet.empty } :: active);
    token

  let retire (scopes : t) agent_name =
    Atomic_util.update scopes (List.map (fun scope ->
      { scope with retired = Set_util.StringSet.add agent_name scope.retired }))

  let rec take (scopes : t) token =
    let active = Atomic.get scopes in
    match List.find_opt (fun scope -> scope.token == token) active with
    | None -> None
    | Some scope ->
        let remaining = List.filter (fun scope -> scope.token != token) active in
        if Atomic.compare_and_set scopes active remaining then Some scope.retired
        else take scopes token

  let clear scopes = Atomic.set scopes []
end

(** Session info stored in registry *)
type session = {
  agent_name: string;
  connected_at: float;     (* Unix timestamp *)
  last_activity: float;
  is_listening: bool;
  message_queue: Yojson.Safe.t Eio.Stream.t;  (* Pending messages *)
}

(** Rate limit tracking per category *)
type rate_tracker = {
  general_timestamps: float list;
  broadcast_timestamps: float list;
  task_ops_timestamps: float list;
  burst_used: int;
  last_burst_reset: float;
}

type 'a resolver = ('a, exn) result Eio.Promise.u

type msg =
  | Register of string * float * session resolver
  | Unregister of string
  | Update_activity of string * bool option * float
  | Check_rate_limit_req of string * rate_limit_category * agent_role * float * (bool * int) resolver
  | Get_rate_limit_status_req of string * agent_role * float * Yojson.Safe.t resolver
  | Push_message of
      { from_agent : string
      ; recipients : Set_util.StringSet.t option
      ; notification : Yojson.Safe.t
      ; reply : string list resolver
      }
  | Push_notification of Yojson.Safe.t * int resolver
  | Get_session of string * session option resolver
  | Get_sessions of session AgentMap.t resolver
  | Restore_discovered_req of Restore_scopes.token * string list * float * unit resolver

type registry_state = {
  sessions: session AgentMap.t;
  rate_trackers: rate_tracker AgentMap.t;
}

(* The owner's mutex covers both taking a message and applying it. A producer
   finding the FIFO full helps with the oldest message, leaving room for its
   own. The stream only wakes an idle actor, and never carries a state change. *)
module Mailbox = struct
  type 'a t = { pending : 'a Queue.t; wake : unit Eio.Stream.t; capacity : int }

  let create capacity = { pending = Queue.create (); wake = Eio.Stream.create 1; capacity }

  let enqueue t ~apply msg =
    if Queue.length t.pending = t.capacity then apply (Queue.take t.pending);
    Queue.add msg t.pending;
    if Eio.Stream.length t.wake = 0 then Eio.Stream.add t.wake ()

  let rec run t ~mutex ~apply =
    let worked = Mutex.protect mutex (fun () ->
      match Queue.take_opt t.pending with
      | Some msg -> apply msg; true
      | None -> false)
    in
    if not worked then Eio.Stream.take t.wake;
    run t ~mutex ~apply
end

(** Session registry - manages all connected agents.

    Most server paths call [start_loop] and serialize updates through
    [mailbox]. A few pure constructors and unit tests intentionally create a
    registry without an Eio switch; those calls use [state] synchronously via
    the same [process_msg] transition function instead of parking forever on a
    promise with no actor consumer. *)
type registry = {
  config: rate_limit_config;
  mailbox: msg Mailbox.t;
  state: registry_state ref;
  state_mutex: Mutex.t;
  loop_started: bool Atomic.t;
  restore_scopes: Restore_scopes.t;
}

exception Registry_closed

(* Bound: 10x the per-session [max_notification_queue] (1000), sized to
   absorb a keeper-fleet boot burst (16 keepers × ~30 messages each =
   ~500) with 20x headroom. Unbounded ([max_int]) caused #10777-class
   heap exhaustion when the consumer fiber stalled. *)
let max_registry_mailbox = 10_000

let empty_registry_state () = {
  sessions = AgentMap.empty;
  rate_trackers = AgentMap.empty;
}

let create ?(config = default_rate_limit) () = {
  config;
  mailbox = Mailbox.create max_registry_mailbox;
  state = ref (empty_registry_state ());
  state_mutex = Mutex.create ();
  loop_started = Atomic.make false;
  restore_scopes = Restore_scopes.create ();
}

let create_tracker now = {
  general_timestamps = [];
  broadcast_timestamps = [];
  task_ops_timestamps = [];
  burst_used = 0;
  last_burst_reset = now;
}

let get_timestamps tracker = function
  | GeneralLimit -> tracker.general_timestamps
  | BroadcastLimit -> tracker.broadcast_timestamps
  | TaskOpsLimit -> tracker.task_ops_timestamps

let set_timestamps tracker category ts =
  match category with
  | GeneralLimit -> { tracker with general_timestamps = ts }
  | BroadcastLimit -> { tracker with broadcast_timestamps = ts }
  | TaskOpsLimit -> { tracker with task_ops_timestamps = ts }

(* Max notification queue size per session. Oldest events are dropped when exceeded. *)
let max_notification_queue = 1000

(** Classification of notifications so overflow logging is typed, not stringly. *)
type notification_kind =
  | Message
  | System_notification

let notification_kind_label = function
  | Message -> "message"
  | System_notification -> "system_notification"
;;

(** Drop the oldest event from a full session queue and return a structured log
    record.  Previously the result of [Eio.Stream.take_nonblocking] was silently
    discarded with [ignore]. *)
let drop_oldest_event ~agent_name ~kind st =
  match Eio.Stream.take_nonblocking st with
  | None ->
    (* Stream reported non-blocking take unavailable despite [length] being at
       capacity.  This is a transient race; log it so operators can see it. *)
    Log.Session.warn
      "Notification queue race for %s (kind=%s): take_nonblocking returned none"
      agent_name
      (notification_kind_label kind);
    None
  | Some dropped_event ->
    Log.Session.warn
      "Dropped oldest notification for %s (queue capacity %d exceeded; kind=%s)"
      agent_name
      max_notification_queue
      (notification_kind_label kind);
    Some dropped_event
;;

let process_msg ~restore_scopes config state msg =
  match msg with
  | Register (agent_name, now, p) ->
      let existing = AgentMap.mem agent_name state.sessions in
      let session = {
        agent_name;
        connected_at = now;
        last_activity = now;
        is_listening = false;
        message_queue = Eio.Stream.create max_notification_queue;
      } in
      let sessions' = AgentMap.add agent_name session state.sessions in
      let total = AgentMap.cardinal sessions' in
      if existing then
        Log.Session.debug "Session refreshed: %s (total: %d)" agent_name total
      else
        Log.Session.info "Session registered: %s (total: %d)" agent_name total;
      Eio.Promise.resolve_ok p session;
      { state with sessions = sessions' }

  | Unregister agent_name ->
      (* Retire even an absent name: a real connection may have registered and
         gone away while an older directory snapshot was in flight. *)
      Restore_scopes.retire restore_scopes agent_name;
      let sessions' = AgentMap.remove agent_name state.sessions in
      let rate_trackers' = AgentMap.remove agent_name state.rate_trackers in
      Log.Session.info "Session unregistered: %s (total: %d)"
        agent_name (AgentMap.cardinal sessions');
      { sessions = sessions'; rate_trackers = rate_trackers' }

  | Update_activity (agent_name, is_listening_opt, now) ->
      (match AgentMap.find_opt agent_name state.sessions with
       | Some session ->
           let is_listen = match is_listening_opt with Some v -> v | None -> session.is_listening in
           let session' = { session with last_activity = now; is_listening = is_listen } in
           { state with sessions = AgentMap.add agent_name session' state.sessions }
       | None -> state)

  | Get_session (agent_name, p) ->
      Eio.Promise.resolve_ok p (AgentMap.find_opt agent_name state.sessions);
      state

  | Get_sessions p ->
      Eio.Promise.resolve_ok p state.sessions;
      state

  | Push_message { from_agent; recipients; notification; reply } ->
      let targets = ref [] in
      let send name session =
        if not (String.equal name from_agent) then begin
          let rec try_add st =
            if Eio.Stream.length st >= max_notification_queue then begin
              ignore (drop_oldest_event ~agent_name:name ~kind:Message st);
              try_add st
            end else
              Eio.Stream.add st notification
          in
          try_add session.message_queue;
          targets := name :: !targets
        end
      in
      (match recipients with
       | None -> AgentMap.iter send state.sessions
       | Some names ->
         Set_util.StringSet.iter (fun name ->
           Option.iter (send name) (AgentMap.find_opt name state.sessions)) names);
      if !targets <> [] then
        Log.Session.debug "Pushed to: %s" (String.concat ", " !targets);
      Eio.Promise.resolve_ok reply !targets;
      state

  | Push_notification (event, reply) ->
      let count = ref 0 in
      AgentMap.iter (fun _name session ->
        let rec try_add st ev =
          if Eio.Stream.length st >= max_notification_queue then begin
            let (_ : Yojson.Safe.t option) =
              drop_oldest_event ~agent_name:_name ~kind:System_notification st
            in
            try_add st ev
          end else
            Eio.Stream.add st ev
        in
        try_add session.message_queue event;
        incr count
      ) state.sessions;
      Eio.Promise.resolve_ok reply !count;
      state

  | Check_rate_limit_req (agent_name, category, role, now, p) ->
      let one_minute_ago = now -. 60.0 in
      let tracker =
        match AgentMap.find_opt agent_name state.rate_trackers with
        | Some t -> t
        | None -> create_tracker now
      in
      let tracker =
        if now -. tracker.last_burst_reset > 60.0 then
          { tracker with burst_used = 0; last_burst_reset = now }
        else tracker
      in
      let timestamps = get_timestamps tracker category in
      let recent = List.filter (fun t -> t > one_minute_ago) timestamps in
      let tracker = set_timestamps tracker category recent in

      let base_limit = effective_limit config ~role ~category in
      let limit =
        if List.mem agent_name config.priority_agents
        then int_of_float (float_of_int base_limit *. 1.5)
        else base_limit
      in

      let current = List.length recent in
      if current >= limit then begin
        if tracker.burst_used < config.burst_allowed then begin
          let tracker' = { tracker with burst_used = tracker.burst_used + 1 } in
          let tracker' = set_timestamps tracker' category (now :: recent) in
          Eio.Promise.resolve_ok p (true, 0);
          { state with rate_trackers = AgentMap.add agent_name tracker' state.rate_trackers }
        end else begin
          let oldest = List.fold_left min now recent in
          let wait = int_of_float (oldest +. 60.0 -. now) in
          Eio.Promise.resolve_ok p (false, max 1 wait);
          { state with rate_trackers = AgentMap.add agent_name tracker state.rate_trackers }
        end
      end else begin
        let tracker' = set_timestamps tracker category (now :: recent) in
        Eio.Promise.resolve_ok p (true, 0);
        { state with rate_trackers = AgentMap.add agent_name tracker' state.rate_trackers }
      end

  | Get_rate_limit_status_req (agent_name, role, now, p) ->
      let one_minute_ago = now -. 60.0 in
      let tracker =
        match AgentMap.find_opt agent_name state.rate_trackers with
        | Some t -> t
        | None -> create_tracker now
      in
      let tracker =
        if now -. tracker.last_burst_reset > 60.0 then
          { tracker with burst_used = 0; last_burst_reset = now }
        else tracker
      in
      let status_for_category category =
        let timestamps = get_timestamps tracker category in
        let recent = List.filter (fun t -> t > one_minute_ago) timestamps in
        let base_limit = effective_limit config ~role ~category in
        let limit =
          if List.mem agent_name config.priority_agents
          then int_of_float (float_of_int base_limit *. 1.5)
          else base_limit
        in
        let current = List.length recent in
        `Assoc [
          ("category", `String (rate_limit_category_to_string category));
          ("current", `Int current);
          ("limit", `Int limit);
          ("remaining", `Int (max 0 (limit - current)));
        ]
      in
      let burst = tracker.burst_used in
      let status = `Assoc [
        ("agent", `String agent_name);
        ("role", `String (agent_role_to_string role));
        ("burst_remaining", `Int (max 0 (config.burst_allowed - burst)));
        ("categories", `List [
          status_for_category GeneralLimit;
          status_for_category BroadcastLimit;
          status_for_category TaskOpsLimit;
        ]);
      ] in
      Eio.Promise.resolve_ok p status;
      state

  | Restore_discovered_req (token, agent_names, now, p) ->
      (match Restore_scopes.take restore_scopes token with
       | None ->
           Eio.Promise.resolve_error p Registry_closed;
           state
       | Some retired ->
           let sessions, restored = List.fold_left (fun (sessions, restored) agent_name ->
             (* Keep both live queues and removals processed while this restore
                was admitted. A later fresh restore has its own empty scope. *)
             if AgentMap.mem agent_name sessions
                || Set_util.StringSet.mem agent_name retired then (sessions, restored)
             else
               let session = {
                 agent_name;
                 connected_at = now;
                 last_activity = now;
                 is_listening = false;
                 message_queue = Eio.Stream.create max_notification_queue;
               } in
               (AgentMap.add agent_name session sessions, restored + 1)
           ) (state.sessions, 0) agent_names in
           if restored > 0 then
             Log.Session.info "Restored %d session(s) from disk" restored;
           Eio.Promise.resolve_ok p ();
           { state with sessions })

let reject_msg error msg =
  let cancel u = Eio.Promise.resolve_error u error in
  match msg with
  | Register (_, _, u) -> cancel u
  | Unregister _ -> ()
  | Update_activity _ -> ()
  | Check_rate_limit_req (_, _, _, _, u) -> cancel u
  | Get_rate_limit_status_req (_, _, _, u) -> cancel u
  | Push_message { reply; _ } -> cancel reply
  | Push_notification (_, u) -> cancel u
  | Get_session (_, u) -> cancel u
  | Get_sessions u -> cancel u
  | Restore_discovered_req (_, _, _, u) -> cancel u

let apply_msg registry msg =
  match process_msg ~restore_scopes:registry.restore_scopes registry.config !(registry.state) msg with
  | next -> registry.state := next
  | exception exn ->
    reject_msg exn msg;
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Log.Session.error "session registry transition failed: %s" (Printexc.to_string exn)

let dispatch registry msg =
  Stdlib.Mutex.protect registry.state_mutex (fun () ->
    if Atomic.get registry.loop_started
    then Mailbox.enqueue registry.mailbox ~apply:(apply_msg registry) msg
    else apply_msg registry msg)

let await_exn_if_needed promise =
  match Eio.Promise.peek promise with
  | Some (Ok value) -> value
  | Some (Error exn) -> raise exn
  | None -> Eio.Promise.await_exn promise

let registry_closed_error = Registry_closed

let start_loop registry ~sw =
  if Atomic.compare_and_set registry.loop_started false true then begin
    Eio.Switch.on_release sw (fun () ->
      Stdlib.Mutex.protect registry.state_mutex (fun () ->
        Atomic.set registry.loop_started false;
        Restore_scopes.clear registry.restore_scopes;
        let rec drain () =
          match Queue.take_opt registry.mailbox.pending with
          | None -> ()
          | Some msg -> reject_msg registry_closed_error msg; drain ()
        in
        drain ())
    );
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Mailbox.run registry.mailbox ~mutex:registry.state_mutex ~apply:(apply_msg registry)
    )
  end

(** Helpers to send messages to the registry *)

let register registry ~agent_name =
  let p, r = Eio.Promise.create () in
  dispatch registry (Register (agent_name, Time_compat.now (), r));
  await_exn_if_needed p

let unregister registry ~agent_name =
  dispatch registry (Unregister agent_name)

let update_activity registry ~agent_name ?is_listening () =
  dispatch registry (Update_activity (agent_name, is_listening, Time_compat.now ()))

let check_rate_limit_ex registry ~agent_name ~category ~role =
  let p, r = Eio.Promise.create () in
  dispatch registry (Check_rate_limit_req (agent_name, category, role, Time_compat.now (), r));
  await_exn_if_needed p

let check_rate_limit registry ~agent_name =
  check_rate_limit_ex registry ~agent_name ~category:GeneralLimit ~role:Worker

let get_rate_limit_status registry ~agent_name ~role =
  let p, r = Eio.Promise.create () in
  dispatch registry (Get_rate_limit_status_req (agent_name, role, Time_compat.now (), r));
  await_exn_if_needed p

let push_message ?request_id ?(context_mentions = []) registry ~from_agent ~content ~mention =
  let recipients = match mention, context_mentions with
    | None, [] -> None
    | _ -> Some (Set_util.StringSet.of_list (Option.to_list mention @ context_mentions))
  in
  let fields =
    [ "type", `String "masc/message"
    ; "from", `String from_agent
    ; "content", `String content
    ; "mention", Json_util.string_opt_to_json mention
    ; "timestamp", `String (now_iso ())
    ]
  in
  let notification = match request_id with
    | None -> `Assoc fields
    | Some id -> `Assoc (("request_id", `String id) :: fields)
  in
  let p, r = Eio.Promise.create () in
  dispatch registry (Push_message { from_agent; recipients; notification; reply = r });
  await_exn_if_needed p

let push_notification_to_active_agents registry ~(event : Yojson.Safe.t) =
  let p, r = Eio.Promise.create () in
  dispatch registry (Push_notification (event, r));
  await_exn_if_needed p

let get_session registry ~agent_name =
  let p, r = Eio.Promise.create () in
  dispatch registry (Get_session (agent_name, r));
  await_exn_if_needed p

let get_sessions registry =
  let p, r = Eio.Promise.create () in
  dispatch registry (Get_sessions r);
  await_exn_if_needed p

let pop_message registry ~agent_name =
  match get_session registry ~agent_name with
  | Some session -> Eio.Stream.take_nonblocking session.message_queue
  | None -> None

let get_inactive_agents registry ~threshold =
  let now = Time_compat.now () in
  let sessions = get_sessions registry in
  AgentMap.fold (fun name session acc ->
    if now -. session.last_activity > threshold then name :: acc else acc
  ) sessions []

let get_agent_statuses registry =
  let now = Time_compat.now () in
  let sessions = get_sessions registry in
  AgentMap.fold (fun name session acc ->
    let idle_secs = int_of_float (now -. session.last_activity) in
    let status_icon =
      if session.is_listening then "🎧"
      else if idle_secs > 60 then "💤"
      else "🔨"
    in
    let status = `Assoc [
      ("name", `String name);
      ("listening", `Bool session.is_listening);
      ("idle_seconds", `Int idle_secs);
      ("status", `String status_icon);
    ] in
    status :: acc
  ) sessions []

let status_string registry =
  let statuses = get_agent_statuses registry in
  if statuses = [] then
    "📡 No agents connected."
  else begin
    let buf = Buffer.create 256 in
    Printf.bprintf buf "📡 Connected agents (%d):\n" (List.length statuses);
    Buffer.add_string buf "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n";

    List.iter (fun status ->
      let name = Json_util.get_string status "name" |> Option.value ~default:"" in
      let icon = Json_util.get_string status "status" |> Option.value ~default:"" in
      let idle = Json_util.get_int status "idle_seconds" |> Option.value ~default:0 in
      let listening = Json_util.get_bool status "listening" |> Option.value ~default:false in
      let idle_info = if idle > 30 then Printf.sprintf "(idle %ds)" idle else "" in
      let listen_info = if listening then "리스닝중" else "" in
      Printf.bprintf buf "  %s %s %s %s\n" icon name listen_info idle_info
    ) statuses;

    Buffer.add_string buf "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n";
    Buffer.add_string buf "🎧=리스닝 🔨=작업중 💤=졸고있음(60s+)";

    let inactive = get_inactive_agents registry ~threshold:Workspace_resilience.default_warning_threshold in
    if inactive <> [] then begin
      Buffer.add_string buf "\n\n**INACTIVE AGENTS**: ";
      Buffer.add_string buf (String.concat ", " inactive);
      Buffer.add_string buf "\n   @mention으로 깨워주세요!"
    end;

    Buffer.contents buf
  end

let connected_agents registry =
  let sessions = get_sessions registry in
  AgentMap.fold (fun name _ acc -> name :: acc) sessions []

let discover_agent_names ~agents_path =
  Eio_guard.run_in_systhread ~label:"agent-session-discovery" (fun () ->
    if Fs_compat.is_directory agents_path then
      Sys.readdir agents_path
      |> Array.to_list
      |> List.filter_map (fun name ->
        if Filename.check_suffix name ".json" then
          Some (Filename.chop_suffix name ".json")
        else None)
    else [])

let restore_from_disk_with ~after_discovery registry ~agents_path =
  Eio_guard.check_if_ready ();
  let now = Time_compat.now () in
  let token = Restore_scopes.open_ registry.restore_scopes in
  Fun.protect
    ~finally:(fun () -> ignore (Restore_scopes.take registry.restore_scopes token))
    (fun () ->
      let agent_names = discover_agent_names ~agents_path in
      after_discovery ();
      Eio_guard.check_if_ready ();
      let p, r = Eio.Promise.create () in
      dispatch registry (Restore_discovered_req (token, agent_names, now, r));
      await_exn_if_needed p)

let restore_from_disk registry ~agents_path =
  restore_from_disk_with ~after_discovery:(fun () -> ()) registry ~agents_path

module For_testing = struct
  let restore_from_disk = restore_from_disk_with
end

(* ============================================ *)
(* MCP 2025-11-25 Spec: Mcp-Session-Id          *)
(* ============================================ *)

(* Lock order invariant: [Server_mcp_transport_http_session.lifecycle_mutex]
   awaits [McpSessionStore] mailbox replies, so [McpSessionStore] handlers must
   remain leaf transitions and never call back into
   [Server_mcp_transport_http_session]. *)
module McpSessionStore = struct
  type mcp_session = {
    id: string;
    created_at: float;
    last_activity: float;
    agent_name: string option;
    metadata: (string * string) list;
    request_count: int;
  }

  type store_msg =
    | Generate_id of string resolver
    | Create of string option * float * mcp_session resolver
    | Get of string * float * mcp_session option resolver
    | Peek of string * mcp_session option resolver
    | Get_or_create of string * string option * float * mcp_session resolver
    | Sync_transport_session of string * string option * float * mcp_session resolver
    | Cleanup_stale of float * float * int resolver
    | List_all of mcp_session list resolver
    | Remove of string * bool resolver

  (* Bound: same rationale as [max_registry_mailbox] above. McpSessionStore
     handles 4 message types (Put/Get/Cleanup_stale/List_all/Remove); 10k
     entries is well above any realistic concurrent HTTP request burst and
     prevents heap exhaustion if the consumer fiber stalls. *)
  let max_mcp_session_mailbox = 10_000

  let mailbox = Mailbox.create max_mcp_session_mailbox
  let state = ref AgentMap.empty
  let state_mutex = Mutex.create ()
  let loop_started = Atomic.make false

  let process_msg state msg =
    match msg with
    | Generate_id p ->
        let id = Random_id.prefixed ~prefix:"mcp_" ~bytes:16 in
        Eio.Promise.resolve_ok p id;
        state

    | Create (agent_name, now, p) ->
        let id = Random_id.prefixed ~prefix:"mcp_" ~bytes:16 in
        let session = {
          id;
          created_at = now;
          last_activity = now;
          agent_name;
          metadata = [];
          request_count = 0;
        } in
        Eio.Promise.resolve_ok p session;
        AgentMap.add session.id session state

    | Get (session_id, now, p) ->
        (match AgentMap.find_opt session_id state with
         | None ->
             Eio.Promise.resolve_ok p None;
             state
         | Some session ->
             let session' = { session with last_activity = now; request_count = session.request_count + 1 } in
             Eio.Promise.resolve_ok p (Some session');
             AgentMap.add session_id session' state)

    | Peek (session_id, p) ->
        Eio.Promise.resolve_ok p (AgentMap.find_opt session_id state);
        state

    | Get_or_create (id, agent_name, now, p) ->
        (match AgentMap.find_opt id state with
         | Some session ->
             Eio.Promise.resolve_ok p session;
             state
         | None ->
             let session = {
               id;
               created_at = now;
               last_activity = now;
               agent_name;
               metadata = [];
               request_count = 0;
             } in
             Eio.Promise.resolve_ok p session;
             AgentMap.add id session state)

    | Sync_transport_session (id, agent_name, last_activity, p) ->
        (match AgentMap.find_opt id state with
         | Some session ->
             let updated_agent =
               match session.agent_name, agent_name with
               | Some _, (Some _ | None) -> session.agent_name
               | None, Some _ -> agent_name
               | None, None -> None
             in
             let session' =
               { session with
                 last_activity = Float.max session.last_activity last_activity
               ; agent_name = updated_agent
               }
             in
             Eio.Promise.resolve_ok p session';
             AgentMap.add id session' state
         | None ->
             let session = {
               id;
               created_at = last_activity;
               last_activity;
               agent_name;
               metadata = [];
               request_count = 0;
             } in
             Eio.Promise.resolve_ok p session;
             AgentMap.add id session state)

    | Cleanup_stale (now, max_age_val, p) ->
        let state', stale_count =
          AgentMap.fold (fun id session (acc_state, acc_count) ->
            if now -. session.last_activity > max_age_val then
              (AgentMap.remove id acc_state, acc_count + 1)
            else
              (acc_state, acc_count)
          ) state (state, 0)
        in
        Eio.Promise.resolve_ok p stale_count;
        state'

    | List_all p ->
        let all = AgentMap.fold (fun _ s acc -> s :: acc) state [] in
        Eio.Promise.resolve_ok p all;
        state

    | Remove (id, p) ->
        let mem = AgentMap.mem id state in
        Eio.Promise.resolve_ok p mem;
        if mem then AgentMap.remove id state else state

  let reject_msg exn = function
    | Generate_id reply -> Eio.Promise.resolve_error reply exn
    | Create (_, _, reply) | Get_or_create (_, _, _, reply)
    | Sync_transport_session (_, _, _, reply) -> Eio.Promise.resolve_error reply exn
    | Get (_, _, reply) | Peek (_, reply) -> Eio.Promise.resolve_error reply exn
    | Cleanup_stale (_, _, reply) -> Eio.Promise.resolve_error reply exn
    | List_all reply -> Eio.Promise.resolve_error reply exn
    | Remove (_, reply) -> Eio.Promise.resolve_error reply exn

  let apply_msg msg =
    match process_msg !state msg with
    | next -> state := next
    | exception exn ->
      reject_msg exn msg;
      Llm_provider.Reserved_exn.reraise_if_reserved exn

  let dispatch msg =
    Stdlib.Mutex.protect state_mutex (fun () ->
      if Atomic.get loop_started
      then Mailbox.enqueue mailbox ~apply:apply_msg msg
      else apply_msg msg)

  let start_loop ~sw =
    if Atomic.compare_and_set loop_started false true then begin
      (* On loop death (switch close) restore the pre-loop state so dispatch
         falls back to synchronous processing, and drain the mailbox so
         stranded callers get a defined answer instead of awaiting an
         unresolved promise forever (영구 먹통 방지).  Mirrors the registry
         start_loop above; the drain preserves the answers returned by this store on close. *)
      Eio.Switch.on_release sw (fun () ->
        Stdlib.Mutex.protect state_mutex (fun () ->
          Atomic.set loop_started false;
          let rec drain () =
            match Queue.take_opt mailbox.pending with
            | None -> ()
            | Some msg ->
              (try match msg with
               | Generate_id u ->
                 Eio.Promise.resolve_ok u (Random_id.prefixed ~prefix:"mcp_" ~bytes:16)
               | Create (agent_name, now, u) ->
                 let session = {
                   id = Random_id.prefixed ~prefix:"mcp_" ~bytes:16;
                   created_at = now;
                   last_activity = now;
                   agent_name;
                   metadata = [];
                   request_count = 0;
                 } in
                 Eio.Promise.resolve_ok u session
               | Get (_, _, u) -> Eio.Promise.resolve_ok u None
               | Peek (_, u) -> Eio.Promise.resolve_ok u None
               | Get_or_create (id, agent_name, now, u) ->
                 let session = {
                   id;
                   created_at = now;
                   last_activity = now;
                   agent_name;
                   metadata = [];
                   request_count = 0;
                 } in
                 Eio.Promise.resolve_ok u session
               | Sync_transport_session (id, agent_name, last_activity, u) ->
                 let session = {
                   id;
                   created_at = last_activity;
                   last_activity;
                   agent_name;
                   metadata = [];
                   request_count = 0;
                 } in
                 Eio.Promise.resolve_ok u session
               | Cleanup_stale (_, _, u) -> Eio.Promise.resolve_ok u 0
               | List_all u -> Eio.Promise.resolve_ok u []
               | Remove (_, u) -> Eio.Promise.resolve_ok u false
               with exn ->
                 reject_msg exn msg;
                 Llm_provider.Reserved_exn.reraise_if_reserved exn);
              drain ()
          in
          drain ()));
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Mailbox.run mailbox ~mutex:state_mutex ~apply:apply_msg)
    end

  let generate_id () =
    let p, r = Eio.Promise.create () in
    dispatch (Generate_id r);
    await_exn_if_needed p

  let create ?agent_name () =
    let p, r = Eio.Promise.create () in
    dispatch (Create (agent_name, Time_compat.now (), r));
    await_exn_if_needed p

  let get session_id =
    let p, r = Eio.Promise.create () in
    dispatch (Get (session_id, Time_compat.now (), r));
    await_exn_if_needed p

  let peek session_id =
    let p, r = Eio.Promise.create () in
    dispatch (Peek (session_id, r));
    await_exn_if_needed p

  let get_or_create ~id ?agent_name () =
    let p, r = Eio.Promise.create () in
    dispatch (Get_or_create (id, agent_name, Time_compat.now (), r));
    await_exn_if_needed p

  let sync_transport_session ~id ?agent_name ~last_activity () =
    let p, r = Eio.Promise.create () in
    dispatch (Sync_transport_session (id, agent_name, last_activity, r));
    await_exn_if_needed p

  let cleanup_stale () =
    let p, r = Eio.Promise.create () in
    dispatch
      (Cleanup_stale (Time_compat.now (), Env_config.Session.max_age_seconds (), r));
    await_exn_if_needed p

  let to_json (s : mcp_session) : Yojson.Safe.t =
    `Assoc [
      ("id", `String s.id);
      ("created_at", `Float s.created_at);
      ("last_activity", `Float s.last_activity);
      ("agent_name", Json_util.string_opt_to_json s.agent_name);
      ("request_count", `Int s.request_count);
      ("metadata", `Assoc (List.map (fun (k, v) -> (k, `String v)) s.metadata));
    ]

  let list_all () =
    let p, r = Eio.Promise.create () in
    dispatch (List_all r);
    await_exn_if_needed p

  let remove id =
    let p, r = Eio.Promise.create () in
    dispatch (Remove (id, r));
    await_exn_if_needed p
end

let start_mcp_session_cleanup_loop ~sw ~clock () =
  (* Also start the store loop since we refactored it to Actor *)
  McpSessionStore.start_loop ~sw;
  Eio.Fiber.fork ~sw (fun () ->
    let rec loop () =
      Eio.Time.sleep clock (Env_config.Session.max_age_seconds () /. 10.0);
      (try
        let removed = McpSessionStore.cleanup_stale () in
        if removed > 0 then
          Log.Session.info "Cleaned up %d stale MCP sessions" removed
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
         Log.Session.warn "mcp session cleanup failed: %s"
           (Printexc.to_string exn));
      loop ()
    in
    loop ()
  )
