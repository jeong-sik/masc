open Lane_addon_types
module Host_progress = Lane_host_progress_laws
module Lifecycle = Lane_addon_lifecycle
module String_set = Set.Make (String)

exception Worker_detached
type operator_error = Lane_addon_worker_protocol.operator_error =
  Operator_unavailable | Operator_rejected | Operator_outcome_unknown
let tool_change_handler = ref (fun () -> ())
let register_tool_change_handler handler = tool_change_handler := handler

let owed_scheduled_acts : (config:Workspace.config -> (string list, string) result) ref =
  ref (fun ~config:_ -> Ok [])
let register_owed_scheduled_acts reader = owed_scheduled_acts := reader
let notify_tool_change (package : package) =
  if package.exported_tools <> [] then !tool_change_handler ()
type owner_event = Export_inventory_changed | Configuration_observed
  | Exact_result_delivered of { installation_id:string; instance_id:string; request_id:string }
type owner_subscription = { root:string; package_id:string; signal:owner_event -> unit }
let owner_subscriptions : owner_subscription Subscriber_list.t=Subscriber_list.create ()
let store_directory config = Lane_addon_store.directory ~masc_dir:(Workspace.masc_dir config)

let subscribe_owner_events ~config ~package_id signal =
  let root=Lane_addon_store.of_config config |> Lane_addon_store.root in
  Subscriber_list.add owner_subscriptions {root;package_id;signal}
let publish_owner_event ~root ~package_id event =
  Eio.Fiber.check ();
  let subscriptions=List.filter (fun subscription -> subscription.root=root && subscription.package_id=package_id)
    (Subscriber_list.current owner_subscriptions) in
  List.iter (fun subscription ->
    Eio.Fiber.check ();
    try subscription.signal event with
    | Eio.Cancel.Cancelled _ as exn ->
      Eio.Fiber.check ();
      Log.Misc.warn "Lane Add-on owner observer cancelled package=%s: %s" package_id (Printexc.to_string exn)
    | exn -> Log.Misc.warn "Lane Add-on owner observer failed package=%s: %s" package_id (Printexc.to_string exn)) subscriptions;
  Eio.Fiber.check ()
(* The two private tools of a worker whose package waits on the host (RFC
   operator-quiz §4.4). Their answers are decoded by the cycle. *)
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
  stop : unit -> (Lifecycle.release, Lifecycle.failure) result;
  await_exit : unit -> string;
  resource : Lifecycle.resource;
  resolved_image : Lane_addon_engine.image_identity option;
  host : host_port option;
  browser : Browser_addon_client.t option;
}
type backend = {
  start : sw:Eio.Switch.t -> state_owner:Lane_addon_worker_state.owner option -> instance_id:string -> installation_id:string -> package:package -> binding:Yojson.Safe.t ->
    on_authority:(Lifecycle.authority -> (unit, string) result) ->
    is_live_instance:(string -> bool) ->
    on_created:(connection -> unit) -> (connection, Lifecycle.failure) result;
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
    authority:Lifecycle.authority -> resource:Lifecycle.resource option -> (Lifecycle.release, Lifecycle.failure) result;
  (* The release receipt must match the original recorded execution authority. *)
  package_ready : package:package -> (unit, string) result;
  condition_met : runtime:runtime -> Lifecycle.condition -> bool;
  (* A waiting failure is re-examined through this one cheap read. False also
     when the condition cannot be established. *)
  sweep : runtime:runtime -> is_live_instance:(string -> bool) ->
    (Lane_addon_slot.sweep_item list, Lifecycle.failure) result;
  (* Removes the containers of this base path that no live incarnation owns. *)
}
type owned_connection =
  { export_owner : Lane_addon_tool_export.owner
  ; worker : connection
  }
(* [Run_actions] serves the action queue only. An action commits the
   package's own result output; it does not stand in for an observation
   request, so a wake raised for an action never schedules a second capture
   of the same state. *)
type observation_request = Idle | Run_actions | Refresh_sources | Observe_now
type host_listing =
  | From_start
  | Continue_after of { id : string; revisit : bool }
  | Recheck_head of { resume_after : string }
  | Resume_tail of { id : string; head_pending : bool }
(* A cycle-wide failure, or the first request-local failure in the last cycle. *)
type host_issue =
  | Listing_failed of string
  | Listing_refused of string
  | Relisted_delivered_request of string
  | Result_delivery_failed of { request_id : string; detail : string }
  | Exact_record_failed of { request_id : string; detail : string }
  | Ask_record_failed of { request_id : string; detail : string }
  | No_exact_runner
  | No_web_search_runner
type model_attempt = {
  job : string;
  http_429_observed : bool;
  http_401_observed : bool;
  http_403_observed : bool;
}
type exact_wait_reason =
  | Waiting_not_final of Lane_addon_exact.not_final
  | Waiting_ring of Lane_addon_exact_rings.ring_wait
type exact_wait = {
  request_id : string;
  output : string;
  reason : exact_wait_reason;
  model_attempt : model_attempt option;
}
let next_beat = Float.neg_infinity
let exact_retry_at (wait : exact_wait) =
  match wait.reason with
  | Waiting_not_final (Lane_addon_exact.Lane_unavailable (Every_slot_held {until}))
  | Waiting_ring (Lane_addon_exact_rings.Resting (Held_until {until})) -> Some until
  | Waiting_not_final (Patch_walk_unanswered _)
  | Waiting_ring (Ringing | Awaited | Unreadable _ | Not_heard _ | Resting (Until_beat _)) -> Some next_beat
  | Waiting_not_final
      (Lane_unavailable (Lane_unconfigured | Lane_off | No_admitted_slots | Lane_registry_unavailable _)
      | Provider_refused _ | Attempt_in_progress)
  | Waiting_ring (Resting (Walks_refused | Nothing_listens)) -> None
type host_wait_reason =
  | Awaiting_operator
  | Source_unavailable of string
  | Exact_waiting of exact_wait

(* The last cycle, with terminal operator asks removed as they resolve. *)
type host_status = { cycles : int; waiting : (string * host_wait_reason) list;
  preparing : bool;
  omitted_waits : bool;
  exact_waiting : exact_wait list; observed_at : float option; issue : host_issue option;
  (* For Inspect only. While the next cycle runs, a visited id supersedes its
     old wait. None means no wait has been established again. *)
  rechecked : (string, exact_wait option) Hashtbl.t }
type patchbay_host_action = {
  identity : Lane_webhook_config.identity;
  configuration_revision : string;
  retained_input : Yojson.Safe.t;
  perform : max_reply_bytes:int -> Lane_addon_action.package_result * string;
}
(* A live worker holds an answer during evidence publication so cleanup
   can retain it on interruption. Only a failed publication needs repair
   by a reader. Both can carry the same provisional outcome. [saved] is the
   state [admit_action] saved before it queued the request, then the state
   of the dispatch record once the worker's save of it succeeded. A
   reader's save does not change it. The receipt beside it can be ahead of
   that state, and the table is asked with [saved]. *)
type current_action =
  | Action_in_progress of { receipt : Lane_addon_action.receipt; saved : Lane_addon_action.state }
  | Action_publication_failed of Lane_addon_action.receipt

(* What came of a request's turn. Only a scheduled act can be taken back or
   find the schedule ledger busy. *)
type turn =
  | Start_recorded of (unit, string) result  (* Whether its start was saved. *)
  | Taken_back  (* Its schedule gave the act up while it waited. *)
  | Ledger_busy (* The schedule ledger stayed busy, so nothing was recorded. *)
  | Ledger_unread
(* [take_turn record] is asked when the request's turn comes. [record] saves
   that it starts, and is not run for an act that its schedule gave up. *)
type take_turn = (unit -> (unit, string) result) -> turn
type queued_action = { receipt : Lane_addon_action.receipt; host_action : patchbay_host_action option;
                       take_turn : take_turn }

(* An operator asked for this worker to be replaced. An entry is one attach, so
   the request stays true until the entry is gone and nothing clears it.
   [held_by] is why the last pass that could have stopped the worker did not. *)
type restart_request = { requested_at : float; held_by : string option }
type held_observation = {
  sequence : int;
  rows_output : output;
  changed_ports : string list;
  refresh_dependents : bool;
  settle : Lifecycle.state -> Lifecycle.state;
}
type retirement = Immediate | Package_refresh of { successor : string }
type export_activity =
  | Taking_calls of int
  | Finishing_calls of { count : int; successor : string }
  | Calls_closed
type entry = {
  mutable export_activity : export_activity;
  instance_id : string; run_id : string; package : package; binding : Yojson.Safe.t;
  mutable state : Lifecycle.state; mutable authority : Lifecycle.authority option;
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
  mutable deferred_captures : String_set.t;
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
  mutable restart_request : restart_request option;
  webhook_actions : string list;
  input_installations : string list;
  webhook_outputs : string list;
  action_queue : queued_action Queue.t;
  schedule_waiters : queued_action Queue.t;
  mutable current_action : current_action option;
  mutable host_progress : Host_progress.state;
  mutable host_listing : host_listing;
  mutable host_status : host_status;
  mutable host_cycle_resolved_asks : String_set.t option;
}
let begin_export e =
  match e.export_activity with
  | Taking_calls count ->
      e.export_activity <- Taking_calls (count + 1);
      Ok ()
  | Finishing_calls _ | Calls_closed ->
      Error (Lane_addon_call_context.Unavailable "Add-on instance is retiring")

let finish_export e =
  match e.export_activity with
  | Taking_calls count -> e.export_activity <- Taking_calls (count - 1)
  | Finishing_calls { count = 1; _ } ->
      e.export_activity <- Calls_closed;
      Eio.Condition.broadcast e.changed
  | Finishing_calls { count; successor } ->
      e.export_activity <- Finishing_calls { count = count - 1; successor }
  | Calls_closed -> ()

let retire_admission ?(mode = Immediate) e =
  e.stopping <- true;
  (match mode, e.export_activity with
   | Package_refresh { successor }, Taking_calls count when count > 0 ->
       e.export_activity <- Finishing_calls { count; successor }
   | Package_refresh { successor }, Finishing_calls { count; successor = _ } ->
       e.export_activity <- Finishing_calls { count; successor }
   | (Package_refresh _ | Immediate), Calls_closed -> ()
   | Immediate, Finishing_calls _ ->
       e.export_activity <- Calls_closed;
       Eio.Condition.broadcast e.changed
   | (Package_refresh _ | Immediate), Taking_calls _ -> e.export_activity <- Calls_closed);
  e.host_progress <- Host_progress.advance e.host_progress Retire;
  (* Every running exact call is cancelled even when one cancel raises. The
     first such exception is raised after the last cancel. *)
  let first =
    List.fold_left (fun first cancel ->
        match cancel Worker_detached with
        | () -> first
        | exception exn ->
            let backtrace = Printexc.get_raw_backtrace () in
            (match first with None -> Some (exn, backtrace) | Some _ -> first))
      None (List.of_seq (Hashtbl.to_seq_values e.cancel_exact)) in
  Option.iter (fun (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace) first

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
  terminal_state : Lifecycle.state;
}
type recovery =
  | Cleaning of (string * Yojson.Safe.t) list
  | Cleanup_request_failed of (string * Yojson.Safe.t) list * string
  | Cleanup_unconfirmed of (string * Yojson.Safe.t) list * string
  | Publishing_cleanup of cleanup_publication
  | Cleanup_commit_failed of cleanup_publication * string
let phase_of (e : entry) = Lifecycle.project e.state
let is_detached = function
  | Lifecycle.Detached _ -> true
  | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Failed _ | Lifecycle.Detaching _ -> false

type sweep_retry = {
  container_id : string;
  instance : string option;
  failure : Lifecycle.failure;
  first_refused_at : string;
}

(* What someone watching a machine can tell apart: each installation that
   offers its screen, and the screen it last published or why it cannot serve
   one. An observing worker still shows the screen before, so an observation
   that starts changes nothing here. *)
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
  sweep_warned : (runtime, (string * string option * Lifecycle.failure) list) Hashtbl.t;
  sweep_unanswered : (runtime, Lifecycle.failure) Hashtbl.t;
  machine_announced : (Machine_lane.t, machine_view) Hashtbl.t;
  keeper_callers : ((string * string * string), unit) Hashtbl.t }
let managers : (string, manager) Hashtbl.t = Hashtbl.create 4
(* RFC server-carries-its-exact-worker-packages 3.2: where a declaration's
   [package = "<name>"] finds the folder of the package this server carries. *)
let carried_packages (m : manager) = Config_dir_resolver.packages_dir ~base_path:m.base_path
let installation_id (e : entry) = Lane_addon_tool_request_owner.installation_id (match e.configuration with
  | Some owner -> Lane_addon_tool_request_owner.Configuration owner.Lane_addon_retained_binding.id
  | None -> Lane_addon_tool_request_owner.Manual e.instance_id)
let keeper_caller (e : entry) ~keeper_name = installation_id e, e.package.id, keeper_name
let note_keeper_call m e ~keeper_name = Hashtbl.replace m.keeper_callers (keeper_caller e ~keeper_name) ()
let keeper_called m e ~keeper_name = Hashtbl.mem m.keeper_callers (keeper_caller e ~keeper_name)
(* Only the address changed. No question was appended, so do not send
   another operator push. *)
let notify_question_target (e : entry) =
  if e.package.operator_asks && Option.is_some e.configuration then
    Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace `Installation_asks
let notify_exports m (e : entry) =
  Eio.Condition.broadcast m.installations_changed;
  if not e.observation_failed then notify_question_target e;
  publish_owner_event ~root:(Lane_addon_store.root m.store) ~package_id:e.package.id Export_inventory_changed;
  notify_tool_change e.package;
  if e.package.exported_tools <> [] then
    Lane_addon_exports_broadcast.changed ()
(* Blocking store, ledger and lease work for a fiber of this runtime. The
   bodies parse, encode and hash as well as read and write, so their thread
   must not belong to the caller's domain: there it would hold the domain lock
   and the caller's other fibers would wait for it at every system call they
   return from. [Systhread_host] starts the thread on its own domain. *)
let offload f = Systhread_host.run ~label:"lane-addon-offload" f
let installation_for ~instance_id = function
  | Some (owner : Lane_addon_retained_binding.configuration_owner) -> Lane_addon_tool_request_owner.Configuration owner.Lane_addon_retained_binding.id
  | None -> Lane_addon_tool_request_owner.Manual instance_id
let state_owner_for ~store ~instance_id ~package_id ~configuration state_storage =
  match state_storage with
  | Ephemeral -> Ok None
  | Persistent ->
      let installation_id = Lane_addon_tool_request_owner.installation_id
        (installation_for ~instance_id configuration) in
      offload (fun () -> Lane_addon_worker_state.create_owner
        ~workspace_root:(Lane_addon_store.root store) ~installation_id ~package_id)
      |> Result.map Option.some

let state_owner_for_entry m (e : entry) =
  state_owner_for ~store:m.store ~instance_id:e.instance_id ~package_id:e.package.id
    ~configuration:e.configuration e.package.state_storage
(* [persist] writes the binding a commit proposes; every other reader sees the
   published state through [entry_json]. *)
let entry_fields_with ~state ~seq ~(output : output) ~action_schema e =
  ["instance_id", `String e.instance_id; "incarnation", `String e.instance_id;
    "action_schema", Option.fold ~none:`Null ~some:Fun.id action_schema;
    "run_id", `String e.run_id;
    "addon_id", `String e.package.id; "title", `String e.package.title;
    "revision", `String e.package.revision; "phase", phase_to_json (Lifecycle.project state);
    "lifecycle", Lifecycle.state_to_json state;
    "execution_authority", (match e.authority with None -> `Null | Some authority -> Lifecycle.authority_to_json authority);
    "resolved_image", Option.fold ~none:`Null ~some:Lane_addon_engine.image_identity_to_json e.resolved_image;
    "observation_seq", `Int seq; "rows_count", `Int (List.length output.rows);
    "observation_pending", `Bool (match e.pending with
      | Observe_now | Refresh_sources -> true | Run_actions | Idle -> false); "coalesced_wakes", `Int e.coalesced_wakes;
    "unchanged_source_refreshes", `Int e.unchanged_source_refreshes;
    "binding", e.binding; "source_access", Lane_addon_sources.access_to_json e.source_access;
    "package", package_to_json e.package;
    "visibility", Lane_addon_visibility.visibility_to_json e.visibility;
    "configuration", Option.fold ~none:`Null ~some:Lane_addon_retained_binding.configuration_owner_json e.configuration;
    "resource", (match e.connection with None -> `Null | Some c -> Lifecycle.resource_to_json c.worker.resource)]
let advertised_action_schema e = Option.bind e.connection (fun c -> c.worker.action_schema ())
(* Row action verdicts are judged each time the state is published, from the
   one schema read for [action_schema], so both fields describe the same
   worker. [persist] never writes them. *)
let entry_fields e =
  let action_schema = advertised_action_schema e in
  entry_fields_with ~state:e.state ~seq:e.seq ~output:e.output ~action_schema e
  @ Lane_addon_row_action.snapshot_fields ~actions:e.package.presentation.Lane_addon_presentation.actions
      ~tool:(match e.package.action_tool, action_schema with
        | Some name, Some schema -> Some (name, schema)
        | Some _, None | None, (Some _ | None) -> None)
let entry_json e = `Assoc (entry_fields e)
(* Kept out of [entry_fields]: evidence stores those, and a request that ended
   with its worker must not be read from a record. *)
let restart_request_field e =
  "restart_request", match e.restart_request with
    | None -> `Null
    | Some { requested_at; held_by } ->
        `Assoc ["requested_at", `Float requested_at;
          "held_by", Option.fold ~none:`Null ~some:(fun reason -> `String reason) held_by]
(* A released worker that never held a resource and never committed an
   observation leaves nothing for Inspect, Slice or Evidence.  When
   its start returned [Error], the masc:lane:resource:acquire_failed event in
   the agent-core event journal records why it did not start; a start that
   raised keeps its reason only in the [Failed] phase until it is retired.
   Its binding would only add a record that every reconciliation reads
   again, and a startup that keeps failing adds one per maintenance beat, so
   its durable form is no file. [persist] and the restart recovery in
   [historical_detach] both decide with this one rule.
   Execution authority is not part of the rule. It is recorded before every
   create, so a create the engine refuses, or a slot another container holds,
   leaves authority and no resource. Until the release is confirmed against
   that authority the worker is not [Detached] and its record stays; once it
   is confirmed, the authority holds nothing more. [Native_retained] is not a
   release of anything: the host left in place what it could not confirm
   released, and the record is what says the operator took it over. *)
let leaves_no_record ~seq ~resource = function
  | Lifecycle.Detached (Lifecycle.Never_created | Lifecycle.Released _ | Lifecycle.Native_released _) ->
      seq=0 && Option.is_none resource
  | Lifecycle.Detached (Lifecycle.Native_retained _)
  | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Failed _ | Lifecycle.Detaching _ -> false
(* The owner consumes the notification before acting. A second event may
   add a different obligation without resolving the same promise twice. *)
let signal e =
  if not (Eio.Promise.is_resolved e.wake) then Eio.Promise.resolve e.resolver ()
let wake ?(request=Observe_now) e =
  let previous = e.pending in
  e.pending <- (match previous,request with
    | Observe_now,_ | _,Observe_now -> Observe_now
    | Refresh_sources,_ | _,Refresh_sources -> Refresh_sources
    | Run_actions,_ | _,Run_actions -> Run_actions
    | Idle,Idle -> Idle);
  if previous<>Idle then e.coalesced_wakes <- e.coalesced_wakes + 1
  else if e.pending<>Idle then signal e

(* An event can owe a publication, another walk, or both. Consult the
   action queue here too so a drained walk releases a waiting action. *)
let host_decision e = Host_progress.take e.host_progress (not (Queue.is_empty e.action_queue))
let set_host_progress e state =
  e.host_progress <- state;
  match host_decision e with
  | Host_progress.Wait -> ()
  | Host_progress.Start | Host_progress.Act -> signal e
  | Host_progress.Publish _ -> wake e
let host_event e event =
  let next = Host_progress.advance e.host_progress event in
  if next=e.host_progress && event=Host_progress.Request then
    e.coalesced_wakes <- e.coalesced_wakes + 1;
  set_host_progress e next
let wake_host e =
  (match e.host_progress with
   | Walking _ | Batching _ | Retired -> ()
   | Quiet | Requested | Finishing _ ->
       match e.host_listing with
       | From_start | Recheck_head _ -> ()
       | Continue_after page -> e.host_listing <- Recheck_head {resume_after=page.id}
       | Resume_tail tail -> e.host_listing <- Resume_tail {tail with head_pending=true});
  host_event e Host_progress.Request
let clear_wake e =
  let promise, resolver = Eio.Promise.create () in
  e.wake <- promise; e.resolver <- resolver; e.pending <- Idle
let entries m = Hashtbl.to_seq_values m.entries |> List.of_seq
  |> List.sort (fun a b -> String.compare a.instance_id b.instance_id)
(* Whether an entry can serve exports now. [Gone] is a detached entry: it no
   longer stands for an installation, so its absence is the truth. *)
type readiness = Ready of owned_connection | Unready of Lane_addon_unready.reason | Gone
let readiness (e : entry) = match e.state, e.connection with
  | Lifecycle.Failed failed, (Some _ | None) -> Unready (Lane_addon_unready.Failed failed)
  | Lifecycle.Detaching _, (Some _ | None) -> Unready Lane_addon_unready.Detaching
  | Lifecycle.Detached _, (Some _ | None) -> Gone
  | (Lifecycle.Attached | Lifecycle.Observing), (Some _ | None) when e.stopping ->
      Unready Lane_addon_unready.Stopping
  | (Lifecycle.Attached | Lifecycle.Observing), Some connection when e.started -> Ready connection
  | (Lifecycle.Attached | Lifecycle.Observing), (Some _ | None) -> Unready Lane_addon_unready.Starting
(* The failure can be observed during persistence, before the loop updates
   its observation_failed flag. The pending walk distinguishes this case
   from a worker whose launch failed. *)
let can_retry_binding (e : entry) =
  e.running && not e.stopping && not e.started && Option.is_some e.connection
  && e.host_progress = Host_progress.Requested &&
  match e.state with
  | Lifecycle.Failed _ -> true
  | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ -> false

(* The id a worker is started with: its declaration's, or its instance's for
   one attached by hand. *)
let name_installation ~instance_id : Lane_addon_retained_binding.configuration_owner option -> string = function
  | Some owner -> owner.Lane_addon_retained_binding.id
  | None -> instance_id
let installation_name (e : entry) = name_installation ~instance_id:e.instance_id e.configuration

(* A stopped worker may have only its saved binding. Its events and stderr
   must still be retrievable by the name it started under. *)
let log_details ~configuration ~instance_id ~package_id ~run_id ~event ~outcome =
  `Assoc [
    "event", `String event;
    "outcome", `String outcome;
    "installation_id", `String (name_installation ~instance_id configuration);
    "instance_id", `String instance_id;
    "package_id", `String package_id;
    "run_id", `String run_id ]

let log_event (e : entry) level ~event ~outcome message =
  Log.LaneAddon.emit level
    ~details:(log_details ~configuration:e.configuration ~instance_id:e.instance_id
                ~package_id:e.package.id ~run_id:e.run_id ~event ~outcome)
    (Printf.sprintf "%s instance %s: %s" e.package.id e.instance_id message)

let unready_of (e : entry) reason = {
  Lane_addon_unready.installation = installation_name e;
  instance_id = e.instance_id; package_id = e.package.id; declared_tools = e.package.exported_tools;
  tool_callers = e.package.tool_callers;
  service = e.package.worker_service; reason }
let unready_message e reason = Lane_addon_unready.message (unready_of e reason)
(* The settings of a Keeper are read above this library, so the server says at
   its start how. Before that no Keeper may use Mac apps. *)
let mac_apps_switch = ref (fun ~base_path:_ ~keeper_name:_ -> false)
let install_mac_apps_switch read = mac_apps_switch := read

let offers m access (package : Lane_addon_types.package) =
  match package.tool_callers with
  | Lane_addon_types.Any_caller | Keeper_only -> true
  | Keeper_with_mac_apps ->
      (match access with
       | Lane_addon_sources.Operator_configuration -> true
       | Keeper keeper_name -> !mac_apps_switch ~base_path:m.base_path ~keeper_name
       | Unauthenticated -> false)

(* One pass over the entries whose tools this caller may have: the usable ones
   with their connection, and every other non-detached one with why it cannot
   serve. The tools of a turn, the tools of the MCP server and each call are
   all read here. *)
type live_reading = { ready : (entry * owned_connection) list; unready : Lane_addon_unready.t list }
let live_reading m access =
  let ready, unready = List.fold_left (fun (ready, unready) (e : entry) ->
    if not (Lane_addon_visibility.can_read access e.visibility && offers m access e.package) then (ready, unready)
    else match readiness e with
      | Ready connection -> ((e, connection) :: ready, unready)
      | Unready reason -> (ready, unready_of e reason :: unready)
      | Gone -> (ready, unready)) ([], []) (entries m) in
  { ready = List.rev ready; unready = List.rev unready }
(* The failure replaces the current one and keeps the earliest different cause,
   so a cleanup that fails afterwards does not erase why the worker failed. *)
let failed_state state cause = match state with
  | Lifecycle.Failed previous | Lifecycle.Detaching (Some previous) ->
      Lifecycle.Failed (Lifecycle.fail_again previous cause)
  | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _ ->
      Lifecycle.Failed (Lifecycle.failed cause)
let fail_state (e : entry) cause = failed_state e.state cause
let change_observer = ref (fun ~base_path:_ -> ())
let install_change_observer observer = change_observer := observer

let machine_view m machine : machine_view =
  let tool = Machine_lane.screen_tool_name machine in
  entries m |> List.filter_map (fun (e : entry) ->
    if not (List.mem tool e.package.exported_tools
            && Lane_addon_visibility.can_read Lane_addon_sources.Unauthenticated e.visibility) then None
    else match readiness e with
      | Gone -> None
      | Unready reason -> Some (e.instance_id, Error reason)
      | Ready _ -> Some (e.instance_id, Ok (List.find_map (fun (row : Lane_addon_types.row) ->
          List.assoc_opt "machine_live" row.fields) e.output.rows)))

(* A machine that came, went or first showed a screen also changes who can
   hold its seat, so the seat readers are told with the screen's. *)
let machine_view_change ~previous ~current =
  if previous = current then `Unchanged
  else
    let served = List.map (fun (id, shown) -> id, Result.fold ~ok:Option.is_some ~error:(fun _ -> false) shown) in
    if served previous = served current then `Screen else `Screen_and_seats

let announce_machines m =
  List.iter (fun machine ->
    let previous = Option.value ~default:[] (Hashtbl.find_opt m.machine_announced machine) in
    let current = machine_view m machine in
    let announce_screen () =
      Hashtbl.replace m.machine_announced machine current;
      Workspace_dataset_event.announce (Workspace_dataset_event.Machine_live { machine }) in
    match machine_view_change ~previous ~current with
    | `Unchanged -> ()
    | `Screen -> announce_screen ()
    | `Screen_and_seats ->
        announce_screen ();
        Workspace_dataset_event.announce Workspace_dataset_event.Play_seats) Machine_lane.all
let storage_identity (e : entry) =
  match e.configuration with
  | Some owner when e.package.shared_storage && e.running && e.started && not e.stopping
      && e.visibility = Lane_addon_visibility.Operator_only && e.source_access = Lane_addon_sources.Operator_configuration ->
      Agent_core_sha256.of_hex owner.Lane_addon_retained_binding.revision |> Result.to_option
      |> Option.map (fun worker_revision ->
           Keeper_storage.{installation_id=owner.Lane_addon_retained_binding.id; worker_revision})
  | Some _ | None -> None
let manager config =
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | Some m -> m
  | None -> let m = { store = Lane_addon_store.create ~root; workspace = config; base_path = config.base_path;
                     artifact_store=Tool_blob_store.create ~base_path:config.Workspace.base_path; entries = Hashtbl.create 8;
                     recovering = Hashtbl.create 4; routes_generation = Atomic.make 0;
                     configuration_mutex = Eio.Mutex.create ();
                     action_mutex = Eio.Mutex.create (); action_repairs = Hashtbl.create 0; broadcast_mutex = Eio.Mutex.create ();
                     fleet_journals=Hashtbl.create 8;
                     fleet_operations=Hashtbl.create 8; fleet_recipients=Hashtbl.create 16; fleet_nudge=(fun () -> ());
                     configuration_status = None; configuration_nudge = (fun () -> ()); configuration_visibility=[];
                     installations_changed = Eio.Condition.create ();
                     swept = []; sweep_retries = Hashtbl.create 2; sweep_warned = Hashtbl.create 2; sweep_unanswered = Hashtbl.create 2;
                     machine_announced = Hashtbl.create 2; keeper_callers = Hashtbl.create 8 } in
      Hashtbl.add managers root m; m

(* Entries and their wake promises belong to the root-switch owner domain. A
   caller on the HTTP serving domain or a pool worker is carried there, like
   [dispatch], instead of being dropped. *)
let notify_activity ~config ~activity = Eio_context.run_on_owner_domain (fun () ->
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | None -> ()
  | Some m -> Hashtbl.iter (fun _ e ->
      if e.running && not e.stopping
        && Lane_addon_sources.interested e.refresh_interest activity
      then wake ~request:Refresh_sources e) m.entries)
