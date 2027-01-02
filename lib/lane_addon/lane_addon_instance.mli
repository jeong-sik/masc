(** The instances this process runs: one entry per attach with its state and wakes, the connection to its worker, and the manager that holds the entries of a workspace. *)

open Lane_addon_types

type patchbay_host_action = {
  identity : Lane_webhook_config.identity;
  configuration_revision : string;
  retained_input : Yojson.Safe.t;
  perform : max_reply_bytes:int -> Lane_addon_action.package_result * string;
}

val notify_activity : config:Workspace.config -> activity:Lane_addon_sources.activity -> unit

val register_tool_change_handler : (unit -> unit) -> unit
(** Server notification bridge. Callbacks signal clients to refresh their
    authorized inventories and must not acquire worker lifecycle locks. *)

val register_owed_scheduled_acts :
  (config:Workspace.config -> (string list, string) result) -> unit
(** The request ids of the Lane acts that the schedule ledger still owes, as
    the ledger holds them now, registered before configuration maintenance. It
    is asked right before a worker is called with a scheduled act, so an act
    that was taken back while it waited is not started, and before receipts of
    superseded instances are removed, so those of an owed act stay. The first
    question comes under {!Schedule_store.with_ledger_lock}, so the reader must
    not take that lock. Until it is registered no act is owed. *)

val owed_scheduled_acts : (config:Workspace.config -> (string list, string) result) ref

type owner_event = Export_inventory_changed | Configuration_observed
  | Exact_result_delivered of { installation_id:string; instance_id:string; request_id:string }

val subscribe_owner_events : config:Workspace.config -> package_id:string ->
  (owner_event -> unit) -> (unit -> unit)
(** Ephemeral hints scoped to this served workspace Store root and package.
    Keeps the MCP tool-change bridge intact. The callback must synchronously
    signal its existing owner only: no I/O, yield or Runtime/worker lock entry.
    Callbacks run outside the subscription lock; lifecycle publishers can hold
    their own locks. Registration does not replay state or start a worker; the
    owner keeps its initial drain and strictly reloads original authority.
    Configuration signals follow actual matching metadata publication, not
    every reconciliation. Result signals require the original Exact request's
    accepted=true reply, after the worker RPC lock has unwound; they are not
    provider completion or domain commit receipts. Observer failure/cancellation
    is isolated; publisher's own cancellation propagates. The returned closure
    idempotently removes only this registration. Fence the original owner before
    unsubscribe, since a copied callback snapshot can still be delivered. *)

type operator_error = Lane_addon_worker_protocol.operator_error =
  Operator_unavailable | Operator_rejected | Operator_outcome_unknown

val install_change_observer : (base_path:string -> unit) -> unit
(** Called after an instance's record was committed, a retained record was
    published or removed, or the declarations were reconciled. *)

val install_mac_apps_switch : (base_path:string -> keeper_name:string -> bool) -> unit
(** How to read whether a Keeper's settings let it use the apps of this Mac.
    Before this is called, no Keeper may. *)

type host_issue =
  | Listing_failed of string
  | Listing_refused of string
  | Relisted_delivered_request of string
  | Result_delivery_failed of { request_id : string; detail : string }
  | Exact_record_failed of { request_id : string; detail : string }
  | Ask_record_failed of { request_id : string; detail : string }
  | No_exact_runner
  | No_web_search_runner
(** A cycle-wide failure, or the first request-local failure in an instance's
    last host request cycle (RFC operator-quiz §4.4). Exact, ask and result
    delivery failures leave that request unresolved and do not suppress other
    requests. Listing, protocol and missing-runner failures stop the cycle and
    take precedence in this projection. A detail is the failure's own text and
    may be blank. This diagnostic grants no execution or result authority. *)

type model_attempt = {
  job : string;
  (** The lane key the host actually resolved for this declaration and output. *)
  http_429_observed : bool;
  (** A response in this attempt's own generation walk had status 429.
      False also covers a missing response. This neither sets a retry
      time nor says that every provider refused the request. *)
  http_401_observed : bool;
  http_403_observed : bool;
  (** Independent observations on the same walk. A transient outcome can
      coexist with a 401 or 403. These flags do not identify a slot or
      determine why access was refused. *)
}

type exact_wait_reason =
  | Waiting_not_final of Lane_addon_exact.not_final
  | Waiting_ring of Lane_addon_exact_rings.ring_wait

type exact_wait = {
  request_id : string;
  output : string;
  reason : exact_wait_reason;
  model_attempt : model_attempt option;
  (** Absent when this pass never reached lane resolution. *)
}
(** An original exact request waiting at the last host cycle. This is an
    observation, never authority to retry or declare its result. *)

exception Worker_detached

val tool_change_handler : (unit -> unit) ref

val store_directory : Workspace_utils_backend_setup.config -> string

val publish_owner_event : root:string -> package_id:string -> owner_event -> unit

type host_port = {
  list_requests : after:string option -> (Yojson.Safe.t, string) result;
  deliver : arguments:Yojson.Safe.t -> (Yojson.Safe.t, string) result;
}

type connection = {
  observe : binding:Yojson.Safe.t -> sources:Yojson.Safe.t -> (output, string) result;
  exported_tools : unit -> Mcp_protocol.Mcp_types.tool list;
  call_exported_tool : on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> on_dispatch:(unit -> (unit, Lane_addon_call_context.host_refusal) result) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal -> model:string option -> name:string -> arguments:Yojson.Safe.t ->
    (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result;
  explain : principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
    (Lane_addon_call_context.explained option, Lane_addon_call_context.invocation_error) result;
  action_schema : unit -> Yojson.Safe.t option;
  operator_schema : unit -> Yojson.Safe.t option;
  observation_effect : string -> Lane_addon_call_context.observation_effect;
  call_operator : admit:(unit -> (unit, operator_error) result) -> arguments:Yojson.Safe.t -> (Yojson.Safe.t, operator_error) result;
  act : arguments:Yojson.Safe.t -> (Lane_addon_action.package_result, string) result;
  stop : unit -> (Lane_addon_lifecycle.release, Lane_addon_lifecycle.failure) result;
  await_exit : unit -> string;
  resource : Lane_addon_lifecycle.resource;
  resolved_image : Lane_addon_engine.image_identity option;
  host : host_port option;
  browser : Browser_addon_client.t option;
}

type backend = {
  start : sw:Eio.Switch.t -> state_owner:Lane_addon_worker_state.owner option -> instance_id:string -> installation_id:string -> package:package -> binding:Yojson.Safe.t ->
    on_authority:(Lane_addon_lifecycle.authority -> (unit, string) result) ->
    is_live_instance:(string -> bool) ->
    on_created:(connection -> unit) -> (connection, Lane_addon_lifecycle.failure) result;
  (* [is_live_instance] names incarnations still owned by this process.
     [on_authority] persists the exact container engine or native installation
     admission before payload creation. *)
  acquire : access:Lane_addon_sources.access -> store:Lane_addon_store.t -> package:package ->
    resolve_machine_output:(Machine_lane.t -> (Lane_addon_sources.machine_output, string) result) ->
    resolve_lane_output:(installation_id:string -> (Lane_addon_sources.lane_output, string) result) ->
    read_browser_document:(installation_id:string -> route:Browser_lane.route -> tab_id:int -> (Browser_lane.answer, string) result) ->
    binding:Yojson.Safe.t ->
    (Yojson.Safe.t, string) result;
  recover_stop : state_owner:Lane_addon_worker_state.owner option -> instance_id:string ->
    authority:Lane_addon_lifecycle.authority -> resource:Lane_addon_lifecycle.resource option -> (Lane_addon_lifecycle.release, Lane_addon_lifecycle.failure) result;
  (* The release receipt must match the original recorded execution authority. *)
  package_ready : package:package -> (unit, string) result;
  condition_met : runtime:runtime -> Lane_addon_lifecycle.condition -> bool;
  (* A waiting failure is re-examined through this one cheap read. False also
     when the condition cannot be established. *)
  sweep : runtime:runtime -> is_live_instance:(string -> bool) ->
    (Lane_addon_slot.sweep_item list, Lane_addon_lifecycle.failure) result;
  (* Removes the containers of this base path that no live incarnation owns. *)
}

type owned_connection =
  { export_owner : Lane_addon_tool_export.owner
  ; worker : connection
  }

type observation_request = Idle | Run_actions | Refresh_sources | Observe_now

type host_listing =
  | From_start
  | Continue_after of { id : string; revisit : bool }
  | Recheck_head of { resume_after : string }
  | Resume_tail of { id : string; head_pending : bool }
(** A fresh hint can turn [Continue_after] into [Recheck_head] even if
    a continuation is already queued. After a head check, [Resume_tail]
    guarantees one window at the saved cursor. Hints received during the
    check or before the tail starts are served after that window.
    [revisit] requests a full pass when the listing ends. [Resume_tail]
    always owes this pass, even when no further hint arrived. *)

val exact_retry_at : exact_wait -> float option
(** The time from which a maintenance beat asks for the request again, or [None]
    if only a new event can help. A stated time is a slot's or a walk's. A
    request whose patch walks still run, ended without an answer, or did not hear
    the ring is asked for on the next beat: the time is then before every other.
    The end of a walk wakes its host before that
    ({!Lane_addon_configuration_pass.walk_settled}). *)

type host_wait_reason =
  | Awaiting_operator
  | Source_unavailable of string
  | Exact_waiting of exact_wait

type host_status = { cycles : int; waiting : (string * host_wait_reason) list;
  preparing : bool;  (** Set by the last valid first page, retained across continuations. *)
  omitted_waits : bool;
  exact_waiting : exact_wait list; observed_at : float option; issue : host_issue option;
  (* For Inspect only. While the next cycle runs, a visited id supersedes its
     old wait. None means no wait has been established again. *)
  rechecked : (string, exact_wait option) Hashtbl.t }

type current_action =
  | Action_in_progress of { receipt : Lane_addon_action.receipt; saved : Lane_addon_action.state }
  | Action_publication_failed of Lane_addon_action.receipt

type turn =
  | Start_recorded of (unit, string) result  (** Whether its start was saved. *)
  | Taken_back  (** Its schedule gave the act up while it waited. *)
  | Ledger_busy  (** The schedule ledger stayed busy, so nothing was recorded. *)
  | Ledger_unread  (** A tick must succeed before we ask the primary again. *)
(** What came of a request's turn. Only a scheduled act can be taken back or
    find the schedule ledger busy. *)

type take_turn = (unit -> (unit, string) result) -> turn
(** [take_turn record] is asked when the request's turn comes. [record] saves
    that it starts, and is not run for an act that its schedule gave up. *)

type queued_action = {
  receipt : Lane_addon_action.receipt;
  host_action : patchbay_host_action option;
  take_turn : take_turn;
}

type restart_request = { requested_at : float; held_by : string option }

type held_observation = {
  sequence : int;
  rows_output : output;
  changed_ports : string list;
  refresh_dependents : bool;
  settle : Lane_addon_lifecycle.state -> Lane_addon_lifecycle.state;
}

type retirement = Immediate | Package_refresh of { successor : string }
(** [successor] is the revision of the declaration that the worker makes way
    for. *)

type export_activity =
  | Taking_calls of int
  | Finishing_calls of { count : int; successor : string }
  | Calls_closed
(** Counts logical exported calls from the first admitted RPC until return.
    The observation refresh count is different. It includes waiters and
    excludes reads. *)

type entry = {
  mutable export_activity : export_activity;
  instance_id : string; run_id : string; package : package; binding : Yojson.Safe.t;
  mutable state : Lane_addon_lifecycle.state; mutable authority : Lane_addon_lifecycle.authority option;
  mutable resolved_image : Lane_addon_engine.image_identity option;
  mutable seq : int; mutable output : output;
  (* An observation file already renamed into place that no binding names
     yet, with how its commit settles the lane state. It is never rewritten,
     and it is published only when a binding write names it (RFC
     lane-addon-observation-commits-at-the-binding). With it go the output
     ports whose rows it changes, the refresh decision and the settle
     its commit applies. *)
  mutable held : held_observation option;
  mutable connection : owned_connection option; mutable stopping : bool;
  mutable cleanup_running : bool; changed : Eio.Condition.t; mutable wake : unit Eio.Promise.t;
  mutable resolver : unit Eio.Promise.u; mutable pending : observation_request;
  refresh_interest : Lane_addon_sources.refresh_interest;
  source_access : Lane_addon_sources.access;
  visibility : Lane_addon_visibility.visibility;
  (* Attached by [open_ego_space] for a caller, not by the operator. *)
  caller_opened : bool;
  mutable last_committed_sources : string option;
  mutable unchanged_source_refreshes : int;
  mutable running : bool; mutable started : bool; mutable active_tool_calls : int; persistence_mutex : Eio.Mutex.t;
  mutable deferred_captures : Set.Make(String).t;
  (* The last completed observation failed. A retry is not a recovery
     until it publishes new output. A command failure, in contrast,
     asks the loop to observe the worker again. *)
  mutable observation_failed : bool;
  mutable coalesced_wakes : int;
  mutable cancel_worker : (unit -> unit) option;
  (* The cancel function of each exact call now running, by request id. *)
  cancel_exact : (string, exn -> unit) Hashtbl.t;
  exact_rings : Lane_addon_exact_rings.t;
  mutable max_exact_in_flight : Lane_addon_config.exact_in_flight;
  mutable configuration : Lane_addon_retained_binding.configuration_owner option;
  delivery_origin : string option;
  (** Storage address component pinned across renames. Only a declared worker
      has one. Current access and binding are checked separately. *)
  mutable restart_request : restart_request option;
  webhook_actions : string list;
  input_installations : string list;
  webhook_outputs : string list;
  action_queue : queued_action Queue.t;
  schedule_waiters : queued_action Queue.t;
  mutable current_action : current_action option;
  mutable host_progress : Lane_host_progress_laws.state;
  mutable host_listing : host_listing;
  mutable host_status : host_status;
  mutable host_cycle_resolved_asks : Set.Make(String).t option;
}

val begin_export : entry -> (unit, Lane_addon_call_context.host_refusal) result
(** Called under the RPC mutex. A queued call must still have a serving owner
    when its first RPC is about to leave. *)
val finish_export : entry -> unit
(** Once for every successful [begin_export], on every exit path. *)

val retire_admission : ?mode:retirement -> entry -> unit
(** Stops all admission. Only an automatic [Package_refresh] may let calls
    already dispatched finish. An immediate stop takes precedence, also
    when it arrives during that wait. A further [Package_refresh] during the
    wait names the successor anew. *)

type configuration_reading = {
  directory : string;
  snapshot : Lane_addon_config.snapshot;
  issues : Lane_addon_config.issue list;
  superseded : Lane_addon_superseded.count option;
      (** RFC-0497 section 4.1 over the bindings this reconciliation read;
          [None] when it could not read them. *)
  cleanup_failed : string list;
      (** The enabled declarations that have no worker because this process
          could not clean up an earlier one. *)
}

type cleanup_publication = {
  fields : (string * Yojson.Safe.t) list;
  terminal : Yojson.Safe.t option;
  terminal_state : Lane_addon_lifecycle.state;
}

type recovery =
  | Cleaning of (string * Yojson.Safe.t) list
  | Cleanup_request_failed of (string * Yojson.Safe.t) list * string
  | Cleanup_unconfirmed of (string * Yojson.Safe.t) list * string
  | Publishing_cleanup of cleanup_publication
  | Cleanup_commit_failed of cleanup_publication * string

val phase_of : entry -> Lane_addon_types.phase

val is_detached : Lane_addon_lifecycle.state -> bool

type sweep_retry = {
  container_id : string;
  instance : string option;
  failure : Lane_addon_lifecycle.failure;
  first_refused_at : string;
}

type machine_view = (string * (Yojson.Safe.t option, Lane_addon_unready.reason) result) list

type manager = { store : Lane_addon_store.t; workspace : Workspace.config; base_path : string; artifact_store : Tool_blob_store.t; entries : (string, entry) Hashtbl.t;
  recovering : (string, recovery) Hashtbl.t;
  (* Counts the patches saved and deleted since this process started. A ring
     that found no walk is sent again when it grows. *)
  routes_generation : int Atomic.t;
  configuration_mutex : Eio.Mutex.t; action_mutex : Eio.Mutex.t; broadcast_mutex : Eio.Mutex.t;
  action_repairs : ((string * string), Lane_addon_action.receipt) Hashtbl.t;
  fleet_journals : (string, unit) Hashtbl.t;
  fleet_operations : ((string * string), unit) Hashtbl.t;
  fleet_recipients : (((string * string) * string), unit) Hashtbl.t; mutable fleet_nudge : unit -> unit; mutable configuration_status : configuration_reading option;
  mutable configuration_nudge : unit -> unit;
  installations_changed : Eio.Condition.t;
  mutable configuration_visibility : (string * Lane_addon_visibility.visibility) list;
  mutable swept : runtime list;
  sweep_retries : (runtime, sweep_retry list) Hashtbl.t;
  sweep_warned : (runtime, (string * string option * Lane_addon_lifecycle.failure) list) Hashtbl.t;
  sweep_unanswered : (runtime, Lane_addon_lifecycle.failure) Hashtbl.t;
      (** The last failure logged for an engine that did not answer a sweep
          and that nothing needs. *)
  machine_announced : (Machine_lane.t, machine_view) Hashtbl.t;
  keeper_callers : ((string * string * string), unit) Hashtbl.t;
      (** The installation id, package id and Keeper name of each exported tool
          call a Keeper made since this process started. *)
}

val managers : (string, manager) Hashtbl.t

val carried_packages : manager -> string

val installation_id : entry -> string

val note_keeper_call : manager -> entry -> keeper_name:string -> unit
(** The Keeper's own call to an exported tool of the installation is being
    written to its worker. *)

val keeper_called : manager -> entry -> keeper_name:string -> bool
(** Whether the Keeper called an exported tool of this installation, with this
    package, since the process started. A worker that was replaced meanwhile
    is the same installation. Kept in memory only: a restart forgets it, and
    [false] means that this process saw no call, not that there was none. *)

val notify_question_target : entry -> unit
val notify_exports : manager -> entry -> unit

val offload : (unit -> 'a) -> 'a

val installation_for :
  instance_id:string -> Lane_addon_retained_binding.configuration_owner option ->
  Lane_addon_tool_request_owner.installation

val state_owner_for :
  store:Lane_addon_store.t -> instance_id:string -> package_id:string ->
  configuration:Lane_addon_retained_binding.configuration_owner option ->
  Lane_addon_types.state_storage -> (Lane_addon_worker_state.owner option, string) result

val state_owner_for_entry :
  manager -> entry -> (Lane_addon_worker_state.owner option, string) result

val entry_fields_with :
  state:Lane_addon_lifecycle.state -> seq:int -> output:Lane_addon_types.output ->
  action_schema:Yojson.Safe.t option -> entry -> (string * Yojson.Safe.t) list

val advertised_action_schema : entry -> Yojson.Safe.t option

val entry_fields : entry -> (string * Yojson.Safe.t) list

val entry_json : entry -> Yojson.Safe.t

val restart_request_field : entry -> string * Yojson.Safe.t

val leaves_no_record : seq:int -> resource:'a option -> Lane_addon_lifecycle.state -> bool

val wake : ?request:observation_request -> entry -> unit

val host_decision : entry -> Lane_host_progress_laws.decision

val set_host_progress : entry -> Lane_host_progress_laws.state -> unit

val host_event : entry -> Lane_host_progress_laws.event -> unit
(** An internal [Request] schedules a walk at the saved position. *)

val wake_host : entry -> unit
(** Use for an external hint that may change earlier requests. Recheck
    the head as soon as the tail has had its promised turn. *)

val clear_wake : entry -> unit

val entries : manager -> entry list

type readiness = Ready of owned_connection | Unready of Lane_addon_unready.reason | Gone

val readiness : entry -> readiness

val can_retry_binding : entry -> bool
(** A live worker failed to observe its initial grants and still owes the first walk. *)

val name_installation :
  instance_id:string -> Lane_addon_retained_binding.configuration_owner option -> string

val installation_name : entry -> string

val log_details :
  configuration:Lane_addon_retained_binding.configuration_owner option ->
  instance_id:string -> package_id:string -> run_id:string ->
  event:string -> outcome:string -> Yojson.Safe.t
(** Identity fields for a worker event, including one from retained cleanup.
    Manual workers use their instance id as their installation name. *)

val log_event : entry -> Log.level -> event:string -> outcome:string -> string -> unit
(** Emit an event for a live entry. Use a fixed description and keep private
    worker diagnostics in the instance's own inspection result. *)

val unready_of : entry -> Lane_addon_unready.reason -> Lane_addon_unready.t

val unready_message : entry -> Lane_addon_unready.reason -> string

val offers : manager -> Lane_addon_sources.access -> Lane_addon_types.package -> bool
(** Whether a caller with this authority may have the package's tools at all.
    A package for Keepers with Mac apps is there for the operator, who sets it
    up, and for the Keepers whose settings turn it on. *)

type live_reading = { ready : (entry * owned_connection) list; unready : Lane_addon_unready.t list }

val live_reading : manager -> Lane_addon_sources.access -> live_reading
(** The installations that this authority may read and whose tools it may have
    ({!offers}). Every list of tools and every call of one goes through it. *)

val failed_state :
  Lane_addon_lifecycle.state -> Lane_addon_lifecycle.failure -> Lane_addon_lifecycle.state

val fail_state : entry -> Lane_addon_lifecycle.failure -> Lane_addon_lifecycle.state

val change_observer : (base_path:string -> unit) ref

val machine_view_change :
  previous:('a * ('b option, 'c) result) list -> current:('a * ('b option, 'c) result) list ->
  [ `Screen | `Screen_and_seats | `Unchanged ]

val announce_machines : manager -> unit

val storage_identity : entry -> Keeper_storage.lane option

val manager : Workspace.config -> manager
