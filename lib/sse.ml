(** SSE (Server-Sent Events) module for MCP Streamable HTTP Transport
    MCP Spec 2025-03-26 compliant

    Concurrency model (per-session stream):
    Each registered client owns an [Eio.Stream.t] mailbox.
    [broadcast] and [send_to] push formatted SSE strings into per-client
    streams under a read-only registry snapshot -- no global write-lock
    during fan-out.  Each SSE connection fiber drains its own stream via
    [pop], calling the transport-layer write independently.

    Session registries use immutable maps behind [Atomic.t] CAS loops.
    Broadcast fan-out runs over a snapshot and never holds a global lock
    while enqueueing per-client events.

    Session kinds:
    [Observer] sessions receive dashboard snapshots but not agent
    workspace traffic.  [Agent_stream] sessions receive heartbeats
    and task events but not dashboard snapshots.  [Presence] sessions
    receive ephemeral liveness/awareness updates through the bufferless
    presence channel.  [broadcast_to All] reaches every durable session
    (backward-compatible with the old [broadcast]).

    Signal handler safety: registry operations avoid [Eio.Mutex] and rely on
    immutable snapshots plus CAS, so readers can inspect counts without
    waiting on a lock held by another fiber. *)

(** Authentication context supplied by SSE transport callers. *)
type registration_auth = {
  config : string;
  token : string option;
}

(** Failure modes for SSE registration. *)
type registration_error =
  | Missing_token
  | Invalid_token of { reason : string }
  | Token_expired of { agent_name : string }
  | Auth_lookup_error of { reason : Masc_domain.masc_error }
  | Unknown_session of { session_id : string }
  | Session_expired of { session_id : string }
  | Session_owner_mismatch of { session_agent : string; token_agent : string }
  | Registration_stale of { session_id : string }

let registration_error_to_string = function
  | Registration_stale { session_id } ->
      Printf.sprintf "SSE registration for %s was replaced by a newer client" session_id
  | Missing_token -> "SSE registration failed: bearer token is required"
  | Invalid_token { reason } ->
      Printf.sprintf "SSE registration failed: invalid token (%s)" reason
  | Token_expired { agent_name } ->
      Printf.sprintf "SSE registration failed: token for %s has expired" agent_name
  | Auth_lookup_error { reason } ->
      Printf.sprintf "SSE registration failed: auth lookup error (%s)"
        (Masc_domain.masc_error_to_string reason)
  | Unknown_session { session_id } ->
      Printf.sprintf "SSE registration failed: unknown session %s" session_id
  | Session_expired { session_id } ->
      Printf.sprintf "SSE registration failed: session %s has expired" session_id
  | Session_owner_mismatch { session_agent; token_agent } ->
      Printf.sprintf
        "SSE registration failed: session belongs to %s but token belongs to %s"
        session_agent token_agent

type data_payload_error = Missing_data_payload

let data_payload_line = Sse_wire.data_payload_line

let data_payload_of_frame frame =
  match
    String.split_on_char '\n' frame
    |> List.filter_map data_payload_line
  with
  | [] -> Error Missing_data_payload
  | payload_lines -> Ok (String.concat "\n" payload_lines)

(** Classification of an SSE session's traffic role. *)
module SMap = Set_util.StringMap
module IntMap = Map.Make (Int)
module IntSet = Set.Make (Int)

(* Test-only hooks for forcing a CAS retry in white-box unit tests. *)
let register_commit_test_hook : (unit -> unit) option Atomic.t = Atomic.make None
let buffer_commit_test_hook : (unit -> unit) option Atomic.t = Atomic.make None

let run_test_hook hook =
  match Atomic.get hook with
  | Some fn -> fn ()
  | None -> ()

type session_kind = Transport_metrics.sse_session_kind =
  | Observer [@tla.symbol "observer"]    (** Dashboard / read-only viewers *)
  | Agent_stream [@tla.symbol "agent_stream"] (** MCP agent connections *)
  | Presence [@tla.symbol "presence"]    (** Ephemeral liveness / awareness channel *)
[@@deriving tla]

type runtime_authority = Runtime_authority of string

let runtime_authority_exn ~base_path =
  match Config_dir_resolver.canonical_base_path base_path with
  | Ok canonical -> Runtime_authority canonical
  | Error error -> invalid_arg (Config_dir_resolver.canonical_base_path_error_to_string error)

let equal_runtime_authority (Runtime_authority left) (Runtime_authority right) =
  String.equal left right

type observer_scope = { authority : runtime_authority; instance_id : string }

let observer_scope ~runtime_authority ~instance_id =
  { authority = runtime_authority; instance_id }

let equal_observer_scope left right =
  equal_runtime_authority left.authority right.authority
  && String.equal left.instance_id right.instance_id

(** Broadcast targeting selector. *)
type broadcast_target =
  | All          (** Every connected session (backward-compatible default) *)
  | Observers    (** Only [Observer] sessions *)
  | Runtime_observers of runtime_authority
  | Scoped_runtime_observers of observer_scope
  | Instance_observers of string
      (** Only [Observer] sessions registered for this workspace instance *)
  | Presence_only (** Only [Presence] sessions; never replay-buffered *)
  | Runtime_presence of runtime_authority

type delivery_audience =
  | Broadcast_audience of broadcast_target
  | Session_audience of string

type delivery =
  { event_id : int
  ; frame : string
  ; payload : Yojson.Safe.t
  ; emitted_at : float
  ; audience : delivery_audience
  }

(** Maximum concurrent SSE clients -- prevents connection storm on restart.
    Increased from 50 to 200 to handle Claude.ai MCP client reconnections. *)
let max_clients = 200

(** Per-client event stream capacity.

    Must be > 0 to avoid synchronous rendez-vous semantics
    ([Eio.Stream.create 0] blocks add until a matching take).

    Read from [MASC_SSE_STREAM_CAPACITY] (catalog: clamped 8-1024,
    default 256).  256 events at 3-10s intervals covers 13-43 minutes of
    buffering.  A client that falls this far behind should reconnect.
    Cap exists because broadcast fan-out at 64+ keepers + multiple
    dashboard tabs accumulates faster than slow consumers can drain;
    the default is sized so silent eviction does not coincide with the
    operator's keeper count.

    The catalog entry in [Env_config_snapshot.sse_entries] documents the
    same clamp range; keep them in sync. *)
let stream_capacity =
  let default = 256 in
  let lower = 8 and upper = 1024 in
  let clamp n = max lower (min upper n) in
  clamp
    (Env_config_core.get_int ~default "MASC_SSE_STREAM_CAPACITY")

type delivery_stream = {
  session_id : string;
  client_id : int;
  queue : delivery Eio.Stream.t;
}

(** SSE client state.
    [event_stream] is the per-session mailbox.  [broadcast] pushes here;
    the SSE connection fiber pops and writes to the HTTP body writer. *)
type client = {
  id: int;
  kind: session_kind;
  agent_name: string;
  role: Masc_domain.agent_role;
  runtime_authority: runtime_authority;
  observer_scope: observer_scope option;
  observer_instance_id: string option;
  event_stream: delivery_stream;
  last_event_id: int Atomic.t;
  created_at: float;
  last_seen_at: float Atomic.t;
  on_disconnect: (unit -> unit) option;
}

type client_registry_state = {
  entries : client SMap.t;
  count : int;
  queue_inventory : Sse_queue_inventory.t;
}

(** Client registry - maps session_id to client plus a linearized count. *)
let empty_client_registry_state = {
  entries = SMap.empty;
  count = 0;
  queue_inventory = Sse_queue_inventory.empty;
}

let clients : client_registry_state Atomic.t =
  Atomic.make empty_client_registry_state

(* Publishing reads the latest committed inventory under this lock. A slower
   publisher cannot overwrite metrics from a later registry update. *)
let transport_snapshot_mutex = Stdlib.Mutex.create ()

let sync_transport_snapshot () =
  Stdlib.Mutex.protect transport_snapshot_mutex (fun () ->
    let inventory = (Atomic.get clients).queue_inventory in
    let total = Sse_queue_inventory.count inventory in
    let avg_depth =
      if total = 0 then 0.0
      else float_of_int (Sse_queue_inventory.total_queue_depth inventory) /. float_of_int total in
    let hot_sessions =
      Sse_queue_inventory.hot ~limit:3 inventory
      |> List.map (fun (session : Sse_queue_inventory.entry) ->
        { Transport_metrics.session_id = session.session_id;
          kind = session.kind;
          queue_depth = session.queue_depth;
          last_event_id = session.last_event_id;
          last_seen_at = session.last_seen_at }) in
    Transport_metrics.set_sse_sessions ~kind:Observer
      (Sse_queue_inventory.count_kind inventory Observer);
    Transport_metrics.set_sse_sessions ~kind:Agent_stream
      (Sse_queue_inventory.count_kind inventory Agent_stream);
    Transport_metrics.set_sse_sessions ~kind:Presence
      (Sse_queue_inventory.count_kind inventory Presence);
    Transport_metrics.set_sse_queue_snapshot ~avg_depth
      ~max_depth:(Sse_queue_inventory.max_queue_depth inventory) ~hot_sessions)

let observe_queue ?(publish = true) (stream : delivery_stream) =
  let current = Lockfree_atomic.update_with_commit clients (fun state ->
    match SMap.find_opt stream.session_id state.entries with
    | Some client when client.id = stream.client_id ->
        let queue_inventory = Sse_queue_inventory.observe state.queue_inventory
          ~session_id:stream.session_id ~client_id:stream.client_id
          ~queue_depth:(Eio.Stream.length stream.queue)
          ~last_event_id:(Atomic.get client.last_event_id)
          ~last_seen_at:(Atomic.get client.last_seen_at) in
        { next_state = { state with queue_inventory }; result = true }
    | None | Some _ -> { next_state = state; result = false }) in
  if publish && current then sync_transport_snapshot ()

let take_delivery stream =
  let delivery = Eio.Stream.take stream.queue in
  observe_queue stream;
  delivery

let take_delivery_nonblocking stream =
  match Eio.Stream.take_nonblocking stream.queue with
  | None -> None
  | Some delivery -> observe_queue stream; Some delivery

let mark_seen (client : client) =
  Atomic.set client.last_seen_at (Time_compat.now ())

(** Monotonic client id for safe replacement/unregister *)
let client_id_counter = Atomic.make 0

let fresh_client_id () = Atomic.fetch_and_add client_id_counter 1 + 1

(** Global event counter for resumability *)
let event_counter = Atomic.make 0

(* Event id allocation, replay-buffer commit, and per-client enqueue are one
   ordered publication boundary. Producers may run on different domains, so
   the short non-yielding critical section uses a standard-library mutex. *)
let delivery_fanout_mutex = Stdlib.Mutex.create ()

(** Event buffer for resumability stores canonical deliveries.

    [event_buffer] is written by every [broadcast_impl] / [send_to] and
    drained by the periodic [cleanup_expired_events] background fiber.
    The buffer is an immutable [event_id -> event] map plus a linearized
    count behind one [Atomic.t]; all mutations are pure map rewrites committed
    via CAS.

    Read from [MASC_SSE_REPLAY_BUFFER_SIZE] (default 1000, clamped 50..1000).
    Sized to bound replay work for clients reconnecting with [Last-Event-Id]
    after a network blip; previously fixed at 100, which was too small to
    cover transient disconnects under 64+ keeper broadcast load and forced
    operators to manually refresh the dashboard. *)
let max_buffer_size =
  let default = 1000 in
  let lower = 50 and upper = 1000 in
  let clamp n = max lower (min upper n) in
  clamp
    (Env_config_core.get_int ~default "MASC_SSE_REPLAY_BUFFER_SIZE")
let buffer_ttl_seconds = Env_config.InternalTimers.sse_buffer_ttl_sec

type event_buffer_state = {
  events_by_id : delivery IntMap.t;
  count : int;
  evicted_through : int;
      (* The highest id either eviction ever removed, 0 when none has. A
         cursor below it may have missed an event the buffer no longer holds;
         without it a replay could not tell that from a quiet stream. *)
}

let empty_event_buffer_state =
  { events_by_id = IntMap.empty; count = 0; evicted_through = 0 }

let event_buffer : event_buffer_state Atomic.t =
  Atomic.make empty_event_buffer_state

let event_buffer_state_of_events events =
  let events_by_id =
    List.fold_left
      (fun acc (delivery : delivery) ->
         IntMap.add delivery.event_id delivery acc)
      IntMap.empty events
  in
  { events_by_id; count = IntMap.cardinal events_by_id; evicted_through = 0 }

let event_buffer_events_newest_first state =
  state.events_by_id |> IntMap.bindings |> List.rev_map snd

let event_buffer_events_for_test () =
  Atomic.get event_buffer |> event_buffer_events_newest_first

let set_event_buffer_for_test events =
  Atomic.set event_buffer (event_buffer_state_of_events events)

let rewrite_event_buffer_for_test () =
  Lockfree_atomic.update event_buffer (fun state ->
    { state with count = state.count })

(** Add one canonical delivery to the replay buffer, maintaining max size. *)
let buffer_event delivery =
  Lockfree_atomic.update_with_commit event_buffer (fun state ->
    run_test_hook buffer_commit_test_hook;
    let replacing = IntMap.mem delivery.event_id state.events_by_id in
    let events_by_id =
      IntMap.add delivery.event_id delivery state.events_by_id
    in
    let count = if replacing then state.count else state.count + 1 in
    let events_by_id, count, evicted_through =
      if count <= max_buffer_size then events_by_id, count, state.evicted_through
      else
        let oldest_id, _oldest = IntMap.min_binding events_by_id in
        ( IntMap.remove oldest_id events_by_id,
          count - 1,
          max state.evicted_through oldest_id )
    in
    { next_state = { events_by_id; count; evicted_through }; result = () })

let session_kind_matches_target target ~runtime_authority ~observer_scope ~observer_instance_id
    ~jsonrpc_payload kind =
  match target with
  | All -> (
      match kind with
      | Observer -> true
      | Agent_stream -> jsonrpc_payload
      | Presence -> false)
  | Observers -> kind = Observer
  | Runtime_observers authority ->
      kind = Observer && Option.exists (equal_runtime_authority authority) runtime_authority
  | Scoped_runtime_observers scope ->
      kind = Observer && Option.exists (equal_observer_scope scope) observer_scope
  | Instance_observers instance_id ->
      kind = Observer && Option.exists (String.equal instance_id) observer_instance_id
  | Presence_only -> kind = Presence
  | Runtime_presence authority ->
      kind = Presence && Option.exists (equal_runtime_authority authority) runtime_authority

type event_visibility =
  | Unrestricted
  | Shared
  | Operator_only
  | Keeper_only of string
  | Invalid_visibility

let event_visibility = function
  | `Assoc fields ->
      (match List.assoc_opt "type" fields, List.assoc_opt "dataset" fields with
       | Some (`String "workspace_dataset_changed"), Some (`String "lane_addons") ->
           (match List.filter (fun (key, _) -> String.equal key "visibility") fields with
            | [ _, `Assoc visibility ] ->
                (match List.sort (fun (left, _) (right, _) -> String.compare left right) visibility with
                 | [ "kind", `String "shared" ] -> Shared
                 | [ "kind", `String "operator" ] -> Operator_only
                 | [ "keeper", `String keeper; "kind", `String "keeper" ]
                   when String.trim keeper <> "" -> Keeper_only keeper
                 | _ -> Invalid_visibility)
            | [] | _ :: _ :: _ | [ _, _ ] -> Invalid_visibility)
       | _ -> Unrestricted)
  | _ -> Unrestricted

let visibility_permitted identity = function
  | Unrestricted | Shared -> true
  | Invalid_visibility -> false
  | Operator_only ->
      (match identity with
       | Some (_, Masc_domain.Admin) -> true
       | Some (_, (Masc_domain.Worker | Masc_domain.Player)) | None -> false)
  | Keeper_only owner ->
      (match identity with
       | Some (_, Masc_domain.Admin) -> true
       | Some (agent_name, Masc_domain.Worker) -> String.equal agent_name owner
       | Some (_, Masc_domain.Player) | None -> false)

let event_matches_session ?identity ~runtime_authority ~observer_scope ~observer_instance_id
    ~session_id ~kind event =
  match event.audience with
  | Session_audience target_session_id ->
    kind = Agent_stream && String.equal target_session_id session_id
  | Broadcast_audience target ->
    (* [frame] is [format_event_yojson] of [payload], so reading the JSON back
       out of the frame's data lines reproduces [payload] - and this runs for
       every buffered event against every replaying session. On 2026-09-07 that
       reparse was the main thread's single largest cost: caml_lex_engine took
       55.7% of its leaf samples and this was the only masc frame above it. *)
    let jsonrpc_payload =
      Sse_jsonrpc_filter.jsonrpc_message_for_agent_stream event.payload
    in
    session_kind_matches_target target ~runtime_authority ~observer_scope ~observer_instance_id
      ~jsonrpc_payload kind
    && visibility_permitted identity (event_visibility event.payload)

(** Get events after given ID for replay (MCP spec MUST) *)
let get_events_after_raw last_id =
  let state = Atomic.get event_buffer in
  let _older_or_equal, _at_last_id, newer = IntMap.split last_id state.events_by_id in
  newer |> IntMap.bindings |> List.map snd

let get_events_after_for_test = get_events_after_raw

type replay_continuity =
  | Continuous
  | After_gap of { missed_through : int }

type replay = { deliveries : delivery list; continuity : replay_continuity }

(* One snapshot answers both: read apart, an eviction in between could drop
   an event from the deliveries while the continuity still said none was. *)
let replay_after_for_session ?runtime_authority ?observer_instance_id ?client_id ~session_id ~kind last_id =
  let observer_scope = match runtime_authority, observer_instance_id with
    | Some runtime_authority, Some instance_id -> Some (observer_scope ~runtime_authority ~instance_id)
    | (None, _ | _, None) -> None in
  let identity = match client_id with
    | Some client_id ->
        (match SMap.find_opt session_id (Atomic.get clients).entries with
         | Some client when client.id = client_id && client.kind = kind ->
             Some (client.agent_name, client.role)
         | Some _ | None -> None)
    | None -> None in
  let state = Atomic.get event_buffer in
  let _older_or_equal, _at_last_id, newer = IntMap.split last_id state.events_by_id in
  let deliveries =
    newer |> IntMap.bindings |> List.map snd
    |> List.filter (event_matches_session ?identity ~runtime_authority ~observer_scope
         ~observer_instance_id ~session_id ~kind)
  in
  let continuity =
    if state.evicted_through > last_id
    then After_gap { missed_through = state.evicted_through }
    else Continuous
  in
  { deliveries; continuity }

type replay_handoff = IntSet.t ref

let create_replay_handoff deliveries =
  ref
    (List.fold_left
       (fun ids (delivery : delivery) -> IntSet.add delivery.event_id ids)
       IntSet.empty
       deliveries)
;;

let accept_live_delivery handoff (delivery : delivery) =
  if IntSet.mem delivery.event_id !handoff
  then (
    handoff := IntSet.remove delivery.event_id !handoff;
    false)
  else true
;;

(** Remove events older than [buffer_ttl_seconds] from the front of the buffer.
    Returns count of evicted events. *)
let cleanup_expired_events () =
  let now = Time_compat.now () in
  Lockfree_atomic.update_with_commit event_buffer (fun state ->
    let events_by_id, evicted, evicted_through =
      IntMap.fold
        (fun id (delivery : delivery) (kept, evicted, through) ->
          if now -. delivery.emitted_at > buffer_ttl_seconds then
            (kept, evicted + 1, max through id)
          else
            (IntMap.add id delivery kept, evicted, through))
        state.events_by_id
        (IntMap.empty, 0, state.evicted_through)
    in
    {
      next_state =
        { events_by_id; count = IntMap.cardinal events_by_id; evicted_through };
      result = evicted;
    })

(** Format SSE event with optional ID and event type.

    When [~id] is supplied the caller has already allocated the event
    ID (typically via {!next_id}); this function must NOT touch the
    counter, or the caller's allocation + this call's
    [fetch_and_add] would leave [event_counter] 2× the number of
    emitted events.  That drift also widens the window for the
    broadcast_impl / send_to peek-then-format pattern: two fibers
    that both peek the counter, both get the same value, and then
    both pass it as [~id] would emit events with the **same** id,
    breaking MCP SSE resumability (the [last_event_id] filter in
    replay lookup skips by id, so a duplicate would be
    dropped).

    When [~id] is omitted the frame is transport-only: it does not advance the
    replay cursor. Only callers inside the ordered delivery publication
    boundary may attach an id. *)
let format_event ?id ?event_type data =
  Sse_wire.format_event ?id ?event_type data

(** Format SSE event from a [Yojson.Safe.t] value without the intermediate
    [to_string] allocation.  Writes JSON bytes directly into the SSE event
    buffer via [Yojson.Safe.to_buffer], cutting one string allocation per
    broadcast (~9/sec → ~9 fewer short-lived strings/sec for GC to collect). *)
let format_event_yojson ?id ?event_type json =
  Sse_wire.format_event_yojson ?id ?event_type json

(** Get current event ID *)
let current_id () = Atomic.get event_counter

(** Allocate next event ID without emitting data. *)
let next_id () =
  (* Atomic fetch_and_add: returns old value, we want new value so +1 *)
  Atomic.fetch_and_add event_counter 1 + 1

(** The callback is carried by the client removed in the atomic registry
    update. A successor can reuse the session id without replacing the
    callback that belongs to the connection being removed. *)
let invoke_disconnect_hook_for session_id client =
  match client.on_disconnect with
  | None -> ()
  | Some hook ->
      (try hook () with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
           Log.Server.error "SSE disconnect hook failed for %s: %s"
             session_id (Printexc.to_string exn))

let registration_credential ~(auth : registration_auth) :
    (Masc_domain.agent_credential, registration_error) result =
  let open Masc_domain in
  match auth.token with
  | None ->
      Error Missing_token
  | Some token ->
    match Auth.find_credential_by_token auth.config ~token with
    | Error (Auth (Auth_error.InvalidToken reason)) ->
        Error (Invalid_token { reason })
    | Error (Auth (Auth_error.TokenExpired agent_name)) ->
        Error (Token_expired { agent_name })
    | Error
        ((Task _ | Agent _ | System _
         | Auth
             (Auth_error.Unauthorized _ | Auth_error.Forbidden _
             | Auth_error.SameOriginBlocked))
         as e) ->
        Log.Server.warn "SSE registration auth lookup failed: %s"
          (masc_error_to_string e);
        Error (Auth_lookup_error { reason = e })
    | Ok credential -> Ok credential

(** A supplied MCP session retains its existence, expiry and owner checks.
    Reading it must not create a session or refresh its activity window. *)
let validate_registration ~auth session_id =
  match registration_credential ~auth with
  | Error error -> Error error
  | Ok credential ->
    match Session.McpSessionStore.peek session_id with
    | None -> Error (Unknown_session { session_id })
    | Some session ->
      let now = Time_compat.now () in
      if now -. session.last_activity > Env_config.Session.max_age_seconds then
        Error (Session_expired { session_id })
      else
        match session.agent_name with
        | Some session_agent when not (String.equal session_agent credential.agent_name) ->
          Error (Session_owner_mismatch { session_agent; token_agent = credential.agent_name })
        | Some _ | None -> Ok credential

let register_validated_client ~kind ?on_disconnect ?observer_instance_id
    ~base_path (credential : Masc_domain.agent_credential) session_id ~last_event_id =
  let runtime_authority = runtime_authority_exn ~base_path in
  let observer_scope = Option.map
      (fun instance_id -> observer_scope ~runtime_authority ~instance_id) observer_instance_id in
  let client_id = fresh_client_id () in
  (* Ids only grow within one process, so a cursor above the last id handed
     out came from an earlier one: MCP sessions outlive a restart, the counter
     does not. As a floor it would hold back every event until the new counter
     passed it, so it counts as no cursor. *)
  let floor = if last_event_id > current_id () then 0 else last_event_id in
  let last_event_id = Atomic.make floor in
  let event_stream =
    { session_id; client_id; queue = Eio.Stream.create stream_capacity }
  in
  let base_client = {
    id = client_id;
    kind;
    agent_name = credential.Masc_domain.agent_name;
    role = credential.Masc_domain.role;
    runtime_authority;
    observer_scope;
    observer_instance_id;
    event_stream;
    last_event_id;
    created_at = 0.0;
    last_seen_at = Atomic.make 0.0;
    on_disconnect;
  } in
  let registration =
    Lockfree_atomic.update_with_commit clients (fun state ->
      run_test_hook register_commit_test_hook;
      let previous = SMap.find_opt session_id state.entries in
      match previous with
      | Some existing when existing.id >= client_id ->
          { next_state = state; result = None }
      | Some _ | None ->
        let evicted =
          if state.count >= max_clients && not (SMap.mem session_id state.entries) then
            let oldest =
              SMap.fold
                (fun sid existing acc ->
                  match acc with
                  | None -> Some (sid, existing)
                  | Some (_, current_oldest) ->
                      if existing.created_at < current_oldest.created_at
                      then Some (sid, existing)
                      else acc)
                state.entries None
            in
            oldest
          else
            None
        in
        let entries_after_eviction =
          match evicted with
          | Some (sid, _) -> SMap.remove sid state.entries
          | None -> state.entries
        in
        let install_time = Time_compat.now () in
        let client = {
          base_client with
          created_at = install_time;
          last_seen_at = Atomic.make install_time;
        } in
        let next_entries = SMap.add session_id client entries_after_eviction in
        let inventory =
          match evicted with
          | Some (sid, old_client) ->
              Sse_queue_inventory.remove state.queue_inventory
                ~session_id:sid ~client_id:old_client.id
          | None -> state.queue_inventory
        in
        let queue_inventory =
          Sse_queue_inventory.register inventory ~session_id ~client_id ~kind
            ~last_event_id:(Atomic.get last_event_id) ~last_seen_at:install_time
        in
        {
          next_state = {
            entries = next_entries;
            count = Sse_queue_inventory.count queue_inventory;
            queue_inventory;
          };
          result = Some (evicted, client, previous);
        })
  in
  match registration with
  | None -> Error (Registration_stale { session_id })
  | Some (evicted, client, previous) ->
    (* The registry and its transport observation commit precede disconnect
       callbacks, which may suspend or re-enter another registration. *)
    sync_transport_snapshot ();
    Transport_metrics.record_sse_lifecycle_change ();
    (match evicted with
     | Some (sid, client) ->
         Transport_metrics.inc_sse_client_evicted ();
         Log.Server.info "Evicting oldest client %s (at cap %d)" sid max_clients;
         (* Wake the connection whose broadcast entry was removed. Callers also
            stop the evicted session by id for lifecycle reporting; a successor
            racing that second stop is tracked separately in #47514. *)
         invoke_disconnect_hook_for sid client
     | None ->
         ());
    Ok (client, previous, Option.map fst evicted)

let register_with_client ?(kind = Agent_stream) ?on_disconnect ?observer_instance_id
    ~(auth : registration_auth) session_id ~last_event_id =
  match validate_registration ~auth session_id with
  | Error error -> Error error
  | Ok credential ->
    register_validated_client ~kind ?on_disconnect ?observer_instance_id
      ~base_path:auth.config credential session_id ~last_event_id

type 'admission_error standalone_observer_error =
  | Credential_refused of registration_error
  | Admission_refused of 'admission_error

let register_admitted_client ~kind ?on_disconnect ?observer_instance_id
    ~admit ~(auth : registration_auth) session_id ~last_event_id = function
  | Error error -> Error (Credential_refused error)
  | Ok credential ->
    match admit credential with
    | Error error -> Error (Admission_refused error)
    | Ok () ->
      register_validated_client ~kind ?on_disconnect ?observer_instance_id
        ~base_path:auth.config credential session_id ~last_event_id
      |> Result.map_error (fun error -> Credential_refused error)

let register_standalone_observer_with_client ?on_disconnect ~observer_instance_id
    ~admit ~(auth : registration_auth) session_id ~last_event_id =
  registration_credential ~auth
  |> register_admitted_client ~kind:Observer ?on_disconnect ~observer_instance_id
       ~admit ~auth session_id ~last_event_id

let register_session_with_client ?(kind = Agent_stream) ?on_disconnect ?observer_instance_id
    ~admit ~(auth : registration_auth) session_id ~last_event_id =
  validate_registration ~auth session_id
  |> register_admitted_client ~kind ?on_disconnect ?observer_instance_id
       ~admit ~auth session_id ~last_event_id

(** Register a new SSE client.
    Returns (client_id, event_stream, evicted_session_id option). *)
let register ?kind ?on_disconnect ?observer_instance_id
    ~(auth : registration_auth) session_id ~last_event_id =
  match register_with_client ?kind ?on_disconnect ?observer_instance_id
    ~auth session_id ~last_event_id with
  | Error _ as error -> error
  | Ok (client, _, evicted) -> Ok (client.id, client.event_stream, evicted)

(** Unregister an SSE client *)
let unregister session_id =
  let removed =
    Lockfree_atomic.update_with_commit clients (fun state ->
      match SMap.find_opt session_id state.entries with
      | Some client ->
        let next_entries = SMap.remove session_id state.entries in
        (* [state.count] is the authoritative cardinality maintained
           by every other [update_with_commit] in this module, so
           re-walking [next_entries] with [SMap.cardinal] (O(N) for
           [Stdlib.Map]) is wasted work.  Slow-client storms that
           fire [unregister] for each dropped session in
           [broadcast_impl]'s failed list paid this O(N) cost per
           call: N dropped × O(N) sweep = O(N²). *)
        {
          next_state = {
            entries = next_entries;
            count = state.count - 1;
            queue_inventory = Sse_queue_inventory.remove state.queue_inventory
              ~session_id ~client_id:client.id;
          };
          result = Some client;
        }
      | None ->
        {
          next_state = state;
          result = None;
        })
  in
  match removed with
  | Some client ->
    sync_transport_snapshot ();
    Transport_metrics.record_sse_lifecycle_change ();
    (* The removed logical inventory is observable before a disconnect hook
       can suspend. Its close may re-enter [unregister_if_current], a no-op. *)
    invoke_disconnect_hook_for session_id client
  | None -> ()

(** Unregister only if the current client matches the given client_id.
    Prevents an old connection's cleanup from unregistering a newer connection
    that re-used the same session_id. *)
let unregister_if_current session_id client_id =
  let removed =
    Lockfree_atomic.update_with_commit clients (fun state ->
      match SMap.find_opt session_id state.entries with
      | Some client when client.id = client_id ->
          let next_entries = SMap.remove session_id state.entries in
          (* Same rationale as [unregister]: state.count is
             authoritative, [SMap.cardinal] is O(N) and unnecessary. *)
          {
            next_state = {
              entries = next_entries;
              count = state.count - 1;
              queue_inventory = Sse_queue_inventory.remove state.queue_inventory
                ~session_id ~client_id;
            };
            result = Some client;
          }
      | _ ->
          {
            next_state = state;
            result = None;
          })
  in
  match removed with
  | Some client ->
    sync_transport_snapshot ();
    Transport_metrics.record_sse_lifecycle_change ();
    (* See [unregister] for the hook ordering rationale. *)
    invoke_disconnect_hook_for session_id client
  | None -> ()

(** Check if client exists *)
let exists session_id =
  SMap.mem session_id (Atomic.get clients).entries

(** Mark a client as recently active *)
let touch session_id =
  match SMap.find_opt session_id (Atomic.get clients).entries with
  | Some client -> mark_seen client; observe_queue client.event_stream
  | None -> ()

let client_matches_target target ~jsonrpc_payload ~visibility (client : client) =
  session_kind_matches_target target ~runtime_authority:(Some client.runtime_authority)
    ~observer_scope:client.observer_scope ~observer_instance_id:client.observer_instance_id
    ~jsonrpc_payload client.kind
  && visibility_permitted (Some (client.agent_name, client.role)) visibility

(** {1 External Subscriber Hook}

    Allows non-SSE consumers (e.g. gRPC Subscribe streams) to receive
    broadcast events without registering as an SSE client.  Subscribers
    are called synchronously after SSE fan-out completes, receiving the
    formatted SSE event string. *)

type external_event = {
  ext_frame : string;
      (** The SSE wire framing of this event. Kept for subscribers that
          forward the frame verbatim; a subscriber that wants the data
          should read {!ext_payload} instead of parsing this back out. *)
  ext_payload : Yojson.Safe.t;
      (** The value passed to [broadcast], before framing. Handing this over
          is what keeps a non-SSE transport off the serialize→parse→serialize
          round trip: the WebSocket relay used to recover this by scanning
          [ext_frame] for its [data:] field and calling
          [Yojson.Safe.from_string] once per broadcast. *)
  ext_event_id : int;
  ext_emitted_at : float;
      (** Broadcast time, so every transport stamps one logical emission
          moment rather than its own arrival time. *)
}

type external_subscriber = {
  sub_id: string;
  runtime_authority: runtime_authority option;
  observer_scope: observer_scope option;
  observer_instance_id: string option;
  callback: external_event -> unit;
  is_alive: unit -> bool;
  (** Returns false if the subscriber should be removed.
      Called before each broadcast delivery. *)
}

type external_subscriber_registry_state = {
  subscribers : external_subscriber SMap.t;
  count : int;
}

let empty_external_subscriber_registry_state = {
  subscribers = SMap.empty;
  count = 0;
}

let external_subscribers : external_subscriber_registry_state Atomic.t =
  Atomic.make empty_external_subscriber_registry_state

let current_external_subscriber_count () =
  (Atomic.get external_subscribers).count

let current_external_subscriber_count_with_prefix prefix =
  SMap.fold
    (fun sub_id _ acc ->
      if String.starts_with ~prefix sub_id then acc + 1 else acc)
    (Atomic.get external_subscribers).subscribers 0

(** Register an external subscriber that receives formatted SSE events
    on every broadcast.  The [callback] must not block (use best-effort).

    [is_alive] is called before each delivery; returning [false] triggers
    automatic unsubscription, preventing resource leaks when the consumer
    disconnects without an explicit [unsubscribe_external] call. *)
let subscribe_external ?runtime_authority ?observer_instance_id ~id ~callback ?(is_alive = fun () -> true) () =
  let observer_scope = match runtime_authority, observer_instance_id with
    | Some runtime_authority, Some instance_id -> Some (observer_scope ~runtime_authority ~instance_id)
    | (None, _ | _, None) -> None in
  let subscriber =
    { sub_id = id; runtime_authority; observer_scope; observer_instance_id; callback; is_alive } in
  let replaced, count =
    Lockfree_atomic.update_with_commit external_subscribers (fun state ->
      let replaced = SMap.mem id state.subscribers in
      let next_subscribers = SMap.add id subscriber state.subscribers in
      let next_count = if replaced then state.count else state.count + 1 in
      {
        next_state = {
          subscribers = next_subscribers;
          count = next_count;
        };
        result = (replaced, next_count);
      })
  in
  if replaced then
    Log.Misc.warn "External subscriber %s replaced (duplicate ID)" id;
  Transport_metrics.set_sse_external_subscribers count

(** Remove a previously registered external subscriber. *)
let unsubscribe_external id =
  let removed, count =
    Lockfree_atomic.update_with_commit external_subscribers (fun state ->
      if SMap.mem id state.subscribers then
        let next_subscribers = SMap.remove id state.subscribers in
        let next_count = state.count - 1 in
        {
          next_state = {
            subscribers = next_subscribers;
            count = next_count;
          };
          result = (true, next_count);
        }
      else
        {
          next_state = state;
          result = (false, state.count);
        })
  in
  if removed then
    Transport_metrics.set_sse_external_subscribers count

(** Number of external subscribers (for diagnostics). *)
let external_subscriber_count () =
  current_external_subscriber_count ()

let external_subscriber_count_with_prefix prefix =
  current_external_subscriber_count_with_prefix prefix

let remove_external_subscribers dead_subs =
  Lockfree_atomic.update_with_commit external_subscribers (fun state ->
    let removed_ids, next_subscribers =
      List.fold_left
        (fun (removed, acc) (sub : external_subscriber) ->
          match SMap.find_opt sub.sub_id acc with
          | Some current when current == sub ->
            (sub.sub_id :: removed, SMap.remove sub.sub_id acc)
          | Some _ | None ->
            (removed, acc))
        ([], state.subscribers) dead_subs
    in
    match removed_ids with
    | [] ->
        {
          next_state = state;
          result = ([], state.count);
        }
    | _ ->
        let removed_ids = List.rev removed_ids in
        let next_count = state.count - List.length removed_ids in
        {
          next_state = {
            subscribers = next_subscribers;
            count = next_count;
          };
          result = (removed_ids, next_count);
        })

(** Fan out an event to all external subscribers.
    Dead subscribers (where [is_alive] returns [false]) are automatically
    removed during iteration, preventing resource leaks. *)
let external_matches_target target (subscriber : external_subscriber) =
  match target with
  | Runtime_observers authority | Runtime_presence authority ->
      Option.exists (equal_runtime_authority authority) subscriber.runtime_authority
  | Scoped_runtime_observers scope ->
      Option.exists (equal_observer_scope scope) subscriber.observer_scope
  | Instance_observers instance_id ->
      Option.exists (String.equal instance_id) subscriber.observer_instance_id
  | All | Observers | Presence_only -> true

let publication_inputs : external_subscriber list Atomic.t = Atomic.make []

let subscribe_publication_inputs ?runtime_authority ?observer_instance_id callback =
  let observer_scope = match runtime_authority, observer_instance_id with
    | Some runtime_authority, Some instance_id -> Some (observer_scope ~runtime_authority ~instance_id)
    | None, _ | Some _, None -> None in
  let subscription =
    { sub_id = "runtime-publication-input"; runtime_authority
    ; observer_scope; observer_instance_id; callback; is_alive = (fun () -> true) } in
  Lockfree_atomic.update publication_inputs (fun current -> subscription :: current);
  fun () -> Lockfree_atomic.update publication_inputs
    (List.filter (fun current -> current != subscription))
;;

let notify_publication_inputs ~target event =
  match target with
  | Presence_only | Runtime_presence _ -> ()
  | All | Observers | Runtime_observers _ | Scoped_runtime_observers _ | Instance_observers _ ->
    let visibility = event_visibility event.ext_payload in
    List.iter (fun subscription ->
      if external_matches_target target subscription
         && visibility_permitted None visibility then
        match subscription.callback event with
        | () -> ()
        | exception exn ->
          (match Log.Server.warn "runtime publication input failed: %s"
             (Printexc.exn_slot_name exn) with
           | () -> ()
           | exception _ -> ())) (Atomic.get publication_inputs)
;;

let notify_external_subscribers ~target event =
  let t0 = Time_compat.now () in
  let record_duration () =
    Transport_metrics.observe_external_subscriber_fanout_duration
      (Time_compat.now () -. t0)
  in
  let report_subscriber_failure (sub : external_subscriber) exn =
    Transport_metrics.inc_external_subscriber_callback_failure ();
    Log.Misc.warn "External subscriber %s failed: %s" sub.sub_id
      (Printexc.to_string exn)
  in
  let visibility = event_visibility event.ext_payload in
  try
    (* [Atomic.get] returns an immutable [SMap.t] snapshot — concurrent
       subscribe/unsubscribe builds a new map via [Lockfree_atomic.update_with_commit]
       and never mutates the one we hold here. So we can iterate the map
       directly without first materializing it as a list, saving one [cons]
       per subscriber per broadcast. At fleet sizes (14 keepers × dashboard
       subs ≈ 30-50) and high event rates this trims sustained allocation
       pressure on the hot fanout path. *)
    let subscribers = (Atomic.get external_subscribers).subscribers in
    let dead = ref [] in
    SMap.iter
      (fun _ (sub : external_subscriber) ->
        try
          if not (sub.is_alive ())
          then dead := sub :: !dead
          else if external_matches_target target sub
                  && visibility_permitted None visibility
          then sub.callback event
        with
        | Eio.Cancel.Cancelled _ as exn ->
            (* A subscriber can raise its own cancellation even when the
               publisher is still live. Do not skip later subscribers in
               that case, but preserve cancellation of the publisher. *)
            (match Fs_compat.execution_context () with
             | Eio_fiber -> Eio.Fiber.check ()
             | Non_eio -> ());
            report_subscriber_failure sub exn
        | exn -> report_subscriber_failure sub exn)
      subscribers;
    (* Remove dead subscribers *)
    if !dead <> [] then begin
      let removed_ids, count = remove_external_subscribers !dead in
      List.iter
        (fun id -> Log.Misc.info "Auto-removed dead external subscriber: %s" id)
        removed_ids;
      if removed_ids <> [] then
        Transport_metrics.set_sse_external_subscribers count
    end;
    record_duration ()
  with
  | Eio.Cancel.Cancelled _ as e ->
      record_duration ();
      raise e

(** Actively reap dead external subscribers.
    Unlike [notify_external_subscribers] which only checks [is_alive] during
    broadcast delivery, this function proactively scans all subscribers and
    removes dead ones.  Call periodically from the background maintenance loop
    to prevent stale subscribers from accumulating when no broadcasts occur. *)
let reap_dead_external_subscribers () =
  (* Same rationale as [notify_external_subscribers]: the [SMap.t] from
     [Atomic.get] is immutable, so we iterate it directly instead of
     allocating a list snapshot first. *)
  let subscribers = (Atomic.get external_subscribers).subscribers in
  let dead = ref [] in
  SMap.iter (fun _ (sub : external_subscriber) ->
    if not (sub.is_alive ()) then
      dead := sub :: !dead
  ) subscribers;
  let removed_ids =
    if !dead <> [] then begin
      let removed_ids, count = remove_external_subscribers !dead in
      List.iter
        (fun id -> Log.Misc.info "Reaped dead external subscriber: %s" id)
        removed_ids;
      if removed_ids <> [] then
        Transport_metrics.set_sse_external_subscribers count;
      removed_ids
    end else
      []
  in
  List.length removed_ids

(** Internal broadcast implementation shared by [broadcast] and [broadcast_to].
    Pushes the canonical delivery into each matching client's
    [event_stream].  Event-id allocation, replay-buffer commit, and live
    enqueue are serialized so every client observes the same cursor order.
    Logging, disconnect hooks, snapshots, and external callbacks stay outside
    that short publication boundary.

    [Eio.Stream.add] on a bounded (capacity 64) stream returns
    immediately as long as the stream is not full.  The per-client drain
    fiber (see [pop]) delivers events to the transport writer
    independently, so broadcast is decoupled from per-connection I/O.

    After SSE fan-out, external subscribers (gRPC streams, etc.) are
    notified with the delivery's formatted frame. *)
(* A broadcast that buffers nothing, notifies no external subscriber, and has
   no session of its target kind is unobservable — yet it still paid for a full
   [format_event_yojson] under the global fanout mutex before discovering that.

   Presence is the live shape of this. It is bufferless by construction and
   [notify_external:false], so a fleet with no presence session is serializing
   for nobody. Measured on the live fleet 2026-08-06: broadcast_count 15,928
   against external_fanout_count 10,905, with sessions_presence = 0.

   The [count = 0] test is O(1) and covers a fleet with no SSE session at all;
   the [SMap.exists] fallback short-circuits on the first presence session, so
   a fleet that does have one pays a scan only until it finds it. *)
let broadcast_is_unobservable target ~buffer ~notify_external =
  (not buffer)
  && (not notify_external)
  &&
  match target with
  | Presence_only | Runtime_presence _ ->
    (* [session_kind_matches_target] is the only definition of which session a
       target reaches. Asking it here rather than re-testing [kind = Presence]
       keeps the skip and the delivery on one predicate: if [Presence_only]
       ever widens, this stops skipping instead of silently dropping the
       broadcast for the sessions it just gained. [jsonrpc_payload] is unused
       on this arm — it only gates [All], which is handled below. *)
    let state = Atomic.get clients in
    state.count = 0
    || not
         (SMap.exists
            (fun _ (client : client) ->
              session_kind_matches_target
                target
                ~runtime_authority:(Some client.runtime_authority)
                ~observer_scope:client.observer_scope
                ~observer_instance_id:client.observer_instance_id
                ~jsonrpc_payload:false
                client.kind)
            state.entries)
  (* Not skipped: these arms need [jsonrpc_payload], which costs a filter pass
     over the payload, so the check would no longer be the O(1) it has to be on
     this path. *)
  | All | Observers | Runtime_observers _ | Scoped_runtime_observers _ | Instance_observers _ ->
    false

(* What a broadcast carries: a value to encode in the frame, or a value encoded
   already, whose text the frame is written from. *)
type broadcast_payload =
  | Value of Yojson.Safe.t
  | Encoded of Sse_wire.encoded_json

let broadcast_deliver ~buffer ~notify_external ~event_type ~on_fanout ~on_committed target payload =
  let t0 = Time_compat.now () in
  let json =
    match payload with
    | Value json -> json
    | Encoded encoded -> encoded.Sse_wire.json
  in
  let jsonrpc_payload =
    Sse_jsonrpc_filter.jsonrpc_message_for_agent_stream json
  in
  let visibility = event_visibility json in
  let target_label = match target with
    | All -> "all"
    | Observers | Runtime_observers _ | Scoped_runtime_observers _ | Instance_observers _ ->
      "observers"
    | Presence_only | Runtime_presence _ -> "presence"
  in
  let delivery, failed =
    Stdlib.Mutex.protect delivery_fanout_mutex (fun () ->
  (* Atomically allocate the event id so two concurrent broadcasts
     cannot observe the same peeked counter value and emit duplicates. *)
  let current_event_id = next_id () in
  (* Write JSON directly into the SSE event buffer, avoiding the
     intermediate [Yojson.Safe.to_string] allocation.  The output
     is byte-for-byte identical to the previous two-step approach. *)
  let frame =
    match payload with
    | Value json -> format_event_yojson ~id:current_event_id ~event_type json
    | Encoded encoded ->
      Sse_wire.format_event_encoded ~id:current_event_id ~event_type encoded
  in
  let delivery =
    { event_id = current_event_id
    ; frame
    ; payload = json
    ; emitted_at = t0
    ; audience = Broadcast_audience target
    }
  in
  if buffer then
    buffer_event delivery;
  (* The [SMap.t] returned by [Atomic.get] is immutable
     (Lockfree_atomic.update_with_commit replaces it wholesale on
     subscribe/unsubscribe), so we iterate it directly with [SMap.iter].
     Skipping the [(k, v) :: acc] fold trims one tuple + cons cell per
     client per broadcast on this hot fan-out path. *)
  let clients_entries = (Atomic.get clients).entries in
  let failed = ref [] in
  SMap.iter (fun session_id client ->
    if client_matches_target target ~jsonrpc_payload ~visibility client
       && current_event_id > Atomic.get client.last_event_id then begin
      (* Pre-check stream capacity to avoid blocking broadcast.
         No producer can fill the stream between [length] and [add] because
         all producers share [delivery_fanout_mutex]; consumers only reduce
         its length.  try/catch is retained as defense-in-depth.
         See TLA+ SSEBroadcastBlock spec. *)
      (let queue_len = Eio.Stream.length client.event_stream.queue in
       if queue_len >= stream_capacity then begin
         (* Tier-A perf fix: queue overflow is now a {b disconnect}
            signal, not a silent drop.  The session is added to
            [failed] (so [unregister_if_current] runs below); the disconnect hook
            installed at register-time wakes the drain fiber via
            [stop_sse_session], closing the HTTP writer.  The client's
            EventSource will reconnect with [Last-Event-Id]; the bumped
            [max_buffer_size] (1000 vs. previous 100) covers the gap.

            Previously the [unregister] removed the broadcast entry but
            left the drain fiber blocked on [Eio.Stream.take], holding
            the HTTP socket open until keep-alive timeout — operators
            saw "WS events stop arriving" with no error indication and
            had to manually refresh.  See plan
            [planning/claude-plans/me-workspace-yousleepwhen-masc-radiant-piglet.md]. *)
         failed := (session_id, client.id, `Full queue_len) :: !failed
       end else
         let enqueued =
           try Eio.Stream.add client.event_stream.queue delivery; Ok () with
           | Eio.Cancel.Cancelled _ as e -> raise e
           | e -> Error e
         in
         match enqueued with
         | Ok () ->
             Atomic.set client.last_event_id current_event_id;
             mark_seen client;
             observe_queue ~publish:false client.event_stream
         | Error e ->
             failed := (session_id, client.id, `Raised e) :: !failed)
    end
  ) clients_entries;
  delivery, !failed)
  in
  (* This callback follows replay insertion and live queue attempts, before
     disconnect hooks or external subscribers can re-enter a publisher. *)
  Option.iter (fun notify -> notify delivery.event_id) on_fanout;
  List.iter
    (fun (session_id, _, failure) ->
       Transport_metrics.inc_broadcast_failure ~target:target_label ();
       match failure with
       | `Full queue_len ->
         Log.Server.warn
           "Broadcast skip: session %s stream full (%d/%d) — disconnecting"
           session_id queue_len stream_capacity
       | `Raised e ->
         Log.Server.error "Broadcast enqueue failed for session %s: %s"
           session_id (Printexc.to_string e))
    failed;
  (* A session can reconnect after the fan-out snapshot. Retire only the
     client whose queue failed, not a successor using the same session id. *)
  List.iter (fun (session_id, client_id, _) ->
    unregister_if_current session_id client_id) failed;
  (* The replay buffer owns the delivery and every live queue was either
     enqueued or unregistered. Later metrics and external subscribers do not
     undo that publication. The callback is a non-yielding receipt. *)
  Option.iter (fun notify -> notify delivery.event_id) on_committed;
  notify_publication_inputs ~target
    { ext_frame = delivery.frame; ext_payload = delivery.payload
    ; ext_event_id = delivery.event_id; ext_emitted_at = delivery.emitted_at };
  (* Record broadcast duration for transport observability *)
  let elapsed = Time_compat.now () -. t0 in
  Transport_metrics.observe_broadcast_duration ~target:target_label elapsed;
  sync_transport_snapshot ();
  (* Notify external subscribers (gRPC streams, etc.) for durable broadcast
     traffic only. Presence is intentionally live-only and bufferless. *)
  if notify_external then
    notify_external_subscribers ~target
      { ext_frame = delivery.frame
      ; ext_payload = delivery.payload
      ; ext_event_id = delivery.event_id
      ; ext_emitted_at = delivery.emitted_at
      }

let broadcast_impl ?(buffer = true) ?(notify_external = true)
    ?(event_type = "message") ?on_fanout ?on_committed target payload =
  if broadcast_is_unobservable target ~buffer ~notify_external
  then Transport_metrics.inc_sse_broadcast_skipped_no_observer ()
  else broadcast_deliver ~buffer ~notify_external ~event_type ~on_fanout ~on_committed target payload

(** Broadcast event to all connected clients (backward-compatible). *)
let broadcast json = broadcast_impl All (Value json)

(** Broadcast event to sessions matching [target].
    - [All]: every session (same as [broadcast])
    - [Observers]: dashboard / read-only viewers only *)
let broadcast_to target json =
  match target with
  | Runtime_presence _ -> invalid_arg "broadcast_to: use broadcast_presence_to_runtime"
  | All | Observers | Runtime_observers _ | Scoped_runtime_observers _ | Instance_observers _
  | Presence_only ->
      broadcast_impl target (Value json)

let broadcast_to_sse_observers json =
  broadcast_impl ~notify_external:false Observers (Value json)

let broadcast_to_sse_runtime_observers authority json =
  broadcast_impl ~notify_external:false (Runtime_observers authority) (Value json)

let broadcast_to_with_commit target ~on_committed json =
  match target with
  | Presence_only | Runtime_presence _ ->
      invalid_arg "broadcast_to_with_commit: presence is not replayed"
  | All | Observers | Runtime_observers _ | Scoped_runtime_observers _ | Instance_observers _ ->
      broadcast_impl ~on_committed:(fun _ -> on_committed ()) target (Value json)

let broadcast_encoded_to_with_receipts target ~on_fanout ~on_committed encoded =
  match target with
  | Presence_only | Runtime_presence _ ->
      invalid_arg "broadcast_encoded_to_with_receipts: presence is not replayed"
  | All | Observers | Runtime_observers _ | Scoped_runtime_observers _ | Instance_observers _ ->
      broadcast_impl ~on_fanout ~on_committed target (Encoded encoded)

(** Broadcast an ephemeral presence/awareness event. Presence events are live
    only: they are not replay-buffered and do not fan out through generic
    external subscribers. Durable consumers continue to receive the caller's
    normal [broadcast] / [broadcast_to] emission. *)
let broadcast_presence json =
  broadcast_impl ~buffer:false ~notify_external:false ~event_type:"presence"
    Presence_only (Value json)

let broadcast_presence_to_runtime authority json =
  broadcast_impl ~buffer:false ~notify_external:false ~event_type:"presence"
    (Runtime_presence authority) (Value json)

(** Send a JSON-RPC message to a specific session.
    Enqueues the event in the session's stream for asynchronous delivery. *)
let send_to session_id json =
  if not (Sse_jsonrpc_filter.jsonrpc_message_for_agent_stream json) then
    Log.Server.warn
      "Dropping non-JSON-RPC payload sent via Sse.send_to for session %s"
      session_id
  else
  let outcome =
    Stdlib.Mutex.protect delivery_fanout_mutex (fun () ->
      let current_event_id = next_id () in
      let delivery =
        { event_id = current_event_id
        ; frame = format_event_yojson ~id:current_event_id ~event_type:"message" json
        ; payload = json
        ; emitted_at = Time_compat.now ()
        ; audience = Session_audience session_id
        }
      in
      buffer_event delivery;
      match SMap.find_opt session_id (Atomic.get clients).entries with
      | None -> `Absent
      | Some client when client.kind <> Agent_stream -> `Wrong_kind client.kind
      | Some client ->
          let queue_len = Eio.Stream.length client.event_stream.queue in
          if queue_len >= stream_capacity then
            `Full (client.id, queue_len)
          else
            let enqueued =
              try Eio.Stream.add client.event_stream.queue delivery; Ok () with
              | Eio.Cancel.Cancelled _ as e -> raise e
              | e -> Error e
            in
            match enqueued with
            | Ok () ->
                Atomic.set client.last_event_id current_event_id;
                mark_seen client;
                observe_queue ~publish:false client.event_stream;
                `Enqueued
            | Error e -> `Raised (client.id, e))
  in
  match outcome with
  | `Absent -> ()
  | `Wrong_kind kind ->
      let kind_label = match kind with
        | Observer -> "observer"
        | Agent_stream -> "agent_stream"
        | Presence -> "presence"
      in
      Log.Server.error
        "Targeted JSON-RPC delivery rejected for non-agent session %s (%s)"
        session_id kind_label
  | `Enqueued -> sync_transport_snapshot ()
  | `Full (client_id, queue_len) ->
      Transport_metrics.inc_broadcast_failure ~target:"send_to" ();
      Log.Server.warn
        "Targeted enqueue skip: session %s stream full (%d/%d) — disconnecting"
        session_id queue_len stream_capacity;
      unregister_if_current session_id client_id
  | `Raised (client_id, e) ->
      Transport_metrics.inc_broadcast_failure ~target:"send_to" ();
      Log.Server.error "Enqueue to %s failed: %s — disconnecting"
        session_id (Printexc.to_string e);
      unregister_if_current session_id client_id

(** Pop the next event from a client's stream.
    Blocks the calling fiber until an event is available.
    Returns [None] if the session does not exist (connection was closed).

    The SSE connection fiber should call this in a loop:
    {[
      let rec drain () =
        match Sse.pop session_id with
        | None -> ()  (* session gone, stop *)
        | Some event ->
            send_raw info event;
            drain ()
      in
      drain ()
    ]} *)
let pop session_id =
  let client_opt = SMap.find_opt session_id (Atomic.get clients).entries in
  match client_opt with
  | None -> None
  | Some client -> Some (take_delivery client.event_stream).frame

(** Non-blocking pop. Returns [Some event] if one is queued, [None] otherwise. *)
let try_pop session_id =
  let client_opt = SMap.find_opt session_id (Atomic.get clients).entries in
  match client_opt with
  | None -> None
  | Some client ->
    take_delivery_nonblocking client.event_stream
    |> Option.map (fun delivery -> delivery.frame)

(** Get client count.
    Uses [Atomic.get] so it is safe to call from signal handlers. *)
let client_count () =
  (Atomic.get clients).count

let client_count_by_kind kind =
  Sse_queue_inventory.count_kind (Atomic.get clients).queue_inventory kind

(** Close all SSE clients - for graceful shutdown.
    Returns the number of clients that were closed. *)
let close_all_clients () =
  let sessions =
    Lockfree_atomic.update_with_commit clients (fun state ->
      let sessions = SMap.fold (fun sid _ acc -> sid :: acc) state.entries [] in
      {
        next_state = empty_client_registry_state;
        result = sessions;
      })
  in
  sync_transport_snapshot ();
  if sessions <> [] then Transport_metrics.record_sse_lifecycle_change ();
  List.length sessions

(** Remove clients idle longer than max_age_s (default 30 min).
    Returns list of evicted session_ids so caller can clean up writers. *)
let cleanup_stale ?(max_age_s=1800.0) () =
  let now = Time_compat.now () in
  let evicted =
    Lockfree_atomic.update_with_commit clients (fun state ->
      let stale, next_entries, next_inventory, removed_count =
        SMap.fold
          (fun sid c (stale_acc, entries_acc, inv_acc, count_acc) ->
            let last_seen = Atomic.get c.last_seen_at in
            if now -. last_seen > max_age_s then
              ( (sid, c, last_seen) :: stale_acc
              , SMap.remove sid entries_acc
              , Sse_queue_inventory.remove inv_acc ~session_id:sid ~client_id:c.id
              , count_acc + 1 )
            else
              (stale_acc, entries_acc, inv_acc, count_acc))
          state.entries
          ([], state.entries, state.queue_inventory, 0)
      in
      if removed_count = 0 then
        { next_state = state; result = [] }
      else
        { next_state =
            { entries = next_entries
            ; count = state.count - removed_count
            ; queue_inventory = next_inventory
            }
        ; result = stale
        })
  in
  if evicted <> [] then begin
    sync_transport_snapshot ();
    Transport_metrics.record_sse_lifecycle_change ();
    List.iter
      (fun (sid, client, last_seen) ->
        Log.Server.info "idle evict: %s (idle %.0fs)" sid (now -. last_seen);
        Transport_metrics.inc_sse_idle_evicted ();
        invoke_disconnect_hook_for sid client)
      evicted
  end;
  List.map (fun (sid, _, _) -> sid) evicted

let () =
  Dashboard_agent_core_bridge.set_broadcast_hook (fun json ->
    broadcast_to Observers json)
