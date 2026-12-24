(** Tool_assignment_telemetry — Unified tool assignment lifecycle events

    See .mli for design rationale and public API. *)

type assignment_id = string

type error_kind = Telemetry_eio.error_kind

let error_kind_of_string = Telemetry_eio.error_kind_of_string

let error_kind_to_string = Telemetry_eio.error_kind_to_string

type tool_event =
  | Assigned of {
      assignment_id : assignment_id;
      agent_id : string;
      profile : string;
      tool_list : string list;
      config_hash : string;
      reason : string;
      timestamp : float;
    }
  | Called of {
      assignment_id : assignment_id;
      tool_name : string;
      arguments_hash : string;
      source : string;
      timestamp : float;
    }
  | Completed of {
      assignment_id : assignment_id;
      tool_name : string;
      success : bool;
      duration_ms : float;
      error_kind : error_kind option;
      timestamp : float;
    }

(* ── JSON serialization ───────────────────────────────── *)

let event_to_json = function
  | Assigned
      { assignment_id; agent_id; profile; tool_list; config_hash; reason;
        timestamp } ->
      `Assoc
        [ ("event_type", `String "Assigned")
        ; ("assignment_id", `String assignment_id)
        ; ("agent_id", `String agent_id)
        ; ("profile", `String profile)
        ; ("tool_list", `List (List.map (fun s -> `String s) tool_list))
        ; ("config_hash", `String config_hash)
        ; ("reason", `String reason)
        ; ("timestamp", `Float timestamp)
        ]
  | Called { assignment_id; tool_name; arguments_hash; source; timestamp } ->
      `Assoc
        [ ("event_type", `String "Called")
        ; ("assignment_id", `String assignment_id)
        ; ("tool_name", `String tool_name)
        ; ("arguments_hash", `String arguments_hash)
        ; ("source", `String source)
        ; ("timestamp", `Float timestamp)
        ]
  | Completed
      { assignment_id; tool_name; success; duration_ms; error_kind; timestamp }
    ->
      `Assoc
        [ ("event_type", `String "Completed")
        ; ("assignment_id", `String assignment_id)
        ; ("tool_name", `String tool_name)
        ; ("success", `Bool success)
        ; ("duration_ms", `Float duration_ms)
        ; ( "error_kind"
          , match error_kind with
            | Some e -> `String (error_kind_to_string e)
            | None -> `Null )
        ; ("timestamp", `Float timestamp)
        ]

(* ── In-memory state ──────────────────────────────────── *)

module Assignment_by_agent = Set_util.StringMap

type runtime_state = {
  epoch : int;
  revision : int;
  store : Dated_jsonl.t option;
  store_base_path : string option;
      (** The base path [store] was opened under; [None] until it exists. *)
  assignments : assignment_id Assignment_by_agent.t;
}

let runtime_state =
  Atomic.make
    {
      epoch = 0;
      revision = 0;
      store = None;
      store_base_path = None;
      assignments = Assignment_by_agent.empty;
    }

let store_lifecycle_lock = Cross_context_mutex.create ()

type active_runtime = {
  epoch : int;
  store : Dated_jsonl.t;
  assignments : assignment_id Assignment_by_agent.t;
}

let activate (runtime : runtime_state) store : active_runtime =
  { epoch = runtime.epoch; store; assignments = runtime.assignments }

(* ── Store lifecycle ──────────────────────────────────── *)

(* A store answers for one base path. A server never changes its base path,
   but a test executable moves between workspaces and deletes the ones it
   leaves; a store bound to the first workspace kept appending into a deleted
   directory, silently while a cached handle survived and loudly once #34341
   made a stale handle reopen. So the store is rebound when the base path in
   force differs from the one it was opened for, and the agent index starts
   over with it: an assignment recorded in another workspace is not this
   workspace's latest. *)
let store_bound_to ~base_path (state : runtime_state) =
  match state.store, state.store_base_path with
  | Some store, Some bound when String.equal bound base_path -> Some store
  | Some _, Some _ | Some _, None | None, Some _ | None, None -> None

let get_or_create_runtime () : active_runtime =
  let base_path = Env_config.base_path () in
  let observed = Atomic.get runtime_state in
  match store_bound_to ~base_path observed with
  | Some store -> activate observed store
  | None ->
    (* Store creation touches the filesystem and callers include tests that run
       outside an Eio scheduler. This cooperative cross-context lock owns only
       the rare initialise/reset effect; normal reads use the atomic snapshot. *)
    Cross_context_mutex.with_lock store_lifecycle_lock (fun () ->
      let current = Atomic.get runtime_state in
      match store_bound_to ~base_path current with
      | Some store -> activate current store
      | None ->
        let location =
          Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Tool_events)
        in
        Fs_compat.mkdir_p (Dated_jsonl.Store.dir location);
        let store = Dated_jsonl.open_store location in
        let rebound = Option.is_some current.store in
        let next =
          {
            epoch = (if rebound then current.epoch + 1 else current.epoch);
            revision = current.revision + 1;
            store = Some store;
            store_base_path = Some base_path;
            assignments =
              (if rebound then Assignment_by_agent.empty else current.assignments);
          }
        in
        Atomic.set runtime_state next;
        activate next store)

let rec update_assignments_for_epoch epoch transition =
  let current = Atomic.get runtime_state in
  if current.epoch <> epoch
  then ()
  else (
    let next =
      {
        current with
        revision = current.revision + 1;
        assignments = transition current.assignments;
      }
    in
    if not (Atomic.compare_and_set runtime_state current next)
    then update_assignments_for_epoch epoch transition)

(* ── Default config hash ──────────────────────────────── *)

let default_config_hash ~profile ~tool_list =
  let input = String.concat "|" (profile :: tool_list) in
  Agent_core_sha256.(digest_string input |> to_hex)

(* ── Public API ───────────────────────────────────────── *)

let emit_assigned
    ~agent_id
    ~profile
    ~tool_list
    ?config_hash
    ?(reason = "")
    () : assignment_id =
  let assignment_id = Random_id.uuid_v7 () in
  let config_hash =
    match config_hash with
    | Some h -> h
    | None -> default_config_hash ~profile ~tool_list
  in
  let event =
    Assigned
      { assignment_id
      ; agent_id
      ; profile
      ; tool_list
      ; config_hash
      ; reason
      ; timestamp = Time_compat.now ()
      }
  in
  let runtime = get_or_create_runtime () in
  Dated_jsonl.append runtime.store (event_to_json event);
  update_assignments_for_epoch runtime.epoch (fun current ->
    Assignment_by_agent.add agent_id assignment_id current);
  assignment_id

let emit_called
    ~agent_id
    ~tool_name
    ?(arguments_hash = "")
    ~source
    () : assignment_id option =
  let runtime = get_or_create_runtime () in
  let assignment_id_opt =
    Assignment_by_agent.find_opt agent_id runtime.assignments
  in
  match assignment_id_opt with
  | None -> None
  | Some assignment_id ->
      let event =
        Called
          { assignment_id
          ; tool_name
          ; arguments_hash
          ; source
          ; timestamp = Time_compat.now ()
          }
      in
      Dated_jsonl.append runtime.store (event_to_json event);
      Some assignment_id

let emit_completed
    ~assignment_id
    ~tool_name
    ~success
    ~duration_ms
    ?error_kind
    () : unit =
  let event =
    Completed
      { assignment_id
      ; tool_name
      ; success
      ; duration_ms
      ; error_kind
      ; timestamp = Time_compat.now ()
      }
  in
  let runtime = get_or_create_runtime () in
  Dated_jsonl.append runtime.store (event_to_json event)

let find_latest_assignment_id ~agent_id : assignment_id option =
  Assignment_by_agent.find_opt agent_id (Atomic.get runtime_state).assignments

let reset_for_testing () : unit =
  Cross_context_mutex.with_lock store_lifecycle_lock (fun () ->
    let current = Atomic.get runtime_state in
    Atomic.set
      runtime_state
      {
        epoch = current.epoch + 1;
        revision = current.revision + 1;
        store = None;
        store_base_path = None;
        assignments = Assignment_by_agent.empty;
      })
