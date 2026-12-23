open Lane_addon_types
module Fleet_ledger = Lane_addon_broadcast_delivery
module Host_progress = Lane_host_progress_laws
module Opening = Browser_opening_laws
module Lifecycle = Lane_addon_lifecycle
module String_set = Set.Make (String)
open Result.Syntax
type operation = Attach | List_live | Inspect | Inspect_live | Observe | Detach | Restart | Retain | Slice | Evidence | Act | Action_status
type error =
  | Request_rejected of string
  | Policy_rejected of string
  | Runtime_failed of string
type evidence_destination = Preserve_only | To_keeper of Keeper_id.Keeper_name.t | To_broadcast
type evidence_delivery = Delivery_receipt of Yojson.Safe.t | Delivery_failed of string
  | Delivery_outcome_unknown of string | Delivery_pending_commit of string
let error_to_string = function
  | Request_rejected detail | Policy_rejected detail | Runtime_failed detail -> detail
let request_result result = Result.map_error (fun detail -> Request_rejected detail) result
let runtime_result result = Result.map_error (fun detail -> Runtime_failed detail) result
exception Fleet_commit_uncertain of string
exception Fleet_commit_pending of string
exception Worker_detached
exception Host_cycle_stopped
exception Action_persistence_failed of string
(* The receipt table gave no move where [perform_action] has one to make. The
   message names the request and the place. *)
exception Action_move_refused of string
type tool_export = Lane_addon_tool_export.t = private
  { owner : Lane_addon_tool_export.owner; instance_id : string; tool : Mcp_protocol.Mcp_types.tool }
type browser_service = {instance_id:string;owner:Lane_addon_tool_export.owner;
  installation:Lane_addon_tool_request_owner.installation;backend:Browser_lane.Backend.t;
  caller_opened:bool}
type browser_service_status = Browser_ready of browser_service
  | Browser_refresh_needed of browser_service | Browser_unavailable | Browser_retired
type tool_call_error = Unavailable of string | Outcome_unknown of string
  | Host_refusal of Lane_addon_call_context.host_refusal
type operator_error = Lane_addon_worker_protocol.operator_error =
  Operator_unavailable | Operator_rejected | Operator_outcome_unknown
let tool_change_handler = ref (fun () -> ())
let register_tool_change_handler handler = tool_change_handler := handler
let notify_tool_change (package : package) =
  if package.exported_tools <> [] then !tool_change_handler ()
type owner_event = Export_inventory_changed | Configuration_observed
  | Exact_result_delivered of { installation_id:string; instance_id:string; request_id:string }
type owner_subscription = { root:string; package_id:string; signal:owner_event -> unit }
let owner_subscriptions_mutex=Stdlib.Mutex.create ()
let owner_subscriptions : owner_subscription list ref=ref []
let store_directory config = Lane_addon_store.directory ~masc_dir:(Workspace.masc_dir config)

let subscribe_owner_events ~config ~package_id signal =
  let root=Lane_addon_store.of_config config |> Lane_addon_store.root in
  let subscription={root;package_id;signal} in
  Stdlib.Mutex.protect owner_subscriptions_mutex (fun () ->
    owner_subscriptions:=subscription :: !owner_subscriptions);
  fun () -> Stdlib.Mutex.protect owner_subscriptions_mutex (fun () ->
    owner_subscriptions:=List.filter (fun current -> current != subscription) !owner_subscriptions)
let publish_owner_event ~root ~package_id event =
  Eio.Fiber.check ();
  let subscriptions=Stdlib.Mutex.protect owner_subscriptions_mutex (fun () ->
    List.filter (fun subscription -> subscription.root=root && subscription.package_id=package_id) !owner_subscriptions) in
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
  call_exported_tool : on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> on_dispatch:(unit -> unit) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
    (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result;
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
type configuration_owner = { id : string; source_path : string; revision : string }
type inventory_presence = Live | Retained
type inventory_instance = {
  instance_id : string; incarnation : string; run_id : string;
  package_id : string; title : string; package_revision : string;
  ui_category : Lane_addon_category.t option;
  configuration : configuration_owner option;
  presence : inventory_presence; phase : phase;
}
(* Why one retained binding record cannot be read. [Store_unreadable] is a
   file or directory the store could not read; the others describe a record
   that was read and does not parse. *)
type retained_fault_reason =
  | Store_unreadable of string
  | Read_authority_absent
  | Visibility_invalid
  | Source_access_invalid
  | Record_invalid of string
(* Whose record it is, as far as the record says. [Unowned] is a record whose
   configuration is null: a manual attach, which belongs to no declaration.
   [Owner_unreadable] is a record whose configuration cannot be read, so it
   could belong to any declaration. *)
type retained_owner = Owned_by of configuration_owner | Unowned | Owner_unreadable
(* One retained record the inventory could not list. [issue_owner] is the
   owner the record names. *)
type inventory_issue = {
  issue_path : string;
  issue_owner : retained_owner;
  issue_terminal : bool;
  issue_reason : retained_fault_reason;
}
type inventory = { instances : inventory_instance list; issues : inventory_issue list }
type visibility = Shared | Operator_only | Keeper_only of string
type skill_export_owner = Declaration of string | Instance of string
type skill_export = { owner : skill_export_owner; instance_id : string; package : package }
let skill_source_id = function
  | Declaration id -> "lane-" ^ Agent_core_sha256.(to_hex (digest_string ("declaration\x00" ^ id)))
  | Instance id -> "lane-" ^ Agent_core_sha256.(to_hex (digest_string ("instance\x00" ^ id)))
(* A declared installation publishes its Skills under its declaration id, a
   manual attachment under its own instance id. *)
let skill_export_owner ~installation_id ~instance_id = match installation_id with
  | Some id -> Declaration id
  | None -> Instance instance_id
let skill_export_handler = ref None
let register_skill_export_handler handler = skill_export_handler := Some handler
(* [Run_actions] serves the action queue only. An action commits the
   package's own result output; it does not stand in for an observation
   request, so a wake raised for an action never schedules a second capture
   of the same state. *)
type observation_request = Idle | Run_actions | Refresh_sources | Observe_now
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
type exact_wait = { request_id : string; output : string; reason : Lane_addon_exact.not_final }
type host_wait_reason =
  | Awaiting_operator
  | Source_unavailable of string
  | Exact_waiting of exact_wait

(* The last cycle, with terminal operator asks removed as they resolve. *)
type host_status = { cycles : int; waiting : (string * host_wait_reason) list;
  exact_waiting : exact_wait list; observed_at : float option; issue : host_issue option }
type patchbay_host_action = {
  identity : Lane_webhook_config.identity;
  configuration_revision : string;
  retained_input : Yojson.Safe.t;
  perform : max_reply_bytes:int -> Lane_addon_action.package_result * string;
}
type 'a patchbay_executor = Package_at_revision of string | Host_webhook of 'a
type patchbay_admission = Worker_unavailable | Admitted of Yojson.Safe.t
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
let current_receipt = function
  | Action_in_progress { receipt; saved = _ } | Action_publication_failed receipt -> receipt

(* What came of a request's turn. Only a scheduled act can be taken back or
   find the schedule ledger busy. *)
type turn =
  | Start_recorded of (unit, string) result  (* Whether its start was saved. *)
  | Taken_back  (* Its schedule gave the act up while it waited. *)
  | Ledger_busy (* The schedule ledger stayed busy, so nothing was recorded. *)
(* [take_turn record] is asked when the request's turn comes. [record] saves
   that it starts, and is not run for an act that its schedule gave up. *)
type take_turn = (unit -> (unit, string) result) -> turn
type queued_action = { receipt : Lane_addon_action.receipt; host_action : patchbay_host_action option;
                       take_turn : take_turn }
type action_origin =
  | Caller_action
  | Patchbay_action of { run_id : string; installation_id : string; action_id : string;
                         executor : patchbay_host_action patchbay_executor }
  | Scheduled_action of { take_turn : take_turn }
let patchbay_action_requester = "patchbay_runtime"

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
type entry = {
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
  visibility : visibility;
  (* Attached by [open_ego_space] for a caller, not by the operator. *)
  caller_opened : bool;
  mutable last_committed_sources : string option;
  mutable unchanged_source_refreshes : int;
  mutable running : bool; mutable started : bool; mutable active_tool_calls : int; persistence_mutex : Eio.Mutex.t;
  mutable deferred_captures : String_set.t;
  (* The run loop's last observation failed and none has begun since. The
     loop then waits to be asked again, unlike after a failure a command
     reports, which asks for an observation itself. *)
  mutable observation_failed : bool;
  mutable coalesced_wakes : int;
  mutable cancel_worker : (unit -> unit) option;
  (* The cancel function of each exact call now running, by request id. *)
  cancel_exact : (string, exn -> unit) Hashtbl.t;
  mutable max_exact_in_flight : Lane_addon_config.exact_in_flight;
  mutable configuration : configuration_owner option;
  mutable restart_request : restart_request option;
  webhook_actions : string list;
  input_installations : string list;
  webhook_outputs : string list;
  action_queue : queued_action Queue.t;
  mutable current_action : current_action option;
  mutable host_progress : Host_progress.state;
  mutable host_status : host_status;
  mutable host_cycle_resolved_asks : String_set.t option;
}
let retire_admission e =
  e.stopping <- true;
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

type manager = { store : Lane_addon_store.t; base_path : string; artifact_store : Tool_blob_store.t; entries : (string, entry) Hashtbl.t;
  recovering : (string, recovery) Hashtbl.t;
  configuration_mutex : Eio.Mutex.t; action_mutex : Eio.Mutex.t; broadcast_mutex : Eio.Mutex.t;
  action_repairs : ((string * string), Lane_addon_action.receipt) Hashtbl.t;
  fleet_journals : (string, unit) Hashtbl.t;
  fleet_operations : ((string * string), unit) Hashtbl.t;
  fleet_recipients : (((string * string) * string), unit) Hashtbl.t; mutable fleet_nudge : unit -> unit; mutable configuration_status : configuration_reading option;
  mutable configuration_nudge : unit -> unit;
  mutable configuration_visibility : (string * visibility) list;
  mutable swept : runtime list;
  sweep_retries : (runtime, sweep_retry list) Hashtbl.t;
  sweep_warned : (runtime, (string * string option * Lifecycle.failure) list) Hashtbl.t;
  machine_announced : (Machine_lane.t, machine_view) Hashtbl.t }
let managers : (string, manager) Hashtbl.t = Hashtbl.create 4
(* RFC server-carries-its-exact-worker-packages 3.2: where a declaration's
   [package = "<name>"] finds the folder of the package this server carries. *)
let carried_packages (m : manager) = Config_dir_resolver.packages_dir ~base_path:m.base_path
let installation_id (e : entry) = Lane_addon_tool_request_owner.installation_id (match e.configuration with
  | Some owner -> Lane_addon_tool_request_owner.Configuration owner.id
  | None -> Lane_addon_tool_request_owner.Manual e.instance_id)
let notify_exports m e =
  publish_owner_event ~root:(Lane_addon_store.root m.store) ~package_id:e.package.id Export_inventory_changed;
  notify_tool_change e.package;
  if e.package.exported_tools <> [] then
    Lane_addon_exports_broadcast.changed ()
let override : backend option ref = ref None
type fleet_backend = {
  snapshot : config:Workspace.config -> caller:string -> access:Lane_addon_sources.access -> (Lane_addon_broadcast_delivery.sender_authority * string list,string) result;
  project : config:Workspace.config -> sender_authority:Lane_addon_broadcast_delivery.sender_authority -> delivery:Workspace_broadcast.broadcast_delivery ->
    recipient:string -> (unit,string) result;
}
let fleet_backend = ref None
let register_fleet_backend backend = fleet_backend := Some backend
let delivery_handler = ref None
let register_delivery_handler handler = delivery_handler := Some handler
let sampling_factory = ref None
let register_sampling_factory factory = sampling_factory := Some factory
let exact_runner : (Lane_addon_exact.runner * Lane_addon_exact.execution_authority) option ref = ref None
let register_exact_runner ~authorize_request runner = exact_runner := Some (runner, authorize_request)
(* Secret-free web-search port (task-2527 E11): the injected runner wraps the
   host tool's provider chain; no key, cache key or provider plan crosses
   this seam — the envelope carries only what the tool already published. *)
let web_search_runner : (access:Lane_addon_sources.access -> query:string -> limit:int option ->
  (Lane_addon_search_result.result, string) result) option ref = ref None
let register_web_search_runner runner = web_search_runner := Some runner
let github_reader : Lane_addon_records.github ref = ref (fun ~repository_id:_ -> Error "this host has no GitHub reader")
let register_github_reader reader = github_reader := reader
let owed_scheduled_acts : (config:Workspace.config -> (string list, string) result) ref =
  ref (fun ~config:_ -> Ok [])
let register_owed_scheduled_acts reader = owed_scheduled_acts := reader
let prepare_sampling_handler ~sw ~store ~instance_id ~(package : package) ~binding =
  match package.model_access with
  | Model_disabled -> Ok None
  | Host_sampling ->
      let* factory = match !sampling_factory with Some factory -> Ok factory
        | None -> Error "host sampling runtime is unavailable" in
      factory ~sw ~store ~instance_id ~package ~binding |> Result.map Option.some
let text fields key = match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error (key ^ " requires a non-blank string")
let object_ = function `Assoc fields -> Ok fields | _ -> Error "expected an object"
let retained_runtime fields = match List.assoc_opt "runtime" fields with
  | Some (`String "host_process") -> Ok None
  | Some (`String value) -> Option.to_result ~none:"invalid retained runtime" (runtime_of_string value) |> Result.map Option.some
  | None -> Ok (Some Docker)
  | Some _ -> Error "invalid retained runtime"
(* Blocking store, ledger and lease work for a fiber of this runtime. The
   bodies parse, encode and hash as well as read and write, so their thread
   must not belong to the caller's domain: there it would hold the domain lock
   and the caller's other fibers would wait for it at every system call they
   return from. [Systhread_host] starts the thread on its own domain. *)
let offload f = Systhread_host.run ~label:"lane-addon-offload" f
let configuration_owner_json (owner : configuration_owner) =
  `Assoc ["id", `String owner.id; "source_path", `String owner.source_path;
    "revision", `String owner.revision]
let configuration_of_fields fields =
  match List.assoc_opt "configuration" fields with
  | None | Some `Null -> Ok None
  | Some value ->
      let* fields = object_ value in
      let* id = text fields "id" in let* source_path = text fields "source_path" in
      let* revision = text fields "revision" in Ok (Some {id; source_path; revision})
let installation_for ~instance_id = function
  | Some (owner : configuration_owner) -> Lane_addon_tool_request_owner.Configuration owner.id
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

let visibility_to_json = function
  | Shared -> `Assoc ["kind", `String "shared"]
  | Operator_only -> `Assoc ["kind", `String "operator"]
  | Keeper_only keeper -> `Assoc ["kind", `String "keeper"; "keeper", `String keeper]
let visibility_of_fields fields =
  let* () = if List.length (List.filter (fun (key, _) -> String.equal key "visibility") fields) = 1
    then Ok () else Error "missing or duplicate retained read visibility" in
  let* value = match List.assoc_opt "visibility" fields with
    | Some value -> object_ value | None -> Error "missing retained read visibility" in
  match List.sort (fun (a, _) (b, _) -> String.compare a b) value with
  | ["kind", `String "shared"] -> Ok Shared
  | ["kind", `String "operator"] -> Ok Operator_only
  | ["keeper", `String keeper; "kind", `String "keeper"] when String.trim keeper <> "" -> Ok (Keeper_only keeper)
  | _ -> Error "invalid retained read visibility"
let can_read access = function
  | Shared -> true
  | Operator_only -> (match access with Lane_addon_sources.Operator_configuration -> true
      | Keeper _ | Unauthenticated -> false)
  | Keeper_only owner -> (match access with
      | Lane_addon_sources.Operator_configuration -> true
      | Keeper keeper -> String.equal owner keeper | Unauthenticated -> false)
let require_read access visibility =
  if can_read access visibility then Ok () else Error "Lane instance is unavailable to this caller"
let resolve_effective_keeper_caller ~access = function
  | Some c -> c
  | None ->
    (match Runtime_account_access.keeper_access_environment () with
     | Runtime_account_access.Test_operator_access ->
       (match access with
        | Lane_addon_sources.Operator_configuration | Lane_addon_sources.Keeper _ ->
          Keeper_access.Operator_keeper_turn
        | Lane_addon_sources.Unauthenticated -> Keeper_access.Unresolved_turn)
     | Runtime_account_access.Multi_account_zone _
     | Runtime_account_access.No_keeper_access -> Keeper_access.Unresolved_turn)
let judge_keeper_visibility ~caller ~scope ~keeper =
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> Error (Policy_rejected "caller is not authorized for this Keeper")
  | Ok keeper_name ->
    (match
       Keeper_access.judge_named_keeper
         ~caller
         ~scope
         ~allow_unregistered_for_admin:false
         ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
     with
     | Keeper_access.Allowed -> Ok ()
     | Keeper_access.Denied_access ->
         Error (Policy_rejected "caller is not authorized for this Keeper")
     | Keeper_access.Denied_pat_lacks_own_keeper ->
       Error
         (Policy_rejected
            (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)))
let judge_operator_only_visibility ~access ~caller ~scope =
  match caller with
  (* An operator-owned Keeper retains its own Lane identity. Apply the
     Inspect/Slice boundary on replay and to downstream installations
     that inherit operator visibility. *)
  | Keeper_access.Operator_keeper_turn when can_read access Operator_only -> Ok ()
  | Keeper_access.Operator_keeper_turn
  | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Keeper_access.Unresolved_turn
  | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ->
    Error (Policy_rejected "caller is not authorized for this Keeper")
  | Keeper_access.Caller authenticated ->
    let operates =
      Keeper_access.is_admin_session authenticated
      ||
      (match authenticated.Auth_gate.role, authenticated.Auth_gate.pat_binding with
       | ( Masc_domain.Admin
         , Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope = pat_scope; expires_at = _ } ) ->
         Authz_types.Effect_scope.names
           Authz_types.Effect.Manage_operator_keeper
           pat_scope.Authz_types.Authorization_scope.allowed_effects
       | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat
       | ( (Masc_domain.Worker | Masc_domain.Player)
         , (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ) ->
         false)
    in
    if not operates
    then Error (Policy_rejected "caller is not authorized for this Keeper")
    else (
      match scope with
      | Keeper_access_scope.Private_read -> Ok ()
      | Keeper_access_scope.Private_mutate
      | Keeper_access_scope.Sandbox_or_stop
      | Keeper_access_scope.Operator_admin ->
        if Keeper_access.pat_allows_keeper_mutation authenticated
        then Ok ()
        else
          Error
            (Policy_rejected
               (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)))
let require_visibility_for_caller ~access ~keeper_caller ~scope visibility =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access ->
      request_result (require_read access visibility)
  | Runtime_account_access.No_keeper_access ->
    Error (Policy_rejected "caller is not authorized for this Keeper")
  | Runtime_account_access.Multi_account_zone _ ->
    (match visibility with
     | Shared -> Ok ()
     | Operator_only -> judge_operator_only_visibility ~access ~caller:keeper_caller ~scope
     | Keeper_only keeper -> judge_keeper_visibility ~caller:keeper_caller ~scope ~keeper)
let rec unique_json = function
  | `Assoc fields ->
      let* () = Json_util.reject_unknown_fields ~surface:"retained binding" ~allowed:(List.map fst fields) fields in
      List.fold_left (fun result (_, value) -> let* () = result in unique_json value) (Ok ()) fields
  | `List values -> List.fold_left (fun result value -> let* () = result in unique_json value) (Ok ()) values
  | _ -> Ok ()
(* A retained binding names its own readers: [visibility] and [source_access]
   are written together by [entry_json]. A record that carries neither names
   no reader and is not read, retired or cleaned up. One unreadable record is
   a fault of that record; it never changes what any other record means. *)
let retained_fault_message = function
  | Store_unreadable detail | Record_invalid detail -> detail
  | Read_authority_absent -> "retained binding records neither read visibility nor source access"
  | Visibility_invalid -> "retained binding read visibility is missing, duplicated or unrecognized"
  | Source_access_invalid -> "retained binding source access is missing or unrecognized"
type retained_binding = {
  binding_fields : (string * Yojson.Safe.t) list;
  read_visibility : visibility;
  binding_owner : configuration_owner option;
}
(* [fault_fields] are the record's own fields, empty when the file was not an
   object. They stay readable so a record that is a terminal history of a
   declaration can still be checked for persistent state. *)
type retained_fault = {
  fault_instance : string option;
  fault_owner : retained_owner;
  fault_fields : (string * Yojson.Safe.t) list;
  fault_reason : retained_fault_reason;
}
type retained_reading = { readable : retained_binding list; faults : retained_fault list }
(* The lifecycle field is the typed state the runtime acts on; "phase" beside
   it is only its display projection. A record without the current lifecycle
   shape cannot be read as detached or as anything else. *)
let lifecycle_of_fields fields = match List.assoc_opt "lifecycle" fields with
  | Some json -> Lifecycle.state_of_json json
  | None -> Error "missing retained lifecycle"
let record_is_detached fields = match lifecycle_of_fields fields with
  | Ok (Lifecycle.Detached _) -> true
  | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Failed _ | Lifecycle.Detaching _) | Error _ -> false
(* Cleanup authority is persisted before creating a container or starting a
   native payload. An observation of a resource does not grant authority. *)
let authority_of_fields fields = match List.assoc_opt "execution_authority" fields with
  | Some `Null -> Ok None
  | Some json -> Result.map Option.some (Lifecycle.authority_of_json json)
  | None -> Error "missing retained execution authority"
let resource_of_fields fields = match List.assoc_opt "resource" fields with
  | Some `Null -> Ok None
  | Some json -> Lifecycle.resource_of_json json |> Result.map Option.some
  | None -> Error "missing retained execution resource"
let retained_execution fields =
  let* authority = authority_of_fields fields in
  let* resource = resource_of_fields fields in
  let* () = match authority,resource with
    | None,None | Some _,None
    | Some (Lifecycle.Container_authority _),Some (Lifecycle.Container_resource _)
    | Some (Lifecycle.Native_admission _),Some (Lifecycle.Native_resource _) -> Ok ()
    | None,Some _ -> Error "retained resource has no execution authority"
    | Some (Lifecycle.Container_authority _),Some (Lifecycle.Native_resource _)
    | Some (Lifecycle.Native_admission _),Some (Lifecycle.Container_resource _) ->
        Error "retained resource differs from its execution authority" in
  Ok (authority,resource)
let failed_in fields = match lifecycle_of_fields fields with
  | Ok (Lifecycle.Failed failed) | Ok (Lifecycle.Detaching (Some failed)) -> Some failed
  | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _)
  | Error _ -> None
(* A record's next failure keeps the earliest different cause it already named. *)
let failed_after fields cause = Lifecycle.Failed (match failed_in fields with
  | Some previous -> Lifecycle.fail_again previous cause
  | None -> Lifecycle.failed cause)
let replace_state fields state =
  `Assoc (("phase", phase_to_json (Lifecycle.project state))
    :: ("lifecycle", Lifecycle.state_to_json state)
    :: List.remove_assoc "phase" (List.remove_assoc "lifecycle" fields))
(* A record belongs to a declaration when it names that installation id or
   that declaration file, the same identity [configuration_json] uses to
   attribute a worker. A record whose owner cannot be read could belong to any
   declaration; a record with no owner belongs to none. *)
let owner_concerns ~id ~source_path = function
  | Owned_by owner -> String.equal owner.id id || String.equal owner.source_path source_path
  | Owner_unreadable -> true
  | Unowned -> false
(* A record that names its declaration and is detached holds no worker and no
   container, so nothing waits on it even when it cannot be read. *)
let owner_is_terminal owner fields = match owner with
  | Owned_by _ -> record_is_detached fields
  | Unowned | Owner_unreadable -> false
let read_authority fields =
  match List.mem_assoc "visibility" fields, List.mem_assoc "source_access" fields with
  | false, false -> Error Read_authority_absent
  | true, true | true, false | false, true ->
      (match visibility_of_fields fields with
       | Error _ -> Error Visibility_invalid
       | Ok visibility ->
           (match List.assoc_opt "source_access" fields with
            | None -> Error Source_access_invalid
            | Some json -> (match Lane_addon_sources.access_of_json json with
                | Ok _ -> Ok visibility
                | Error _ -> Error Source_access_invalid)))
(* The owner of an unreadable record is read only to say whose declaration it
   belongs to. A configuration that is absent or null names no declaration; one
   that cannot be parsed could name any. *)
let owner_of_fields fields = match configuration_of_fields fields with
  | Ok (Some owner) -> Owned_by owner
  | Ok None -> Unowned
  | Error _ -> Owner_unreadable
let fault_of_fields fields reason = { fault_instance = Result.to_option (text fields "instance_id");
  fault_owner = owner_of_fields fields; fault_fields = fields; fault_reason = reason }
let parse_retained_binding = function
  | `Assoc fields ->
      (match read_authority fields with
       | Error reason -> Error (fault_of_fields fields reason)
       | Ok read_visibility ->
           (match configuration_of_fields fields with
            | Error detail -> Error (fault_of_fields fields (Record_invalid detail))
            | Ok binding_owner ->
                (match lifecycle_of_fields fields, retained_execution fields with
                 | Error detail, _ | _, Error detail -> Error (fault_of_fields fields (Record_invalid detail))
                 | Ok _, Ok _ -> Ok { binding_fields = fields; read_visibility; binding_owner })))
  | _ -> Error { fault_instance = None; fault_owner = Owner_unreadable; fault_fields = [];
      fault_reason = Record_invalid "expected an object" }
(* The reads [read_retained_bindings] makes of one record (the store's sequence
   read, then [parse_retained_binding]), judged the way configuration
   application judges a fault: a record that names its declaration and is
   detached holds nothing anyone waits on, so it is kept as evidence and refuses
   nothing. *)
let check_retained_binding json =
  let fault = match Lane_addon_store.binding_sequence json, json with
    | Error detail, `Assoc fields -> Some (fault_of_fields fields (Record_invalid detail))
    | Error detail, _ -> Some { fault_instance = None; fault_owner = Owner_unreadable; fault_fields = [];
        fault_reason = Record_invalid detail }
    | Ok _, _ -> Result.fold ~ok:(fun _ -> None) ~error:Option.some (parse_retained_binding json) in
  match fault with
  | None -> Ok ()
  | Some fault when owner_is_terminal fault.fault_owner fault.fault_fields -> Ok ()
  | Some fault -> Error (retained_fault_message fault.fault_reason)
let fault_of_unreadable (unreadable : Lane_addon_store.unreadable_binding) =
  let located = unreadable.path ^ ": " ^ unreadable.detail in
  let unattributed reason = { fault_instance = None; fault_owner = Owner_unreadable;
    fault_fields = []; fault_reason = reason } in
  match unreadable.contents with
  | Some (`Assoc fields) -> fault_of_fields fields (Record_invalid located)
  | Some _ -> unattributed (Record_invalid located)
  | None -> unattributed (Store_unreadable located)
let split_retained values =
  let readable, faults = List.fold_left (fun (readable, faults) value ->
    match parse_retained_binding value with
    | Ok binding -> binding :: readable, faults
    | Error fault -> readable, fault :: faults) ([], []) values in
  { readable = List.rev readable; faults = List.rev faults }
let authorize_retained_read ?keeper_caller ~bindings ~access json =
  let* fields = object_ json in
  let* id = text fields "instance_id" in
  match List.filter (function `Assoc f -> List.assoc_opt "instance_id" f = Some (`String id) | _ -> false) bindings with
  | [`Assoc stored] ->
      (match read_authority stored with
       | Ok visibility ->
           let effective_keeper_caller = resolve_effective_keeper_caller ~access keeper_caller in
           Result.map_error
             error_to_string
             (require_visibility_for_caller
                ~access
                ~keeper_caller:effective_keeper_caller
                ~scope:Keeper_access_scope.Private_read
                visibility)
       | Error reason -> Error (retained_fault_message reason))
  | _ -> Error "retained instance identity is ambiguous or absent"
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
    "visibility", visibility_to_json e.visibility;
    "configuration", Option.fold ~none:`Null ~some:configuration_owner_json e.configuration;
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
let wake_host e = host_event e Host_progress.Request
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
(* The id a worker is started with: its declaration's, or its instance's for
   one attached by hand. *)
let name_installation ~instance_id : configuration_owner option -> string = function
  | Some owner -> owner.id
  | None -> instance_id
let installation_name (e : entry) = name_installation ~instance_id:e.instance_id e.configuration
let unready_of (e : entry) reason = {
  Lane_addon_unready.installation = installation_name e;
  instance_id = e.instance_id; package_id = e.package.id; declared_tools = e.package.exported_tools;
  service = e.package.worker_service; reason }
let unready_message e reason = Lane_addon_unready.message (unready_of e reason)
(* One pass over the entries this caller may read: the usable ones with their
   connection, and every other non-detached one with why it cannot serve. *)
type live_reading = { ready : (entry * owned_connection) list; unready : Lane_addon_unready.t list }
let live_reading m access =
  let ready, unready = List.fold_left (fun (ready, unready) (e : entry) ->
    if not (can_read access e.visibility) then (ready, unready)
    else match readiness e with
      | Ready connection -> ((e, connection) :: ready, unready)
      | Unready reason -> (ready, unready_of e reason :: unready)
      | Gone -> (ready, unready)) ([], []) (entries m) in
  { ready = List.rev ready; unready = List.rev unready }

(* Whether this caller reads a declaration: the operator reads every one,
   another caller the ones whose desired visibility admits it. *)
let reads_declaration m ~access id =
  (match access with
   | Lane_addon_sources.Operator_configuration -> true
   | Keeper _ | Unauthenticated -> false)
  || List.exists (fun (known, visibility) -> known = id && can_read access visibility) m.configuration_visibility

let authorize_captured_exact_dispatch ~store ~declaration_id ~package_id ~configuration_revision =
  let not_now detail = Error (Lane_addon_exact.Not_now { detail }) in
  Eio_context.run_on_owner_domain (fun () ->
    match Hashtbl.find_opt managers (Lane_addon_store.root store) with
    | None -> not_now "Original Add-on Runtime owner is unavailable"
    | Some m ->
    (* Host cycles already belong to their entry. Re-entering action_mutex can
       deadlock an RPC that is awaiting that cycle. The configuration serializer
       is sufficient for this local admission; release it before provider I/O. *)
    Eio.Mutex.use_ro m.configuration_mutex (fun () ->
      match m.configuration_status with
      | None -> not_now "Original Add-on configuration has not been observed"
      | Some reading ->
      let snapshot=offload (fun () -> Lane_addon_config.load ~packages:(carried_packages m) ~workspace:m.base_path ~directory:reading.directory) in
      if not snapshot.complete
      then not_now "Original Exact dispatch requires a complete fresh Add-on configuration"
      else
      match List.filter (fun (d : Lane_addon_config.declaration) ->
          d.id=declaration_id) snapshot.declarations with
      | [] | _::_::_ -> not_now "Original Exact semantic configuration no longer permits dispatch"
      | [declaration] ->
      if not (declaration.enabled && declaration.package.id=package_id)
      then not_now "Original Exact semantic configuration no longer permits dispatch"
      else
      (* The worker attached for the declaration as it reads now. A file that
         was edited and not yet reconciled has none: the request waits. *)
      let live=List.filter (fun (e : entry) ->
        not e.stopping && Option.is_some e.connection
        && (match e.configuration with
          | Some owner -> owner.id=declaration_id && owner.source_path=declaration.source_path
            && owner.revision=declaration.revision
          | None -> false)
        (* Last: it serializes both packages, so it runs only for an entry the
           identity checks above already selected. *)
        && same_execution_package declaration.package e.package) (entries m) in
      match live with
      | [] | _::_::_ -> not_now "Original Exact configured incarnation is unavailable or ambiguous"
      | [_] ->
        if declaration.revision=configuration_revision
        then (Eio.Fiber.check (); Ok ())
        else Error Lane_addon_exact.Declaration_replaced))
let status_coverage e = {
  source_id = e.instance_id; incarnation = e.instance_id;
  cursor = Some (string_of_int e.seq);
  complete = (match phase_of e with
    | Attached | Detached -> e.seq > 0
    | Observing | Failed _ | Detaching -> false);
  detail = (match phase_of e with
    | Attached when e.seq > 0 -> None
    | Attached -> Some "no completed observation"
    | Observing -> Some "observation pending; showing last completed rows"
    | Failed message -> Some message
    | Detaching -> Some "cleanup pending; environment owners continue"
    | Detached -> Some "detached; history retained") }
(* Why a worker failed can be its own text, and both the phase and the status
   tell it. *)
let tells_a_failure e = match phase_of e with
  | Failed _ -> true
  | Attached | Observing | Detaching | Detached -> false
let visibility_covers consumer producer = match consumer, producer with
  | Operator_only, _ | _, Shared -> true
  | Keeper_only a, Keeper_only b -> String.equal a b
  | Shared, (Operator_only | Keeper_only _) | Keeper_only _, Operator_only -> false
let depends_on ~(consumer : entry) ~(producer : entry) =
  let lane_changed = match producer.configuration with
    | Some owner -> consumer.run_id = producer.run_id && List.mem owner.id consumer.input_installations
    | None -> false in
  let machine_changed = producer.visibility = Shared && List.exists (fun machine ->
    List.mem (Machine_lane.screen_tool_name machine) producer.package.exported_tools
    && Lane_addon_sources.interested consumer.refresh_interest (Lane_addon_sources.Machine_changed machine))
    Machine_lane.all in
  (* A [browser_document] source reads the browser installation it names, so
     that installation's first and later observations, failure and detach
     change what the consumer can read. *)
  let browser_changed = match producer.package.worker_service, producer.configuration with
    | Browser_service _, Some owner ->
        Lane_addon_sources.reads_browser_installation consumer.refresh_interest owner.id
    | Browser_service _, None | Mcp_tools, (Some _ | None) -> false in
  lane_changed || machine_changed || browser_changed

let machine_ready (e : entry) =
  e.state = Lifecycle.Attached && e.started && not e.stopping && e.seq > 0
  && e.pending = Idle && e.active_tool_calls = 0 && Option.is_none e.current_action
let resolve_machine_output m ~consumer_id machine =
  let name = Machine_lane.screen_tool_name machine in
  let candidates = entries m |> List.filter (fun (e : entry) ->
    e.visibility = Shared
    && List.mem name e.package.exported_tools
    && match phase_of e with Detached | Detaching -> false | Attached | Observing | Failed _ -> true) in
  match candidates with
  | [e] when e.instance_id = consumer_id -> Error "a machine cannot capture its own output"
  | [e] when machine_ready e ->
      Ok {Lane_addon_sources.worker_instance=e.instance_id;worker_seq=e.seq;
        worker_max_bytes=(Lane_addon_types.max_reply_bytes e.package);worker_output=e.output}
  | [e] ->
      if e.active_tool_calls > 0 || Option.is_some e.current_action then
        e.deferred_captures <- String_set.add consumer_id e.deferred_captures;
      Error (match readiness e with
      | Unready reason -> unready_message e reason
      | Ready _ | Gone -> if e.seq = 0 then "machine worker has no completed observation yet"
          else "machine worker observation is refreshing")
  | [] -> Error "no shared machine worker is attached"
  | _ -> Error "multiple shared workers provide the machine"
let storage_input_allowed ~shared_storage = function
  | Keeper_only _ -> not shared_storage
  | Operator_only | Shared -> true
let storage_input_error = "shared storage conflicts with a Keeper-owned binding"

let resolve_lane_output m ~access ~visibility ~shared_storage ~run_id ~installation_id =
  let producers = entries m |> List.filter_map (fun e -> match e.configuration with
    | Some owner when owner.id = installation_id -> Some (e, owner) | Some _ | None -> None) in
  match producers with
  | [e, _] when not (can_read access e.visibility) -> Error "upstream installation is unavailable to this caller"
  | [e, _] when not (storage_input_allowed ~shared_storage e.visibility) -> Error storage_input_error
  | [e, _] when not (visibility_covers visibility e.visibility) ->
      Error "upstream read visibility changed; reattach this consumer before capturing new output"
  | [e, _] when e.run_id <> run_id -> Error "upstream installation belongs to another run"
  | [e, _] when e.stopping -> Error "upstream installation is being replaced or removed"
  | [e, _] when e.seq = 0 -> Error (match readiness e with
      | Unready reason -> unready_message e reason
      | Ready _ | Gone -> "upstream installation has no completed output")
  | [e, owner] -> Ok {Lane_addon_sources.installation_id; instance_id=e.instance_id;
      run_id=e.run_id; configuration_revision=owner.revision; package_revision=e.package.revision;
      outputs=e.package.outputs;
      observation_seq=e.seq; output=e.output; status=status_coverage e}
  | [] -> Error "upstream installation is unavailable"
  | _ -> Error "multiple workers claim the upstream installation"
let wake_dependents m producer =
  producer.deferred_captures <- String_set.empty;
  entries m |> List.iter (fun e ->
    if e.instance_id <> producer.instance_id && e.running && not e.stopping
      && depends_on ~consumer:e ~producer then wake ~request:Refresh_sources e)
(* A private read's effect becomes known only after the RPC. A consumer
   that tried to capture meanwhile may have committed an unavailable source.
   Retry only those captures, once the last overlapping call is settled. *)
let resume_captures m producer =
  let waiting = producer.deferred_captures in
  if not (String_set.is_empty waiting) && machine_ready producer then (
    producer.deferred_captures <- String_set.empty;
    String_set.iter (fun id -> match Hashtbl.find_opt m.entries id with
      | Some e when e.running && not e.stopping && depends_on ~consumer:e ~producer ->
          wake ~request:Refresh_sources e
      | Some _ | None -> ()) waiting)
let finish_tool_call m e count =
  e.active_tool_calls <- e.active_tool_calls - count;
  resume_captures m e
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
            && can_read Lane_addon_sources.Unauthenticated e.visibility) then None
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

type binding_writer = store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t ->
  (unit, Lane_addon_store.binding_write_error) result
let binding_writer_key : binding_writer Eio.Fiber.key = Eio.Fiber.create_key ()
(* Every binding write names the held observation, if any, so the write that
   lands is its commit.
   A write that fails after its rename is visible and commits too: the staged
   writer's contract converges memory before propagating [After_rename].
   Whichever write commits, the commit converges, applies the held settle to
   the state current at that moment and issues any source wakes before this
   mutex is released. Progress commits notify Patchbay and the dashboard.
   The last read wakes other workers, including readers that connected
   while the write was in flight. *)
let notify_change m =
  announce_machines m;
  !change_observer ~base_path:m.base_path

(* The announcements go out before the observer, whose reads can yield: a
   viewer hears of the new screen without waiting for them. *)
let notify_commit m e =
  announce_machines m;
  Workspace_dataset_event.announce_lane_addon
    ~instance_id:e.instance_id ~visibility:(visibility_to_json e.visibility);
  !change_observer ~base_path:m.base_path

(* A retained installation's cleanup moved. One whose record names no reader is
   told to operators, who alone are shown it. *)
let notify_retained m ~instance_id fields =
  let visibility = Result.value ~default:Operator_only (read_authority fields) in
  Workspace_dataset_event.announce_lane_addon ~instance_id ~visibility:(visibility_to_json visibility);
  notify_change m

(* The outputs an observation fills. A webhook's output is filled by the
   request it receives, and rings there. A package whose ports a binding
   names (Lane_webhook_config.is_dynamic_port_package) fills none: each
   binding's request rings its own output. *)
let observed_outputs e =
  if Lane_webhook_config.is_dynamic_port_package e.package.id then []
  else List.filter (fun (id, _) -> not (List.mem id e.webhook_outputs)) e.package.outputs

let observation_committed_observer =
  ref (fun ~base_path:_ ~run_id:_ ~installation_id:_ ~instance_id:_ ~seq:_ ~output_ids:_ -> ())
let install_observation_committed_observer observer = observation_committed_observer := observer
(* Only a declared installation has the id a patch cable names it by, and an
   observation that changed no output's rows has nothing to tell. *)
let notify_observation_committed m (e : entry) ~seq ~output_ids =
  match e.configuration, output_ids with
  | None, _ | Some _, [] -> ()
  | Some (owner : configuration_owner), _ :: _ ->
      try !observation_committed_observer ~base_path:m.base_path ~run_id:e.run_id
        ~installation_id:owner.id ~instance_id:e.instance_id ~seq ~output_ids
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Log.Misc.warn "Lane observation committed observer failed instance=%s seq=%d: %s"
          e.instance_id seq (Printexc.to_string exn)
(* Whether the manager holds this entry: [attach_live_entry] puts it in
   [m.entries] and [release_detached] takes it out. *)
let holds m e = match Hashtbl.find_opt m.entries e.instance_id with
  | Some held -> held == e
  | None -> false
(* An instance's record belongs to its entry while the manager holds the
   entry, and to the store afterwards ([release_detached]). [attaching] is
   the one write before that: [attach_live_entry] saves the first record and
   only then lets readers see the entry. *)
let persist ?(attaching = false) m e =
  let committed = ref None in
  let result = Eio.Mutex.use_ro e.persistence_mutex (fun () ->
  (* Capture mutable state on the owning domain after serializing writes.
     The I/O thread sees only the immutable snapshot. Every write, including
     a late one after detach, derives the file from the same state under this
     mutex, so the last write leaves the record that state calls for.
     An entry the manager let go writes nothing: a configuration pass may
     already have deleted its record. This is read under the mutex, where
     [release_detached] takes the entry out. *)
  if not (attaching || holds m e) then Ok () else
  let held = e.held in
  let seq, output, refresh_dependents = match held with
    | Some row -> row.sequence, row.rows_output, row.refresh_dependents
    | None -> e.seq, e.output, true in
  if leaves_no_record ~seq ~resource:(Option.map (fun c -> c.worker.resource) e.connection) e.state
  then offload (fun () -> Lane_addon_store.remove_binding m.store ~instance_id:e.instance_id)
  else
    let proposed = match held with
      | Some row when not e.stopping -> row.settle e.state
      | Some _ | None -> e.state in
    let json = `Assoc (entry_fields_with ~state:proposed ~seq ~output
      ~action_schema:(advertised_action_schema e) e) in
    let write = match Eio.Fiber.get binding_writer_key with
      | Some write -> write
      | None -> (fun ~store ~instance_id json -> Lane_addon_store.save_binding_staged store ~instance_id json) in
    let commit ~unconfirmed = Option.iter (fun row ->
      e.seq <- seq; e.output <- output; e.held <- None;
      if not e.stopping then e.state <- unconfirmed (row.settle e.state);
      if refresh_dependents then wake_dependents m e;
      committed := Some (seq, row.changed_ports)) held in
    match offload (fun () -> write ~store:m.store ~instance_id:e.instance_id json) with
    | Ok () -> commit ~unconfirmed:Fun.id; notify_commit m e; Ok ()
    | Error (Lane_addon_store.Binding_rejected detail) -> Error detail
    | Error (Lane_addon_store.Binding_publication_failed failure) ->
        let detail = Fs_compat.atomic_replace_failure_to_string failure in
        let detail = match failure.Fs_compat.stage, held with
          | Fs_compat.Before_rename, (Some _ | None) | Fs_compat.After_rename, None -> detail
          | Fs_compat.After_rename, Some _ ->
              let detail = "binding published with unconfirmed durability: " ^ detail in
              commit ~unconfirmed:(fun state -> failed_state state (Lifecycle.Persistence_failed detail));
              detail in
        (match failure.Fs_compat.stage with
         | Fs_compat.After_rename -> notify_commit m e
         | Fs_compat.Before_rename -> ());
        (match failure.exception_ with
         | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
         | _ -> Error detail)) in
  (* Told after the mutex is released, so the observer never runs inside the
     commit's no-yield step. *)
  Option.iter (fun (seq, output_ids) -> notify_observation_committed m e ~seq ~output_ids) !committed;
  result
let failed ?(refresh_dependents = true) m e cause =
  if not e.stopping then (e.state <- fail_state e cause; notify_exports m e);
  match persist m e with
  | Ok () -> if refresh_dependents then wake_dependents m e
  | Error error ->
    if not e.stopping then
      e.state <- fail_state e (Lifecycle.Persistence_failed (Lifecycle.failure_to_string cause ^ "; binding persistence: " ^ error))
    else Log.Misc.error "Lane stopped binding persistence: %s" error
(* A command whose outcome is unknown marks its installation failed and owes
   it one observation: the worker lives, and what it lists next says what the
   command did. An entry is failed with a live worker and no end in sight
   only through here ([standing] reads it as [Recovering]), so every wait on
   such an entry ends with the observation asked for here. [failed] writes
   the binding, and a caller cancelled in that write owes the observation
   all the same: [wake] neither yields nor raises. *)
let outcome_unknown m e detail =
  Fun.protect ~finally:(fun () -> wake e)
    (fun () -> failed m e (Lifecycle.Effect_outcome_unknown detail))
(* A detached worker is settled once a cleanup attempt has ended, whichever
   way. Its fiber may still be winding down or waiting for a retry; what the
   declaration depends on is the verdict on the container. Detach waits for
   this before it touches the declaration. *)
let settled (e : entry) =
  not e.cleanup_running
  (* A start that is still running owns the create it has not resolved, the
     same rule [stop_entry] follows. When that start fails, the state turns
     Failed before the run fiber ends and before the cleanup is forked, so the
     state alone would let a waiting Detach report a failure of its own. *)
  && not (e.running && Option.is_none e.connection)
  && (match e.state with
      | Lifecycle.Detached _ | Lifecycle.Failed _ -> true
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ -> false)
let rec await_settled (e : entry) =
  if settled e then
    (match e.state with
     | Lifecycle.Failed failed -> Error (Lifecycle.failed_to_string failed)
     | Lifecycle.Detached _ | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ -> Ok ())
  else (Eio.Condition.await_no_mutex e.changed; await_settled e)
let fork_isolated ~sw f =
  Eio.Switch.check sw;
  Eio.Fiber.fork ~sw (fun () ->
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Misc.error "Lane Add-on background boundary: %s" (Printexc.to_string exn))
(* Lets a detached entry go. From then on the instance's record belongs to
   the store: a configuration pass deletes the binding of an instance this
   process no longer holds when a newer one supersedes it, and its receipts
   after it ([remove_superseded]). [retained_action] reads a binding with no
   receipt as an instance that never took the request, so a binding written
   again after that removal would turn a request the worker ran into one that
   never reached it. The entry therefore leaves [m.entries] under the
   persistence mutex: a binding write that began earlier lands first, and
   [persist] writes nothing for an entry it does not find there. The wait is
   the persists already queued on that mutex, and it is not cancelled, so
   every caller lets the entry go as it did when this did not wait. The
   run and the cleanup of one entry both come here, and the entry is let go
   once: the second finds it no longer held. *)
let release_detached m e =
  let let_go = Eio.Cancel.protect (fun () -> Eio.Mutex.use_ro e.persistence_mutex (fun () ->
    let ended = holds m e && is_detached e.state && not e.running && not e.cleanup_running in
    if ended then Hashtbl.remove m.entries e.instance_id;
    ended)) in
  if let_go then (wake_dependents m e; announce_machines m; m.configuration_nudge ())
let publish_resource lifecycle e resource detail =
  Lane_addon_resource_events.publish lifecycle
    { instance_id = e.instance_id; run_id = e.run_id;
      package_id = e.package.id; package_revision = e.package.revision;
      resource; detail }
(* A release must name the same persisted authority and observed resource.
   Absence of authority and resource is the only never-created proof. *)
let check_release ~instance_id ~authority ~resource release =
  let refused () = Error (Lifecycle.Cleanup_unconfirmed "release does not match retained execution authority/resource") in
  match release with
  | Lifecycle.Never_created ->
      if Option.is_none authority && Option.is_none resource then Ok release else refused ()
  | Lifecycle.Released {engine;container_id} ->
      (match authority with
       | Some (Lifecycle.Container_authority owned) when Lifecycle.engine_equal engine owned.engine ->
           (match resource with
            | None -> Ok release
            | Some (Lifecycle.Container_resource id) when container_id=Some id -> Ok release
            | Some (Lifecycle.Container_resource _ | Lifecycle.Native_resource _) -> refused ())
       | None | Some (Lifecycle.Container_authority _ | Lifecycle.Native_admission _) -> refused ())
  | Lifecycle.Native_released {installation_id;instance_id=released}
  | Lifecycle.Native_retained {installation_id;instance_id=released} ->
      (match authority with
       | Some (Lifecycle.Native_admission owned) when installation_id=owned.installation_id
           && released=instance_id ->
           (match resource with None | Some (Lifecycle.Native_resource _) -> Ok release
            | Some (Lifecycle.Container_resource _) -> refused ())
       | None | Some (Lifecycle.Container_authority _ | Lifecycle.Native_admission _) -> refused ())
(* A cleanup that does not confirm the release is an event an operator needs
   in the server log, not only in the resource event stream. *)
let installation_field (configuration : configuration_owner option) = match configuration with
  | Some owner -> `String owner.id
  | None -> `Null

(* One LaneAddon line when an instance's release is confirmed, whatever asked
   for the Detach: a removed or disabled declaration, the operator, or server
   shutdown. A cleanup that is not confirmed is [log_cleanup_failure]. *)
let log_detached ~(configuration : configuration_owner option) ~package_id ~run_id ~instance_id =
  Log.LaneAddon.emit Log.Info
    ~details:(`Assoc [
      "event", `String "detach";
      "outcome", `String "detached";
      "installation_id", installation_field configuration;
      "instance_id", `String instance_id;
      "package_id", `String package_id;
      "run_id", `String run_id ])
    (Printf.sprintf "detached %s instance %s%s" package_id instance_id
       (match configuration with
        | Some owner -> " for installation " ^ owner.id
        | None -> " attached by manual Attach"))

(* Attach has already logged this instance as attached, so a start that fails
   needs its own line, in the module where that one is read. *)
let log_not_started (e : entry) failure =
  let reason = Lifecycle.failure_to_string failure in
  Log.LaneAddon.emit Log.Warn
    ~details:(`Assoc [
      "event", `String "start";
      "outcome", `String "failed";
      "installation_id", installation_field e.configuration;
      "instance_id", `String e.instance_id;
      "package_id", `String e.package.id;
      "run_id", `String e.run_id;
      "reason", `String reason ])
    (Printf.sprintf "%s instance %s did not start: %s" e.package.id e.instance_id reason)

let log_cleanup_failure instance_id package_id resource failure =
  Log.Misc.warn "Lane Add-on cleanup was not confirmed for instance %s (package %s, resource %s): %s"
    instance_id package_id (Option.fold ~none:"none" ~some:Lifecycle.resource_to_string resource) (Lifecycle.failure_to_string failure)

let rec stop_entry ~sw ~backend m e =
  if not e.cleanup_running then
    let cleanup = match e.connection, e.authority with
      | Some c, _ -> Some (Some c.worker.resource, c.worker.stop)
      | None, None when not e.running -> Some (None, fun () -> Ok Lifecycle.Never_created)
      | None, Some authority when not e.running -> Some (None, fun () ->
          let* state_owner = state_owner_for_entry m e
            |> Result.map_error (fun message -> Lifecycle.Cleanup_unconfirmed message) in
          backend.recover_stop ~state_owner ~instance_id:e.instance_id ~authority ~resource:None)
      | None, (None | Some _) -> None (* startup still owns the unresolved create operation *) in
    match cleanup with
    | None -> ()
    | Some (resource, stop) ->
        Eio.Switch.check sw;
        e.cleanup_running <- true;
        fork_isolated ~sw (fun () ->
          (match Fun.protect
            ~finally:(fun () ->
              (* Every way out of the cleanup passes here, a raised log call or
                 a cancellation included, because Detach waits on this flag.
                 The finally only sets the flag and wakes the waiters. It does
                 not yield and cannot raise, so it cannot replace the exception
                 it follows. *)
              e.cleanup_running <- false;
              Eio.Condition.broadcast e.changed)
            (fun () ->
              let result = try stop () with
                | Eio.Cancel.Cancelled _ as exn -> raise exn
                | exn -> Error (Lifecycle.Cleanup_unconfirmed (Printexc.to_string exn)) in
              (match result with
               | Ok release ->
                   (match check_release ~instance_id:e.instance_id ~authority:e.authority ~resource release with
                    | Ok release ->
                        let already_detached = is_detached e.state in
                        e.state <- Lifecycle.Detached release; wake e;
                        Option.iter (fun cancel -> cancel ()) e.cancel_worker;
                        (* start-hang can run stop twice; the release is announced
                           once, at the transition into Detached. *)
                        if not already_detached then (
                          log_detached ~configuration:e.configuration ~package_id:e.package.id
                            ~run_id:e.run_id ~instance_id:e.instance_id;
                          publish_resource Lane_addon_resource_events.Release_confirmed e
                            resource None)
                    | Error failure ->
                        e.state <- fail_state e failure;
                        log_cleanup_failure e.instance_id e.package.id resource failure;
                        publish_resource Lane_addon_resource_events.Release_incomplete e
                          resource (Some (Lifecycle.failure_detail failure)))
               | Error failure ->
                   e.state <- fail_state e failure;
                   log_cleanup_failure e.instance_id e.package.id resource failure;
                   publish_resource Lane_addon_resource_events.Release_incomplete e
                     resource (Some (Lifecycle.failure_detail failure)));
              (match persist m e with Ok () -> () | Error message ->
                e.state <- fail_state e (Lifecycle.Persistence_failed ("cleanup state persistence: " ^ message)));
              wake_dependents m e)
           with
           | () -> ()
           | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
           | exception exn ->
               Log.Misc.error "Lane Add-on cleanup of instance %s raised after its verdict: %s"
                 e.instance_id (Printexc.to_string exn));
          release_detached m e;
          (* A cleanup that is not cancelled writes Detached or Failed before
             it can yield or raise, and only detach_entry writes Detaching. So
             Detaching here means a Detach came after the verdict, while the
             log, the event or the binding write yielded, saw the flag still
             set and started nothing. Its Detaching state is answered by the
             cleanup it asked for, or its wait for a settled state never ends.
             A Detach that came while [release_detached] waited found the flag
             cleared and started its own cleanup; [stop_entry] then starts
             nothing here. *)
          match e.state with
          | Lifecycle.Detaching _ -> stop_entry ~sw ~backend m e
          | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Failed _ | Lifecycle.Detached _ -> ())
let namespace ~instance_id seq output =
  let prefix value = instance_id ^ "/" ^ string_of_int seq ^ "/" ^ value in
  { output with rows = List.map (fun (row : row) -> { row with
      id = prefix row.id; lane_id = instance_id ^ "/" ^ row.lane_id;
      related_ids = List.map prefix row.related_ids }) output.rows }
let add_output_bytes left right =
  if left > Int64.sub Int64.max_int right
  then Error "namespaced observation size overflow"
  else Ok (Int64.add left right)
let namespace_allowance ~instance_id seq output =
  let escaped_bytes value =
    Int64.of_int (String.length (Yojson.Safe.to_string (`String value)) - 2) in
  let lane_prefix = escaped_bytes (instance_id ^ "/") in
  let row_prefix = escaped_bytes (instance_id ^ "/" ^ string_of_int seq ^ "/") in
  List.fold_left (fun total (row : row) ->
    let* total = total in
    let* total = add_output_bytes total lane_prefix in
    let* total = add_output_bytes total row_prefix in
    List.fold_left (fun total _ -> let* total = total in add_output_bytes total row_prefix)
      (Ok total) row.related_ids) (Ok 0L) output.rows
type action_writer = store:Lane_addon_store.t -> instance_id:string -> request_id:string ->
  Yojson.Safe.t -> (unit, string) result
let action_writer_key : action_writer Eio.Fiber.key = Eio.Fiber.create_key ()
let save_action_unlocked m (receipt : Lane_addon_action.receipt) =
  let write = match Eio.Fiber.get action_writer_key with
    | None -> (fun ~store ~instance_id ~request_id json ->
        Lane_addon_store.save_action store ~instance_id ~request_id json)
    | Some write -> write in
  offload (fun () -> write ~store:m.store ~instance_id:receipt.instance_id
    ~request_id:receipt.request_id (Lane_addon_action.to_json receipt))
let save_action m receipt = Eio.Mutex.use_ro m.action_mutex (fun () -> save_action_unlocked m receipt)
(* The receipt after [event], as the table extracted from proofs/lane_action
   decides it, or [None] when the table leaves the receipt as it is. [saved]
   is the state its caller holds as saved: the value a worker keeps for the
   request in hand, the state of a receipt in the queue, or the state a
   reader found in the file. It is not always [receipt.state]:
   [perform_action] keeps provisional receipts in memory. The table sets the
   state alone. Each caller fills detail, executor and result. *)
let move ~saved (receipt : Lane_addon_action.receipt) event =
  Option.map (fun state -> {receipt with Lane_addon_action.state})
    (Lane_action_laws.next saved event)
(* [action_mutex] protects the receipt and its outstanding repair together.
   Detach can release the entry while a write yields. Keep only the receipt
   until a writer confirms it, independently of that worker's lifetime. *)
let remember_action_repair m (receipt : Lane_addon_action.receipt) =
  Hashtbl.replace m.action_repairs (receipt.instance_id, receipt.request_id) receipt
let repair_action_unlocked m ~instance_id ~request_id =
  let key = instance_id, request_id in
  match Hashtbl.find_opt m.action_repairs key with
  | None -> Ok ()
  | Some receipt ->
      let* () = save_action_unlocked m receipt in
      Hashtbl.remove m.action_repairs key;
      Ok ()
let action_settled_observer =
  ref (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
let install_action_settled_observer observer = action_settled_observer := observer
(* Called with no mutex held, after the terminal receipt is on disk. The
   worker's run loop calls it, so an observer that raises must not end the
   worker. *)
let notify_action_settled m (receipt : Lane_addon_action.receipt) =
  try !action_settled_observer ~base_path:m.base_path ~instance_id:receipt.instance_id
    ~request_id:receipt.request_id ~requester:receipt.requester
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Misc.warn "Lane action settled observer failed request=%s: %s"
      receipt.request_id (Printexc.to_string exn)
let finalize_actions m e =
  (* The worker's lifetime owns dispatch. Cleanup never replays work against a
     replacement incarnation. Remaining queued work is known not to have run. *)
  let ended ~saved (receipt : Lane_addon_action.receipt) detail =
    Option.map (fun (moved : Lane_addon_action.receipt) ->
        let detail = match receipt.detail with None -> detail | Some previous -> previous ^ "; " ^ detail in
        {moved with detail = Some detail})
      (move ~saved receipt Lane_action_laws.Owner_gone) in
  (* A worker holds a request from its queued receipt to the save of a
     settled one, and the queue holds queued receipts, so the table has a
     move for each. If it has none the receipt is left as it is. *)
  let unmoved (receipt : Lane_addon_action.receipt) =
    Log.Misc.error "Lane action finalization: the receipt table has no move for request %s; receipt left as it is"
      receipt.request_id in
  let finish receipt = function
    | Ok () -> notify_action_settled m receipt
    | Error message -> Log.Misc.error "Lane action finalization persistence: %s" message in
  (match e.current_action with
   | None -> ()
   | Some current ->
       let settled = Eio.Mutex.use_ro m.action_mutex (fun () ->
         let receipt = match current with
           | Action_publication_failed receipt ->
               (* A reader may already have completed this repair. *)
               Some receipt
           | Action_in_progress {receipt; saved} ->
               let detail = match saved with
                 | Lane_addon_action.Queued -> "worker lifetime ended before dispatch"
                 | Lane_addon_action.Running | Lane_addon_action.Confirmed
                 | Lane_addon_action.Failed_before_effect | Lane_addon_action.Outcome_unknown ->
                     "worker lifetime ended before a durable action result; no automatic retry" in
               (match ended ~saved receipt detail with
                | Some interrupted -> remember_action_repair m interrupted; Some interrupted
                | None -> unmoved receipt; None) in
         Option.map (fun (receipt : Lane_addon_action.receipt) ->
           receipt, repair_action_unlocked m ~instance_id:receipt.instance_id ~request_id:receipt.request_id)
           receipt) in
       e.current_action <- None;
       Option.iter (fun (receipt, written) -> finish receipt written) settled);
  Queue.iter (fun queued ->
    match ended ~saved:queued.receipt.state queued.receipt "worker lifetime ended while request was queued" with
    | Some receipt -> finish receipt (save_action m receipt)
    | None -> unmoved queued.receipt) e.action_queue;
  Queue.clear e.action_queue
type observation_writer = store:Lane_addon_store.t -> instance_id:string -> seq:int ->
  sources:Yojson.Safe.t -> output -> (unit, Lane_addon_store.observation_write_error) result
let observation_writer_key : observation_writer Eio.Fiber.key = Eio.Fiber.create_key ()
(* [output] as the instance's observation [seq], and the [ports] whose rows it
   changes. The committed observation is [committed], of [committed_seq]. *)
let named_observation ~instance_id ~max_bytes ~ports ~committed_seq ~committed ~seq output =
  (* The declared observation envelope also bounds the host representation:
     package-controlled relation lists cannot manufacture extra retained
     capacity. The allowance is never negative, so this one check also covers
     the package's own bytes. *)
  let* allowance = namespace_allowance ~instance_id seq output in
  let* namespaced_bytes = add_output_bytes
    (Int64.of_int (String.length (Yojson.Safe.to_string (output_to_json output)))) allowance in
  let* () =
    if namespaced_bytes <= Int64.of_int max_bytes
    then Ok () else Error "namespaced observation exceeds the declared host observation envelope" in
  (* Judged against the committed observation, which the write that follows does
     not move. A row id carries its observation's sequence, so the new rows
     take the committed sequence to be compared. *)
  let changed = match ports with
    | [] -> []
    | _ :: _ ->
        changed_outputs ~instance_id ports ~committed
          ~next:(namespace ~instance_id committed_seq output).rows in
  Ok (changed, namespace ~instance_id seq output)
let commit_output ?(refresh_dependents = true) m e ~sources output =
  (* A held observation is committed before another is written, so at most
     one is held and the next sequence follows the committed one. *)
  let* () = match e.held with None -> Ok () | Some _ -> persist m e in
  let seq = e.seq + 1 in
  let instance_id = e.instance_id in
  let write = match Eio.Fiber.get observation_writer_key with
    | Some write -> write
    | None -> (fun ~store ~instance_id ~seq ~sources output ->
        Lane_addon_store.append_observation store ~instance_id ~seq ~sources output) in
  (* Only the entry's own loop commits rows, so [e.seq] and [e.output] stay
     what they are here until this commit is written. A loop cancelled while its
     answer is named, or during the write below, never publishes it. *)
  let* changed, output =
    let committed_seq = e.seq and committed = e.output.rows in
    let max_bytes = Lane_addon_types.max_reply_bytes e.package in
    let ports = match e.configuration with None -> [] | Some _ -> observed_outputs e in
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      named_observation ~instance_id ~max_bytes ~ports ~committed_seq ~committed ~seq output) in
  let published = offload (fun () -> write ~store:m.store ~instance_id ~seq ~sources output) in
  (* A renamed file reserves its sequence: it is held, never rewritten, and
     published by the binding write that names it. *)
  let hold settle =
    e.held <- Some {sequence = seq; rows_output = output; changed_ports = changed;
                    refresh_dependents; settle} in
  match published with
  | Ok () ->
    (* Commit and the chosen wakes are one step. Preserve a newer state,
       such as a failure that arrived during the binding write. *)
    let held_from = e.state in
    hold (fun current -> if current = held_from then Lifecycle.Attached else current);
    persist m e
  | Error (Lane_addon_store.Observation_rejected detail) -> Error detail
  | Error (Lane_addon_store.Publication_failed {failure;verification_error}) ->
    let cause=Lane_addon_store.observation_write_error_to_string
      (Lane_addon_store.Publication_failed {failure;verification_error}) in
    let detail = match failure.Fs_compat.stage with
      | Fs_compat.Before_rename -> cause
      | Fs_compat.After_rename -> "observation published with unconfirmed durability: " ^ cause in
    let saved = match failure.stage with
      | Fs_compat.Before_rename -> Ok ()
      | Fs_compat.After_rename ->
        hold (fun current -> failed_state current (Lifecycle.Persistence_failed detail));
        persist m e in
    if refresh_dependents then wake_dependents m e;
    (match failure.exception_ with
     | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
     | _ -> match saved with
       | Ok () -> Error detail
       | Error error -> Error (detail ^ "; binding persistence: " ^ error))
let perform_action m e (c : connection) ({receipt = queued; host_action; take_turn} as request : queued_action) =
  let hold ~saved receipt = e.current_action <- Some (Action_in_progress {receipt; saved}) in
  (* [admit_action] saved this receipt before it queued it. *)
  hold ~saved:queued.state queued;
  (* The saved state at each place below has a move for its event. A refusal
     ends the worker before the next step, the call to the worker included,
     and [finalize_actions] then settles the request the worker holds. *)
  let after ~saved place event (receipt : Lane_addon_action.receipt) =
    match move ~saved receipt event with
    | Some receipt -> receipt
    | None -> raise (Action_move_refused (Printf.sprintf
        "request %s: the receipt table has no move at %s" receipt.request_id place)) in
  let settle_unasked place event detail =
    let receipt = {(after ~saved:queued.state place event queued) with detail = Some detail} in
    match save_action m receipt with
    | Ok () -> e.current_action <- None; notify_action_settled m receipt
    | Error error -> raise (Action_persistence_failed error) in
  let executor = match host_action with None -> Some c.resource | Some _ -> None in
  let running = {(after ~saved:queued.state "the dispatch record"
    Lane_action_laws.Dispatch_recorded queued) with executor} in
  (* The start is held as saved before the turn is over. The end of a turn can
     yield, and a stop at that moment has to find a request that started. *)
  let record_start () =
    let* () = save_action m running in
    hold ~saved:running.state running;
    Ok () in
  match take_turn record_start with
  | Ledger_busy ->
      (* It waits behind the others, and the loop comes back to it. *)
      e.current_action <- None;
      Queue.add request e.action_queue
  | Taken_back ->
      settle_unasked "a withdrawn request" Lane_action_laws.Withdrawn
        "the schedule no longer owes this action; the worker was not asked"
  | Start_recorded (Error message) ->
      settle_unasked "a failed dispatch record" Lane_action_laws.Dispatch_record_failed
        ("dispatch record could not be persisted: " ^ message)
  | Start_recorded (Ok ()) ->
      (* From here to the last save the file says [running.state], whatever
         the receipt in hand says. *)
      let hold_ahead receipt = hold ~saved:running.state receipt in
      let unkept place receipt =
        after ~saved:running.state place Lane_action_laws.Result_not_kept receipt in
      let result = try
        match host_action with
        | None ->
            let arguments = Lane_addon_action.arguments ~instance_id:e.instance_id
              ~request_id:running.request_id ~action:running.action in
            Result.map (fun answer -> answer, None) (c.act ~arguments)
        | Some host ->
            let answer, detail = host.perform ~max_reply_bytes:(Lane_addon_types.max_reply_bytes e.package) in
            Ok (answer, Some detail)
      with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn) in
      let finished = match result with
        | Error message -> {(unkept "a missing package result" running) with
            detail = Some ("dispatched action has no valid package result: " ^ message)}
        | Ok (package_result, host_detail) ->
            (* Held in memory only. Its state is the one to write if the
               result is not kept. *)
            let received = {(unkept "a received package result" running) with
              result = Some package_result.result;
              detail = Some "package result received; evidence and receipt durability not yet established"} in
            (* Filesystem publication can fail after rename. Preserve the
               received payload before either evidence or receipt writes yield. *)
            hold_ahead received;
            let sources = `Assoc ["kind", `String "lane_action";
              "request", Lane_addon_action.to_json running;
              "package_status", Lane_action_wire.status_json package_result.Lane_addon_action.status] in
            (* A receipt alone never advances the observation sequence.
               An actual packet with empty rows does. *)
            let evidence = match host_action, package_result.output with
              | None, Some output -> commit_output m e ~sources output
              | Some _, _ | None, None -> Ok () in
            (match evidence with
             | Error message -> {(unkept "uncommitted evidence" received) with
                 detail = Some ("package returned a result but its evidence was not committed: " ^ message)}
             | Ok () ->
                 let detail = match host_detail, package_result.output with
                   | Some detail, _ -> detail
                   | None, None -> "package outcome recorded without a new observation"
                   | None, Some _ -> "outcome reported by the package; interpret its result and retained evidence" in
                 {(after ~saved:running.state "a kept package result"
                     (Lane_action_laws.Package_answered package_result.status) received) with
                   detail = Some detail}) in
      hold_ahead finished;
      (* Asked before the save, so that a refusal cannot replace an exception
         the save raises. *)
      let not_kept = unkept "a failed result save" finished in
      let uncertain message =
        let detail = match finished.detail with
          | None -> "action result persistence failed: " ^ message
          | Some previous -> previous ^ "; action result persistence failed: " ^ message in
        let receipt = {not_kept with detail = Some detail} in
        remember_action_repair m receipt;
        e.current_action <- Some (Action_publication_failed receipt) in
      (* Publish the save outcome to readers before releasing their serializer.
         A post-rename fsync error must not expose its visible terminal JSON as
         a confirmed result while failure handling yields to other fibers. *)
      let saved = Eio.Mutex.use_ro m.action_mutex (fun () ->
        match save_action_unlocked m finished with
        | Ok () -> e.current_action <- None; Ok ()
        | Error message -> uncertain message; Error message
        | exception exn ->
            let backtrace = Printexc.get_raw_backtrace () in
            uncertain (Printexc.to_string exn);
            Printexc.raise_with_backtrace exn backtrace) in
      (match saved with
       | Ok () -> notify_action_settled m finished
       | Error message -> raise (Action_persistence_failed ("action result persistence: " ^ message)))

(* Only an operator-owned TOML declaration may hold record grants. *)
let operator_owned ~configuration ~source_access = match configuration, source_access with
  | Some _, Lane_addon_sources.Operator_configuration -> true
  | Some _, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) | None, _ -> false

let storage_identity (e : entry) =
  match e.configuration with
  | Some owner when e.package.shared_storage && e.running && e.started && not e.stopping
      && e.visibility = Operator_only && e.source_access = Lane_addon_sources.Operator_configuration ->
      Some Keeper_storage.{installation_id=owner.id; worker_revision=owner.revision}
  | Some _ | None -> None

let host_issue_kind = function
  | Listing_failed _ -> "listing_failed"
  | Listing_refused _ -> "listing_refused"
  | Relisted_delivered_request _ -> "relisted_delivered_request"
  | Result_delivery_failed _ -> "result_delivery_failed"
  | Exact_record_failed _ -> "exact_record_failed"
  | Ask_record_failed _ -> "ask_record_failed"
  | No_exact_runner -> "no_exact_runner"
  | No_web_search_runner -> "no_web_search_runner"

let host_issue_to_json issue =
  let fields = match issue with
    | Listing_failed detail | Listing_refused detail -> ["detail", `String detail]
    | Relisted_delivered_request request_id -> ["request_id", `String request_id]
    | Result_delivery_failed {request_id; detail}
    | Exact_record_failed {request_id; detail}
    | Ask_record_failed {request_id; detail} -> ["request_id", `String request_id; "detail", `String detail]
    | No_exact_runner | No_web_search_runner -> [] in
  `Assoc (("kind", `String (host_issue_kind issue)) :: fields)

(* A refused listing repeats on every cycle, so a line is written when the kind
   of issue changes, not once a cycle. The detail can quote what the worker
   sent, so the line names only the kind; Inspect shows the detail. *)
let log_host_issue_change (e : entry) ~previous ~current =
  let emit level ~outcome text =
    Log.LaneAddon.emit level
      ~details:(`Assoc [
        "event", `String "host_requests";
        "outcome", `String outcome;
        "installation_id", installation_field e.configuration;
        "instance_id", `String e.instance_id;
        "package_id", `String e.package.id;
        "run_id", `String e.run_id ])
      (Printf.sprintf "%s instance %s: %s" e.package.id e.instance_id text) in
  match Option.map host_issue_kind previous, Option.map host_issue_kind current with
  | None, None -> ()
  | Some before, Some kind when String.equal before kind -> ()
  | (None | Some _), Some kind ->
      emit Log.Warn ~outcome:kind ("its requests to MASC are not all handled: " ^ kind)
  | Some before, None -> emit Log.Info ~outcome:"handled" ("its requests to MASC are handled again after " ^ before)

let host_wait_reason_json = function
  | Awaiting_operator -> `Assoc ["reason", `String "awaiting_operator"]
  | Source_unavailable detail ->
      `Assoc ["reason", `String "source_unavailable"; "detail", `String detail]
  | Exact_waiting exact -> Lane_addon_exact.not_final_to_json exact.reason

let host_status_json status =
  `Assoc ["cycles", `Int status.cycles;
    "waiting", `List (List.map (fun (request_id, reason) ->
      `Assoc ["request_id", `String request_id; "reason", host_wait_reason_json reason]) status.waiting);
    "issue", Option.fold ~none:`Null ~some:host_issue_to_json status.issue]

let record_resolved_host_ask e ask_id =
  e.host_cycle_resolved_asks <-
    Option.map (String_set.add ask_id) e.host_cycle_resolved_asks;
  let waiting = List.filter (function
    | request_id, Awaiting_operator -> not (String.equal request_id ask_id)
    | _, (Source_unavailable _ | Exact_waiting _) -> true) e.host_status.waiting in
  e.host_status <- { e.host_status with waiting }

(* One cycle (RFC operator-quiz §4.4): list, deliver what is final or try each
   request once, list again until a listing delivers nothing. *)
(* What one try of a request gives: a final result body to deliver, or the
   reason it waits for the next event. *)
type host_attempt =
  | Deliver of Yojson.Safe.t
  | Restore of Yojson.Safe.t
  | Wait of host_wait_reason

(* How one request of a listing ended. [run_host_cycle] reads these in the
   order the walk reached the requests, so the status it writes does not
   depend on which exact call ended first. *)
type request_end =
  | Request_delivered
  | Request_waiting of { request_id : string; reason : host_wait_reason }
  | Request_failed of host_issue

(* Results of an ended exact attempt that are not an Exact outcome: the
   instance retired while the call ran, the host could not keep its record,
   or the attempt raised. *)
let exact_attempt_stopped = "stopped"
let exact_attempt_record_failed = "record_failed"
let exact_attempt_raised = "raised"
(* What the line shows for an output the package does not declare. A declared
   name is a-z, 0-9 and _ (Lane_addon_manifest), so this is never one. *)
let exact_attempt_undeclared_output = "-"

(* Per-cycle pass and page bounds in [run_host_cycle] so an endless chain of
   newly-emitted requests or an unbounded paged listing yields back to the
   instance actor loop for [action_queue], [observe], and [host_status]
   updates. When forward progress (at least one delivery) occurred and more
   work remains, [wake_host] schedules the next bounded cycle. *)
let max_host_cycle_passes = 64
let max_host_cycle_pages = 64

let run_host_cycle m e (port : host_port) =
  (* A cycle can read an open ask before the operator answers and settle after
     that answer. Remember terminal asks until this cycle publishes its view. *)
  e.host_cycle_resolved_asks <- Some String_set.empty;
  Fun.protect ~finally:(fun () -> e.host_cycle_resolved_asks <- None) @@ fun () ->
  let delivered = Hashtbl.create 8 and tried = Hashtbl.create 8 in
  (* Each ended request with the position the walk reached it at, counted
     across the listings of this cycle. *)
  let ends = ref [] and reached = ref 0 in
  let check_live () = if e.stopping then raise Host_cycle_stopped in
  let current_owner () : Lane_addon_host_delivery.owner = {
    holder=(match e.package.state_storage with
      | Persistent -> Lane_addon_host_delivery.Installation (installation_id e)
      | Ephemeral -> Lane_addon_host_delivery.Instance e.instance_id);
    (* Sorted as the declaration's revision is: reordering [binding] keys
       leaves the declaration as it was. *)
    authority=Yojson.Safe.sort (`Assoc [
      "configuration", Option.fold ~none:`Null ~some:configuration_owner_json e.configuration;
      "source_access", Lane_addon_sources.access_to_json e.source_access; "binding", e.binding]);
  } in
  let owner = current_owner () in
  let not_allowed reason = Deliver (`Assoc ["status", `String "not_allowed"; "reason", `String reason]) in
  (* The asker is the installation: a declaration that declares [world.asks]. *)
  let asker = match e.package.operator_asks, e.configuration with
    | false, _ -> Error "the package manifest does not declare [world.asks] operator = true"
    | true, None -> Error "a manual Attach has no installation to ask from"
    | true, Some owner -> Ok owner.id in
  let read_answer = function
    | Lane_addon_records.Page body -> Ok (Deliver body)
    | Lane_addon_records.Not_allowed reason -> Ok (not_allowed reason)
    | Lane_addon_records.Unavailable detail ->
        Ok (Wait (Source_unavailable detail)) in
  let produce ~running_at_start = function
    | Lane_addon_host_request.Exact_output exact ->
        let attempt = match e.configuration, !exact_runner with
          | None, _ ->
              (* A manual Attach has no declaration id, so it owns no add-on lane. *)
              Ok (Lane_addon_exact.Not_final (Lane_addon_exact.Lane_unavailable Lane_addon_exact.Lane_unconfigured))
          | Some _, None -> Error No_exact_runner
          | Some owner, Some (runner, authorize_request) ->
             (* One line per ended attempt (RFC host-cycle-runs-exact-requests-
                side-by-side 3.6): hourly throughput, time per request and
                overlap are counted from it. It carries no request body. *)
             let stopwatch = Monotonic_deadline.start () in
             (* The output name comes from the worker and can be any text, so
                the line carries it only when the package declares it. *)
             let output =
               match List.find_opt
                 (fun (declared : Lane_addon_types.exact_output) -> String.equal declared.name exact.output)
                 e.package.exact_outputs with
               | Some declared -> declared.name
               | None -> exact_attempt_undeclared_output in
             let ended result =
               Log.Misc.info
                 "Lane Add-on exact attempt ended installation=%s output=%s result=%s elapsed_ms=%.0f running_at_start=%d"
                 owner.id output result
                 (Monotonic_deadline.elapsed_ms stopwatch) running_at_start in
             let result =
               try Eio.Cancel.sub (fun cancellation ->
                 Hashtbl.replace e.cancel_exact exact.request_id (Eio.Cancel.cancel cancellation);
                 (* The entry leaves the table inside this context: cancelling a
                    finished context raises. *)
                 Fun.protect ~finally:(fun () -> Hashtbl.remove e.cancel_exact exact.request_id) (fun () ->
                   check_live ();
                   Lane_addon_exact.run ~store:m.store ~declaration_id:owner.id ~package:e.package
                     ~runner ~authorize_request exact))
               with
               | Eio.Cancel.Cancelled Worker_detached ->
                 (* Consume only retirement of this exact call. Worker/root
                    cancellation must still propagate through this boundary,
                    and so must the cancellation a sibling call's
                    [Host_cycle_stopped] brings. The line is written first, so
                    every retired call has one. *)
                 ended exact_attempt_stopped;
                 Eio.Fiber.check ();
                 raise Host_cycle_stopped
               | Host_cycle_stopped as stopped ->
                 (* The instance retired before the call was entered. *)
                 ended exact_attempt_stopped;
                 raise stopped
               | Eio.Cancel.Cancelled _ as cancelled ->
                 (* The worker or the server is going away. No line is written. *)
                 raise cancelled
               | exn ->
                 let backtrace = Printexc.get_raw_backtrace () in
                 ended exact_attempt_raised;
                 Printexc.raise_with_backtrace exn backtrace in
             ended (match result with
               | Ok (Lane_addon_exact.Final final) -> Lane_addon_exact.final_status final
               | Ok (Lane_addon_exact.Not_final reason) -> Lane_addon_exact.not_final_reason reason
               | Error (_ : string) -> exact_attempt_record_failed);
             result
              |> Result.map_error (fun detail ->
                Exact_record_failed {request_id = exact.Lane_addon_exact.request_id; detail}) in
        Result.map (function
          | Lane_addon_exact.Final final -> Deliver (Lane_addon_exact.final_to_json final)
          | Lane_addon_exact.Not_final reason ->
              Wait (Exact_waiting {request_id=exact.request_id;output=exact.output;reason})) attempt
    | Lane_addon_host_request.Read_records {request_id; source_id; start} ->
        (match Lane_addon_records.grants ~operator_owned:(operator_owned ~configuration:e.configuration
            ~source_access:e.source_access) e.binding with
         | Error reason -> Ok (not_allowed reason)
         | Ok grants ->
             let measure result = String.length (Yojson.Safe.to_string
               (Lane_addon_host_request.result_arguments ~request_id ~result)) in
             read_answer (Lane_addon_records.read_records ~base_path:m.base_path ~store:m.store ~grants
               ~github:!github_reader ~measure
               ~max_bytes:(Lane_addon_types.max_reply_bytes e.package) ~source_id ~start))
    | Lane_addon_host_request.Ask {request_id; questions; context} ->
        (match asker with
         | Error reason -> Ok (not_allowed reason)
         | Ok declaration_id ->
             match Lane_addon_asks.ask ~ask_id:request_id ~declaration_id ~title:e.package.title ~questions
                 ?context ~asked_at:(Time_compat.now ()) () with
             | Error reason -> Ok (not_allowed reason)
             | Ok asked ->
                 let failed detail = Ask_record_failed {request_id; detail} in
                 let* recorded = offload (fun () -> Lane_addon_asks.record m.store asked) |> Result.map_error failed in
                 match recorded with
                 | Lane_addon_asks.Id_reused -> Ok (Deliver (`Assoc ["status", `String "request_id_reused"]))
                 | Lane_addon_asks.Recorded | Lane_addon_asks.Already_recorded ->
                     let* rows = offload (fun () -> Lane_addon_asks.rows m.store ~declaration_id)
                       |> Result.map_error failed in
                     (* The answer is delivered only once the operator answered or
                        the package withdrew (RFC operator-quiz §4.4). *)
                     match List.assoc_opt request_id rows with
                     | None -> Error (failed "the recorded question has no row")
                     | Some (_, Keeper_ask.Open) ->
                         Ok (Wait Awaiting_operator)
                     | Some (_, Keeper_ask.Answered_by {answers; responder; answered_at}) ->
                         Ok (Deliver (`Assoc ["status", `String "answered";
                           "answers", `List (List.map Keeper_ask.answer_to_json answers);
                           "responder", Keeper_ask.responder_to_json responder;
                           "answered_at", `Float answered_at]))
                     | Some (_, Keeper_ask.Withdrawn_because {reason; withdrawn_at}) ->
                         Ok (Deliver (`Assoc ["status", `String "withdrawn"; "reason", `String reason;
                           "withdrawn_at", `Float withdrawn_at])))
    | Lane_addon_host_request.Withdraw_ask {request_id; ask_id; reason} ->
        (match asker with
         | Error reason -> Ok (not_allowed reason)
         | Ok declaration_id ->
             let* outcome = offload (fun () ->
                 Lane_addon_asks.withdraw m.store ~declaration_id ~ask_id ~reason ~now:(Time_compat.now ()))
               |> Result.map_error (fun detail -> Ask_record_failed {request_id; detail}) in
             match outcome with
             | Lane_addon_asks.Withdrawn | Lane_addon_asks.Was_withdrawn ->
                 record_resolved_host_ask e ask_id;
                 Ok (Deliver (`Assoc ["status", `String "withdrawn"]))
             | Lane_addon_asks.Was_answered ->
                 record_resolved_host_ask e ask_id;
                 Ok (Deliver (`Assoc ["status", `String "already_answered"]))
             | Lane_addon_asks.Not_asked -> Ok (not_allowed ("the package asked no question " ^ ask_id)))
    | Lane_addon_host_request.Read_file {request_id = _; source_id; commit; path} ->
        (match Lane_addon_records.grants ~operator_owned:(operator_owned ~configuration:e.configuration
            ~source_access:e.source_access) e.binding with
         | Error reason -> Ok (not_allowed reason)
         | Ok grants ->
             read_answer (Lane_addon_records.read_file ~base_path:m.base_path ~store:m.store ~grants
               ~source_id ~commit ~path))
    | Lane_addon_host_request.Storage request ->
        (match storage_identity e with
         | None -> Ok (not_allowed "shared storage requires an operator installation with world.shared_storage")
         | Some lane ->
             let request_id = Lane_addon_storage.request_id request in
             let fits result =
               let arguments = Lane_addon_host_request.result_arguments ~request_id ~result in
               Lane_addon_host_delivery.arguments_bytes arguments <= Lane_addon_types.max_reply_bytes e.package
             in
             Ok (Deliver (Lane_addon_storage.perform ~base_path:m.base_path ~lane ~fits request)))
    | Lane_addon_host_request.Read_result {request_id; original_request_id; source_id; sha256; offset} ->
        (match offload (fun () -> Lane_addon_host_delivery.read ~store:m.store ~owner ~request_id
            ~original_request_id ~source_id ~sha256 ~offset ~max_bytes:(Lane_addon_types.max_reply_bytes e.package)) with
         | Ok body -> Ok (Deliver body)
         | Error (Lane_addon_host_delivery.Refused reason) -> Ok (not_allowed reason)
         | Error (Storage_failed detail) -> Error (Result_delivery_failed {request_id; detail}))
    | Lane_addon_host_request.Web_search {request_id = _; query; limit} ->
        (match e.package.web_search, !web_search_runner with
         | false, _ ->
             Ok (not_allowed "the package manifest does not declare [world] web_search = true")
         | true, None -> Error No_web_search_runner
         | true, Some run ->
             (match run ~access:e.source_access ~query ~limit with
              | Ok envelope ->
                  Ok (Deliver (Lane_addon_search_result.result_to_json envelope))
              | Error detail ->
                  Ok (not_allowed ("host web search failed: " ^ detail)))) in
  let try_request ~running_at_start request =
    let request_id = Lane_addon_host_request.request_id request in
    let* retained = offload (fun () -> Lane_addon_host_delivery.restore ~store:m.store ~owner ~request
        ~max_bytes:(Lane_addon_types.max_reply_bytes e.package))
      |> Result.map_error (function
        | Lane_addon_host_delivery.Refused detail | Storage_failed detail -> Result_delivery_failed {request_id; detail}) in
    check_live ();
    match retained with Some arguments -> Ok (Restore arguments) | None -> produce ~running_at_start request in
  let deliver_arguments request arguments =
    let request_id=Lane_addon_host_request.request_id request in
    let* () = if e.stopping || (current_owner ()).authority <> owner.authority then
        Error (Result_delivery_failed {request_id; detail="installation authority changed before result delivery"})
      else Ok () in
    let* answer = port.deliver ~arguments
      |> Result.map_error (fun detail -> Result_delivery_failed {request_id; detail}) in
    let* accepted=Lane_addon_host_request.accepted_of_json answer
      |> Result.map_error (fun detail -> Result_delivery_failed {request_id; detail}) in
    if accepted && not e.stopping && (current_owner ()).authority=owner.authority then (match request with
      | Lane_addon_host_request.Exact_output _ ->
        (* The worker has committed its result and released the RPC lock.
           Only signal here. The instance owner remains the sole writer. *)
        host_event e Host_progress.Accepted;
        publish_owner_event ~root:(Lane_addon_store.root m.store) ~package_id:e.package.id
          (Exact_result_delivered {installation_id=installation_id e;instance_id=e.instance_id;request_id})
      | Lane_addon_host_request.Read_records _ | Read_file _ | Read_result _ | Ask _
      | Lane_addon_host_request.Withdraw_ask _ | Lane_addon_host_request.Web_search _ | Storage _ -> ());
    Ok () in
  (* The package's [max_reply_bytes] bounds the arguments object sent to the
     worker. Its JSON-RPC envelope is outside that bound. *)
  let deliver request result =
    let request_id = Lane_addon_host_request.request_id request in
    let* arguments = offload (fun () -> Lane_addon_host_delivery.arguments ~store:m.store ~owner ~request
        ~max_bytes:(Lane_addon_types.max_reply_bytes e.package) ~result)
      |> Result.map_error (function
        | Lane_addon_host_delivery.Refused detail | Storage_failed detail -> Result_delivery_failed {request_id; detail}) in
    deliver_arguments request arguments in
  (* One request from its retained result or its work to its delivery. *)
  let run_request ~position request ~running_at_start =
    let request_id = Lane_addon_host_request.request_id request in
    let settled request_end =
      (match request_end with
       | Request_delivered -> Hashtbl.replace delivered request_id ()
       | Request_waiting _ | Request_failed _ ->
           (* Tried at most once per cycle, so it cannot keep a cycle running. *)
           Hashtbl.replace tried request_id ());
      ends := (position, request_end) :: !ends;
      Ok () in
    let attempted =
      let* attempt = try_request ~running_at_start request in
      match attempt with
      | Restore arguments ->
          Result.map (fun () -> Request_delivered) (deliver_arguments request arguments)
      | Deliver result ->
          Result.map (fun () -> Request_delivered) (deliver request result)
      | Wait reason -> Ok (Request_waiting {request_id; reason}) in
    match attempted with
    | Ok request_end -> settled request_end
    | Error ((Exact_record_failed _ | Ask_record_failed _ | Result_delivery_failed _) as issue) ->
        (* Preserve the failure without delivering a fabricated terminal or
           retrying it in this cycle. Other original requests remain independent. *)
        settled (Request_failed issue)
    | Error ((Listing_failed _ | Listing_refused _ | Relisted_delivered_request _
            | No_exact_runner | No_web_search_runner) as issue) ->
        Error issue in
  let step request =
    check_live ();
    let request_id = Lane_addon_host_request.request_id request in
    let position = !reached in
    incr reached;
    if Hashtbl.mem delivered request_id then Lane_addon_host_walk.Halt (Relisted_delivered_request request_id)
    else if Hashtbl.mem tried request_id then Lane_addon_host_walk.Skip
    else match request with
      | Lane_addon_host_request.Exact_output _ ->
          Lane_addon_host_walk.Beside (run_request ~position request)
      | Lane_addon_host_request.Read_records _ | Read_file _ | Read_result _ | Ask _
      | Lane_addon_host_request.Withdraw_ask _ | Lane_addon_host_request.Web_search _ | Storage _ ->
          Lane_addon_host_walk.Here (run_request ~position request) in
  let more_work = ref false in
  let rec pass ~pass_num =
    check_live ();
    (* One listing is what the worker answers in the package's
       host_request_listing. A Pages worker is read one page at a time, as the
       walk reaches each. Every page lists ids above the last id of the page
       before it, so the listing starts no request twice; an empty page ends
       it. *)
    let read ~after =
      check_live ();
      port.list_requests ~after |> Result.map_error (fun detail -> Listing_failed detail) in
    let refused result = Result.map_error (fun detail -> Listing_refused detail) result in
    let pages_read = ref 0 in
    let rec page ~after =
      let* answer = read ~after in
      let* requests = Lane_addon_host_request.page_of_json ~after answer |> refused in
      Ok (match requests with
        | [] -> Lane_addon_host_walk.Done
        | first :: rest ->
            incr pages_read;
            let last = List.fold_left (fun _ request -> request) first rest in
            Lane_addon_host_walk.Page (first, rest, fun () ->
              if !pages_read >= max_host_cycle_pages then (
                more_work := true;
                Ok Lane_addon_host_walk.Done)
              else page ~after:(Some (Lane_addon_host_request.request_id last)))) in
    let* listing = match e.package.host_request_listing with
      | Lane_addon_types.Pages -> page ~after:None
      | Lane_addon_types.One_answer ->
          let* answer = read ~after:None in
          let* requests = Lane_addon_host_request.listing_of_json answer |> refused in
          Ok (match requests with
            | [] -> Lane_addon_host_walk.Done
            | first :: rest -> Lane_addon_host_walk.Page (first, rest, fun () -> Ok Lane_addon_host_walk.Done)) in
    let delivered_before = Hashtbl.length delivered in
    (* The pass keeps the count it started with (RFC 3.2). *)
    match Lane_addon_host_walk.walk ~max_in_flight:e.max_exact_in_flight
        ~propagates:(function Host_cycle_stopped -> true | _ -> false) ~step listing with
    | Some issue -> Error issue
    | None ->
        if !more_work then Ok ()
        else if Hashtbl.length delivered > delivered_before then
          if pass_num >= max_host_cycle_passes then (
            more_work := true;
            Ok ())
          else pass ~pass_num:(pass_num + 1)
        else Ok () in
  let outcome = try pass ~pass_num:1 with Host_cycle_stopped -> Ok () in
  let in_order = List.sort (fun (left, _) (right, _) -> Int.compare left right) !ends |> List.map snd in
  let resolved_asks = Option.value e.host_cycle_resolved_asks ~default:String_set.empty in
  let waiting = List.filter_map (function
    | Request_waiting {request_id; reason} ->
      (match reason with
       | Awaiting_operator when String_set.mem request_id resolved_asks -> None
       | Awaiting_operator | Source_unavailable _ | Exact_waiting _ ->
         Some (request_id, reason))
    | Request_delivered | Request_failed _ -> None) in_order in
  let exact_waiting = List.filter_map (function
    | _, Exact_waiting exact -> Some exact
    | _, (Awaiting_operator | Source_unavailable _) -> None) waiting in
  let request_issue = List.find_map (function
    | Request_failed issue -> Some issue
    | Request_delivered | Request_waiting _ -> None) in_order in
  let previous = e.host_status.issue in
  let current = match outcome with Ok () -> request_issue | Error issue -> Some issue in
  e.host_status <- { cycles = e.host_status.cycles + 1; waiting; exact_waiting;
    observed_at = Some (Time_compat.now ()); issue = current };
  log_host_issue_change e ~previous ~current;
  if !more_work && Result.is_ok outcome && not e.stopping then
    if Hashtbl.length delivered > 0 then wake_host e
    else
      Log.Misc.warn
        "Lane Add-on instance %s (package %s): host cycle reached %d-page limit with no delivered requests; waiting for next host event"
        e.instance_id e.package.id max_host_cycle_pages

let observing m e =
  let recovering = match e.state with Lifecycle.Failed _ -> true
    | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ -> false in
  e.state <- Lifecycle.Observing;
  if recovering then notify_exports m e

(* An incarnation is live in this process while it has an entry or a cleanup
   in progress. A container of any other incarnation of the same installation
   was left by a process that died, which is the only server on this base path. *)
let is_live_instance m id = Hashtbl.mem m.entries id || Hashtbl.mem m.recovering id

let run ~sw ~read_browser_document backend m e =
  fork_isolated ~sw (fun () ->
    let work () = try
      Eio.Switch.run (fun worker_sw ->
        e.cancel_worker <- Some (fun () -> Eio.Switch.fail worker_sw Worker_detached);
        let installation_id = installation_name e in
        let export_owner =
          Lane_addon_tool_export.create_owner ~installation_id ~instance_id:e.instance_id in
        let on_authority authority =
          e.authority <- Some authority;
          persist m e in
        let created c = e.connection <- Some {export_owner;worker=c};
          e.resolved_image <- c.resolved_image;
          publish_resource Lane_addon_resource_events.Acquired e (Some c.resource) None;
          (match persist m e with Ok () -> () | Error message ->
            retire_admission e;
            e.state <- fail_state e (Lifecycle.Persistence_failed message));
          if e.stopping then stop_entry ~sw ~backend m e in
        let started = let* state_owner = state_owner_for_entry m e
            |> Result.map_error (fun message -> Lifecycle.Worker_failed message) in
          backend.start ~state_owner ~sw:worker_sw ~instance_id:e.instance_id
            ~installation_id
            ~package:e.package ~binding:e.binding ~on_authority
            ~is_live_instance:(is_live_instance m) ~on_created:created in
        match started with
        | Error failure ->
            publish_resource Lane_addon_resource_events.Acquire_failed e
              (Option.map (fun c -> c.worker.resource) e.connection) (Some (Lifecycle.failure_detail failure));
            if e.stopping then (
              match e.connection with None -> e.state <- fail_state e failure
              | Some _ -> stop_entry ~sw ~backend m e)
            else (
              log_not_started e failure;
              failed m e failure)
        | Ok c ->
            let export_owner =
              match e.configuration, e.visibility, e.source_access with
              | Some owner, Shared, Lane_addon_sources.Operator_configuration ->
                  Lane_addon_tool_export.configured_owner ~owner:export_owner
                    ~observation_effect:c.observation_effect ~installation_id:owner.id
                    ~run_id:e.run_id ~source_path:owner.source_path ~package:e.package ~binding:e.binding
              | None, _, _ | Some _, (Operator_only | Keeper_only _), _
              | Some _, Shared, (Lane_addon_sources.Keeper _ | Unauthenticated) -> export_owner in
            e.connection <- Some {export_owner;worker=c}; e.started <- true;
            Eio.Condition.broadcast e.changed;
            notify_exports m e;
            (* Every stop this runtime asks for marks the entry stopping before
               the worker is told. A process that ends without that request
               cannot serve again, so the entry turns failed and stopping. Its
               owner retires it as it retires a failed start: a declaration on
               the next configuration pass, which then starts a new instance,
               and an instance attached without one on the operator's Detach. *)
            fork_isolated ~sw:worker_sw (fun () ->
              let ended = c.await_exit () in
              if not e.stopping then (
                let cause = Lifecycle.Worker_failed ("worker process ended on its own: " ^ ended) in
                Log.Misc.warn "Lane Add-on instance %s (package %s): %s" e.instance_id e.package.id
                  (Lifecycle.failure_to_string cause);
                retire_admission e;
                e.state <- fail_state e cause;
                Eio.Condition.broadcast e.changed;
                notify_exports m e;
                (match persist m e with Ok () -> wake_dependents m e | Error detail ->
                  Log.Misc.error "Lane Add-on instance %s exit state persistence: %s" e.instance_id detail)));
            (match c.host, e.configuration with
             | Some _, Some owner ->
                 (* A publication that changes one of this installation's add-on
                    lanes is a host event. The callback only signals. *)
                 let unsubscribes = List.filter_map (fun (output : exact_output) ->
                   match Runtime_schema.addon_lane ~declaration_id:owner.id ~output:output.name with
                   | Ok lane ->
                       Some (Runtime_exact_output_registry.subscribe_lane_changes
                         ~lane_id:(Runtime_schema.exact_lane_key (Runtime_schema.Addon lane))
                         (fun () -> Eio_context.run_on_owner_domain (fun () -> wake_host e)))
                   | Error detail ->
                       Log.Misc.error "Lane Add-on %s cannot own exact output %s: %s" owner.id output.name detail;
                       None) e.package.exact_outputs in
                 Eio.Switch.on_release worker_sw (fun () -> List.iter (fun unsubscribe -> unsubscribe ()) unsubscribes)
             | Some _, None | None, (Some _ | None) -> ());
            (* A worker that finished initializing is the first host event. *)
            if Option.is_some c.host then wake_host e;
            let observe ~refresh_dependents request =
              let previous_state = e.state in
              e.observation_failed <- false;
              if request=Observe_now then observing m e;
              let* sources = backend.acquire ~access:e.source_access ~store:m.store ~package:e.package ~binding:e.binding
                ~resolve_machine_output:(resolve_machine_output m ~consumer_id:e.instance_id)
                ~resolve_lane_output:(resolve_lane_output m ~access:e.source_access ~visibility:e.visibility
                  ~shared_storage:e.package.shared_storage ~run_id:e.run_id)
                ~read_browser_document:(read_browser_document ~access:e.source_access
                  ~visibility:e.visibility ~shared_storage:e.package.shared_storage) in
              if e.stopping then Ok () else
              let* fingerprint = match e.package.refresh_policy with
                | Source_changes -> Lane_addon_sources.refresh_fingerprint e.refresh_interest sources
                | Every_hint -> Ok None in
              if request=Refresh_sources && previous_state=Lifecycle.Attached
                && Option.is_some fingerprint && fingerprint=e.last_committed_sources
              then (
                e.unchanged_source_refreshes <- e.unchanged_source_refreshes + 1;
                Ok ())
              else (
                observing m e;
                let* output = c.observe ~binding:e.binding ~sources in
                let* () = commit_output ~refresh_dependents m e ~sources output in
                e.last_committed_sources <- fingerprint;
                Ok ())
            in
            let publish request =
              match request with
              | Idle | Run_actions -> ()
              | Observe_now | Refresh_sources ->
                  (* Capture before I/O. A sampling reader can attach during
                     observation, even behind an ordinary intermediary. *)
                  let refresh_dependents = Host_progress.refresh_dependents e.host_progress in
                  (match observe ~refresh_dependents request with
                   | Ok () -> ()
                   | Error message ->
                       failed ~refresh_dependents m e (Lifecycle.Worker_failed message);
                       e.observation_failed <- true);
                  (* A command's failure may have arrived during this read.
                     Wake readers after every attempt, including a failure. *)
                  Eio.Condition.broadcast e.changed
            in
            let rec loop () =
              if e.stopping then (
                match e.state with Lifecycle.Detached _ -> () | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Failed _ -> let pending = e.wake in
                  Eio.Promise.await pending; clear_wake e; loop ())
              else (
                let pending = e.wake in
                Eio.Promise.await pending;
                let request = e.pending in
                clear_wake e;
                if e.stopping then loop () else (
                  (match host_decision e with
                  | Host_progress.Act ->
                    let queued = Queue.take e.action_queue in
                    perform_action m e c queued;
                    (* The package result is committed with its own output.
                       Carry forward only what this wake still owes: the next
                       queued action, or an observation request that arrived
                       beside the action. No Keeper turn waits on this queue. *)
                    let follow_up = match request, Queue.is_empty e.action_queue with
                      | (Observe_now | Refresh_sources), _ -> Some request
                      | (Run_actions | Idle), false -> Some Run_actions
                      | (Run_actions | Idle), true -> None in
                    Option.iter (fun request -> wake ~request e) follow_up;
                    if Option.is_some c.host then wake_host e
                  | Host_progress.Start ->
                    let batch = match e.package.model_access with
                      | Host_sampling -> true | Model_disabled -> false in
                    host_event e (Host_progress.Begin_walk batch);
                    let walk () =
                      Option.iter (run_host_cycle m e) c.host;
                      host_event e Host_progress.Walk_ended
                    in
                    if batch then (
                      (* Preserve the single coalesced read after all queued
                         actions and walks when reading may call a model. *)
                      walk ();
                      if not e.stopping then wake e)
                    else (
                      (* One child owns the complete walk. The worker switch
                         joins it on retirement. Only this loop commits rows. *)
                      Eio.Fiber.fork ~sw:worker_sw walk;
                      if not e.stopping then publish request)
                  | Host_progress.Publish next ->
                    (* Consume before I/O. A result arriving during this read
                       schedules a further read even when the walk is busy. *)
                    set_host_progress e next;
                    publish Observe_now
                  | Host_progress.Wait -> publish request);
                  resume_captures m e;
                  loop ()))
            in loop ());
    with
    | Worker_detached -> ()
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> failed m e (Lifecycle.Worker_failed (Printexc.to_string exn))
    in
    match work () with
    | () -> e.running <- false; e.cancel_worker <- None;
        Eio.Cancel.protect (fun () -> finalize_actions m e);
        if e.stopping && not (is_detached e.state) then stop_entry ~sw ~backend m e;
        Eio.Condition.broadcast e.changed;
        release_detached m e
    | exception exn -> e.running <- false; e.cancel_worker <- None;
        Eio.Cancel.protect (fun () -> finalize_actions m e);
        Eio.Condition.broadcast e.changed;
        release_detached m e; raise exn)
let native_claims_directory = "native-claims"
let native_claim_root store = Filename.concat (Lane_addon_store.root store) native_claims_directory
(* Every directory under [native_claim_root] is one installation's claim
   slot, named by the digest of the installation id. *)
let native_claim_directory store ~id =
  Filename.concat (native_claim_root store) (Lane_addon_store.digest id)
let is_installation_slot = String_util.is_lowercase_sha256_hex
let native_directories store installation_id =
  [native_claim_directory store ~id:installation_id]
let native_result result = Result.map_error (fun error ->
  Lifecycle.Cleanup_unconfirmed (Native_addon_lease.error_to_string error)) result
(* Where a released browser allocation's files for the Keeper go, one folder
   per instance. The host never removes them. *)
let kept_files_dirname = "kept-files"
let native_kept_root store = Filename.concat (Lane_addon_store.root store) kept_files_dirname
type browser_cleanup = admission:Native_addon_lease.t -> directory:string -> kept_root:string ->
  (Browser_addon_socket.cleanup_result, string) result
let browser_cleanup_key : browser_cleanup Eio.Fiber.key = Eio.Fiber.create_key ()
let native_settlement ~store claim =
  let cleanup = Option.value ~default:Browser_addon_socket.cleanup (Eio.Fiber.get browser_cleanup_key) in
  let* status = offload (fun () -> Native_addon_lease.status claim) |> native_result in
  match status with
  | Native_addon_lease.Settled ->
      (match Native_addon_lease.directories claim with
       | directory::_ ->
           let* result = offload (fun () -> cleanup ~admission:claim ~directory
               ~kept_root:(native_kept_root store))
             |> Result.map_error (fun detail -> Lifecycle.Cleanup_unconfirmed detail) in
           (match result with
            | Browser_addon_socket.Cleanup_kept {directory;files} ->
                Log.Misc.warn "Lane Add-on instance %s left %d file(s) for the Keeper; they were \
                  moved to %s and its allocation was released" (Native_addon_lease.instance_id claim) files directory
            | Cleanup_released | Cleanup_retained -> ());
           Ok (match result with
             | Browser_addon_socket.Cleanup_released | Cleanup_kept _ -> Browser_addon_socket.Allocation_released
             | Cleanup_retained -> Allocation_retained)
       | [] -> Error (Lifecycle.Cleanup_unconfirmed "native claim has no host slot"))
  | Awaiting_exec | Live _ | Cleanup_pending _ ->
      Error (Lifecycle.Cleanup_unconfirmed "native claim has not settled")
(* For the callers that only need the claim settled: a retained allocation is
   settled as well, and it is never removed by them. *)
let native_settled ~store claim =
  Result.map (fun (_ : Browser_addon_socket.settlement) -> ()) (native_settlement ~store claim)
(* An allocation the operator retained is never reported as released, even
   when the binding still says Failed because its own write did not land. *)
let native_release ~installation_id ~instance_id = function
  | Browser_addon_socket.Allocation_released -> Lifecycle.Native_released {installation_id;instance_id}
  | Allocation_retained -> Lifecycle.Native_retained {installation_id;instance_id}
let native_recover ~store ~installation_id ~instance_id =
  let* claim = offload (fun () -> Native_addon_lease.reopen
    ~directories:(native_directories store installation_id) ~instance_id) |> native_result in
  let* () = offload (fun () -> Native_addon_lease.request_termination claim) |> native_result in
  let* settlement = native_settlement ~store claim in
  Ok (native_release ~installation_id ~instance_id settlement)
(* What the host still confirms before the operator takes an instance's
   resources over: the admission is Settled (its process and process group are
   gone), each browser child claim is already Settled, and the allocation keeps
   its recorded identity. Nothing here retires a claim or signals a process. *)
let native_retain ~store ~installation_id ~instance_id =
  let refused detail = Error (Browser_addon_socket.Retain_refused detail) in
  let lease result = Result.map_error (fun error ->
    Browser_addon_socket.Retain_refused (Native_addon_lease.error_to_string error)) result in
  let* claim = offload (fun () -> Native_addon_lease.reopen
    ~directories:(native_directories store installation_id) ~instance_id) |> lease in
  let* status = offload (fun () -> Native_addon_lease.status claim) |> lease in
  match status, Native_addon_lease.directories claim with
  | Native_addon_lease.Settled, directory::_ ->
      let* settlement = offload (fun () -> Browser_addon_socket.retain ~admission:claim ~directory) in
      Ok (native_release ~installation_id ~instance_id settlement)
  | Native_addon_lease.Settled, [] -> refused "native claim has no host slot"
  | (Native_addon_lease.Awaiting_exec | Live _ | Cleanup_pending _), _ ->
      refused "native claim has not settled; its process or process group may still run"
let native_claim_root_requirement =
  {Resource_requirement.kind=Unix.S_DIR;owner=Effective_user;mode=Clear 0o077;links=Any_count}
let prepare_native ~store ~installation_id ~instance_id ~cleanup_context ~is_live_instance =
  let* () = offload (fun () ->
    try
      let root = native_claim_root store in
      (try Unix.mkdir root 0o700 with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
      let stat = Unix.lstat root in
      Resource_requirement.check ~label:"native claim root" native_claim_root_requirement ~path:root stat
      |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail)
    with (Unix.Unix_error _ | Sys_error _) as exn -> Error (Lifecycle.Worker_failed (Printexc.to_string exn))) in
  let directories = native_directories store installation_id in
  let* old = offload (fun () ->
    match directories with
    | [directory] -> (match Unix.lstat directory with
        | _ -> Native_addon_lease.recover_preparation ~directory |> Result.map (function
            | Native_addon_lease.Unpublished -> None
            | Current claim -> Some claim)
        | exception Unix.Unix_error (Unix.ENOENT,_,_) -> Ok None)
    | [] | _::_::_ -> Error (Native_addon_lease.Invalid_claim "native installation must have one host-selected slot"))
    |> native_result in
  let* () = match old with
    | None -> Ok ()
    | Some claim ->
        if is_live_instance (Native_addon_lease.instance_id claim) then
          Error (Lifecycle.Worker_failed "native installation still belongs to a live incarnation")
        else
          (* This also recovers an orphan reservation if the server stopped
             between preparing it and saving its binding. Never re-admit it. *)
          let* () = offload (fun () -> Native_addon_lease.request_termination claim) |> native_result in
          native_settled ~store claim in
  offload (fun () -> Native_addon_lease.prepare ~directories ~instance_id ~cleanup_context) |> native_result
(* The executable the worker starts from: its command's first word, found as
   [command_lookup] says (RFC server-carries-its-machine-addon-packages 3.4). *)
let native_package_ready ~command_lookup (package : package) =
  let* () = match package.model_access with
    | Model_disabled -> Ok ()
    | Host_sampling -> Error "native observation sampling is not connected to the host broker" in
  let* _launcher = Native_addon_program.(locate Launcher) in
  let* () = match Eio_context.get_clock_opt (),Fs_compat.get_fs_opt () with
    | Some _,Some _ -> Ok ()
    | None,_ | _,None -> Error "native Add-ons require the server Eio clock and filesystem" in
  match package.command with
  | [] -> Error "native Add-on command is empty"
  | command::_ ->
      Native_addon_program.executable ~package_directory:package.directory command_lookup command
(* A browser worker serves its package's one source, given that source's
   table in the runtime.toml this server loaded and no other. A source whose
   table is missing does not start. *)
let browser_source_table configuration ~backend source =
  let unstarted reason = Error (Printf.sprintf "the %s browser source does not start: %s"
      (Browser_lane.Backend.to_wire backend) reason) in
  match configuration with
  | None -> unstarted "this server has not loaded a runtime.toml"
  | Some configuration -> (match Browser_configuration.source_table source configuration with
      | Some table -> Ok table
      | None -> unstarted (Printf.sprintf "the runtime.toml this server loaded has no [%s] table"
          (Browser_configuration.source_path source)))
let backend ~store ~artifact_store () = match !override with
  | Some backend -> backend
  | None ->
    let clock = Eio_context.get_clock_opt () in
    let control_timeout_sec = Env_config_runtime.Lane_addon_control.command_timeout_sec () in
    let scope = Lane_addon_store.digest (Lane_addon_store.root store) in
    {
      start = (fun ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority ~is_live_instance ~on_created ->
        match package.execution with
        | Host_process { command_lookup; max_reply_bytes = _ } ->
            let* executable = native_package_ready ~command_lookup package
              |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* launcher = Native_addon_program.(locate Launcher) |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* clock = Option.to_result ~none:(Lifecycle.Worker_failed "native clock is unavailable") clock in
            let* fs = Option.to_result ~none:(Lifecycle.Worker_failed "native filesystem is unavailable") (Fs_compat.get_fs_opt ()) in
            let* contract = Lane_addon_worker_protocol.contract_of_package package
              |> Result.map_error (fun _ -> Lifecycle.Worker_failed "invalid native MCP contract") in
            let* () = match package.state_storage, state_owner with
              | Persistent, None -> Error (Lifecycle.Worker_failed
                  "persistent state requires a host-owned installation identity")
              | Ephemeral, Some _ -> Error (Lifecycle.Worker_failed "package did not declare persistent state")
              | Persistent, Some owner when not (Lane_addon_worker_state.belongs_to owner ~package_id:package.id) ->
                  Error (Lifecycle.Worker_failed "persistent state owner belongs to a different package")
              | Persistent, Some _ | Ephemeral, None -> Ok () in
            (* The directory exists before the worker starts, so an owner that
               another installation holds refuses the attach instead of being
               discovered by the worker's first write. *)
            let* arguments_of_command = match state_owner with
              | None -> Ok Fun.id
              | Some owner ->
                  let* directory = offload (fun () ->
                    Lane_addon_worker_state.ensure_native_directory ~root:(Lane_addon_store.root store) owner)
                    |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
                  Ok (Lane_addon_types.with_state_directory ~directory) in
            let* command = match arguments_of_command
                (Lane_addon_types.with_max_reply_bytes package package.command) with
              | [] -> Error (Lifecycle.Worker_failed "native command is empty")
              | (_ : string)::arguments -> Ok {Lane_addon_native_worker.executable;arguments} in
            let env = match package.worker_service with
              | Mcp_tools | Browser_service _ ->
                  Some (Browser_addon_environment.project (Unix.environment ())) in
            let* cleanup_context,live_ego=match package.worker_service with
              | Mcp_tools -> Ok (None,None)
              | Browser_service backend -> offload (fun () ->
                  let table source =
                    browser_source_table (Runtime.browser_configuration ()) ~backend source in
                  let* source,live_ego=match backend with
                    (* Ego owns its browser; the SDK session follows the
                       worker's IPC lifetime. Its configuration rides the
                       worker's arguments, not the cleanup descriptor. *)
                    | Browser_lane.Backend.Ego ->
                      let* default=table Browser_configuration.Live_ego in
                      let* target=Browser_ego_installation.target binding in
                      let* ego=Browser_ego_installation.resolve ~default target in
                      Ok (Browser_addon_socket.Ego,Some ego) in
                  Browser_addon_socket.context ~instance_id ~source
                  |> Result.map (fun context -> Some context,live_ego))
                  |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* admission = prepare_native ~store ~installation_id ~instance_id ~cleanup_context ~is_live_instance in
            let retire () = offload (fun () -> Native_addon_lease.retire admission) |> native_result in
            (* A stop that comes before the worker answers its start ends that
               start, and then both settle this one allocation. Together, one
               removes the directory while the other reads it, and a stop that
               finds it gone in the middle reports a failure nothing retries.
               One at a time, the second finds the released record. *)
            let settling = Eio.Mutex.create () in
            let settle () = Eio.Mutex.use_ro settling (fun () -> native_settlement ~store admission) in
            let settled () = Result.map (fun (_ : Browser_addon_socket.settlement) -> ()) (settle ()) in
            (try
            Eio.Switch.check sw;
            let* () = match on_authority (Lifecycle.Native_admission {installation_id}) with
              | Ok () -> Ok ()
              | Error detail ->
                  let* () = retire () in Error (Lifecycle.Persistence_failed detail) in
            let* socket=match package.worker_service with
              | Mcp_tools -> Ok None
              | Browser_service _ ->
                  let directory=List.hd (Native_addon_lease.directories admission) in
                  (match Eio.Cancel.protect (fun () -> offload (fun () -> Browser_addon_socket.acquire ~admission ~directory)) with
                   | Ok socket -> Ok (Some socket)
                   | Error detail -> let* ()=retire () in
                       let* ()=settled () in Error (Lifecycle.Worker_failed detail)) in
            let command=match socket with None -> command | Some socket ->
              {command with arguments=command.arguments @ Browser_addon_socket.arguments socket
                ~max_message_bytes:(Lane_addon_types.max_reply_bytes package)
                @ (match live_ego with Some ego -> Browser_addon_live_ego.arguments ego | None -> [])} in
            let browser_client=ref None and combined_release=ref None in
            let stop_worker worker=match !combined_release with
              | Some receipt -> Ok receipt
              | None ->
                (* Orderly backend cleanup precedes the native worker's short
                   abort grace. Unknown transport cannot authorize a replay. *)
                (match !browser_client with
                 | Some client when Lane_addon_native_worker.phase worker=Lane_addon_native_worker.Serving ->
                     ignore (Browser_addon_client.call client ~on_cancel_after_dispatch:(fun () -> ()) Browser_addon_wire.Retire)
                 | None|Some _ -> ());
                Option.iter Browser_addon_client.revoke !browser_client;
                let* _receipt=Lane_addon_native_worker.stop worker
                  |> Result.map_error (fun error -> Lifecycle.Cleanup_unconfirmed (Lane_addon_native_worker.error_to_string error)) in
                let* settlement=settle () in
                let receipt=native_release ~installation_id ~instance_id settlement in
                combined_release:=Some receipt;Ok receipt in
            let wrap ~ready worker =
              let* browser=match !browser_client,socket with
                | Some client,Some _ -> Ok (Some client)
                | None,None -> Ok None
                | Some _,None -> Error "native browser socket ownership changed"
                | None,Some socket ->
                    let* client=Browser_addon_client.create ~socket_path:(Browser_addon_socket.socket_path socket)
                      ~incarnation:instance_id ~max_message_bytes:(Lane_addon_types.max_reply_bytes package)
                      ~control_timeout_sec ~available:(fun () -> Lane_addon_native_worker.phase worker=Lane_addon_native_worker.Serving) in
                    browser_client:=Some client;Ok (Some client) in
              let browser_snapshot ()=match browser with
                | None -> Ok None
                | Some client ->
                    (match Browser_addon_client.call client ~on_cancel_after_dispatch:(fun () -> ()) Browser_addon_wire.Snapshot with
                     | Ok (Browser_addon_wire.Snapshot_result snapshot) -> Ok (Some snapshot)
                     | Ok (Download_reply _|Poll_result _|Receipt|Issue_result _|Service_refusal _) -> Error "browser service readiness was refused"
                     | Error (Browser_addon_client.Unavailable detail|Outcome_unknown detail) -> Error detail) in
              let* ()=if ready then browser_snapshot () |> Result.map (fun _ -> ()) else Ok () in
              let* resource = Option.to_result ~none:"native child identity is unavailable"
                (Lane_addon_native_worker.process_identity worker) in
              let finalize_result=match socket,browser with
                | Some socket,Some client -> Some (Browser_addon_artifacts.finalize ~socket ~client ~store:artifact_store)
                | None,None | Some _,None | None,Some _ -> None in
              Ok {
                resource;browser;
                resolved_image=None;
                (* The manifest refuses exact outputs and asks in a browser
                   package, so only a tools worker reaches this port. *)
                host=(if not (uses_host_requests package) then None else Some {
                  list_requests=(fun ~after -> Lane_addon_native_worker.host_requests worker ~after
                    |> Result.map_error Lane_addon_native_worker.error_to_string);
                  deliver=(fun ~arguments -> Lane_addon_native_worker.host_result worker ~arguments
                    |> Result.map_error Lane_addon_native_worker.error_to_string)});
                exported_tools=(fun () -> Lane_addon_native_worker.exported_tools worker);
                action_schema=(fun () -> Lane_addon_native_worker.action_schema worker);
                operator_schema=(fun () -> Lane_addon_native_worker.operator_schema worker);
                observation_effect=(fun name -> Lane_addon_native_worker.observation_effect worker name);
                call_operator=(fun ~admit ~arguments -> Lane_addon_native_worker.call_operator worker ~admit ~arguments);
                call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~name ~arguments ->
                  Lane_addon_native_worker.call_exported_tool ~on_result ~on_dispatch ?authorize ~principal ?finalize_result worker ~name ~arguments
                  |> Result.map_error (function
                    | Lane_addon_native_worker.Protocol (Lane_addon_worker_protocol.Host_refusal refusal) -> Lane_addon_call_context.Host_refusal refusal
                    | (Lane_addon_native_worker.Invalid_specification _ | Start_failed _ | Admission _
                      | Protocol (Lane_addon_worker_protocol.Invalid_contract _ | Protocol_failed _ | Invalid_observation _ | Stopped)
                      | Cleanup_unconfirmed _ | Stopped) as error ->
                        Lane_addon_call_context.Transport_error (Lane_addon_native_worker.error_to_string error)));
                act=(fun ~arguments -> Lane_addon_native_worker.act worker ~arguments |> Result.map_error Lane_addon_native_worker.error_to_string);
                observe=(fun ~binding ~sources ->
                  let* snapshot=browser_snapshot () in
                  match snapshot with
                  | Some snapshot -> Browser_addon_observation.of_snapshot ~observed_at:(Time_compat.now ()) snapshot
                  | None -> Lane_addon_native_worker.observe worker ~binding ~sources
                      |> Result.map_error Lane_addon_native_worker.error_to_string);
                stop=(fun () -> stop_worker worker);
                await_exit=(fun () -> match Lane_addon_native_worker.await_completion worker with
                  | Ok release -> Format.asprintf "%a" Eio.Process.pp_status release.exit_status
                  | Error error -> Lane_addon_native_worker.error_to_string error);
              } in
               match Lane_addon_native_worker.start ~sw ~clock ~installation_id ~admission ~launcher ~contract ~command
                 ?env
                 ~grace_seconds:Process_eio.child_exit_grace_seconds ~cwd:Eio.Path.(fs / package.directory)
                 ~artifact_store:store ~on_created:(fun worker ->
                   let* connection = wrap ~ready:false worker in on_created connection;Ok ()) () with
               | Ok worker ->
                   (match wrap ~ready:true worker with
                    | Ok connection -> Ok connection
                    | Error detail -> let* _receipt=stop_worker worker in
                        Error (Lifecycle.Worker_failed detail))
               | Error error -> let* () = retire () in
                   let* () = settled () in
                   Error (match error with
                    | Lane_addon_native_worker.Cleanup_unconfirmed detail -> Lifecycle.Cleanup_unconfirmed detail
                    | (Invalid_specification _ | Start_failed _ | Admission _ | Protocol _ | Stopped) as error ->
                        Lifecycle.Worker_failed (Lane_addon_native_worker.error_to_string error))
             with Eio.Cancel.Cancelled _ as exn ->
               Eio.Cancel.protect (fun () ->
                 match retire () with
                 | Error failure -> Log.Misc.error "Cancelled native retirement: %s" (Lifecycle.failure_detail failure)
                 | Ok () -> match settled () with
                   | Ok () -> ()
                   | Error failure -> Log.Misc.error "Cancelled native resources remain retained: %s" (Lifecycle.failure_detail failure));
               raise exn)
        | Container container ->
          let* sampling_handler = prepare_sampling_handler ~sw ~store ~instance_id ~package ~binding
            |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
          let recorded = ref None in
          let on_engine engine =
            let* () = on_authority (Lifecycle.Container_authority {runtime=container.runtime;engine}) in
            recorded := Some engine;Ok () in
          let wrap worker = {
            resource=Lifecycle.Container_resource (Lane_addon_worker.container_id worker);
             resolved_image=Some (Lane_addon_worker.image_identity worker);
            browser=None;
            host=(if not (uses_host_requests package) then None else Some {
              list_requests=(fun ~after -> Lane_addon_worker.host_requests worker ~after
                |> Result.map_error Lane_addon_worker.error_to_string);
              deliver=(fun ~arguments -> Lane_addon_worker.host_result worker ~arguments |> Result.map_error Lane_addon_worker.error_to_string)});
            exported_tools=(fun () -> Lane_addon_worker.exported_tools worker);
            operator_schema=(fun () -> Lane_addon_worker.operator_schema worker);
            observation_effect=(fun name -> Lane_addon_worker.observation_effect worker name);
            call_operator=(fun ~admit ~arguments -> Lane_addon_worker.call_operator worker ~admit ~arguments);
            call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~name ~arguments ->
              Lane_addon_worker.call_exported_tool ~on_result ~on_dispatch ?authorize ~principal worker ~name ~arguments
              |> Result.map_error (function
                | Lane_addon_worker.Host_refusal refusal -> Lane_addon_call_context.Host_refusal refusal
                | (Lane_addon_worker.Stopped | Invalid_package _ | Docker_failed _ | Engine_failed _ | Control_timed_out _ | Engine_fault _ | Lifecycle _ | Protocol_failed _ | Invalid_observation _) as error ->
                    Lane_addon_call_context.Transport_error (Lane_addon_worker.error_to_string error)));
            action_schema=(fun () -> Lane_addon_worker.action_schema worker);
            act=(fun ~arguments -> Lane_addon_worker.act worker ~arguments |> Result.map_error Lane_addon_worker.error_to_string);
            observe=(fun ~binding ~sources -> Lane_addon_worker.observe worker ~binding ~sources |> Result.map_error Lane_addon_worker.error_to_string);
            stop=(fun () ->
              let* () = Lane_addon_worker.stop worker |> Result.map_error Lane_addon_worker.cleanup_failure in
              match !recorded with
              | Some engine -> Ok (Lifecycle.Released {engine;container_id=Some (Lane_addon_worker.container_id worker)})
              | None -> Error (Lifecycle.Cleanup_unconfirmed "container has no recorded engine"));
            await_exit=(fun () -> Format.asprintf "%a" Eio.Process.pp_status (Lane_addon_worker.await_exit worker)) } in
          let* clock = Option.to_result ~none:(Lifecycle.Worker_failed "container clock is unavailable") clock in
          Lane_addon_worker.start ~sw ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr
            ~installation_id ~instance_id ~package ?state_owner ~on_engine ~is_live_instance ~scope
            ~on_created:(fun worker -> on_created (wrap worker)) ~artifact_store:store ?sampling_handler ()
          |> Result.map wrap |> Result.map_error Lane_addon_worker.start_failure);
      acquire=Lane_addon_sources.acquire;
      package_ready=(fun ~package -> match package.execution with
        | Host_process { command_lookup; max_reply_bytes = _ } ->
            native_package_ready ~command_lookup package |> Result.map (fun (_ : string) -> ())
        | Container _ ->
            let* clock = Option.to_result ~none:"container clock is unavailable" clock in
            Lane_addon_worker.inspect_image ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~package ()
            |> Result.map (fun (_ : Lane_addon_engine.image_identity) -> ()) |> Result.map_error Lane_addon_worker.error_to_string);
      recover_stop=(fun ~state_owner ~instance_id ~authority ~resource -> match authority with
        | Lifecycle.Native_admission {installation_id} -> native_recover ~store ~installation_id ~instance_id
        | Container_authority {runtime;engine} ->
            let* container_id = match resource with
              | None -> Ok None | Some (Lifecycle.Container_resource id) -> Ok (Some id)
              | Some (Lifecycle.Native_resource _) -> Error (Lifecycle.Cleanup_unconfirmed "native identity cannot authorize container cleanup") in
            let* clock = Option.to_result ~none:(Lifecycle.Cleanup_unconfirmed "container clock is unavailable") clock in
            let* () = Lane_addon_worker.recover_stop ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr
              ~runtime ~instance_id ~container_id ~engine ?state_owner () |> Result.map_error Lane_addon_worker.cleanup_failure in
            Ok (Lifecycle.Released {engine;container_id}));
      condition_met=(fun ~runtime condition -> match clock with
        | None -> false
        | Some clock -> match condition with
          | Lifecycle.Engine_reachable -> Result.is_ok (Lane_addon_worker.read_engine ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime ())
          | Engine_is expected -> (match Lane_addon_worker.read_engine ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime () with
              | Ok actual -> Lifecycle.engine_equal actual expected | Error _ -> false)
          | Holder_changes holder -> Lane_addon_worker.holder_changed ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime holder);
      sweep=(fun ~runtime ~is_live_instance ->
        let* clock = Option.to_result ~none:(Lifecycle.Worker_failed "container clock is unavailable") clock in
        Lane_addon_worker.sweep ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime ~scope ~is_live_instance ()) }
let manager config =
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | Some m -> m
  | None -> let m = { store = Lane_addon_store.create ~root; base_path = config.base_path;
                     artifact_store=Tool_blob_store.create ~base_path:config.Workspace.base_path; entries = Hashtbl.create 8;
                     recovering = Hashtbl.create 4; configuration_mutex = Eio.Mutex.create ();
                     action_mutex = Eio.Mutex.create (); action_repairs = Hashtbl.create 0; broadcast_mutex = Eio.Mutex.create ();
                     fleet_journals=Hashtbl.create 8;
                     fleet_operations=Hashtbl.create 8; fleet_recipients=Hashtbl.create 16; fleet_nudge=(fun () -> ());
                     configuration_status = None; configuration_nudge = (fun () -> ()); configuration_visibility=[];
                     swept = []; sweep_retries = Hashtbl.create 2; sweep_warned = Hashtbl.create 2;
                     machine_announced = Hashtbl.create 2 } in
      Hashtbl.add managers root m; m
let installation_exports ((e : entry), connection) =
  connection.worker.exported_tools () |> List.filter_map (fun (tool : Mcp_protocol.Mcp_types.tool) ->
    if List.mem tool.Mcp_protocol.Mcp_types.name e.package.exported_tools
    then Some (Lane_addon_tool_export.create ~owner:connection.export_owner ~tool) else None)
(* Public tools are the exports of MCP tool installations. Keeper tool lists,
   MCP tools/list and lookups by name read only these, and one public name
   names one installation. A browser service's export is called only by the
   browser host, which finds the installation by its identity; several browser
   installations may export the same name. *)
let serves_public_tools (service : Lane_addon_types.worker_service) = match service with
  | Mcp_tools -> true
  | Browser_service _ -> false
let public_reading (reading : live_reading) = ({
  ready = List.filter (fun ((e : entry), _) -> serves_public_tools e.package.worker_service) reading.ready;
  unready = List.filter (fun (unready : Lane_addon_unready.t) -> serves_public_tools unready.service) reading.unready;
} : live_reading)
let reading_exports (reading : live_reading) =
  List.concat_map installation_exports (public_reading reading).ready
let browser_reading_exports (reading : live_reading) =
  reading.ready |> List.filter (fun ((e : entry), _) -> not (serves_public_tools e.package.worker_service))
  |> List.concat_map installation_exports
(* [export] is still served by the incarnation that published it: a public
   export where its name is not quarantined, a browser export by identity. *)
let export_current ~reserved (reading : live_reading) (export : tool_export) =
  let same (current : tool_export) =
    Lane_addon_tool_export.equal_owner current.owner export.owner && current.tool = export.tool in
  List.exists same (Lane_addon_tool_export.isolate ~reserved (reading_exports reading)).exports
  || List.exists same (browser_reading_exports reading)
(* A held export that is no longer live names its own incarnation's state when
   that incarnation is still visible; [ended] is the text when it is not. *)
let installation_ended = "Add-on tool installation is no longer available"
let ended_export ~ended (reading : live_reading) (export : tool_export) =
  match List.find_opt (fun (unready : Lane_addon_unready.t) ->
    String.equal unready.instance_id export.instance_id) reading.unready with
  | Some unready -> Unavailable (Lane_addon_unready.message unready)
  | None -> Unavailable ended

type export_snapshot = {
  exports : tool_export list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
let current_reading ~config ~access =
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | None -> ({ ready = []; unready = [] } : live_reading)
  | Some m -> live_reading m access

let tool_export_snapshot ~config ~access ~reserved = Eio_context.run_on_owner_domain (fun () ->
  let reading = public_reading (current_reading ~config ~access) in
  let isolated = Lane_addon_tool_export.isolate ~reserved (reading_exports reading) in
  ({ exports = isolated.exports; conflicts = isolated.conflicts; unready = reading.unready } : export_snapshot))

let exported_tool_names ~config = Eio_context.run_on_owner_domain (fun () ->
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | None -> []
  | Some m ->
      entries m
      |> List.concat_map (fun (e : entry) ->
             match (serves_public_tools e.package.worker_service, readiness e) with
             | true, Ready _ -> e.package.exported_tools
             | true, (Unready _ | Gone) | false, (Ready _ | Unready _ | Gone) -> [])
      |> List.sort_uniq String.compare)

let directed_exports reading ~reserved ~route =
  Lane_addon_tool_export.for_webhook route ~reserved (reading_exports reading)

let webhook_exports ~config ~access ~reserved ~route =
  Eio_context.run_on_owner_domain (fun () ->
    directed_exports (current_reading ~config ~access) ~reserved ~route)

let webhook_availability ~config ~access ~reserved ~route =
  Eio_context.run_on_owner_domain (fun () ->
    Lane_addon_tool_export.webhook_availability route ~reserved
      (reading_exports (current_reading ~config ~access)))

type tool_execution = {
  export : tool_export;
  installation_id : string option;
  package_id : string;
  configuration_revision : string option;
  exact_waiting : exact_wait list;
  last_cycle_at : float option;
  host_issue : host_issue option;
}
type tool_execution_snapshot = {
  serving : tool_execution list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
let tool_execution_snapshot ~config ~access ~reserved = Eio_context.run_on_owner_domain (fun () ->
  let reading = public_reading (current_reading ~config ~access) in
  let isolated = Lane_addon_tool_export.isolate ~reserved (reading_exports reading) in
  let serving = List.filter_map (fun (export : tool_export) ->
    match List.find_opt (fun ((entry : entry), connection) ->
      String.equal entry.instance_id export.instance_id
      && Lane_addon_tool_export.equal_owner connection.export_owner export.owner) reading.ready with
    | None -> None
    | Some (entry, _) -> Some {
        export;
        installation_id=Option.map (fun (owner : configuration_owner) -> owner.id) entry.configuration;
        package_id=entry.package.id;
        configuration_revision=Option.map (fun (owner : configuration_owner) -> owner.revision) entry.configuration;
        exact_waiting=entry.host_status.exact_waiting;
        last_cycle_at=entry.host_status.observed_at;
        host_issue=entry.host_status.issue;
      }) isolated.exports in
  ({serving;conflicts=isolated.conflicts;unready=reading.unready} : tool_execution_snapshot))

let tool_execution_skill_owner (serving : tool_execution) =
  skill_export_owner ~installation_id:serving.installation_id ~instance_id:serving.export.instance_id

type export_observation = {
  instance_id : string;
  observation_seq : int;
  max_bytes : int;
  refreshing : bool;
  output : output;
}
type export_refusal =
  | Unready_installations of Lane_addon_unready.t * Lane_addon_unready.t list
  | Not_yet_observed of { installation : string; package_id : string }
  | Ambiguous_installations of string list
let export_refusal_message = function
  | Unready_installations (first, rest) ->
      String.concat "; " (List.map Lane_addon_unready.message (first :: rest))
  | Not_yet_observed {installation; package_id} ->
      Printf.sprintf "Add-on installation %s (package %s) has no completed observation yet" installation package_id
  | Ambiguous_installations installations ->
      "multiple visible installations provide this export: " ^ String.concat ", " installations

(* The cached observation of the one installation among [entries]. A
   detaching incarnation gives way to its replacement; only when none remains
   does it explain why the observation cannot be read. *)
let observation_of_entries entries =
  let serving, detaching = entries
    |> List.filter_map (fun (e : entry) -> match readiness e with
      | Gone -> None
      | Unready Lane_addon_unready.Detaching -> Some (Either.Right e)
      | Ready _ | Unready (Lane_addon_unready.Starting | Stopping | Failed _) -> Some (Either.Left e))
    |> List.partition_map Fun.id in
  match serving, List.map (fun e -> unready_of e Lane_addon_unready.Detaching) detaching with
  | [], [] -> Ok None
  | [], first :: rest -> Error (Unready_installations (first, rest))
  | [e], ([] | _ :: _) ->
      (match readiness e with
       | Unready reason -> Error (Unready_installations (unready_of e reason, []))
       | Gone -> Ok None
       | Ready _ ->
           if e.seq = 0 then Error (Not_yet_observed {installation=installation_name e;package_id=e.package.id})
           else Ok (Some {instance_id=e.instance_id;observation_seq=e.seq;max_bytes=(Lane_addon_types.max_reply_bytes e.package);
             refreshing=e.state = Lifecycle.Observing || e.pending <> Idle || e.active_tool_calls > 0 || Option.is_some e.current_action;output=e.output}))
  | _ :: _ :: _, ([] | _ :: _) -> Error (Ambiguous_installations (List.map installation_name serving))
let observation_for_export ~config ~access ~name = Eio_context.run_on_owner_domain (fun () ->
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | None -> Ok None
  | Some m -> observation_of_entries (entries m |> List.filter (fun (e : entry) ->
      can_read access e.visibility && List.mem name e.package.exported_tools)))

(* Runs [undo] for a call that ended in [exn], shielded from the caller's
   cancellation. What [undo] raises is logged and goes no further, so it
   does not replace the exception the caller is owed, a cancellation above
   all. Running out of memory or stack is not the undo's failure and is
   raised. *)
let undo_for ~undo exn =
  try Eio.Cancel.protect undo with
  (* Not failures of the undo: the process is out of memory or stack. *)
  | (Out_of_memory | Stack_overflow) as fatal -> raise fatal
  | undo_failure ->
    Log.Misc.error "Lane Add-on: the undo of a call that ended in %s raised %s"
      (Printexc.to_string exn) (Printexc.to_string undo_failure)

(* Ends a call that raised [exn]: runs [undo], then raises [exn] with the
   backtrace it had. It is called first in a handler: the backtrace read is
   that of the last raise. *)
let raise_after ~undo exn =
  let backtrace = Printexc.get_raw_backtrace () in
  undo_for ~undo exn;
  Printexc.raise_with_backtrace exn backtrace

(* [abandoned] runs on the owner domain when the work ends in an exception,
   after it has stopped: its wait was cut short, or it returned and its
   caller's cancellation took the answer. A caller on another domain is
   cancelled before the work here has stopped, so what the work must undo is
   undone here. An answer the work returned can still be lost on its way to
   a caller on another domain; that caller sees the exception and the work
   does not, so a call that must undo then as well does it at the caller. *)
let with_tool_call_owner ?(abandoned = fun () -> ()) work =
  let cancelled, signal_cancelled = Eio.Promise.create () in
  try Eio_context.run_on_owner_domain (fun () ->
    (* The general owner dispatcher deliberately outlives its waiter. Tool
       invocations explicitly carry their caller's cancellation across domains. *)
    match Eio.Promise.peek cancelled with
    | Some exn -> raise exn
    | None ->
        match Eio.Fiber.first work (fun () -> raise (Eio.Promise.await cancelled)) with
        | answer ->
            (* A caller on another domain can be gone while the work runs on
               to its answer without stopping anywhere. That answer has
               nowhere to go, and the caller's own undo may have looked
               before there was anything to undo. *)
            (match Eio.Promise.peek cancelled with
             (* Not in a handler: there is no backtrace of this exception to keep. *)
             | Some exn -> undo_for ~undo:abandoned exn; raise exn
             | None -> answer)
        | exception exn -> raise_after ~undo:abandoned exn)
  with Eio.Cancel.Cancelled _ as exn ->
    ignore (Eio.Promise.try_resolve signal_cancelled exn);
    raise exn

let with_operator_connection ~config ~access ~instance_id ~expected_incarnation use =
  let* () = match access with
    | Lane_addon_sources.Operator_configuration -> Ok ()
    | Keeper _ | Unauthenticated -> Error Operator_rejected in
  let* () = if instance_id = expected_incarnation then Ok () else Error Operator_unavailable in
  with_tool_call_owner (fun () ->
    let root = store_directory config in
    let* m = Option.to_result ~none:Operator_unavailable (Hashtbl.find_opt managers root) in
    (* Capture the original generative owner before a fresh disk read yields.
       No global serializer is acquired under the per-worker RPC mutex: the
       captured-request path acquires those in the opposite order. *)
    let* e, original = match List.find_opt (fun ((e : entry), _) ->
        e.instance_id = instance_id) (live_reading m access).ready with
      | Some pair -> Ok pair | None -> Error Operator_unavailable in
    let original_configuration = e.configuration in
    let confirm () =
      let still_original () = match Hashtbl.find_opt m.entries instance_id with
        | Some current when current == e && current.configuration=original_configuration ->
            (match readiness current with
             | Ready connection when Lane_addon_tool_export.equal_owner
                 original.export_owner connection.export_owner -> Ok connection.worker
             | Ready _ | Gone | Unready _ -> Error Operator_unavailable)
        | Some _ | None -> Error Operator_unavailable in
      let* _ = still_original () in
      let* () = match original_configuration with
        | None -> Ok ()
        | Some owner ->
            let* reading = Option.to_result ~none:Operator_unavailable m.configuration_status in
            let snapshot = offload (fun () -> Lane_addon_config.load ~packages:(carried_packages m) ~workspace:m.base_path ~directory:reading.directory) in
            if snapshot.complete && List.exists (fun (d : Lane_addon_config.declaration) ->
                d.id=owner.id && d.source_path=owner.source_path && d.revision=owner.revision
                && d.enabled && same_execution_package d.package e.package) snapshot.declarations
            then Ok () else Error Operator_unavailable in
      still_original () in
    let* connection = confirm () in
    let admit () = confirm () |> Result.map (fun _ -> ()) in
    use m e connection ~admit)

let operator_schema ~config ~access ~instance_id ~expected_incarnation =
  with_operator_connection ~config ~access ~instance_id ~expected_incarnation
    (fun _m _e connection ~admit:_ -> Ok (connection.operator_schema ()))

(* A call whose effect on the worker is unknown ends its instance: nothing
   more is admitted, the installation turns failed with [detail], and the
   worker is stopped on the server's switch. A call can end after its
   instance was detached, since a Detach does not wait for calls in flight.
   That instance has already ended, its cleanup having reached its verdict,
   so it is left as it is: it is not turned failed again, and its cleanup
   does not run a second time. The log line is what the instance's side keeps
   of that call. The caller gets its own error either way. *)
let end_after_unknown_effect ~sw m e detail =
  if is_detached e.state then
    Log.Misc.warn "Lane Add-on instance %s was already detached when a call ended with an unknown effect: %s"
      e.instance_id detail
  else (
    retire_admission e;
    e.state <- fail_state e (Lifecycle.Effect_outcome_unknown detail);
    notify_exports m e;
    (match persist m e with Ok () -> () | Error error ->
      Log.Misc.error "Lane Add-on instance %s state after a call with an unknown effect was not saved: %s"
        e.instance_id error);
    stop_entry ~sw ~backend:(backend ~store:m.store ~artifact_store:m.artifact_store ()) m e)
let call_operator ~config ~access ~instance_id ~expected_incarnation ~arguments =
  with_operator_connection ~config ~access ~instance_id ~expected_incarnation
    (fun m e connection ~admit ->
      let* _ = Option.to_result ~none:Operator_unavailable (connection.operator_schema ()) in
      let* sw = Option.to_result ~none:Operator_unavailable (Eio_context.get_root_switch_opt ()) in
      let retire () =
        (* No provider error, request or result enters retained lifecycle state. *)
        end_after_unknown_effect ~sw m e "private operator call outcome unknown" in
      e.active_tool_calls <- e.active_tool_calls + 1;
      Fun.protect ~finally:(fun () -> finish_tool_call m e 1) (fun () ->
        try
          match connection.call_operator ~admit ~arguments with
          | Ok reply ->
              let declared, payload = Lane_addon_call_context.inspect_operator_reply reply in
              (match declared with
               | Some Lane_addon_call_context.Reads_only -> ()
               | Some Lane_addon_call_context.May_change | None -> if not e.stopping then wake e);
              Ok payload
          | Error (Operator_unavailable | Operator_rejected) as error -> error
          | Error Operator_outcome_unknown as error -> Eio.Cancel.protect retire; error
        with Eio.Cancel.Cancelled _ as exn ->
          Eio.Cancel.protect retire;
          raise exn))

(* An enabled browser declaration that stands for no installation, with what
   the last configuration pass recorded against it. *)
type browser_unapplied = { unapplied_id : string; unapplied_issues : string list }
type browser_reading = { services : browser_service list; unready : Lane_addon_unready.t list }
(* The browser service a running entry offers, named by its installation,
   its export owner and the sources its package serves, and whether a caller
   opened it. *)
let browser_service_of (e : entry) connection = match e.package.worker_service with
  | Mcp_tools -> None
  | Browser_service backend -> Some {instance_id=e.instance_id;owner=connection.export_owner;
      installation=installation_for ~instance_id:e.instance_id e.configuration;backend;
      caller_opened=e.caller_opened}
(* Only an issue the pass recorded under the declaration's own id counts. A
   declaration with none is left out: nothing here says why it holds no
   installation. That leaves out a pass that applied nothing because the
   declaration directory or one of its files could not be read, or because
   the retained bindings could not be listed: its issue names the directory
   or the file, not a declaration. One binding record that cannot be read is
   different: it is recorded under each declaration it may belong to, so
   that declaration is named. A declaration that did not load, or that shares
   its id with another, is not in the snapshot and is left out. One that an
   installation still stands for is left out too, whether or not this caller
   reads that installation. [reads_declaration] is the rule Inspect lists
   declarations by. *)
let browser_unapplied m access =
  match m.configuration_status with
  | None -> []
  | Some reading ->
      reading.snapshot.declarations |> List.filter_map (fun (d : Lane_addon_config.declaration) ->
        let installed = List.exists (fun (e : entry) ->
          (match e.configuration with Some owner -> String.equal owner.id d.id | None -> false)
          && (match readiness e with Ready _ | Unready _ -> true | Gone -> false)) (entries m) in
        let recorded = List.filter_map (fun (issue : Lane_addon_config.issue) ->
          if issue.id = Some d.id then Some issue.message else None) reading.issues in
        if d.enabled && Option.is_some (Lane_addon_config.browser_source d) && not installed
           && recorded <> [] && reads_declaration m ~access d.id
        then Some { unapplied_id = d.id; unapplied_issues = recorded }
        else None)
let browser_reading (reading : live_reading) =
  let services = reading.ready |> List.filter_map (fun ((e : entry), connection) -> browser_service_of e connection) in
  let unready = reading.unready |> List.filter (fun (unready : Lane_addon_unready.t) ->
    match unready.service with Browser_service _ -> true | Mcp_tools -> false) in
  { services; unready }
let browser_service_reading ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  browser_reading (current_reading ~config ~access))
let browser_unapplied_reading ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt managers (store_directory config) with
  | None -> []
  | Some m -> browser_unapplied m access)
let browser_services ~config ~access = (browser_service_reading ~config ~access).services
let browser_export_reading ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  browser_reading_exports (current_reading ~config ~access))
(* Runs on the owner domain; both callers enter it through [with_tool_call_owner]. *)
let call_manager_browser_service m ~access ~(service:browser_service) ~command =
    let* ()=match command with
      | Browser_addon_wire.Retire | Download_claim _|Download_commit _|Download_release _ ->
          Error (Browser_addon_client.Unavailable "browser lifecycle and model ports belong to their host owner")
      | Snapshot|Upload_stage _|Upload_discard _|Poll _|Deliver _|Disconnect _|Issue _ -> Ok () in
    let* e,client=match Hashtbl.find_opt m.entries service.instance_id with
      | Some ({connection=Some connection;_} as e)
        when e.started && not e.stopping && can_read access e.visibility
          && Lane_addon_tool_export.equal_owner connection.export_owner service.owner ->
          (match phase_of e,connection.worker.browser with
           | (Attached|Observing),Some client -> Ok (e,client)
           | Failed _,Some client when (match command with
               | Browser_addon_wire.Deliver _|Disconnect _|Upload_discard _ -> true
               | Snapshot|Retire|Upload_stage _|Download_claim _|Download_commit _|Download_release _|Poll _|Issue _ -> false) -> Ok (e,client)
           | (Attached|Observing|Failed _|Detaching|Detached),(None|Some _) ->
               Error (Browser_addon_client.Unavailable "original browser Add-on is unavailable"))
      | None|Some _ -> Error (Browser_addon_client.Unavailable "original browser Add-on was retired") in
    let* sw=match Eio_context.get_root_switch_opt () with
      | Some sw -> Ok sw
      | None -> Error (Browser_addon_client.Unavailable "browser Add-on background owner is unavailable") in
    (* A command that changes nothing (Browser_addon_wire.changes_nothing),
       such as a snapshot the host reads before it chooses a browser, leaves
       no effect whose outcome is unknown when its reply is lost; only its
       reader learns that it failed, and the worker keeps serving. *)
    let changes_nothing=Browser_addon_wire.changes_nothing command in
    let on_cancel_after_dispatch ()=match command with
      | Browser_addon_wire.Issue {only_if_idle=true;_} -> ()
      | Browser_addon_wire.Issue {only_if_idle=false;_} ->
        Browser_addon_client.revoke client;
        end_after_unknown_effect ~sw m e "browser call cancelled after dispatch; effect outcome unknown"
      | Snapshot|Retire|Upload_stage _|Upload_discard _|Download_claim _|Download_commit _|Download_release _|Poll _|Deliver _|Disconnect _ -> () in
    e.active_tool_calls<-e.active_tool_calls+1;
    Fun.protect ~finally:(fun () -> finish_tool_call m e 1) (fun () ->
      let result=Browser_addon_client.call client ~on_cancel_after_dispatch command in
      (match result with
       | Ok reply ->
           let changed=match reply with
             | Browser_addon_wire.Poll_result {state_id;_} -> Browser_addon_client.notice_poll_state client ~state_id
             | Issue_result _ -> not changes_nothing
             | Receipt -> (match command with Browser_addon_wire.Disconnect _ -> true
                 | Snapshot|Retire|Upload_stage _|Upload_discard _|Download_claim _|Download_commit _|Download_release _|Poll _|Deliver _|Issue _ -> false)
             | Snapshot_result _|Download_reply _|Service_refusal _ -> false in
           if changed && not e.stopping then wake e
       | Error (Browser_addon_client.Unavailable _) -> ()
       | Error (Browser_addon_client.Outcome_unknown detail) ->
           if not e.stopping && not changes_nothing then outcome_unknown m e detail);
      result)
let call_browser_service ~config ~access ~service ~command =
  with_tool_call_owner (fun () ->
    let root = store_directory config in
    match Hashtbl.find_opt managers root with
    | Some m -> call_manager_browser_service m ~access ~service ~command
    | None -> Error (Browser_addon_client.Unavailable "browser Add-on owner is unavailable"))
(* A consuming installation's [browser_document] source. The browser Add-on
   worker process holds the browser connections, so the read goes to the
   browser Add-on installation the source names. The answer and every refusal
   become the consuming worker's input, which can reach Keepers, so an unready
   installation is named by its caller rendering, never the operator's. *)
(* Whether the browser Add-on serving the bound client is the one a
   [browser_document] source names. Another installation serving the same
   client is not read in its place. As with [lane_output], the consumer's
   output must not reach more readers than the browser it reads. *)
type 'service document_service =
  | Document_service of 'service
  | No_browser_service
  | Another_installation_serves
  | Browser_narrower_than_consumer
let choose_document_service ~shared_storage ~visibility ~installation_id = function
  | None -> No_browser_service
  | Some (service, (installation : Lane_addon_tool_request_owner.installation), producer) ->
      let named = match installation with
        | Configuration id -> String.equal id installation_id
        | Manual _ -> false in
      if not named then Another_installation_serves
      else if storage_input_allowed ~shared_storage producer && visibility_covers visibility producer
      then Document_service service
      else Browser_narrower_than_consumer
(* A live document read uses the exact observed publisher. The same native
   identity conflict policy is used by public discovery and Page dispatch.
   At most one service publishes a route's client: two that list the same
   client are refused as a conflict. *)
let document_route_services ~services ~unready ~backend ~clients route =
  let live=List.filter (fun service -> Browser_addon_observation.serves_live (backend service)) services in
  let observed=List.map (fun service -> service,clients service) live in
  let identities=List.map (fun (service,observation) -> backend service,observation) observed
    @ List.map (fun backend -> backend,Browser_addon_observation.Unobserved_clients) unready in
  let knowledge=Browser_addon_observation.ego_identity_knowledge identities in
  match route with
  | Browser_lane.Live_route None -> (match knowledge,live with
      | Browser_addon_observation.Unknown_ego_identities,_ ->
          Error "live browser controller identities are incomplete; the document read requires an explicit observed non-Ego client"
      | Known_ego_identities,[] -> Ok None
      | Known_ego_identities,[service] -> Ok (Some service)
      | Known_ego_identities,_::_::_ -> Error "a live document read requires an explicit client when multiple workers are visible")
  | Live_route (Some client_id) ->
      let listed=List.concat_map (function
        | _,Browser_addon_observation.Observed_clients clients -> clients
        | _,Unobserved_clients -> []) observed in
      let conflicts=Browser_addon_observation.live_conflicts listed in
      (match List.find_opt (fun (client:Browser_lane.client_info) -> client.client_id=client_id) listed with
       | Some client ->
           let* ()=Browser_addon_observation.check_ego_identity knowledge client in
           (match List.find_opt (Browser_addon_observation.conflicts_with client) conflicts with
            | Some conflict -> Error (Browser_addon_observation.conflict_message conflict)
            (* No conflict names this client, so exactly one service lists it. *)
            | None -> Ok (List.find_map (function
                | service,Browser_addon_observation.Observed_clients clients
                  when List.exists (fun (client:Browser_lane.client_info) -> client.client_id=client_id) clients -> Some service
                | _,(Observed_clients _|Unobserved_clients) -> None) observed))
       | None -> Ok None)
let document_services m (reading : browser_reading) route =
  let clients (service : browser_service) = match Hashtbl.find_opt m.entries service.instance_id with
    | None -> Browser_addon_observation.Unobserved_clients
    | Some (e : entry) -> (match Browser_addon_observation.read e.output with
        | Ok published -> Browser_addon_observation.Observed_clients published.clients
        | Error _ -> Browser_addon_observation.Unobserved_clients) in
  let unready=List.filter_map (fun (source:Lane_addon_unready.t) -> match source.service with
    | Browser_service backend -> Some backend | Mcp_tools -> None) reading.unready in
  document_route_services ~services:reading.services ~unready ~backend:(fun (service : browser_service) -> service.backend)
    ~clients route
(* Why the named browser installation serves no document on this route: it is
   starting, failing or leaving; it is ready and lists no such client; or no
   installation this caller may read has that declaration id. *)
let named_browser_absence m (reading : browser_reading) ~installation_id =
  let named instance_id = match Hashtbl.find_opt m.entries instance_id with
    | Some ({configuration=Some owner;_} : entry) -> String.equal owner.id installation_id
    | Some {configuration=None;_} | None -> false in
  match Lane_addon_unready.summary (List.filter (fun (unready : Lane_addon_unready.t) ->
      named unready.instance_id) reading.unready) with
  | Some summary -> summary
  | None ->
      if List.exists (fun (service : browser_service) -> named service.instance_id) reading.services
      then "browser Add-on installation " ^ installation_id ^ " does not serve the bound browser client"
      else "browser Add-on installation " ^ installation_id ^ " is not attached"
let read_browser_document m ~access ~visibility ~shared_storage ~installation_id ~route ~tab_id =
  with_tool_call_owner (fun () ->
    let reading=browser_reading (live_reading m access) in
    match document_services m reading route with
    | Error detail -> Error detail
    | Ok service ->
    let candidate=Option.bind service (fun (service:browser_service) ->
      Hashtbl.find_opt m.entries service.instance_id
      |> Option.map (fun (browser:entry) -> service, service.installation, browser.visibility)) in
    match choose_document_service ~shared_storage ~visibility ~installation_id candidate with
    | Document_service service ->
        (* The existing transport deadline; the worker never creates a
           session, selects another document or waits for a primary action. *)
        let command=Browser_addon_wire.Issue {route;verb=Browser_lane.Page_document {tab_id};
          actor=None;timeout_sec=Browser_lane.default_timeout_sec;only_if_idle=true} in
        (match call_manager_browser_service m ~access ~service ~command with
         | Ok (Browser_addon_wire.Issue_result (Ok answer)) -> Ok answer
         | Ok (Browser_addon_wire.Issue_result (Error error)) -> Error (Browser_lane.selection_error_message error)
         | Ok (Browser_addon_wire.Service_refusal {message;disposition=Browser_addon_wire.(Not_started|Outcome_unknown)}) ->
             Error message
         | Ok (Browser_addon_wire.(Snapshot_result _|Download_reply _|Poll_result _|Receipt)) ->
             Error "the browser Add-on answered the document read with another kind of reply"
         (* Transport detail names host sockets and exceptions; it goes to
            the operator log, and the reader gets the kind of failure. *)
         | Error (Browser_addon_client.Unavailable detail) ->
             Log.Misc.warn "Lane Add-on browser document read could not reach browser Add-on %s: %s"
               service.instance_id detail;
             Error "the browser Add-on could not be reached for the document read"
         | Error (Browser_addon_client.Outcome_unknown detail) ->
             Log.Misc.warn "Lane Add-on browser document read got no usable answer from browser Add-on %s: %s"
               service.instance_id detail;
             Error "the browser Add-on gave no usable answer to the document read")
    | No_browser_service -> Error (named_browser_absence m reading ~installation_id)
    | Another_installation_serves ->
        Error ("the bound browser client is served by a browser Add-on installation other than " ^ installation_id)
    | Browser_narrower_than_consumer when shared_storage -> Error storage_input_error
    | Browser_narrower_than_consumer ->
        Error "the attached browser Add-on is visible to fewer readers than this installation's output, so its document is not read")

let retain_tool_request_owner ~config ~access ~reserved ~(export : tool_export) ~scope ~request_id ~summary ~request =
  with_tool_call_owner (fun () ->
    let root = store_directory config in
    let* m = match Hashtbl.find_opt managers root with
      | Some m -> Ok m | None -> Error (Unavailable "Add-on owner is unavailable") in
    let reading = live_reading m access in
    let* () = if export_current ~reserved reading export
      then Ok () else Error (ended_export ~ended:installation_ended reading export) in
    let* e = match Hashtbl.find_opt m.entries export.instance_id with
      | Some e -> Ok e | None -> Error (Unavailable "Add-on tool connection is unavailable") in
    let installation_id = Lane_addon_tool_request_owner.installation_id (match e.configuration with
      | Some owner -> Lane_addon_tool_request_owner.Configuration owner.id
      | None -> Lane_addon_tool_request_owner.Manual e.instance_id) in
    Eio.Mutex.use_ro m.action_mutex (fun () ->
      offload (fun () -> Lane_addon_tool_request_owner.retain ~store:m.store ~scope ~request_id
        ~installation_id ~package_id:e.package.id ~tool:export.tool.name ~summary ~request)
      |> Result.map_error (function
        | Lane_addon_tool_request_owner.Store_unavailable detail -> Unavailable detail
        | (Binding_conflict | Invalid_identity _ | Invalid_request _) as error ->
          Host_refusal (Lane_addon_call_context.Rejected (Lane_addon_tool_request_owner.error_to_string error)))))

type tool_request_destination = {
  installation_id : string; package_id : string; tool : string;
  source_revision : string; configuration_revision : string; max_reply_bytes : int;
}
let with_tool_request_destination_on_owner ~config ~access ~reserved ~(export : tool_export) ~prepare ~use =
    let root = store_directory config in
    let* m = match Hashtbl.find_opt managers root with
      | Some m -> Ok m | None -> Error (Unavailable "Add-on owner is unavailable") in
    Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    Eio.Mutex.use_ro m.action_mutex (fun () ->
    let* prepared=Eio.Cancel.protect (fun () ->
      (* Acquiring the serializer can yield. Inspect authority only afterwards. *)
      let reading = live_reading m access in
      let* () = if export_current ~reserved reading export
        then Ok () else Error (ended_export ~ended:installation_ended reading export) in
      let* e, owner = match Hashtbl.find_opt m.entries export.instance_id with
        | Some ({configuration=Some owner;connection=Some connection;_} as e)
          when Lane_addon_tool_export.equal_owner connection.export_owner export.owner -> Ok (e,owner)
        | _ -> Error (Unavailable "New captured work requires its configured live installation") in
      let* directory = match m.configuration_status with
        | None -> Error (Unavailable "Add-on configuration has not been observed")
        | Some reading -> Ok reading.directory in
      let snapshot = offload (fun () -> Lane_addon_config.load ~packages:(carried_packages m) ~workspace:m.base_path ~directory) in
      let* () = if snapshot.complete then Ok ()
        else Error (Unavailable "New work requires a complete fresh Add-on declaration reading") in
      let* declaration = match List.find_opt (fun (d : Lane_addon_config.declaration) ->
          d.id=owner.id && d.source_path=owner.source_path && d.revision=owner.revision
          && d.enabled && same_execution_package d.package e.package) snapshot.declarations with
        | Some declaration -> Ok declaration
        | None -> Error (Unavailable "Fresh Add-on declaration no longer permits the configured installation") in
      let reading = live_reading m access in
      let* ()=if export_current ~reserved reading export
        then Ok () else Error (ended_export ~ended:"Add-on export ended during declaration confirmation" reading export) in
      let destination = {
        installation_id=Lane_addon_tool_request_owner.installation_id
          (Lane_addon_tool_request_owner.Configuration owner.id);
        package_id=e.package.id;tool=export.tool.name;
        source_revision=declaration.source_revision;configuration_revision=owner.revision;
        max_reply_bytes=Lane_addon_types.max_reply_bytes e.package} in
      prepare destination) in
    (* Local publication is protected; the worker RPC is cancellable while
       these same serializers still preserve the admitted configuration. *)
    Eio.Fiber.check ();
    use prepared))
let with_tool_request_destination ~config ~access ~reserved ~export ~publish =
  Eio_context.run_on_owner_domain_joined (fun () ->
    with_tool_request_destination_on_owner ~config ~access ~reserved ~export
      ~prepare:publish ~use:(fun value -> Ok value))
let capture_tool_request_owner ~config ~access ~reserved ~export ~scope ~request_id ~capture =
  with_tool_request_destination ~config ~access ~reserved ~export ~publish:(fun destination ->
    let* value,request,summary = capture destination |> Result.map_error (fun detail ->
      Host_refusal (Lane_addon_call_context.Rejected detail)) in
    let store=Lane_addon_store.of_config config in
    let* () = offload (fun () -> Lane_addon_tool_request_owner.retain ~store ~scope ~request_id
      ~installation_id:destination.installation_id ~package_id:destination.package_id
      ~tool:destination.tool ~summary ~request)
      |> Result.map_error (function
        | Lane_addon_tool_request_owner.Store_unavailable detail -> Unavailable detail
        | (Binding_conflict | Invalid_identity _ | Invalid_request _) as error ->
          Host_refusal (Lane_addon_call_context.Rejected (Lane_addon_tool_request_owner.error_to_string error))) in
    Ok value)

let call_exported_tool_on_owner ~webhook ~on_complete ~on_result ~authorize ~principal ~config ~access ~reserved ~(export : tool_export) ~arguments =
    Fun.protect ~finally:on_complete (fun () ->
    let root = store_directory config in
    let* m = match Hashtbl.find_opt managers root with
      | Some m -> Ok m | None -> Error (Unavailable "Add-on owner is unavailable") in
    let reading = live_reading m access in
    let current = match webhook with
      | None -> export_current ~reserved reading export
      | Some route ->
        List.exists (fun candidate -> candidate == export)
          (directed_exports reading ~reserved ~route).exports in
    let* () = if current then Ok ()
      else Error (ended_export ~ended:installation_ended reading export) in
    let* e, original = match Hashtbl.find_opt m.entries export.instance_id with
      | Some ({connection=Some connection; _} as e)
        when Lane_addon_tool_export.equal_owner connection.export_owner export.owner -> Ok (e, connection)
      | _ -> Error (Unavailable "Add-on tool connection is unavailable") in
    let* sw = match Eio_context.get_root_switch_opt () with
      | Some sw -> Ok sw | None -> Error (Unavailable "Add-on background owner is unavailable") in
    (* The worker declares, on its private effect port, which exports leave its
       observation as it was; the host cannot see worker-owned state and takes
       that word as it takes the worker's rows. A declared read neither marks
       the observation refreshing nor holds back a machine consumer's capture
       while it runs. Every other call is counted, and a consumer refused as
       "refreshing" meanwhile is woken again when it ends: through the
       observation it schedules, through [failed], or directly on a refusal. *)
    let declared = original.worker.observation_effect export.tool.name in
    let in_flight = match declared with
      | Lane_addon_call_context.Reads_only -> 0
      | Lane_addon_call_context.May_change -> 1 in
    e.active_tool_calls <- e.active_tool_calls + in_flight;
    (* Whether this call wrote anything to the worker. *)
    let reached = ref false in
    let wake_after_return = ref false in
    let on_dispatch () = reached := true in
    Fun.protect ~finally:(fun () ->
      e.active_tool_calls <- e.active_tool_calls - in_flight;
      if !wake_after_return && not e.stopping then
        Eio.Cancel.protect (fun () -> wake_dependents m e)
      else resume_captures m e) (fun () ->
    try
      let principal = match principal with
        | Some principal -> principal
        | None -> match access with
          | Lane_addon_sources.Keeper name -> Lane_addon_call_context.Keeper name
          | Lane_addon_sources.Operator_configuration -> Lane_addon_call_context.Operator
          | Lane_addon_sources.Unauthenticated -> Lane_addon_call_context.Anonymous in
      let connection=original.worker in
      let result = connection.call_exported_tool ~on_result ~on_dispatch ~authorize ~principal ~name:export.tool.name ~arguments in
      (* Worker-owned state is not an input source, so source-change hints alone
         cannot reveal a tool's effect. Refresh its observation after a completed
         reply, including a worker error that may have changed machine state.
         A successful reply from a declared read skips that refresh: by the
         worker's word the call changed nothing, so the last observation still
         stands. An error reply from that tool still refreshes.
         Any reply can also have admitted a durable host request. Signal the
         same instance's host cycle after RPC serialization has unwound; merely
         observing its rows never lists or dispatches that request. That cycle
         ends with an observation, so a worker with a host port still observes
         after a declared read; the skip holds only for a worker without one. *)
      (match result with
       | Ok reply -> if not e.stopping then (
           (match declared, reply.Mcp_protocol.Mcp_types.is_error with
            | Lane_addon_call_context.Reads_only, (None | Some false) -> ()
            | Lane_addon_call_context.Reads_only, Some true
            | Lane_addon_call_context.May_change, (None | Some true | Some false) -> wake e);
           if Option.is_some connection.host then wake_host e)
       | Error (Lane_addon_call_context.Host_refusal _) ->
           (* The requested mutation was refused and schedules nothing, but
              while it was counted a consumer may have been refused. *)
           (match declared with
            | Lane_addon_call_context.Reads_only -> ()
            | Lane_addon_call_context.May_change -> wake_after_return := true)
       | Error (Lane_addon_call_context.Transport_error detail) ->
           if not e.stopping then outcome_unknown m e ("tool outcome unknown: " ^ detail));
      result |> Result.map_error (function
        | Lane_addon_call_context.Host_refusal refusal -> Host_refusal refusal
        | Transport_error detail -> Outcome_unknown detail)
    with Eio.Cancel.Cancelled _ as exn ->
      (* A call cancelled before it wrote to the worker, such as one waiting
         behind another call, changed nothing there; the worker keeps serving.
         Otherwise this caller has a shorter lifetime than the observer:
         retire both projections before handing cleanup to the server-owned
         switch. *)
      if !reached then Eio.Cancel.protect (fun () ->
        end_after_unknown_effect ~sw m e "exported tool call cancelled; effect outcome unknown")
      else (match declared with
        | Lane_addon_call_context.Reads_only -> ()
        | Lane_addon_call_context.May_change -> wake_after_return := true);
      raise exn))

let call_checked_webhook ~route ~on_complete ~on_result ~authorize ~principal
    ~config ~access ~reserved ~export ~arguments =
  with_tool_call_owner (fun () -> call_exported_tool_on_owner ~webhook:(Some route)
    ~on_complete ~on_result ~authorize:(Some authorize) ~principal:(Some principal)
    ~config ~access ~reserved ~export ~arguments)

let call_exported_tool_with_authority ~on_complete ~on_result ~authorize ~principal
    ~config ~access ~reserved ~export ~arguments =
  with_tool_call_owner (fun () -> call_exported_tool_on_owner ~webhook:None ~on_complete ~on_result
    ~authorize ~principal ~config ~access ~reserved ~export ~arguments)

let call_captured_tool_request ~config ~access ~reserved ~export ~installation_id
    ~package_id ~tool ~configuration_revision ~(original : Lane_addon_tool_request_owner.Record.t)
    ~prepare_arguments =
  with_tool_call_owner (fun () ->
    with_tool_request_destination_on_owner ~config ~access ~reserved ~export
      ~prepare:(fun destination ->
        let* () = if destination.installation_id=installation_id
            && destination.package_id=package_id && destination.tool=tool
            && destination.configuration_revision=configuration_revision
            && Lane_addon_tool_request_owner.Record.installation_id original=installation_id
            && Lane_addon_tool_request_owner.Record.package_id original=package_id
            && Lane_addon_tool_request_owner.Record.tool original=tool
          then Ok () else Error (Host_refusal (Lane_addon_call_context.Rejected
            "Captured request no longer owns this configured tool destination")) in
        let store=Lane_addon_store.of_config config in
        (* The caller retained this original before it could reach a call, so
           the call writes nothing: it reads the record again and checks that
           it still names what the caller holds. *)
        let* ()=offload (fun () -> Lane_addon_tool_request_owner.confirm_listed ~store original)
          |> Result.map_error (fun error ->
            Unavailable (Lane_addon_tool_request_owner.error_to_string error)) in
        offload (fun () -> prepare_arguments ~max_reply_bytes:destination.max_reply_bytes)
        |> Result.map_error (fun detail -> Host_refusal (Lane_addon_call_context.Rejected detail)))
      ~use:(fun arguments -> call_exported_tool_on_owner ~webhook:None ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ())
          ~authorize:None ~principal:(Some Lane_addon_call_context.Operator)
          ~config ~access ~reserved ~export ~arguments))

let reconcile_captured_exact_replacement ~config ~access ~reserved ~export
    ~(original:Lane_addon_tool_request_owner.Record.t) ~(request:Lane_addon_exact.request) =
  Eio_context.run_on_owner_domain_joined (fun () ->
    let* prepared=with_tool_request_destination_on_owner ~config ~access ~reserved ~export
      ~prepare:(fun destination ->
        let* ()=if Lane_addon_tool_request_owner.Record.installation_id original=destination.installation_id
            && Lane_addon_tool_request_owner.Record.package_id original=destination.package_id
            && Lane_addon_tool_request_owner.Record.tool original=destination.tool
            && Lane_addon_tool_request_owner.Record.request_id original=request.request_id
          then Ok () else Error (Host_refusal (Lane_addon_call_context.Rejected
            "Original Exact ending belongs to another configured tool owner")) in
        let* m=match Hashtbl.find_opt managers (store_directory config) with
          | Some m -> Ok m | None -> Error (Unavailable "Original Add-on Runtime owner is unavailable") in
        let* e,owner=match Hashtbl.find_opt m.entries export.instance_id with
          | Some ({configuration=Some owner;_} as e) -> Ok (e,owner)
          | None | Some {configuration=None;_} ->
            Error (Unavailable "Original Exact ending requires its configured installation") in
        let* ()=offload (fun () -> Lane_addon_tool_request_owner.confirm_listed ~store:m.store original)
          |> Result.map_error (fun error -> Unavailable (Lane_addon_tool_request_owner.error_to_string error)) in
        let* authorize_request=match !exact_runner with
          | Some (_,authorize_request) -> Ok authorize_request
          | None -> Error (Unavailable "Original Exact host authority is unavailable") in
        let* _=authorize_request ~store:m.store ~declaration_id:owner.id ~package:e.package request
          |> Result.map_error (function
            | Lane_addon_exact.Unowned {reason} -> Host_refusal (Lane_addon_call_context.Rejected reason)
            | Undecided {detail} -> Unavailable detail) in
        let* schema=Option.to_result ~none:(Host_refusal (Lane_addon_call_context.Rejected
          "Original Exact ending lacks its captured schema")) request.schema in
        Ok (m.store,owner.id,e.package,authorize_request,schema))
      ~use:(fun value -> Ok value) in
    let store,declaration_id,package,authorize_request,schema=prepared in
    Lane_addon_exact.reconcile_replaced ~store ~declaration_id ~schema ~package ~authorize_request request
    |> Result.map_error (function
      | Lane_addon_exact.Recovery_invalid detail -> Host_refusal (Lane_addon_call_context.Rejected detail)
      | Recovery_unavailable detail -> Unavailable detail))

let call_exported_tool_with_principal = call_exported_tool_with_authority ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ()) ~authorize:None

let call_exported_tool = call_exported_tool_with_principal ~principal:None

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
let find m args = let* id = text args "instance_id" in
  match Hashtbl.find_opt m.entries id with Some e -> Ok e | None -> Error "unknown active instance"
(* The records of the cleanups this process is running. Each stands in place of
   the stored record of the same instance. *)
let recovery_bindings m =
  Hashtbl.to_seq_values m.recovering |> List.of_seq |> List.map (fun recovery ->
    let fields,state = match recovery with
      | Cleaning fields -> fields,Lifecycle.Detaching (failed_in fields)
      | Publishing_cleanup publication -> publication.fields,Lifecycle.Detaching (failed_in publication.fields)
      | Cleanup_request_failed (fields,message) ->
          fields,failed_after fields (Lifecycle.Persistence_failed ("cleanup request persistence: " ^ message))
      | Cleanup_unconfirmed (fields,message) ->
          fields,failed_after fields (Lifecycle.Cleanup_unconfirmed message)
      | Cleanup_commit_failed (publication,message) ->
          publication.fields,failed_after publication.fields (Lifecycle.Persistence_failed ("cleanup state persistence: " ^ message)) in
    replace_state fields state)
(* The stored records, judged on the thread that read them: a store keeps the
   record of every released instance, and judging them all on the owner domain
   would hold its other fibers. *)
type stored_reading = { judged : retained_reading; unreadable_files : retained_fault list }
let judge_stored (stored : Lane_addon_store.binding_reading) =
  { judged = split_retained stored.readable;
    unreadable_files = List.map fault_of_unreadable stored.unreadable }
let retained_reading m stored =
  let not_recovering fields = match List.assoc_opt "instance_id" fields with
    | Some (`String id) -> not (Hashtbl.mem m.recovering id) | _ -> true in
  let recovering = split_retained (recovery_bindings m) in
  { readable = List.filter (fun binding -> not_recovering binding.binding_fields) stored.judged.readable
      @ recovering.readable;
    faults = List.filter (fun fault -> not_recovering fault.fault_fields) stored.judged.faults
      @ recovering.faults @ stored.unreadable_files }
let read_retained_bindings m =
  let* stored = offload (fun () ->
    Lane_addon_store.read_bindings m.store |> Result.map judge_stored) in
  Ok (retained_reading m stored)
(* One instance's retained binding: only its file is read, with the same
   recovery overlay, so a cleanup in progress reads as it does in the whole
   reading. *)
let read_retained_binding m ~instance_id =
  let* stored = offload (fun () ->
    Lane_addon_store.read_binding m.store ~instance_id |> Result.map judge_stored) in
  Ok (retained_reading m stored)
let browser_service_status ~config ~access ~instance_id = Eio_context.run_on_owner_domain (fun () ->
  let root = store_directory config in
  match Hashtbl.find_opt managers root with
  | None -> Browser_unavailable
  | Some m -> match Hashtbl.find_opt m.entries instance_id with
    | Some e when can_read access e.visibility ->
        if e.stopping then Browser_retired else
        (match phase_of e with
         | Detaching|Detached -> Browser_retired
         | Failed _ ->
             (match e.connection with
              | Some connection when e.started ->
                  (match browser_service_of e connection with
                   | Some service -> Browser_refresh_needed service
                   | None -> Browser_unavailable)
              | None|Some _ -> Browser_unavailable)
         | Attached|Observing ->
             if not e.started then Browser_unavailable else
             match e.connection with
             | Some connection ->
                 (match browser_service_of e connection with
                  | Some service -> Browser_ready service
                  | None -> Browser_unavailable)
             | None -> Browser_unavailable)
    | Some _ -> Browser_unavailable
    | None ->
        (match read_retained_binding m ~instance_id with
         | Error _ -> Browser_unavailable
         | Ok reading ->
             let named binding=text binding.binding_fields "instance_id"=Ok instance_id in
             if List.exists (fun fault -> fault.fault_instance=Some instance_id) reading.faults
             then Browser_unavailable else
             match List.filter named reading.readable with
             | [binding] when can_read access binding.read_visibility ->
                 (match lifecycle_of_fields binding.binding_fields with
                  | Ok (Lifecycle.Detached _|Detaching _) -> Browser_retired
                  | Ok (Attached|Observing|Failed _) | Error _ -> Browser_unavailable)
             | []|[_]|(_::_::_) -> Browser_unavailable))
let is_live m (binding : retained_binding) =
  match List.assoc_opt "instance_id" binding.binding_fields with
  | Some (`String id) -> Hashtbl.mem m.entries id
  | _ -> false
let without_live m reading =
  { reading with readable = List.filter (fun binding -> not (is_live m binding)) reading.readable }
let historical m =
  let* reading = read_retained_bindings m in
  Ok (without_live m reading)
(* The record decoder the inventory applies to one retained binding file.
   [recovering] names the instances this process is still cleaning up; it only
   changes the projected phase, never whether a record is read, so it is asked
   of the decoded record and not of the decoder. *)
let retained_inventory_instance path json
  : (recovering:(string -> bool) -> inventory_instance, retained_fault_reason) result =
  let invalid result = Result.map_error (fun detail -> Record_invalid detail) result in
  let* () = invalid (unique_json json) in
  let* fields = match json with
    | `Assoc fields -> Ok fields
    | _ -> invalid (Error "expected an object") in
  let* _visibility = read_authority fields in
  let* instance_id = invalid (text fields "instance_id") in
  let* () = match path with
    | None -> Ok () (* In-process cleanup owns this already-admitted record. *)
    | Some path when Filename.basename path = Lane_addon_store.digest instance_id ^ ".json" -> Ok ()
    | Some _ -> invalid (Error "binding filename does not match its instance identity") in
  let* incarnation = invalid (text fields "incarnation") in
  let* () = if incarnation=instance_id then Ok ()
    else invalid (Error "retained incarnation does not match its instance identity") in
  let* run_id = invalid (text fields "run_id") in
  let* package_id = invalid (text fields "addon_id") in
  let* title = invalid (text fields "title") in
  let* package_revision = invalid (text fields "revision") in
  let* ui_category = invalid (match List.assoc_opt "package" fields with
    | None -> Ok None
    | Some (`Assoc package) -> (match List.assoc_opt "ui_category" package with
        | None -> Ok None
        | Some value -> Lane_addon_category.of_json value |> Result.map Option.some)
    | Some _ -> Error "invalid retained package metadata") in
  let* configuration = match List.assoc_opt "configuration" fields with
    | None -> invalid (Error "missing retained configuration owner")
    | Some _ -> invalid (configuration_of_fields fields) in
  let* recorded = invalid (lifecycle_of_fields fields) in
  Ok (fun ~recovering ->
    let state = match recorded with
      | Lifecycle.Detached release -> Lifecycle.Detached release
      | Lifecycle.Failed failed -> Lifecycle.Failed failed
      | Lifecycle.Detaching previous when recovering instance_id ->
          Lifecycle.Detaching previous
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ ->
          Lifecycle.Failed (Lifecycle.failed Lifecycle.Previous_process) in
    {instance_id;incarnation;run_id;package_id;title;package_revision;ui_category;
      configuration;presence=Retained;phase=Lifecycle.project state})
let check_inventory_record ~path json =
  match retained_inventory_instance (Some path) json, json with
  | Ok _, _ -> Ok ()
  | Error _, `Assoc fields when owner_is_terminal (owner_of_fields fields) fields -> Ok ()
  | Error reason, _ -> Error (retained_fault_message reason)
let live_instance (e : entry) =
  { instance_id=e.instance_id; incarnation=e.instance_id; run_id=e.run_id;
    package_id=e.package.id; title=e.package.title; package_revision=e.package.revision;
    ui_category=e.package.ui_category;
    configuration=e.configuration; presence=Live; phase=phase_of e }
let live_instances ~config = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt managers (store_directory config) with
  | None -> []
  | Some m -> List.map live_instance (entries m))
(* The stored records are decoded on the thread that read them, as
   [read_retained_bindings] judges them. What this process holds, its live
   workers and its cleanups, is then laid over the decoded records on the
   owner domain. *)
let inventory_at_root ~root =
  let decode path json =
    Result.map_error (fun reason ->
      let owner, terminal = match json with
        | `Assoc fields -> let owner = owner_of_fields fields in owner, owner_is_terminal owner fields
        | _ -> Owner_unreadable, false in
      { issue_path = Option.value ~default:root path; issue_owner = owner;
        issue_terminal = terminal; issue_reason = reason })
      (retained_inventory_instance path json) in
  let stored, decoded = offload (fun () ->
    let stored = Lane_addon_store.binding_inventory ~root in
    stored, List.map (fun (path,json) ->
      let named = match json with
        | `Assoc fields -> Result.to_option (text fields "instance_id")
        | _ -> None in
      named, decode (Some path) json) stored.records) in
  let manager = Hashtbl.find_opt managers root in
  let live = match manager with
    | None -> []
    | Some m -> List.map live_instance (entries m) in
  let is_live instance_id = Option.exists (fun m -> Hashtbl.mem m.entries instance_id) manager in
  let recovering instance_id = Option.exists (fun m -> Hashtbl.mem m.recovering instance_id) manager in
  let pending = match manager with
    | None -> []
    | Some m -> List.map (decode None) (recovery_bindings m) in
  let stored_issues = List.map (fun (path, detail) ->
    { issue_path = path; issue_owner = Owner_unreadable; issue_terminal = false;
      issue_reason = Store_unreadable detail }) stored.issues in
  let records = List.filter_map (fun (named, record) ->
    if Option.exists recovering named then None else Some record) decoded in
  let retained,issues = List.fold_left (fun (values,issues) -> function
    | Error issue -> values,issue::issues
    | Ok instance ->
        let value : inventory_instance = instance ~recovering in
        if is_live value.instance_id then values,issues else value::values,issues)
    ([],stored_issues) (records @ pending) in
  {instances=List.sort (fun (a : inventory_instance) b -> String.compare a.instance_id b.instance_id) (live @ retained);
   issues=List.sort_uniq Stdlib.compare issues}
let inventory_issue_message (issue : inventory_issue) =
  issue.issue_path ^ ": " ^ retained_fault_message issue.issue_reason
(* The same owner-domain observation serves Inspect and the common inventory.
   The supplied inventory was captured after retained filesystem reads; no work
   is started, reconciled or cleaned by this projection. *)
let configuration_application m ~access ~(reading : configuration_reading)
    ~(inventory : inventory option) (d : Lane_addon_config.declaration) =
  match inventory with
  | None ->
      let live_running =
        Hashtbl.to_seq_values m.entries
        |> Seq.exists (fun (e : entry) ->
          can_read access e.visibility
          && e.running && e.started && not e.stopping
          && match e.configuration with
             | Some owner -> owner.id = d.id || owner.source_path = d.source_path
             | None -> false)
      in
      let status_note =
        if not d.enabled then "비활성 선언 (상세 실행 이력은 운영자 권한 필요)"
        else if live_running then "활성 워커 실행 중 (세부 이력은 운영자 권한 필요)"
        else "상세 적용 상태는 운영자 권한에서 확인 가능"
      in
      Lane_addon_application.Unknown [status_note]
  | Some inventory ->
      let workers = inventory.instances |> List.filter_map (fun (item : inventory_instance) ->
        match item.configuration with
        | None -> None
        | Some owner when owner.id <> d.id && owner.source_path <> d.source_path -> None
        | Some owner ->
            let activity = match item.presence with
              | Retained -> (match item.phase with
                  | Detached -> Lane_addon_application.Stopped
                  | Detaching -> Stopping
                  | Failed detail -> Worker_failed detail
                  | Attached | Observing -> Starting)
              | Live -> (match Hashtbl.find_opt m.entries item.instance_id with
                  | None -> Lane_addon_application.Stopping
                  | Some e -> match phase_of e with
                      | Failed detail -> Worker_failed detail
                      | Detached when not e.running && not e.cleanup_running -> Stopped
                      | Detached | Detaching -> Stopping
                      | Attached | Observing when e.stopping -> Stopping
                      | Attached | Observing ->
                          if e.running && e.started then Running else Starting) in
            Some {Lane_addon_application.instance_id=item.instance_id;
              matches_desired=owner.id=d.id && owner.source_path=d.source_path && owner.revision=d.revision;
              activity}) in
      let issues = reading.issues |> List.filter_map (fun (issue : Lane_addon_config.issue) ->
        if issue.source_path=reading.directory || issue.source_path=d.source_path || issue.id=Some d.id
        then Some issue.message else None) in
      (* A record that names another declaration says nothing about
         this one. A record whose owner cannot be read could be any
         declaration's worker, so it leaves every reading incomplete.
         A detached record that names this one holds no worker; it is
         listed for the operator and leaves the reading complete. *)
      let concerns = List.filter (fun (issue : inventory_issue) ->
        owner_concerns ~id:d.id ~source_path:d.source_path issue.issue_owner
        && not issue.issue_terminal) inventory.issues in
      let unattributed = List.exists (fun (issue : inventory_issue) ->
        match issue.issue_owner with
        | Owner_unreadable -> true
        | Owned_by _ | Unowned -> false) inventory.issues in
      Lane_addon_application.observe ~enabled:d.enabled
        ~complete:(reading.snapshot.complete && not unattributed)
        ~issues:(issues @ List.map inventory_issue_message concerns) ~workers
let storage_installations ~config = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt managers (store_directory config) with
  | None -> []
  | Some m -> entries m |> List.filter_map storage_identity |> List.sort_uniq Stdlib.compare)

let persisted_binding m id =
  let* reading = runtime_result (read_retained_binding m ~instance_id:id) in
  let named (binding : retained_binding) = match text binding.binding_fields "instance_id" with
    | Ok found -> String.equal found id | Error _ -> false in
  match List.find_opt named reading.readable with
  | Some binding -> Ok binding.binding_fields
  | None ->
      (match List.find_opt (fun fault -> fault.fault_instance = Some id) reading.faults with
       | Some fault -> Error (Runtime_failed (retained_fault_message fault.fault_reason))
       | None -> Error (Request_rejected "Lane instance is unavailable to this caller"))
type cleanup_writer = store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t option -> (unit,string) result
let cleanup_writer_key : cleanup_writer Eio.Fiber.key = Eio.Fiber.create_key ()
let default_cleanup_writer ~store ~instance_id = function
  | None -> Lane_addon_store.remove_binding store ~instance_id
  | Some json -> Lane_addon_store.save_binding store ~instance_id json
let publish_cleanup m ~id ~writer publication =
  Hashtbl.replace m.recovering id (Publishing_cleanup publication);
  let persisted =
    try offload (fun () -> writer ~store:m.store ~instance_id:id publication.terminal) with
    | Eio.Cancel.Cancelled _ as exn ->
        Hashtbl.replace m.recovering id (Cleanup_commit_failed (publication,"publication cancelled"));
        raise exn
    | exn -> Error (Printexc.to_string exn) in
  match persisted with
  | Ok () ->
      Hashtbl.remove m.recovering id;
      notify_retained m ~instance_id:id publication.fields;
      if is_detached publication.terminal_state then m.configuration_nudge ()
  | Error message ->
      (* Keep the owner even after rename/unlink. The next maintenance beat
         retries only publication: successful resource release is not replayed. *)
      Hashtbl.replace m.recovering id (Cleanup_commit_failed (publication,message));
      Log.Misc.error "Lane recovered cleanup persistence: %s" message
let fork_recovery ~sw m ~id ~on_failure work =
  (* Cancellation can occur while scheduling, before the child starts. Keep
     the same retry obligation as a cancellation inside its work. *)
  try fork_isolated ~sw work with
  | Eio.Cancel.Cancelled _ as exn ->
      Hashtbl.replace m.recovering id (on_failure (Printexc.to_string exn)); raise exn
  | exn -> Hashtbl.replace m.recovering id (on_failure (Printexc.to_string exn)); raise exn
(* [wait] runs the work in the caller's fiber, so the caller can read how the
   cleanup ended. *)
let run_recovery ~sw ~wait m ~id ~on_failure work =
  if wait then
    (try work () with exn ->
       Hashtbl.replace m.recovering id (on_failure (Printexc.to_string exn)); raise exn)
  else fork_recovery ~sw m ~id ~on_failure work

(* What a retained record's cleanup came to by the time the call returned. *)
type detach_outcome =
  | Already_detached
  | In_progress  (* another cleanup of this record is still running *)
  | Started      (* forked; its result is published later *)
  | Finished of Lifecycle.state

let historical_detach ~sw ?(wait = false) m fields =
  let* id = text fields "instance_id" in
  let* previous = lifecycle_of_fields fields in
  let writer = Option.value ~default:default_cleanup_writer (Eio.Fiber.get cleanup_writer_key) in
  match Hashtbl.find_opt m.recovering id with
  | Some (Cleaning _ | Publishing_cleanup _) ->
      Ok (replace_state fields (Lifecycle.Detaching (failed_in fields)), In_progress)
  | Some (Cleanup_commit_failed (publication,_)) ->
      Hashtbl.replace m.recovering id (Publishing_cleanup publication);
      run_recovery ~sw ~wait m ~id ~on_failure:(fun detail -> Cleanup_commit_failed (publication,detail))
        (fun () -> publish_cleanup m ~id ~writer publication);
      Ok (replace_state fields (Lifecycle.Detaching (failed_in fields)),
          if wait then Finished publication.terminal_state else Started)
  | None when is_detached previous -> Ok (`Assoc fields, Already_detached)
  | None | Some (Cleanup_request_failed _ | Cleanup_unconfirmed _) ->
    let* authority,resource = retained_execution fields in
    let* seq = match List.assoc_opt "observation_seq" fields with
      | Some (`Int n) when n >= 0 -> Ok n
      | _ -> Error "missing persisted observation sequence" in
    let* package = match List.assoc_opt "package" fields with
      | Some json -> object_ json | None -> Error "missing persisted package" in
    let* run_id = text fields "run_id" in
    let* retained_runtime = retained_runtime package in
    let* package_id = text package "id" in
    let* package_revision = text package "revision" in
    let* configuration = configuration_of_fields fields in
    let* state_storage = match List.assoc_opt "state_storage" package with
      | None | Some (`String "ephemeral") -> Ok Ephemeral
      | Some (`String "persistent") -> Ok Persistent
      | Some _ -> Error "invalid retained state storage" in
    let* state_owner = state_owner_for ~store:m.store ~instance_id:id ~package_id
        ~configuration state_storage in
    let* () = match authority,retained_runtime with
      | None,_ -> Ok ()
      | Some (Lifecycle.Container_authority owned),Some runtime when owned.runtime=runtime -> Ok ()
      | Some (Lifecycle.Native_admission owned),None ->
          let expected = match configuration with Some owner -> owner.id | None -> id in
          if owned.installation_id=expected then Ok () else Error "native installation authority mismatch"
      | Some (Lifecycle.Container_authority _ | Lifecycle.Native_admission _),(None | Some _) ->
          Error "retained execution authority differs from package runtime" in
    let detaching = replace_state fields (Lifecycle.Detaching (failed_in fields)) in
    Hashtbl.replace m.recovering id (Cleaning fields);
    let intent =
      try offload (fun () -> Lane_addon_store.save_binding m.store ~instance_id:id detaching) with
      | Eio.Cancel.Cancelled _ as exn ->
          Hashtbl.replace m.recovering id (Cleanup_request_failed (fields,"publication cancelled"));
          raise exn
      | exn -> Error (Printexc.to_string exn) in
    let* () = match intent with
      | Ok () -> notify_retained m ~instance_id:id fields; Ok ()
      | Error message -> Hashtbl.replace m.recovering id (Cleanup_request_failed (fields,message)); Error message in
    let backend = backend ~store:m.store ~artifact_store:m.artifact_store () in
    let finished = ref None in
    run_recovery ~sw ~wait m ~id ~on_failure:(fun detail -> Cleanup_unconfirmed (fields,detail)) (fun () ->
      let result = match authority with
        | None -> check_release ~instance_id:id ~authority ~resource Lifecycle.Never_created
        | Some owner ->
            (try backend.recover_stop ~state_owner ~instance_id:id ~authority:owner ~resource with
             | Eio.Cancel.Cancelled _ as exn ->
                 Hashtbl.replace m.recovering id (Cleanup_unconfirmed (fields,"cleanup cancelled before its result was confirmed"));raise exn
             | exn -> Error (Lifecycle.Cleanup_unconfirmed (Printexc.to_string exn)))
            |> fun result -> let* release = result in check_release ~instance_id:id ~authority ~resource release in
      let state = match result with
        | Ok release -> Lifecycle.Detached release | Error failure -> failed_after fields failure in
      finished := Some state;
      let terminal =
        if leaves_no_record ~seq ~resource state
        then None else Some (replace_state fields state) in
      let publication = {fields;terminal;terminal_state=state} in
      (* Event publication can yield. The cleanup result already exists, so
         preserve its storage obligation before reporting the resource event. *)
      Hashtbl.replace m.recovering id (Publishing_cleanup publication);
      (try
         (* A log call that raises is a publication failure like the rest of
            this block: the obligation is kept and the next beat retries it. *)
         (match result with
          | Ok _ -> log_detached ~configuration ~package_id ~run_id ~instance_id:id
          | Error failure -> log_cleanup_failure id package_id resource failure);
         Lane_addon_resource_events.publish
           (match result with
            | Ok _ -> Lane_addon_resource_events.Release_confirmed
            | Error _ -> Lane_addon_resource_events.Release_incomplete)
           { instance_id = id; run_id; package_id; package_revision;
             resource;
             detail = (match result with Ok _ -> None | Error failure -> Some (Lifecycle.failure_detail failure)) };
         publish_cleanup m ~id ~writer publication
       with
       | Eio.Cancel.Cancelled _ as exn ->
           Hashtbl.replace m.recovering id (Cleanup_commit_failed (publication,"result publication cancelled"));
           raise exn
       | exn ->
           Hashtbl.replace m.recovering id (Cleanup_commit_failed (publication,Printexc.to_string exn));
           raise exn));
    Ok (detaching, if not wait then Started else
          match !finished with Some state -> Finished state | None -> In_progress)
(* The operator takes over the resources of a native instance whose cleanup
   could not be confirmed. The host
   still confirms what it can observe, in [native_retain]. What it cannot
   observe, an allocation's contents, is not inferred: the
   record says the operator took it over, and the declaration may start a new
   instance. A refusal changes nothing. *)
let retain_unconfirmed m args =
  let* id = request_result (text args "instance_id") in
  let refused detail = Error (Request_rejected detail) in
  Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    if Hashtbl.mem m.entries id then
      refused "this Lane instance is still held by this server process; use Detach"
    else
    let previous = Hashtbl.find_opt m.recovering id in
    match previous with
    | Some (Cleaning _ | Publishing_cleanup _ | Cleanup_commit_failed _) ->
        refused "cleanup of this instance is in progress; repeat once it ends"
    | None | Some (Cleanup_request_failed _ | Cleanup_unconfirmed _) ->
    let* fields = persisted_binding m id in
    let* state = runtime_result (lifecycle_of_fields fields) in
    let* failed = match state with
      | Lifecycle.Failed ({cause = Lifecycle.Cleanup_unconfirmed _; _} as failed) -> Ok failed
      | Lifecycle.Failed {cause = (Lifecycle.Engine_unreachable _ | Engine_mismatch _ | Slot_foreign _
          | Slot_predecessor_unremovable _ | Worker_failed _ | Persistence_failed _ | Previous_process
          | Effect_outcome_unknown _); _}
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ ->
          refused "only a failed instance whose cleanup was not confirmed can be retained" in
    let* authority,resource = runtime_result (retained_execution fields) in
    let* installation_id = match authority with
      | Some (Lifecycle.Native_admission {installation_id}) -> Ok installation_id
      | None | Some (Lifecycle.Container_authority _) ->
          refused "only a native instance can be retained; a container's engine confirms its absence" in
    let* configuration = runtime_result (configuration_of_fields fields) in
    let expected = match configuration with Some owner -> owner.id | None -> id in
    let* () = if installation_id = expected then Ok ()
      else Error (Runtime_failed "native installation authority mismatch") in
    (* Checked before anything is written: [native_retain] answers with this
       exact installation and incarnation. *)
    let* (_ : Lifecycle.release) =
      check_release ~instance_id:id ~authority ~resource (Lifecycle.Native_retained {installation_id;instance_id=id})
      |> Result.map_error (fun failure -> Request_rejected (Lifecycle.failure_detail failure)) in
    let restore () = match previous with
      | None -> Hashtbl.remove m.recovering id
      | Some recovery -> Hashtbl.replace m.recovering id recovery in
    Hashtbl.replace m.recovering id (Cleaning fields);
    let retained = try native_retain ~store:m.store ~installation_id ~instance_id:id with
      | Eio.Cancel.Cancelled _ as exn -> restore (); raise exn
      | exn -> Error (Browser_addon_socket.Retained_record_unconfirmed (Printexc.to_string exn)) in
    match retained with
    | Error (Browser_addon_socket.Retain_refused detail) ->
        restore (); refused ("the host could not confirm what it observes: " ^ detail)
    | Error (Browser_addon_socket.Retained_record_unconfirmed detail) ->
        (* The binding still says Failed, so the next cleanup pass reads the
           acquisition record and records whatever it finds. *)
        restore ();
        Error (Runtime_failed ("the retained record was not confirmed written; the allocation may already be retained, and the next cleanup pass records this instance from what it finds: " ^ detail))
    | Ok release ->
    (* [native_release] names the installation and incarnation checked above;
       a mismatch here would follow a write, so it is never a refusal. *)
    match check_release ~instance_id:id ~authority ~resource release with
    | Error failure ->
        restore ();
        Error (Runtime_failed ("the allocation was answered for, but its release does not match the retained authority: "
          ^ Lifecycle.failure_detail failure))
    | Ok release ->
        let state = Lifecycle.Detached release in
        let terminal = replace_state fields state in
        let publication = {fields; terminal = Some terminal; terminal_state = state} in
        let writer = Option.value ~default:default_cleanup_writer (Eio.Fiber.get cleanup_writer_key) in
        (* The release already holds. As in [historical_detach], a raising log
           call is a publication failure: the next maintenance beat retries
           only the publication. *)
        (try
           (match release with
            | Lifecycle.Native_retained _ ->
                Log.Misc.warn "Lane Add-on instance %s was retained by the operator; resources not confirmed released stay in place (%s)"
                  id (Lifecycle.failed_to_string failed)
            | Lifecycle.Native_released _ | Lifecycle.Never_created | Lifecycle.Released _ ->
                Log.Misc.info "Lane Add-on instance %s asked to be retained was found released (%s)"
                  id (Lifecycle.failed_to_string failed));
           publish_cleanup m ~id ~writer publication
         with
         | Eio.Cancel.Cancelled _ as exn ->
             Hashtbl.replace m.recovering id (Cleanup_commit_failed (publication,"retain publication cancelled"));
             raise exn
         | exn -> Hashtbl.replace m.recovering id (Cleanup_commit_failed (publication,Printexc.to_string exn)));
        match Hashtbl.find_opt m.recovering id with
        | None -> Ok terminal
        | Some (Cleanup_commit_failed (_,detail)) ->
            Error (Runtime_failed ("retained, but the record was not saved; the next maintenance pass saves it: " ^ detail))
        | Some (Cleaning _ | Cleanup_request_failed _ | Cleanup_unconfirmed _ | Publishing_cleanup _) ->
            Error (Runtime_failed "retained, but the record's publication did not finish"))

(* Minimal rack-wiring projection of [declaration.binding] for non-operator
   Read_auth callers already admitted by [reads_declaration]. Retains only
   source/record identifiers and target installation/port links ([sources],
   optional [records]) and omits unattached binding parameters
   ([Snapshot_file.path], browser tab/request selectors, record grant scopes,
   and package-specific [binding] keys). Declaration [source_path], [package],
   and live/retained worker records keep their existing read surface. *)
let declaration_binding_projection binding =
  let source_json = function
    | Lane_addon_sources.Snapshot_file { id; _ } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Snapshot_file_kind)]
    | Lane_addon_sources.Msx_capture { id } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Msx_capture_kind)]
    | Lane_addon_sources.Dos_capture { id } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Dos_capture_kind)]
    | Lane_addon_sources.Lane_output { id; installation_id; output_id } ->
        `Assoc (["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Lane_output_kind);
          "installation_id", `String installation_id]
          @ (match output_id with None -> [] | Some out -> ["output_id", `String out]))
    | Lane_addon_sources.Browser_document { id; installation_id; _ } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Browser_document_kind);
          "installation_id", `String installation_id] in
  let record_json grant =
    let kind = match grant with
      | Lane_addon_records.Board _ -> "board"
      | Lane_addon_records.Repository _ -> "repository"
      | Lane_addon_records.Wiki _ -> "wiki"
      | Lane_addon_records.Github_pulls _ -> "github_pulls" in
    `Assoc ["source_id", `String (Lane_addon_records.source_id grant); "kind", `String kind] in
  match Lane_addon_sources.parse binding, Lane_addon_records.grants_of_binding binding with
  | Ok sources, Ok grants ->
      let records_field = match grants with
        | [] -> []
        | _ :: _ -> ["records", `List (List.map record_json grants)] in
      `Assoc (("sources", `List (List.map source_json sources)) :: records_field)
  | Error _, (Ok _ | Error _) | Ok _, Error _ -> `Null

(* [Brief] leaves out what one instance's own read holds: its package and its
   binding. Why a declaration does not run stays in either form. *)
type configuration_detail = Whole | Brief
let configuration_json ?(detail = Whole) m ~access =
  match m.configuration_status with
  | None -> `Null
  | Some reading ->
      let operator = match access with
        | Lane_addon_sources.Operator_configuration -> true
        | Keeper _ | Unauthenticated -> false in
      let visible = reads_declaration m ~access in
      (* This read observes durable cleanup and current live owners. It never
         reconciles or nudges a retry. Read after the filesystem offload so that
         live state is captured back on its owner domain. *)
      let inventory = if operator then Some (inventory_at_root ~root:(Lane_addon_store.root m.store)) else None in
      let nullable = function None -> `Null | Some value -> `String value in
      let declaration (d : Lane_addon_config.declaration) =
        let live = entries m |> List.filter (fun e -> match e.configuration with
          | Some owner -> owner.id = d.id && can_read access e.visibility | None -> false) in
        let active = match live with [e] -> Some e | [] | _ :: _ -> None in
        let application = configuration_application m ~access ~reading ~inventory d in
        let visibility = match List.assoc_opt d.id m.configuration_visibility with
          | Some vis when can_read access vis -> visibility_to_json vis
          | Some _ | None -> `Null in
        let binding = match access with
          | Lane_addon_sources.Operator_configuration -> d.binding
          | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated ->
              declaration_binding_projection d.binding in
        let webhook_outputs = Lane_webhook_config.inbound_output_ids d.webhooks in
        let webhook_actions = Lane_webhook_config.outbound_action_ids d.webhooks in
        `Assoc (["id", `String d.id; "source_path", `String d.source_path; "enabled", `Bool d.enabled;
          "title", `String d.package.title; "run_id", `String d.run_id;
          "source_revision", `String d.source_revision;
          "desired_revision", `String d.revision;
          "applied_revision", nullable (Option.bind active (fun e -> Option.map (fun owner -> owner.revision) e.configuration));
          "instance_id", nullable (Option.map (fun (e : entry) -> e.instance_id) active);
          "visibility", visibility;
          "application", Lane_addon_application.to_json application]
          @ (match detail with
             | Whole -> ["package", package_to_json d.package; "binding", binding]
             | Brief -> [])
          @ (if webhook_outputs = [] then [] else ["webhook_outputs", `List (List.map (fun s -> `String s) webhook_outputs)])
          @ (if webhook_actions = [] then [] else ["webhook_actions", `List (List.map (fun s -> `String s) webhook_actions)])
          @ (match d.package.ui_category with None -> []
             | Some category -> ["ui_category", Lane_addon_category.to_json category])) in
      (* Unreadable retained records are read at this call, not at the last
         reconciliation, and are listed for the operator beside the
         reconciliation's own issues. *)
      let unreadable = match inventory with
        | None -> []
        | Some inventory -> List.map (fun (issue : inventory_issue) ->
            let source_path, id = match issue.issue_owner with
              | Owned_by owner -> owner.source_path, `String owner.id
              | Unowned | Owner_unreadable -> issue.issue_path, `Null in
            `Assoc ["source_path", `String source_path; "id", id;
              "message", `String (inventory_issue_message issue)]) inventory.issues in
      let superseded = match operator, reading.superseded with
        | true, Some (count : Lane_addon_superseded.count) ->
            ["superseded", `Assoc ["eligible", `Int (List.length count.eligible);
              "protected", `Int count.protected; "diverging_bindings", `Int count.diverging_bindings;
              "diverging_groups", `Int count.diverging_groups]]
        | true, None | false, (None | Some _) -> [] in
      `Assoc (["directory", `String reading.directory; "complete", `Bool reading.snapshot.complete;
        "issues", `List (reading.issues |> List.filter (fun (issue : Lane_addon_config.issue) ->
          operator || Option.exists visible issue.id) |> List.map (fun (issue : Lane_addon_config.issue) ->
            `Assoc ["source_path", `String issue.source_path; "id", nullable issue.id; "message", `String issue.message])
          |> fun listed -> listed @ unreadable);
        "declarations", `List (reading.snapshot.declarations |> List.filter (fun (d : Lane_addon_config.declaration) -> visible d.id)
          |> List.map declaration)] @ superseded)
(* Nearly every retained binding is a detached instance, so a reader that
   shows only what runs asks for [Live_only] and none of them is built. The
   directory is read either way: one that cannot be listed fails both. *)
type retained_instances = With_retained | Live_only
(* The answer, and the installations it shows. *)
let snapshot m ~access ~retained:wanted ?instance_id () =
  let* reading = historical m in
  let live = entries m |> List.filter (fun e ->
    can_read access e.visibility && Option.fold ~none:true ~some:(String.equal e.instance_id) instance_id) in
  let past = List.filter (fun (binding : retained_binding) ->
    Option.fold ~none:true ~some:(fun id ->
      List.assoc_opt "instance_id" binding.binding_fields = Some (`String id)) instance_id
    && can_read access binding.read_visibility) reading.readable in
  let* () = if Option.is_some instance_id && live = [] && past = []
    then
      (* An operator asking for one instance is told its record is unreadable;
         any other caller learns nothing about an unreadable record. *)
      match access, List.find_opt (fun fault -> fault.fault_instance = instance_id) reading.faults with
      | Lane_addon_sources.Operator_configuration, Some fault -> Error (retained_fault_message fault.fault_reason)
      | Lane_addon_sources.Operator_configuration, None
      | Keeper _, _ | Unauthenticated, _ -> Error "Lane instance is unavailable to this caller"
    else Ok () in
  let retained (binding : retained_binding) =
    let fields = binding.binding_fields in
    let state = match lifecycle_of_fields fields with
      | Ok (Lifecycle.Detached release) -> Lifecycle.Detached release
      | Ok (Lifecycle.Failed failed) -> Lifecycle.Failed failed
      | Ok (Lifecycle.Detaching previous) when (match text fields "instance_id" with
          | Ok id -> Hashtbl.mem m.recovering id | Error _ -> false) -> Lifecycle.Detaching previous
      | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _) | Error _ ->
          Lifecycle.Failed (Lifecycle.failed Lifecycle.Previous_process) in
    `Assoc (("runtime_presence", `String "retained")
      :: ("phase", phase_to_json (Lifecycle.project state))
      :: ("lifecycle", Lifecycle.state_to_json state)
      :: ("configuration", Option.fold ~none:`Null ~some:configuration_owner_json binding.binding_owner)
      :: (fields |> List.remove_assoc "runtime_presence"
          |> List.remove_assoc "phase" |> List.remove_assoc "lifecycle"
          |> List.remove_assoc "configuration")) in
  let past = match wanted with With_retained -> past | Live_only -> [] in
  let installations = List.map installation_name live
    @ List.filter_map (fun (binding : retained_binding) ->
        match binding.binding_owner, text binding.binding_fields "instance_id" with
        | configuration, Ok instance_id -> Some (name_installation ~instance_id configuration)
        | Some owner, Error _ -> Some owner.id
        | None, Error _ -> None) past in
  let output = { rows = List.concat_map (fun (e : entry) -> e.output.rows) live;
    coverage = List.concat_map (fun e -> status_coverage e :: e.output.coverage) live } in
  (* [stopping] is not in the phase: a worker that failed and is being retired
     keeps [failed] until its cleanup ends, and Restart refuses it. *)
  let live_json (entry : entry) = `Assoc (("runtime_presence", `String "live")
      :: ("host_requests", host_status_json entry.host_status)
      :: ("stopping", `Bool entry.stopping)
      :: restart_request_field entry :: entry_fields entry) in
  Ok (`Assoc (("configuration", configuration_json m ~access)
    :: ("instances", `List (List.map live_json live @ List.map retained past)) :: output_fields output),
    installations)
(* On 2026-12-22 one workspace kept 621 instances and 14 of them were attached:
   the whole snapshot was 3 MB, and a reader saw the head of it. The answer, and
   the installations whose text it holds: of a worker it tells only a failure. *)
let live_listing m ~access =
  (* First: it yields while it reads the declarations, and the instances below
     have to be the ones it names. *)
  let configuration = configuration_json ~detail:Brief m ~access in
  let readable = entries m |> List.filter (fun (e : entry) -> can_read access e.visibility) in
  let instance (e : entry) =
    `Assoc ["instance_id", `String e.instance_id;
      "declaration_id", Option.fold ~none:`Null ~some:(fun owner -> `String owner.id) e.configuration;
      "title", `String e.package.title; "run_id", `String e.run_id;
      "phase", phase_to_json (Lifecycle.project e.state); "stopping", `Bool e.stopping;
      "rows_count", `Int (List.length e.output.rows);
      "takes_actions", `Bool (Option.is_some e.package.action_tool)] in
  `Assoc ["instances", `List (List.map instance readable); "configuration", configuration],
  List.map installation_name (List.filter tells_a_failure readable)
(* An unreadable record has no recorded reader, so it cannot be shown to
   anyone but the operator. Every caller still learns that the reading is
   incomplete. *)
let unreadable_coverage ~access faults =
  match access, faults with
  | (Lane_addon_sources.Operator_configuration | Keeper _ | Unauthenticated), [] -> []
  | Lane_addon_sources.Operator_configuration, _ :: _ ->
      List.map (fun fault ->
        let source_id = Option.value ~default:"unnamed-retained-binding" fault.fault_instance in
        { source_id; incarnation = source_id; cursor = None; complete = false;
          detail = Some (retained_fault_message fault.fault_reason) }) faults
  | (Keeper _ | Unauthenticated), _ :: _ ->
      [{ source_id = "unreadable-retained-bindings"; incarnation = "unreadable-retained-bindings";
         cursor = None; complete = false;
         detail = Some (Printf.sprintf "%d retained bindings cannot be read" (List.length faults)) }]
(* The answer, and the installations it shows. *)
let slice m ~access args =
  let optional_text key = match List.assoc_opt key args with
    | None -> Ok None | Some _ -> Result.map Option.some (text args key) in
  let optional_time key = match List.assoc_opt key args with
    | None -> Ok None | Some (`Int n) -> Ok (Some (float_of_int n))
    | Some (`Float t) when Float.is_finite t -> Ok (Some t)
    | _ -> Error (key ^ " requires a finite epoch timestamp") in
  let* run_id = request_result (optional_text "run_id") in let* lane_id = request_result (optional_text "lane_id") in
  let* since = request_result (optional_time "since") in let* until = request_result (optional_time "until") in
  let* () = match since, until with Some a, Some b when a > b -> Error (Request_rejected "since exceeds until") | _ -> Ok () in
  let* instance_id = request_result (optional_text "instance_id") in
  (* A row's lane is named by its instance and the package's own name for it
     ([e.instance_id ^ "/" ^ row.lane_id]), so one lane is in one record. The
     package's name alone matched no row, and finding that out read every
     record: 16 such calls took 3,105 seconds in the week to 2026-12-22. *)
  let* lane_instance = match lane_id with
    | None -> Ok None
    | Some lane ->
        (match String.index_opt lane '/' with
         | Some slash -> Ok (Some (String.sub lane 0 slash))
         | None -> Error (Request_rejected
             "lane_id is \"<instance_id>/<lane>\", as a row carries it. For every lane of one instance pass instance_id; masc_lane_inspect lists the running instances.")) in
  let* named = match instance_id, lane_instance with
    | Some instance, Some of_lane when not (String.equal instance of_lane) ->
        Error (Request_rejected "lane_id belongs to another instance than instance_id")
    | Some instance, (Some _ | None) | None, Some instance -> Ok (Some instance)
    | None, None -> Ok None in
  let* reading = runtime_result (match named with
    | None -> read_retained_bindings m
    | Some instance_id -> read_retained_binding m ~instance_id) in
  (* The reading of one instance can still carry the fault of another whose
     cleanup is being recovered. A fault that names no instance is the opened
     file's own: it is not JSON, so nothing in it could be read. *)
  let faults = match named with
    | None -> reading.faults
    | Some instance -> List.filter (fun fault ->
        Option.fold ~none:true ~some:(String.equal instance) fault.fault_instance) reading.faults in
  let* selected = match named with
    | None -> Ok reading.readable
    | Some instance ->
        (match List.filter (fun (binding : retained_binding) ->
           can_read access binding.read_visibility
           && List.assoc_opt "instance_id" binding.binding_fields = Some (`String instance)) reading.readable with
         | _ :: _ as selected -> Ok selected
         | [] ->
             (* As in [snapshot]: only the operator is told that the record is
                there and unreadable. *)
             (match access, faults with
              | Lane_addon_sources.Operator_configuration, fault :: _ ->
                  Error (Runtime_failed (retained_fault_message fault.fault_reason))
              | Lane_addon_sources.Operator_configuration, []
              | (Keeper _ | Unauthenticated), _ ->
                  (* A package names its own lanes, and such a name can hold a
                     slash ("outputs/producer/count"), so what stood before the
                     slash may be no instance at all. *)
                  Error (Request_rejected (match lane_instance with
                    | None -> "Lane instance is unavailable to this caller"
                    | Some _ -> "the part of lane_id before its first slash names no instance this caller can read; lane_id is \"<instance_id>/<lane>\", as a row carries it")))) in
  let rec read acc statuses installations = function
    | [] -> Ok (List.rev acc, List.rev statuses, List.sort_uniq String.compare installations)
    | (binding : retained_binding) :: rest ->
        let fields = binding.binding_fields in
        let* id = text fields "instance_id" in let* run = text fields "run_id" in
        if not (can_read access binding.read_visibility)
          || Option.fold ~none:false ~some:(fun selected -> selected <> run) run_id
        then read acc statuses installations rest
        else
          let* package = match List.assoc_opt "package" fields with Some json -> object_ json | None -> Error "missing retained package" in
          let* resources = match List.assoc_opt "resources" package with Some json -> object_ json | None -> Error "missing retained resources" in
          let* max_bytes = match List.assoc_opt "max_reply_bytes" resources with
            | Some (`Int value) when value > 0 -> Ok value | _ -> Error "missing retained query byte envelope" in
          let* expected_seq = match List.assoc_opt "observation_seq" fields with
            | Some (`Int value) when value >= 0 -> Ok value | _ -> Error "missing retained sequence" in
          let* output = offload (fun () -> Lane_addon_store.query_observations m.store
            ~instance_id:id ~expected_seq ~max_bytes ~since ~until ~lane_id) in
          let live = Hashtbl.find_opt m.entries id in
          let status = match live with
            | Some e -> status_coverage e
            | None ->
                let detached = record_is_detached fields in
                { source_id = id; incarnation = id; cursor = Some (string_of_int expected_seq);
                  complete = detached && expected_seq > 0;
                  detail = Some (if detached then "detached; retained range only"
                    else "previous process; current observation and cleanup state are unknown") } in
          (* The query closes the coverage with its own receipt, so one entry
             and no row is a record that shows nothing of its installation,
             unless the status tells its failure. *)
          let shown = Option.fold ~none:false ~some:tells_a_failure live
            || (match output.rows, output.coverage with
                | [], ([] | [_]) -> false
                | _ :: _, _ | [], _ :: _ :: _ -> true) in
          let installations = if shown
            then name_installation ~instance_id:id binding.binding_owner :: installations
            else installations in
          read (output :: acc) (status :: statuses) installations rest in
  let* outputs, statuses, installations = runtime_result (read [] [] [] selected) in
  (* Each instance response is bounded by its own declared resource envelope.
     File parsing and filtering happened outside the owner domain. *)
  let rows = List.concat_map (fun output -> output.rows) outputs in
  let coverage = List.concat_map (fun output -> output.coverage) outputs @ statuses
    @ unreadable_coverage ~access faults in
  let complete = outputs <> [] && List.for_all (fun (c : coverage) -> c.complete) coverage in
  Ok (`Assoc (("complete", `Bool complete) :: output_fields { rows; coverage }), installations)

type retained_image_error =
  | Image_instance_unavailable
  | Image_observation_uncommitted of { committed : int }
  | Image_not_in_observation
  | Image_missing
  | Image_too_large
  | Image_unreadable of string
(* One retained picture for a caller that can read its instance. The reader is
   judged by the visibility [slice] judges and, where accounts share a server,
   by the caller's own account as well, so this opens nothing a slice hides. *)
let read_retained_image ?keeper_caller ~config ~access ~instance_id ~seq ~max_bytes
    (reference : evidence) = Eio_context.run_on_owner_domain (fun () ->
  let unreadable result = Result.map_error (fun detail -> Image_unreadable detail) result in
  let m = manager config in
  let* reading = unreadable (read_retained_binding m ~instance_id) in
  let readable (binding : retained_binding) =
    let json = `Assoc binding.binding_fields in
    can_read access binding.read_visibility
    && Result.is_ok (authorize_retained_read ?keeper_caller ~bindings:[json] ~access json) in
  let named (binding : retained_binding) =
    List.assoc_opt "instance_id" binding.binding_fields = Some (`String instance_id) in
  let* fields = match List.filter named reading.readable with
    | [binding] when readable binding -> Ok binding.binding_fields
    | [] | [_] | _ :: _ :: _ -> Error Image_instance_unavailable in
  let* committed = match List.assoc_opt "observation_seq" fields with
    | Some (`Int value) when value >= 0 -> Ok value
    | Some _ | None -> Error (Image_unreadable "missing retained sequence") in
  let* () = if seq > 0 && seq <= committed then Ok ()
    else Error (Image_observation_uncommitted { committed }) in
  let nested key fields = match List.assoc_opt key fields with
    | Some json -> object_ json | None -> Error ("missing retained " ^ key) in
  let* reply_bytes = unreadable
    (let* package = nested "package" fields in
     let* resources = nested "resources" package in
     match List.assoc_opt "max_reply_bytes" resources with
     | Some (`Int value) when value > 0 -> Ok value
     | Some _ | None -> Error "missing retained query byte envelope") in
  (* The store's detail carries server paths: the log keeps it, and the caller
     reads what [Slice] answers for the same file. *)
  let* output = offload (fun () ->
    Lane_addon_store.read_observation ~instance_id ~seq ~max_bytes:reply_bytes m.store)
    |> Result.map_error (fun detail ->
      Log.Misc.warn "Lane retained picture read failed instance=%s seq=%d: %s" instance_id seq detail;
      Image_unreadable "a retained observation is unreadable") in
  (* A URI names its bytes by digest. The row is what ties them to this
     instance: a digest alone opens no picture of another one. *)
  let* () = if List.exists (fun (row : row) ->
      List.exists (fun (declared : evidence) -> String.equal declared.uri reference.uri) row.evidence)
      output.rows then Ok ()
    else Error Image_not_in_observation in
  offload (fun () -> Lane_addon_store.read_blob_bounded
    ~budget:(Lane_addon_store.read_budget ~max_bytes) m.store reference)
  |> Result.map_error (function
    | Lane_addon_store.Read_missing _ -> Image_missing
    | Lane_addon_store.Read_limit_exceeded -> Image_too_large
    | Lane_addon_store.Read_failed detail -> Image_unreadable detail))

let validate_connection m ~run_id ~configuration_id ~binding =
  let* input_installations = Lane_addon_sources.dependencies binding in
  let graph = entries m |> List.filter_map (fun e -> match e.configuration with
    | Some o when not e.stopping && e.run_id = run_id -> Some (o.id, e.input_installations)
    | _ -> None) in
  let graph = (configuration_id, input_installations) :: List.remove_assoc configuration_id graph in
  let rec visit trail id =
    if List.mem id trail then Error ("cyclic lane_output connection: " ^ String.concat " -> " (List.rev (id :: trail)))
    else match List.assoc_opt id graph with
      | None -> Ok () (* An unavailable upstream has no active dependency edges. *)
      | Some dependencies -> List.fold_left (fun result dependency ->
          let* () = result in visit (id :: trail) dependency) (Ok ()) dependencies in
  let* () = visit [] configuration_id in
  Ok input_installations

let validate_live_connections m candidate =
  let nodes = candidate :: List.filter (fun (e : entry) -> not e.stopping) (entries m) in
  let complete = Hashtbl.create (List.length nodes) in
  let rec visit trail (node : entry) =
    if List.mem node.instance_id trail then Error "cyclic Lane source connection, including implicit machine inputs"
    else if Hashtbl.mem complete node.instance_id then Ok ()
    else
      let* () = List.fold_left (fun result producer ->
        let* () = result in
        if depends_on ~consumer:node ~producer then visit (node.instance_id::trail) producer else Ok ())
        (Ok ()) nodes in
      Hashtbl.add complete node.instance_id (); Ok () in
  List.fold_left (fun result node -> let* () = result in visit [] node) (Ok ()) nodes

let binding_visibility_with ~access ~resolve_visibility ~shared_storage binding =
  let* sources = Lane_addon_sources.parse binding in
  let merge left right = match left, right with
    | Shared, value | value, Shared -> value
    | Keeper_only a, Keeper_only b when String.equal a b -> Keeper_only a
    | Operator_only, _ | _, Operator_only | Keeper_only _, Keeper_only _ -> Operator_only in
  List.fold_left (fun result source ->
    let* current = result in
    let* restriction = match source with
      | Lane_addon_sources.Lane_output {installation_id;_} ->
          let* visibility = resolve_visibility installation_id in
          let* () = require_read access visibility
            |> Result.map_error (fun _ -> "upstream installation is unavailable to this caller") in
          Ok visibility
      | Lane_addon_sources.Snapshot_file _ | Lane_addon_sources.Msx_capture _
      | Lane_addon_sources.Dos_capture _ | Lane_addon_sources.Browser_document _ -> Ok Shared in
    (* Two different Keeper owners fold to Operator_only. Check each source
       first so combining them cannot admit a disallowed input. *)
    if storage_input_allowed ~shared_storage restriction then Ok (merge current restriction)
    else Error storage_input_error) (Ok Shared) sources

let binding_visibility m ~access ?resolve_visibility binding =
  let resolve_visibility = match resolve_visibility with
    | Some resolve -> resolve
    | None -> fun installation_id ->
        (match entries m |> List.filter (fun e -> match e.configuration with
            | Some owner -> String.equal owner.id installation_id | None -> false) with
          | [producer] -> Ok producer.visibility
          | [] -> (match List.assoc_opt installation_id m.configuration_visibility with
              | Some visibility -> Ok visibility
              | None -> Error "upstream installation is unavailable to this caller")
          | _ -> Error "upstream installation identity is ambiguous") in
  binding_visibility_with ~access ~resolve_visibility ~shared_storage:false binding

let installation_visibility (d:Lane_addon_config.declaration) inherited =
  (* A worker may include what it reads in its observation, state or output.
     Keep the entire installation private even before the first grant. *)
  let* inherited = match d.package.shared_storage, inherited with
    | false, any -> Ok any
    | true, (Shared | Operator_only) -> Ok Operator_only
    | true, Keeper_only _ -> Error storage_input_error
  in
  let* owner = Lane_webhook_config.keeper_owner d.webhooks in
  match owner,inherited with
  | None,visibility -> Ok visibility
  | Some keeper,Shared -> Ok (Keeper_only keeper)
  | Some keeper,Keeper_only existing when String.equal keeper existing -> Ok inherited
  | Some _,(Keeper_only _ | Operator_only) -> Error "webhook declaration conflicts with the installation's existing private owner"

let rec declaration_desired_visibility declarations visiting (d : Lane_addon_config.declaration) =
  if List.mem d.id visiting
  (* The members are named for the same reason the missing installation
     is below: the declaration that reports the cycle may stand outside it. *)
  then Error ("Lane output connection cycle: " ^ String.concat " -> " (List.rev (d.id :: visiting)))
  else let* inherited = binding_visibility_with ~access:Lane_addon_sources.Operator_configuration
    ~shared_storage:d.package.shared_storage
    ~resolve_visibility:(fun id ->
      match List.filter (fun (candidate : Lane_addon_config.declaration) -> String.equal candidate.id id)
        declarations with
      | [producer] -> declaration_desired_visibility declarations (d.id :: visiting) producer
      (* The id is named: the declaration that reports this may read the
         missing one through another that is off and reports nothing. *)
      | [] -> Error (Printf.sprintf "upstream installation %s is unavailable" id)
      | _ -> Error "upstream installation identity is ambiguous") d.binding in
  installation_visibility d inherited

let declaration_visibilities declarations =
  List.filter_map (fun (d : Lane_addon_config.declaration) ->
    match declaration_desired_visibility declarations [] d with
    | Ok visibility -> Some (d.id, visibility)
    | Error _ -> None) declarations

let filter_visible_declarations ~access declarations =
  match access with
  | Lane_addon_sources.Operator_configuration -> declarations
  | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated ->
      let visibilities = declaration_visibilities declarations in
      List.filter (fun (d : Lane_addon_config.declaration) ->
        List.exists (fun (known, visibility) ->
          String.equal known d.id && can_read access visibility) visibilities)
        declarations
let preserve_state_owner ~configuration ~visibility ~(package : package) bindings =
  match configuration, package.state_storage with
  | None, _ | Some _, Ephemeral -> Ok ()
  | Some (owner : configuration_owner), Persistent ->
      List.fold_left (fun result value ->
        let* () = result in
        let* fields = object_ value in
        let* previous_owner = configuration_of_fields fields in
        match previous_owner with
        | Some previous when previous.id = owner.id ->
            let* previous_package = match List.assoc_opt "package" fields with
              | Some value -> object_ value | None -> Error "missing retained package" in
            let* previous_id = text previous_package "id" in
            if previous_id <> package.id
               || List.assoc_opt "state_storage" previous_package <> Some (`String "persistent")
            then Ok ()
            else
              let* previous_runtime = retained_runtime previous_package in
              (* A package can retain bytes from its folders or from another
                 private producer. The durable state outlives this revision. *)
              let* previous_visibility = visibility_of_fields fields in
              if previous_runtime <> Lane_addon_types.container_runtime package then
                Error "Persistent state belongs to a different runtime; use a new installation id"
              else if not (visibility_covers visibility previous_visibility) then
                Error "Persistent state has a more restrictive owner; use a new installation id"
              else Ok ()
        | None | Some _ -> Ok ()) (Ok ()) bindings

(* A terminal fault holds no worker, but its own fields still say which
   runtime wrote persistent state, so [preserve_state_owner] reads them. *)
let fault_is_terminal fault = owner_is_terminal fault.fault_owner fault.fault_fields
(* Unreadable records that may hold this declaration's worker or its privacy
   owner and cannot be checked. *)
let blocking_faults ~id ~source_path faults =
  List.filter (fun fault -> owner_concerns ~id ~source_path fault.fault_owner
    && not (fault_is_terminal fault)) faults
(* One retained binding as RFC-0497 section 4.1 reads it. *)
let superseded_binding (binding : retained_binding) =
  let fields = binding.binding_fields in
  let identity = match text fields "instance_id" with
    | Error _ -> Lane_addon_superseded.Unminted
    | Ok instance_id -> (match Random_id.uuid_v7_time_ms instance_id with
        | Ok minted_ms -> Lane_addon_superseded.Minted { instance_id; minted_ms }
        | Error _ -> Lane_addon_superseded.Unminted) in
  let release = match lifecycle_of_fields fields with
    | Ok (Lifecycle.Detached (Lifecycle.Never_created | Lifecycle.Released _ | Lifecycle.Native_released _)) ->
        Lane_addon_superseded.Released
    | Ok (Lifecycle.Detached (Lifecycle.Native_retained _) | Lifecycle.Attached | Lifecycle.Observing
         | Lifecycle.Failed _ | Lifecycle.Detaching _)
    | Error _ -> Lane_addon_superseded.Not_released in
  let persistence =
    let package = match List.assoc_opt "package" fields with
      | Some json -> object_ json | None -> Error "missing retained package" in
    match package with
    | Error _ -> Lane_addon_superseded.Package_unreadable
    | Ok package -> (match List.assoc_opt "state_storage" package with
        | Some (`String "ephemeral") -> Lane_addon_superseded.Ephemeral
        | Some (`String "persistent") -> (match text package "id", retained_runtime package with
            | Ok package_id, Ok runtime -> Lane_addon_superseded.Persistent { package_id; runtime }
            | Error _, (Ok _ | Error _) | Ok _, Error _ -> Lane_addon_superseded.Package_unreadable)
        | Some _ | None -> Lane_addon_superseded.Package_unreadable) in
  { Lane_addon_superseded.identity; release; persistence;
    owner = Option.map (fun (o : configuration_owner) ->
      { Lane_addon_superseded.id = o.id; source_path = o.source_path; revision = o.revision }) binding.binding_owner;
    visibility = binding.read_visibility }
(* RFC-0497 layer one: what section 4.1 would delete from one whole reading,
   with the instances this process holds or cleans up now. *)
let superseded_count m (reading : retained_reading) =
  Lane_addon_superseded.plan
    ~now_ms:(Int64.of_float (Time_compat.now () *. 1000.))
    ~live:(fun id -> Hashtbl.mem m.entries id || Hashtbl.mem m.recovering id)
    ~owner_faulted:(fun (o : Lane_addon_superseded.owner) ->
      blocking_faults ~id:o.id ~source_path:o.source_path reading.faults <> [])
    (List.map superseded_binding reading.readable)
(* What one configuration pass removes, planned
   under the configuration lock from the folders listed before [reading] and
   the instances this process holds at that moment. *)
type superseded_removal = { bindings : string list; folders : Lane_addon_store.instance_folder list }
let no_removal = { bindings = []; folders = [] }
let superseded_removal m ~folders ~(reading : retained_reading) (count : Lane_addon_superseded.count) =
  let leaving = Hashtbl.create (List.length count.eligible) in
  List.iter (fun id -> Hashtbl.replace leaving id ()) count.eligible;
  let kept = List.fold_left (fun kept (binding : retained_binding) ->
    match kept, text binding.binding_fields "instance_id" with
    | Some ids, Ok id -> Some (if Hashtbl.mem leaving id then ids else id :: ids)
    | Some _, Error _ | None, (Ok _ | Error _) -> None) (Some []) reading.readable in
  let named = List.fold_left (fun named fault ->
    match named, fault.fault_instance with
    | Some ids, Some id -> Some (id :: ids)
    | Some _, None | None, (Some _ | None) -> None) (Some []) reading.faults in
  let claims = match kept, named with
    | Some kept, Some named ->
        Lane_addon_superseded.Claimed (kept @ named
          @ List.of_seq (Hashtbl.to_seq_keys m.entries) @ List.of_seq (Hashtbl.to_seq_keys m.recovering))
    | None, (Some _ | None) | Some _, None -> Lane_addon_superseded.Unattributed in
  { bindings = count.eligible;
    folders = Lane_addon_superseded.unclaimed ~folder_key:Lane_addon_store.instance_folder_key
      ~instance_key:Lane_addon_store.instance_key claims folders }
(* The receipts of an act that a schedule still owes stay after their worker is
   gone: [scheduled_act] reads there whether the act may have started. The next
   pass plans a folder left here again, and it goes once the occurrence is
   closed. *)
let keep_owed_receipts m ~config removal =
  let holds_receipts = function
    | Lane_addon_store.Action_folder _ -> true
    | Lane_addon_store.Observation_folder _ -> false in
  if not (List.exists holds_receipts removal.folders) then removal else
  let owed =
    let* request_ids = !owed_scheduled_acts ~config in
    List.fold_left (fun owed request_id ->
      let* owed = owed in
      let* found = Eio.Mutex.use_ro m.action_mutex (fun () ->
        offload (fun () -> Lane_addon_store.actions_of_request m.store ~request_id)) in
      Ok (List.rev_append (List.map fst found) owed)) (Ok []) request_ids in
  let stays = match owed with
    | Ok owed -> fun folder -> List.mem folder owed
    | Error detail ->
        Log.Misc.warn "Lane action receipts of superseded instances stay for this pass: the scheduled acts still owed could not be read: %s" detail;
        holds_receipts in
  { removal with folders = List.filter (fun folder -> not (stays folder)) removal.folders }
(* Deletes retained Lane instance records. Bindings go
   first: a reader then sees an instance that is gone, never one whose
   observations are half removed, and a pass stopped after a binding leaves
   folders the next pass finds unclaimed. A binding that could not be removed
   keeps its instance's folders for the same reason: [retained_action] reads
   a missing receipt under a binding as a request the instance never took.
   Configuration passes run one after
   another on one pulse, and this runs inside its pass, so two removals never
   overlap. One offload per record lets a server stop end the pass between
   records. *)
let remove_superseded m removal =
  match removal with
  | { bindings = []; folders = [] } -> ()
  | { bindings; folders } ->
      let remove relative remove_record =
        match offload remove_record with
        | Ok () -> true
        | Error detail ->
            Log.Misc.warn "Superseded Lane instance record %s was not removed: %s" relative detail;
            false in
      let removed, stayed = List.partition (fun instance_id ->
        remove (Lane_addon_store.binding_path instance_id)
          (fun () -> Lane_addon_store.remove_binding m.store ~instance_id)) bindings in
      let stayed = List.map Lane_addon_store.instance_key stayed in
      let leaving = List.filter (fun folder ->
        not (List.mem (Lane_addon_store.instance_folder_key folder) stayed)) folders in
      let removed_folders = List.length (List.filter (fun folder ->
        remove (Lane_addon_store.instance_folder_path folder)
          (fun () -> Lane_addon_store.remove_instance_folder m.store folder)) leaving) in
      Log.Misc.info "Superseded Lane instances removed: %d of %d bindings and %d of %d instance folders"
        (List.length removed) (List.length bindings) removed_folders (List.length folders)
type superseded_reading = { root : string; eligible : string list; kept : string list }
(* RFC-0497 layer one at server start: the whole reading once, with the
   instances this process holds now. Not under the configuration lock: a
   binding a pass writes meanwhile may fall on either side. *)
let superseded_reading ~config = Eio_context.run_on_owner_domain (fun () ->
  let m = manager config in
  let* reading = read_retained_bindings m in
  let eligible = (superseded_count m reading).Lane_addon_superseded.eligible in
  let leaving = Hashtbl.create (List.length eligible) in
  List.iter (fun id -> Hashtbl.replace leaving id ()) eligible;
  let kept = List.filter_map (fun (binding : retained_binding) ->
    match text binding.binding_fields "instance_id" with
    | Ok id when not (Hashtbl.mem leaving id) -> Some id
    | Ok _ | Error _ -> None) reading.readable in
  Ok { root = Lane_addon_store.root m.store; eligible; kept })
(* What a refusal says about one record: why it cannot be read and, when the
   record names it, its instance id. Without this the operator sees only a
   count and has to read every file of the store to find the one. *)
let blocking_fault_detail fault =
  let reason = retained_fault_message fault.fault_reason in
  match fault.fault_instance with
  | Some instance -> Printf.sprintf "instance %s: %s" instance reason
  | None -> reason
let terminal_fault_records ~id ~source_path faults =
  List.filter_map (fun fault ->
    if owner_concerns ~id ~source_path fault.fault_owner && fault_is_terminal fault
    then Some (`Assoc fault.fault_fields) else None) faults

let host_process_denied = "host_process execution requires operator configuration"

let authorize_execution ~access (package : Lane_addon_types.package) =
  match package.execution, access with
  | Lane_addon_types.Container _, (Lane_addon_sources.Operator_configuration | Keeper _ | Unauthenticated)
  | Lane_addon_types.Host_process _, Lane_addon_sources.Operator_configuration -> Ok ()
  | Lane_addon_types.Host_process _, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) ->
      Error host_process_denied

let same_access left right = match left, right with
  | Lane_addon_sources.Operator_configuration, Lane_addon_sources.Operator_configuration
  | Unauthenticated, Unauthenticated -> true
  | Keeper a, Keeper b -> String.equal a b
  | Operator_configuration, (Keeper _ | Unauthenticated)
  | Keeper _, (Operator_configuration | Unauthenticated)
  | Unauthenticated, (Operator_configuration | Keeper _) -> false

let operator_authority_is_operator_only = "only the operator can save operator_authority = true"
let marked_file_is_operator_only =
  "only the operator can change or remove a declaration that carries operator_authority = true"
let operator_sources_need_marker =
  "a binding that reads an operator-only source requires operator_authority = true"
let keeper_visibility_needs_marker =
  "a declaration only one Keeper may read requires operator_authority = true"
let marker_lifts_it = "; only the operator allows it, with operator_authority = true"

type declared_authority = { executes_as : Lane_addon_sources.access; reads_as : Lane_addon_sources.access }

(* RFC lane-declaration-operator-authority 3.2. A
   declaration file carries operator authority only when it says so, and the
   save path refuses that line from anyone else. An unmarked file may have
   been saved by anyone allowed to save its bytes, so its worker gets the least
   of those authorities. A Shared binding reads nothing an unauthenticated
   caller cannot read. A Keeper_only visibility comes from a webhook that
   carries the Keeper's identity or from an upstream Lane, and an upstream's
   can change after the save, so it names no saver. Nobody but the operator may
   save an operator-only binding. A marked Keeper_only declaration still reads
   as its Keeper, since only that Keeper sees its output. *)
let declared_authority (authority : Lane_addon_config.authority) visibility =
  match authority, visibility with
  | Lane_addon_config.Operator_marked, Keeper_only keeper ->
      Ok {executes_as=Lane_addon_sources.Operator_configuration; reads_as=Lane_addon_sources.Keeper keeper}
  | Operator_marked, (Shared | Operator_only) ->
      Ok {executes_as=Lane_addon_sources.Operator_configuration; reads_as=Lane_addon_sources.Operator_configuration}
  | Unmarked, Keeper_only _ -> Error keeper_visibility_needs_marker
  | Unmarked, Shared ->
      Ok {executes_as=Lane_addon_sources.Unauthenticated; reads_as=Lane_addon_sources.Unauthenticated}
  | Unmarked, Operator_only -> Error operator_sources_need_marker

(* The checks [authority] passes before the declaration's worker attaches. *)
let admit_with ~workspace ~configuration (d : Lane_addon_config.declaration) authority =
  let* () = Lane_webhook_grant.authorize_declaration ~base_path:workspace d in
  let* () = authorize_execution ~access:authority.executes_as d.package in
  let* () = Lane_addon_sources.authorize ~workspace ~access:authority.reads_as d.binding in
  Lane_addon_records.grants
    ~operator_owned:(operator_owned ~configuration ~source_access:authority.reads_as) d.binding
  |> Result.map (fun (_ : Lane_addon_records.grant list) -> ())

(* An unmarked refusal names the operator's line only
   when the line would lift it, that is when the same checks pass with the
   authority a marked file of this visibility gets. A marked Keeper_only file
   still reads as its Keeper, so its record grant is refused either way. *)
let admit_declared ~workspace ~configuration (d : Lane_addon_config.declaration) visibility authority =
  match admit_with ~workspace ~configuration d authority with
  | Ok () -> Ok ()
  | Error message ->
      let lifted = match d.authority with
        | Lane_addon_config.Operator_marked -> false
        | Unmarked ->
            (match declared_authority Lane_addon_config.Operator_marked visibility with
             | Ok marked -> Result.is_ok (admit_with ~workspace ~configuration d marked)
             | Error _ -> false) in
      Error (if lifted then message ^ marker_lifts_it else message)

(* What a running worker does that only the operator's line allows. *)
let operator_held (e : entry) = match e.package.execution, e.source_access with
  | Lane_addon_types.Host_process _, (Lane_addon_sources.Operator_configuration | Keeper _ | Unauthenticated)
  | Lane_addon_types.Container _, Lane_addon_sources.Operator_configuration -> true
  | Lane_addon_types.Container _, (Lane_addon_sources.Keeper _ | Unauthenticated) -> false

(* RFC lane-declaration-operator-authority 3.5. A file
   that carries the operator's line is the operator's: no one else may save
   over it or remove it, so no one else can swap what the operator vouched
   for. *)
let change_declaration_file ~access (authority : Lane_addon_config.authority) =
  match access, authority with
  | Lane_addon_sources.Operator_configuration, (Lane_addon_config.Operator_marked | Unmarked)
  | (Lane_addon_sources.Keeper _ | Unauthenticated), Lane_addon_config.Unmarked -> Ok ()
  | (Lane_addon_sources.Keeper _ | Unauthenticated), Lane_addon_config.Operator_marked ->
      Error marked_file_is_operator_only

(* Attach leaves one LaneAddon line whether it attaches or not. A manual
   Attach has no declaration, so it names no installation; a declared one
   names its installation. A declared Attach that fails is not logged here:
   it is retried every beat and already shows as the declaration's issue. *)
let log_attached ~configuration ~(package : package) ~run_id ~instance_id =
  Log.LaneAddon.emit Log.Info
    ~details:(`Assoc [
      "event", `String "attach";
      "outcome", `String "attached";
      "installation_id", installation_field configuration;
      "instance_id", `String instance_id;
      "package_id", `String package.id;
      "run_id", `String run_id ])
    (Printf.sprintf "attached %s as instance %s%s" package.id instance_id
       (match configuration with
        | Some owner -> " for installation " ^ owner.id
        | None -> " by manual Attach"))

let log_manual_attach_refused ~manifest_path ~run_id error =
  let level, outcome, reason = match error with
    | Request_rejected reason | Policy_rejected reason -> Log.Warn, "rejected", reason
    | Runtime_failed reason -> Log.Error, "failed", reason in
  let optional = function Some text -> `String text | None -> `Null in
  Log.LaneAddon.emit level
    ~details:(`Assoc [
      "event", `String "attach";
      "outcome", `String outcome;
      "installation_id", `Null;
      "manifest_path", optional manifest_path;
      "run_id", optional run_id;
      "reason", `String reason ])
    (Printf.sprintf "manual Attach %s: %s" outcome reason)

(* One line for each accepted Observe command. The observation itself runs
   later on the worker fiber, so the line says it was asked for, not that it
   finished. Scheduled and source-driven observations do not come this way. *)
let log_observe_requested (e : entry) =
  Log.LaneAddon.emit Log.Info
    ~details:(`Assoc [
      "event", `String "observe";
      "outcome", `String "requested";
      "installation_id", installation_field e.configuration;
      "instance_id", `String e.instance_id;
      "package_id", `String e.package.id;
      "run_id", `String e.run_id ])
    (Printf.sprintf "observe requested for %s instance %s" e.package.id e.instance_id)

(* A restart leaves one line when it is asked for and one when a pass stops the
   worker for it. The settled stop and the replacement's attach have their own. *)
type restart_step = Restart_requested | Restart_stopping
let log_restart (e : entry) step =
  let outcome, text = match step with
    | Restart_requested -> "requested", "restart requested for"
    | Restart_stopping -> "stopping", "stopping for a requested restart:" in
  Log.LaneAddon.emit Log.Info
    ~details:(`Assoc [
      "event", `String "restart";
      "outcome", `String outcome;
      "installation_id", installation_field e.configuration;
      "instance_id", `String e.instance_id;
      "package_id", `String e.package.id;
      "run_id", `String e.run_id ])
    (Printf.sprintf "%s %s instance %s" text e.package.id e.instance_id)

let package_ready m ~package =
  (backend ~store:m.store ~artifact_store:m.artifact_store ()).package_ready ~package

let attach_live_entry ~sw m ~run_id ~package ~binding ~configuration ~webhook_actions ~webhook_outputs ~source_access ~visibility ~max_exact_in_flight ~caller_opened =
  let* () =
    if package.shared_storage && not (visibility = Operator_only && operator_owned ~configuration ~source_access)
    then Error "shared storage requires an operator-only declaration with operator_authority = true"
    else Ok ()
  in
  (* An image that is not on the host is not a worker that failed. Creating one
     would fail the same way on every attempt and leave an instance behind each
     time (#37897). Every caller looks first, so a declaration and a direct
     Attach both stop before an instance exists. *)
  let* () = package_ready m ~package in
  (* Record grants are checked before an instance exists (RFC operator-quiz
     §4.5): only an operator-owned declaration may hold them. *)
  let* (_ : Lane_addon_records.grant list) =
    Lane_addon_records.grants ~operator_owned:(operator_owned ~configuration ~source_access) binding in
  let* () = match configuration, package.state_storage with
    | None, _ | Some _, Ephemeral -> Ok ()
    | Some owner, Persistent ->
        let* reading = read_retained_bindings m in
        let* () = match blocking_faults ~id:owner.id ~source_path:owner.source_path reading.faults with
          | [] -> Ok ()
          | _ :: _ -> Error "Persistent state cannot be checked while this installation has unreadable retained bindings" in
        preserve_state_owner ~configuration ~visibility ~package
          (List.map (fun (binding : retained_binding) -> `Assoc binding.binding_fields) reading.readable
           @ terminal_fault_records ~id:owner.id ~source_path:owner.source_path reading.faults) in
  let* refresh_interest = Lane_addon_sources.refresh_interest binding in
  let* input_installations = match configuration with
    | None -> Lane_addon_sources.dependencies binding
    | Some owner -> validate_connection m ~run_id ~configuration_id:owner.id ~binding in
  let promise, resolver = Eio.Promise.create () in
  let e = { instance_id = Random_id.uuid_v7 (); run_id; package; binding;
    state = Lifecycle.Attached; authority = None; resolved_image = None; seq = 0; output = {rows=[];coverage=[]}; held = None; connection = None;
    stopping = false; cleanup_running = false; changed = Eio.Condition.create (); wake = promise; resolver; pending = Idle;
    refresh_interest; source_access; visibility; caller_opened; last_committed_sources=None; unchanged_source_refreshes=0;
    running = true; started = false; active_tool_calls = 0; deferred_captures = String_set.empty;
    persistence_mutex = Eio.Mutex.create (); coalesced_wakes = 0;
    observation_failed = false;
    webhook_actions; action_queue = Queue.create (); current_action = None;
    host_progress = Host_progress.Quiet; host_status = { cycles = 0; waiting = []; exact_waiting = []; observed_at = None; issue = None };
    host_cycle_resolved_asks = None;
    cancel_worker = None; cancel_exact = Hashtbl.create 4; max_exact_in_flight; configuration;
    restart_request = None;
    input_installations; webhook_outputs } in
  let* () = validate_live_connections m e in
  (* Construction only validates the registered host boundary. Discard this
     root-switch closure: backend.start constructs the actual callback with
     the worker switch, so provider work cannot outlive its worker. *)
  let* _prepared = prepare_sampling_handler ~sw ~store:m.store
    ~instance_id:e.instance_id ~package ~binding in
  let* () = persist ~attaching:true m e in
  Hashtbl.add m.entries e.instance_id e;
  log_attached ~configuration ~package ~run_id ~instance_id:e.instance_id;
  wake e; run ~sw ~read_browser_document:(read_browser_document m)
    (backend ~store:m.store ~artifact_store:m.artifact_store ()) m e;
  Ok e
let attach_entry ~sw m ~run_id ~package ~binding ~configuration ~webhook_actions ~webhook_outputs ~source_access ~visibility ~max_exact_in_flight =
  attach_live_entry ~sw m ~run_id ~package ~binding ~configuration ~webhook_actions ~webhook_outputs ~source_access ~visibility ~max_exact_in_flight
    ~caller_opened:false
  |> Result.map entry_json

let detach_entry ~sw m e =
  (match e.state with
   | Lifecycle.Detached _ -> ()
   | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Failed _ ->
    let earlier = match e.state with
      | Lifecycle.Failed failed | Lifecycle.Detaching (Some failed) -> Some failed
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _ -> None in
    retire_admission e;
    e.state <- Lifecycle.Detaching earlier; notify_exports m e; wake e;
    wake_dependents m e;
    stop_entry ~sw ~backend:(backend ~store:m.store ~artifact_store:m.artifact_store ()) m e);
  let* () = persist m e in Ok (entry_json e)

(* RFC-browser-ego-spaces 4.3: a caller of the browser tools opens an ego
   Space by name. The worker that serves it is one more installation of the
   ego package an installation here already runs. The command that starts on
   the host is therefore the one the operator admitted, and the caller supplies
   only the Space name and the Profile id its binding carries, so
   [authorize_execution] is not asked again. *)
type opened_ego_space = { ego_service : browser_service; attached : bool; ego_profile : string option }
type ego_space_error = Ego_space_not_started of error | Ego_space_start_failed of string

(* The Space an ego installation serves, as its worker is told: its own
   binding's, else the one [runtime.toml] declares. A binding's own Space is
   read without that table, so an installation opened by name is found by
   its name whatever the workspace configuration reads as now. *)
let ego_space_of (e : entry) = match e.package.worker_service with
  | Lane_addon_types.Mcp_tools -> None
  | Browser_service Browser_lane.Backend.Ego ->
      (match Browser_ego_installation.target e.binding with
       | Ok (Browser_ego_installation.Installation_space admission) -> Some admission
       | Ok Browser_ego_installation.Workspace_default ->
           (match browser_source_table (Runtime.browser_configuration ())
                    ~backend:Browser_lane.Backend.Ego Browser_configuration.Live_ego with
            | Ok (default : Browser_configuration.live_ego) -> default.space
            | Error (_ : string) -> None)
       | Error (_ : string) -> None)
(* The Profile an ego installation's Space is declared in. One declared by
   its number names none. *)
let declared_profile (e : entry) = match ego_space_of e with
  | Some (Browser_configuration.Profiled_space declared) -> Some declared.profile_id
  | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> None
let is_ego (e : entry) = match e.package.worker_service with
  | Lane_addon_types.Browser_service Browser_lane.Backend.Ego -> true
  | Mcp_tools -> false

(* Where an installation stands for a caller that wants it to serve.
   [Failed] is two things. A failure a command reports while the worker
   lives, an outcome it could not learn, is followed by an observation
   ([outcome_unknown] asks for it with the failure), and that observation
   leaves the failure behind ([observing]). A start that
   failed, a worker that ended, a run loop that ended, an entry told to stop
   and an observation of the run loop's own that failed are followed by
   nothing: the entry serves again only when someone replaces it or asks it
   to observe. [e.changed] is signalled when the first kind observes again,
   and when either kind ends.
   A package with an action tool has a third way to fail while its worker
   lives: an action whose output was published with unconfirmed durability
   ([perform_action]), which asks for no observation. No ego package has an
   action tool, and this is read for ego installations only. *)
type ('connection, 'reason) standing_of = ('connection, 'reason) Opening.standing =
  | Serving of 'connection
  | Coming_up
  | Recovering of 'reason
  | Ended of 'reason
  | Leaving
  | Removed
type standing = (owned_connection, Lane_addon_unready.reason) standing_of
let standing (e : entry) : standing = match readiness e with
  | Ready connection -> Serving connection
  | Unready Lane_addon_unready.Starting -> Coming_up
  | Unready (Lane_addon_unready.Failed _ as reason) ->
      if e.running && e.started && not e.stopping && not e.observation_failed
      then Recovering reason else Ended reason
  | Unready (Lane_addon_unready.Stopping as reason) -> Ended reason
  | Unready Lane_addon_unready.Detaching -> Leaving
  | Gone -> Removed
(* Whether an installation failed. A detach keeps the failure until its
   cleanup is done; a detached entry no longer says. *)
let has_failed (e : entry) = match e.state with
  | Lifecycle.Failed _ | Lifecycle.Detaching (Some _) -> true
  | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _ -> false

(* Why something went wrong with an installation a caller opened holds host
   facts (paths, worker errors) that are the operator's to read, and what a
   caller is told travels to its model provider ([Lane_addon_unready.message]).
   The reason goes to the server log; the caller reads that it happened. *)
let operator_reads (e : entry) ~doing detail =
  Log.Misc.error "Lane Add-on instance %s, an ego Space a caller opened: %s failed: %s"
    e.instance_id doing detail
let not_removed (e : entry) ~doing detail =
  operator_reads e ~doing detail;
  Printf.sprintf "ego installation %s was not removed; the operator reads why in the server log and can detach it"
    e.instance_id

(* Detaches an installation a caller opened and waits for its cleanup, or
   waits for a detach someone else began. [ended_only] leaves alone one that
   serves or may serve again. A failure is logged here; the error is what
   any caller may read.
   An entry another path is already stopping ([Stopping], a cleanup that
   runs) is detached here once more, as the operator's Detach does for a
   worker that ended on its own. That is harmless: [retire_admission] sets
   the flag that is set and cancels again only calls it already cancelled,
   [stop_entry] does nothing while a cleanup runs, and a stop that runs
   twice announces its release once. *)
let retire ~sw m (e : entry) ~ended_only =
  let detach () = match detach_entry ~sw m e with
    | Ok (_ : Yojson.Safe.t) -> Ok true
    | Error detail -> Error (not_removed e ~doing:"recording its detach" detail) in
  let* detaching = Eio.Mutex.use_ro m.configuration_mutex (fun () -> match standing e with
    | Removed -> Ok false
    | Leaving -> Ok true
    | Ended _ -> detach ()
    | Serving _ | Coming_up | Recovering _ -> if ended_only then Ok false else detach ()) in
  if not detaching then Ok () else match await_settled e with
    | Ok () -> Ok ()
    | Error detail -> Error (not_removed e ~doing:"its cleanup" detail)

(* Work on an installation a caller opened that outlives the call. It runs
   on the server's root switch, where an exception that escapes would end
   the server, so one is logged. [retire] logs its own failure. *)
let for_caller_opened ~sw (e : entry) ~doing work =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (match work () with
     | Ok () | Error (_ : string) -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
         Log.Misc.error "Lane Add-on instance %s, an ego Space a caller opened: %s raised %s"
           e.instance_id doing (Printexc.to_string exn));
    `Stop_daemon)

(* An installation a caller opened belongs to no declaration: no
   configuration pass replaces it and no operator knows to detach it. One
   that does not serve again still counts as a live controller nobody can
   observe, and that refuses every ego command of every installation
   ([Browser_addon_observation.check_ego_identity]). So it is detached when
   it ends, whenever that is. *)
let retire_when_ended ~sw m (e : entry) =
  (* An installation whose own observation failed serves again when an
     observation someone asks for succeeds. That may happen while the detach
     waits for the lock; [retire] then leaves it alone, and it is watched on
     until it is gone. A detach that failed is not tried again. *)
  let rec watch () = match standing e with
    | Serving _ | Coming_up | Recovering _ -> Eio.Condition.await_no_mutex e.changed; watch ()
    | Removed -> Ok ()
    | Ended _ | Leaving ->
        let* () = retire ~sw m e ~ended_only:true in
        watch () in
  for_caller_opened ~sw e ~doing:"the detach after it ended" watch

(* Detaches an installation a caller opened once that caller no longer
   answers for it. The detach runs on the server's switch and is not waited
   for. *)
let detach_for_leaving_caller ~sw m (e : entry) =
  for_caller_opened ~sw e ~doing:"the detach after its caller left" (fun () ->
    retire ~sw m e ~ended_only:false)
let discard_caller_opened ~sw ~config instance_id =
  Eio.Cancel.protect (fun () -> Eio_context.run_on_owner_domain (fun () ->
    match Hashtbl.find_opt managers (store_directory config) with
    | None -> ()
    | Some m ->
        (match Hashtbl.find_opt m.entries instance_id with
         | Some e when e.caller_opened -> detach_for_leaving_caller ~sw m e
         | Some _ | None -> ())))

(* What the lock decided for a name: an installation to wait for, or one a
   caller opened that goes first. [was_live] says this call stopped an
   installation that served or was about to: from then on a failure is no
   longer one that changed nothing. *)
type ego_space_step =
  | Placed of entry * bool
  | After of { old : entry; was_live : bool }

(* An ego installation as the proved rules see it
   (proofs/browser_opening/BrowserOpeningLaws.v). [replacing] names the one
   the host found serving no connection. *)
let known_ego ~access ~replacing (e : entry) =
  { Opening.itself = e;
    opened_by_a_caller = e.caller_opened;
    can_be_read = can_read access e.visibility;
    serves_nobody = Option.equal String.equal replacing (Some e.instance_id);
    stands = standing e;
    space = (match ego_space_of e with
      | Some (Browser_configuration.Profiled_space declared) -> Some (declared.name, declared.profile_id)
      | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> None) }

(* Why no Space is opened, in words any caller may read. That a name is taken
   is no more than ego's own Space list says, which every caller may read
   (RFC-browser-ego-spaces 4.4). An installation the operator attached is the
   operator's to replace: the configuration pass for a declaration, Detach
   for the rest. *)
let why_not_opened ~name why =
  let operators e reason = Printf.sprintf
    "ego Space %S is declared by an installation the operator attached, and it is not serving: %s"
    name (unready_message e reason) in
  match why with
  | Opening.Of_another_caller _ -> Printf.sprintf
      "ego Space %S is served by an installation this caller cannot use; choose another name" name
  | Opening.In_another_profile (_, profile_id) -> Printf.sprintf
      "ego Space %S is declared in Profile %S, and a Space stays in the Profile it was made in; open it with that Profile or choose another name"
      name profile_id
  | Opening.Operators_serves_nobody _ -> Printf.sprintf
      "ego Space %S is declared by an installation the operator attached, and it lists no connection for it; take_over with lane=live and no clientId has its worker look at the Space again and take it back, or say why not"
      name
  | Opening.Operators_has_ended (e, reason) -> operators e reason
  | Opening.Operators_is_leaving e -> operators e Lane_addon_unready.Detaching
  | Opening.One_has_failed (e, reason) -> Printf.sprintf
      "no ego Space is opened while an ego installation the operator attached is failed, because no ego command is served in the meantime; ask again once it serves or the operator has replaced or detached it: %s"
      (unready_message e reason)
  | Opening.No_package ->
      "no ego browser installation the operator attached is running, so there is no ego package to open a Space with"
  | Opening.No_profile_is_known ->
      "open_space needs a profile here: no ego Space the operator declared names a browser Profile to open another Space in; give the id of a browser Profile, such as Default; list_spaces on an ego connection lists the ids"
  | Opening.Several_profiles declared -> Printf.sprintf
      "open_space needs a profile here: the ego Spaces the operator declared are in Profiles %s; give the one whose sign-ins this Space should use; list_spaces on an ego connection lists every Profile with its name"
      (String.concat ", " (List.map (Printf.sprintf "%S") (List.sort String.compare declared)))

let open_ego_space ~replacing ~config ~access ~name ~profile =
  let refused detail = Error (Ego_space_not_started (Request_rejected detail)) in
  let checked profile_id = Browser_configuration.validate_admission (Profiled_space { name; profile_id })
    |> Result.map_error (fun detail -> Ego_space_not_started (Request_rejected ("an ego Space to open " ^ detail))) in
  let* () = match profile with
    | Some profile_id -> checked profile_id
    | None -> if String.trim name <> "" then Ok ()
        else refused "an ego Space to open must name a non-empty task space" in
  (* Starting a host process is the operator's to allow. A Keeper is allowed
     this one, with the package the operator admitted; a caller with no
     Keeper behind it is not. *)
  let* () = match access with
    | Lane_addon_sources.Keeper _ | Operator_configuration -> Ok ()
    | Unauthenticated -> refused "an ego Space is opened by a Keeper or by the operator" in
  let* sw = match Eio_context.get_root_switch_opt () with
    | Some sw -> Ok sw
    | None -> Error (Ego_space_not_started (Runtime_failed "server background owner unavailable")) in
  (* The installation this call attached. It is read and written on the
     owner domain only. *)
  let attached_here = ref None in
  (* A caller that leaves while its worker comes up leaves an installation
     nobody waits for, and a worker that never answers its start would stand
     as a controller nobody can observe. The wrapper also takes the answer of
     a wait that was woken before the cancellation arrived. Either way nobody
     answers for the installation, so what this call attached is detached
     whenever the call ends in an exception. Another caller that was answered
     the same installation meanwhile loses it and opens the name again, as
     when the caller that attached it leaves during the host's reading. *)
  let abandoned () =
    (* Taken and cleared before the detach is forked: the fork can yield, and
       the other side's undo then finds nothing to detach a second time. *)
    let taken = !attached_here in
    attached_here := None;
    Option.iter (fun (m, e) -> detach_for_leaving_caller ~sw m e) taken in
  (* A tool call: its caller's cancellation reaches the waits below. *)
  match with_tool_call_owner ~abandoned (fun () ->
  let m = manager config in
  (* The mutex every Attach and Detach holds. Two callers that ask for one
     name at once are served one after the other: the second finds the
     installation the first attached and waits for the same start. *)
  let step () = Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    let known = List.filter_map (fun (e : entry) ->
      if is_ego e then Some (known_ego ~access ~replacing e) else None) (entries m) in
    let attach (source : entry) ~profile_id =
      let* () = checked profile_id in
      let binding = `Assoc ["sources", `List [];
        "space", Browser_configuration.admission_to_json (Profiled_space { name; profile_id })] in
      let* () = Browser_ego_installation.validate source.package.worker_service binding
        |> Result.map_error (fun detail -> Ego_space_not_started (Request_rejected detail)) in
      (* The attach does not wait for the worker. A caller cancelled in
         the middle of it would leave an installation nobody watches, so
         the attach and its watcher are one step. *)
      let* e = Eio.Cancel.protect (fun () ->
        let* e = attach_live_entry ~sw m ~run_id:source.run_id ~package:source.package ~binding ~webhook_actions:[] ~webhook_outputs:[]
            ~configuration:None ~source_access:access ~visibility:source.visibility
            ~max_exact_in_flight:source.max_exact_in_flight ~caller_opened:true in
        attached_here := Some (m, e);
        retire_when_ended ~sw m e;
        Ok e)
        |> Result.map_error (fun detail ->
          Log.Misc.error "An ego Space a caller asked for was not attached with the package of instance %s: %s"
            source.instance_id detail;
          Ego_space_not_started (Runtime_failed
            "the installation for the ego Space could not be attached; the operator reads why in the server log")) in
      Ok (Placed (e, true)) in
    (* [old], which a caller opened, goes before a new installation is
       attached. Its detach begins under the lock; the cleanup is waited for
       outside it, so no Attach or Detach waits behind this call's. A detach
       that was not recorded has begun all the same, and the next call finds
       it leaving. *)
    let stop (old : entry) ~was_live = match detach_entry ~sw m old with
      | Ok (_ : Yojson.Safe.t) -> Ok (After { old; was_live })
      | Error detail ->
          operator_reads old ~doing:"recording its detach" detail;
          Error (Ego_space_start_failed (Printf.sprintf
            "the detach of ego installation %s, which a caller opened, was not recorded, so no Space was opened; the operator reads why in the server log"
            old.instance_id)) in
    (* An installation that ended is replaced when somebody asks for its Space
       again, as the configuration pass replaces a failed declaration. One
       that runs is waited for and never replaced, unless the host found it
       serving no connection: whoever asks for the name may be another caller
       than the one that uses it. *)
    match Opening.decide String.equal String.equal name profile known with
    | Opening.Wait_for e -> Ok (Placed (e, false))
    | Opening.Wait_until_gone old -> Ok (After { old; was_live = false })
    | Opening.Stop_first (old, was_live) -> stop old ~was_live
    | Opening.Start_with (source, profile_id) -> attach source ~profile_id
    | Opening.Refuse why -> refused (why_not_opened ~name why)) in
  (* The name is looked for again once an installation that went first is
     gone. [stopped] says an earlier round stopped a live one. *)
  let rec place ~stopped = match step () with
    | Ok (Placed (e, attached)) -> Ok (e, attached)
    | Ok (After { old; was_live }) ->
        let stopped = stopped || was_live in
        (match await_settled old with
         | Ok () -> place ~stopped
         | Error detail ->
             let detail = Printf.sprintf
               "%s, so no Space was opened. No ego command is served while it stays; asking again tries its removal again"
               (not_removed old ~doing:"its cleanup" detail) in
             if stopped then Error (Ego_space_start_failed detail)
             else Error (Ego_space_not_started (Runtime_failed detail)))
    | Error (Ego_space_not_started error as unchanged) ->
        if stopped then Error (Ego_space_start_failed (Printf.sprintf
          "the installation that served ego Space %S was stopped, and a new one was not started: %s"
          name (error_to_string error)))
        else Error unchanged
    | Error (Ego_space_start_failed _ as failure) -> Error failure in
  match place ~stopped:false with
  | Error error -> Error error
  | Ok ((e : entry), attached) ->
  let rec answer () = match standing e with
    | Coming_up | Recovering _ -> Eio.Condition.await_no_mutex e.changed; answer ()
    | Serving connection ->
        (match browser_service_of e connection with
         | Some ego_service -> Ok { ego_service; attached; ego_profile = declared_profile e }
         | None -> Error (Ego_space_start_failed "the installation opened for the ego Space is not a browser service"))
    | Ended _ | Leaving | Removed ->
        (* The watcher, or another caller's reading, may have begun the
           detach already. The failure is read before that detach is done. *)
        let cause = if has_failed e then "its installation failed"
          else "its installation was detached before it served" in
        if not attached then
          Error (Ego_space_start_failed (Printf.sprintf "ego Space %S did not open: %s" name cause))
        else
        (* What this call attached and cannot answer for is gone before the
           call returns. *)
        let removal = match retire ~sw m e ~ended_only:false with
          | Ok () -> "The installation started for it was removed"
          | Error unremoved -> unremoved in
        let in_profile = match declared_profile e with
          | Some profile_id -> Printf.sprintf " in Profile %S" profile_id
          | None -> "" in
        Error (Ego_space_start_failed (Printf.sprintf
          "ego Space %S did not open%s: %s. %s. A worker that started says why in the server log under instance %s. ego does not open a Space whose name a Space the operator made holds, one that already lives in another Profile, or one in a Profile id it does not list. list_spaces on an ego connection lists the Profile ids and the Spaces ego has"
          name in_profile cause removal e.instance_id)) in
  answer ()) with
  | answer -> answer
  (* On the owner domain the work has undone it already and this finds
     nothing. A caller on another domain may have lost an answer the work
     returned, or be ahead of work that has not stopped yet: the first is
     undone here, the second where the work stops. *)
  | exception exn -> raise_after ~undo:(fun () -> Eio_context.run_on_owner_domain abandoned) exn

(* Returns once no ego installation is coming up, observing again after a
   failure, or being detached. An
   installation a caller opened that ended is detached by its watcher; that
   is done here as well, so a reading does not find it between its end and
   its detach. One whose detach failed is not tried twice. *)
type unsettled = Awaited of entry | Retired_here of entry
let await_ego_installations_settled ~config =
  match Eio_context.get_root_switch_opt () with
  | None -> ()
  | Some sw -> with_tool_call_owner (fun () ->
      match Hashtbl.find_opt managers (store_directory config) with
      | None -> ()
      | Some m ->
          let rec settle ~unretired =
            let unsettled (e : entry) = if not (is_ego e) then None else match standing e with
              | Coming_up | Recovering _ | Leaving -> Some (Awaited e)
              | Ended _ when e.caller_opened && not (List.mem e.instance_id unretired) -> Some (Retired_here e)
              | Serving _ | Ended _ | Removed -> None in
            match List.find_map unsettled (entries m) with
            | None -> ()
            | Some (Awaited e) -> Eio.Condition.await_no_mutex e.changed; settle ~unretired
            | Some (Retired_here e) ->
                (match retire ~sw m e ~ended_only:true with
                 | Ok () -> settle ~unretired
                 | Error (_ : string) -> settle ~unretired:(e.instance_id :: unretired)) in
          settle ~unretired:[])

(* Whether another ego installation is told to serve this Space by its
   number. The runtime does not know such a Space's name, and its worker
   lists the Space only to callers that read that installation, so a caller
   that opened the Space by name may not see its second controller. *)
let ego_space_declared_by_number ~config ~except id = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt managers (store_directory config) with
  | None -> false
  | Some m -> List.exists (fun (e : entry) ->
      is_ego e && not (String.equal e.instance_id except)
      && (match standing e with
          | Serving _ | Coming_up | Recovering _ | Ended _ | Leaving -> true
          | Removed -> false)
      && (match ego_space_of e with
          | Some (Browser_configuration.Agent_space declared | Claim_operator_space declared) -> declared = id
          | Some (Browser_configuration.Profiled_space _) | None -> false)) (entries m))

let abandon_ego_space ~config (opened : opened_ego_space) =
  match Eio_context.get_root_switch_opt () with
  | None -> Error (Runtime_failed "server background owner unavailable")
  | Some sw ->
      (match with_tool_call_owner (fun () ->
        match Hashtbl.find_opt managers (store_directory config) with
        | None -> Ok false
        | Some m ->
            (match Hashtbl.find_opt m.entries opened.ego_service.instance_id with
             | None -> Ok false
             | Some e when not e.caller_opened -> Ok false
             | Some e ->
                 let* () = runtime_result (retire ~sw m e ~ended_only:false) in
                 Ok true)) with
       | answer -> answer
       (* The host found this installation to be a second controller of its
          Space, or could not answer for it. A caller cancelled before the
          detach began, or while it ran, would leave it, so the server then
          detaches it. The installation is known before the work starts, so
          this does not wait for the work to stop. *)
       | exception exn ->
           raise_after ~undo:(fun () -> discard_caller_opened ~sw ~config opened.ego_service.instance_id) exn)

let discard_ego_space ~config (opened : opened_ego_space) =
  match Eio_context.get_root_switch_opt () with
  | None -> ()
  | Some sw ->
      (* The caller raises its own exception after this, so one raised here,
         as when the server's switch is already off, is logged. *)
      (try discard_caller_opened ~sw ~config opened.ego_service.instance_id with exn ->
        Log.Misc.error "Lane Add-on instance %s, an ego Space a caller left: its detach was not begun: %s"
          opened.ego_service.instance_id (Printexc.to_string exn))

let configuration_directory config =
  let resolution = Config_dir_resolver.resolve_for_base_path ~base_path:config.Workspace.base_path in
  Lane_addon_config.directory ~config_root:resolution.config_root.path

let authorize_document m ~workspace ~access (document : Lane_addon_declaration.document) =
  match access with
  | Lane_addon_sources.Operator_configuration -> Ok ()
  | (Keeper _ | Unauthenticated) when document.storage_private ->
      Error {Lane_addon_declaration.code=Invalid_request;
        message="Lane declaration is unavailable to this caller";current=None}
  | Keeper _ | Unauthenticated ->
      let* ownership = offload (fun () -> Lane_addon_document_owner.read
        ~root:(Lane_addon_store.root m.store) ~source_path:document.source_path)
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Io_error;message;current=None}) in
      match ownership with
      | Some owner ->
          (match access with
           | Keeper keeper when Lane_addon_document_owner.permits owner ~keeper
               ~source_revision:document.source_revision -> Ok ()
           | Keeper _ | Unauthenticated | Operator_configuration ->
               Error {Lane_addon_declaration.code=Invalid_request;
                 message="Lane declaration is unavailable to this caller";current=None})
      | None ->
      let* binding = document.binding |> Option.to_result
        ~none:{Lane_addon_declaration.code=Invalid_request;
          message="Lane declaration is unavailable to this caller";current=None} in
      let* () = Lane_addon_sources.authorize ~workspace ~access binding
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
      let* visibility = binding_visibility m ~access binding
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
      require_read access visibility
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None})

let read_declaration ?(access = Lane_addon_sources.Unauthenticated) ~config json = Eio_context.run_on_owner_domain (fun () ->
  let* source_path = Lane_addon_declaration.read_request json in
  let directory = configuration_directory config in
  let m = manager config in
  Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    let denied = {Lane_addon_declaration.code=Invalid_request;
      message="Lane declaration is unavailable to this caller";current=None} in
    let* document = offload (fun () -> Lane_addon_declaration.read ~packages:(carried_packages m) ~workspace:m.base_path ~directory ~source_path)
      |> Result.map_error (fun error -> match access, error.Lane_addon_declaration.code with
        | (Keeper _ | Unauthenticated), Not_found -> denied
        | ((Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated), (Lane_addon_declaration.Invalid_request | (Lane_addon_declaration.Revision_conflict | (Lane_addon_declaration.Invalid_declaration | Lane_addon_declaration.Io_error))))
        | (Lane_addon_sources.Operator_configuration, _) -> error) in
    let* () = authorize_document m ~workspace:config.Workspace.base_path ~access document
      |> Result.map_error (fun error -> match access with
        | Lane_addon_sources.Operator_configuration -> error
        | Keeper _ | Unauthenticated -> denied) in
    Ok (Lane_addon_declaration.document_to_json document)))

let declaration_writer_key = Eio.Fiber.create_key ()
let save_declaration_receipt ?(access = Lane_addon_sources.Unauthenticated) ~config json = Eio_context.run_on_owner_domain (fun () ->
  let write = Option.value ~default:Lane_addon_declaration.write
    (Eio.Fiber.get declaration_writer_key) in
  let* request = Lane_addon_declaration.write_request json in
  let directory = configuration_directory config in
  let m = manager config in
  Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    let* () = match offload (fun () -> Lane_addon_declaration.read ~packages:(carried_packages m) ~workspace:m.base_path ~directory
      ~source_path:(Filename.concat directory request.file_name)) with
      | Ok current ->
          let* () = authorize_document m ~workspace:config.Workspace.base_path ~access current in
          (* Text that is not a TOML table carries no line, and the document
             check above already left it to the operator. *)
          (match Lane_addon_config.source_authority current.source_text with
           | Ok authority -> change_declaration_file ~access authority
               |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None})
           | Error _ -> Ok ())
      | Error {Lane_addon_declaration.code=Not_found;_} -> Ok ()
      | Error ({Lane_addon_declaration.code=Invalid_request | Revision_conflict | Invalid_declaration | Io_error;_} as error) -> Error error in
    let* () = match access with
      | Lane_addon_sources.Operator_configuration -> Ok ()
      | Keeper _ | Unauthenticated ->
          let* declaration = offload (fun () -> Lane_addon_config.load_source ~packages:(carried_packages m)
            ~manifest_scope:(Lane_addon_config.Within_workspace config.Workspace.base_path)
            ~source_path:(Filename.concat directory request.file_name) ~source_text:request.source_text)
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_declaration;message;current=None}) in
          let* () = match declaration.authority with
            | Lane_addon_config.Unmarked -> Ok ()
            | Operator_marked -> Error {Lane_addon_declaration.code=Invalid_request;
                message=operator_authority_is_operator_only;current=None} in
          let* () = if declaration.package.shared_storage then
              Error {Lane_addon_declaration.code=Invalid_request;
                message="shared storage requires operator_authority = true";current=None}
            else Ok () in
          let* () = authorize_execution ~access declaration.package
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          let* () = Lane_addon_sources.authorize ~workspace:config.Workspace.base_path ~access declaration.binding
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          (* Reconcile gives this unmarked declaration
             the least authority that could have saved it, and that authority
             holds no record grant (RFC lane-declaration-operator-authority
             3.2). Refusing here says so before the file is written. *)
          let* (_ : Lane_addon_records.grant list) =
            Lane_addon_records.grants ~operator_owned:false declaration.binding
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          let* visibility = binding_visibility m ~access declaration.binding
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          (* Reconcile reads these unmarked bytes with the table's authority;
             a binding it refuses is refused before it is written. *)
          let* (_ : declared_authority) =
            declared_authority Lane_addon_config.Unmarked visibility
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          Ok () in
    let source_path = Filename.concat directory request.file_name in
    let ownership_error message = {Lane_addon_declaration.code=Io_error;message;current=None} in
    let* receipt = offload (fun () -> write ~packages:(carried_packages m) ~workspace:m.base_path ~directory request)
      |> Result.map_error (fun error -> match access with
          | Lane_addon_sources.Operator_configuration -> error
          | Keeper _ | Unauthenticated -> {error with Lane_addon_declaration.current=None}) in
    (* The owner on record was for the bytes this save replaced. Reconcile
       names one again when only one Keeper may read the new ones. *)
    let* () = offload (fun () ->
      let* observed = Lane_addon_declaration.read ~packages:(carried_packages m) ~workspace:m.base_path ~directory ~source_path in
      if observed.source_revision <> receipt.document.source_revision
      then Error (ownership_error "declaration changed before shared ownership withdrawal")
      else Lane_addon_document_owner.revoke ~root:(Lane_addon_store.root m.store) ~source_path
        |> Result.map_error ownership_error) in
    let* () = authorize_document m ~workspace:config.Workspace.base_path ~access receipt.document in
    m.configuration_nudge ();
    Ok receipt))

let save_declaration ?access ~config json =
  save_declaration_receipt ?access ~config json |> Result.map Lane_addon_declaration.receipt_to_json

(* Explicit removal edits the desired configuration. Otherwise the next
   reconciliation would legitimately create the just-detached observer again. *)
(* Reads the directory and says which file removes this installation's
   declaration, if any. Detach asks this before it stops anything, so a
   declaration that changed or became invalid since it was applied is refused
   while the worker still runs. *)
let removable_declaration ~packages ~access ~workspace ~directory (owner : configuration_owner) =
  let snapshot = Lane_addon_config.load ~packages ~workspace ~directory in
  if not snapshot.complete then Error "Lane configuration directory could not be read; removal was not applied"
  else
    let matches = List.filter (fun (d : Lane_addon_config.declaration) -> d.id = owner.id) snapshot.declarations in
    let issues = List.filter (fun (i : Lane_addon_config.issue) -> i.id = Some owner.id) snapshot.issues in
    match matches, issues with
    | [d], [] when d.revision = owner.revision ->
        let* () = change_declaration_file ~access d.authority in Ok (Some d.source_path)
    | [_], [] -> Error "Lane configuration changed; refresh before removing its current installation"
    | [], [] when not (List.mem owner.source_path snapshot.paths) -> Ok None
    | ([] | [_]), issues when not (List.exists (fun (i : Lane_addon_config.issue) ->
        i.kind = Lane_addon_config.Duplicate_id) issues) ->
        Error "Lane declaration is invalid; correct or remove the declaration before detaching"
    | _ -> Error "Lane configuration identity is ambiguous; remove its duplicate declarations"

let check_configuration_removable ~packages ~access ~workspace ~directory owner =
  Result.map (fun (_ : string option) -> ()) (removable_declaration ~packages ~access ~workspace ~directory owner)

(* What one Detach did to the declaration that wanted its worker. Deleting the
   file edits the operator's configuration, so the answer names the file. *)
type declaration_kept = Instance_already_detached | Applied_by_another_instance
type declaration_outcome =
  | Not_declared  (* attached by request; no declaration wanted it *)
  | Declaration_removed of string  (* this Detach deleted the file at this path *)
  | Declaration_absent  (* declared, but no file declares it any more *)
  | Declaration_kept of declaration_kept
(* Decided before anything stops: the declaration to delete once the cleanup
   is confirmed, or why this Detach leaves the directory as it is. *)
type declaration_plan = Remove_declaration of configuration_owner | Leave_declaration of declaration_outcome

let declaration_outcome_json outcome =
  `Assoc (match outcome with
    | Not_declared -> ["outcome", `String "not_declared"]
    | Declaration_removed path -> ["outcome", `String "removed"; "path", `String path]
    | Declaration_absent -> ["outcome", `String "absent"]
    | Declaration_kept Instance_already_detached ->
        ["outcome", `String "kept"; "reason", `String "instance_already_detached"]
    | Declaration_kept Applied_by_another_instance ->
        ["outcome", `String "kept"; "reason", `String "applied_by_another_instance"])

let remove_configuration_file ~packages ~access ~workspace ~directory (owner : configuration_owner) =
    let* path = removable_declaration ~packages ~access ~workspace ~directory owner in
    match path with
    | None -> Ok Declaration_absent
    | Some path ->
        (* Take ownership of the directory entry before validating the bytes
           to remove. An editor can replace it while the inventory is read.
           The staged name is outside the *.toml inventory and stays in the
           same directory so relative manifest/source paths retain meaning. *)
        let staged = Filename.concat (Filename.dirname path)
          (".lane-removal-" ^ Random_id.uuid_v7 ()) in
        let restore message =
          try
            (* A hard link restores only an absent destination. A newer save
               at [path] is never overwritten; retain both files on conflict. *)
            Unix.link staged path; Unix.unlink staged; Error message
          with Unix.Unix_error (error, call, _) ->
            Error (message ^ "; declaration retained at " ^ staged ^ "; "
              ^ call ^ ": " ^ Unix.error_message error) in
        (try
           Unix.rename path staged;
           match Lane_addon_config.load_file ~packages ~workspace ~path:staged with
           | Ok current when current.id = owner.id && current.revision = owner.revision ->
               (* The line is outside the revision, so it is read again here. *)
               (match change_declaration_file ~access current.authority with
                | Ok () -> Unix.unlink staged; Ok (Declaration_removed path)
                | Error message -> restore message)
           | Ok _ -> restore "Lane configuration changed during removal; detach was not applied"
           | Error message -> restore ("Lane declaration could not be verified during removal: " ^ message)
         with
         | Unix.Unix_error (Unix.ENOENT, _, _) when not (Sys.file_exists staged) -> Ok Declaration_absent
         | Unix.Unix_error (error, call, _) -> Error (call ^ ": " ^ Unix.error_message error))

let retained_action_unlocked m ~instance_id ~request_id =
  (* A failed parent sync can leave a confirmed file visible. Repair before
     reading it, including after the original entry has been detached. *)
  let* () = repair_action_unlocked m ~instance_id ~request_id in
  let* json = offload (fun () -> Lane_addon_store.load_action m.store ~instance_id ~request_id) in
  match json with
  | None -> Ok None
  | Some json ->
      let* receipt = Lane_addon_action.of_json json in
      let* () = if receipt.instance_id = instance_id && receipt.request_id = request_id then Ok ()
        else Error "retained receipt belongs to a different request" in
      let active = match Hashtbl.find_opt m.entries instance_id with
        | Some e when e.running ->
            let owns (queued : Lane_addon_action.receipt) = queued.request_id = request_id in
            Option.fold ~none:false ~some:(fun action -> owns (current_receipt action)) e.current_action
              || Queue.fold (fun owned queued -> owned || owns queued.receipt) false e.action_queue
        | _ -> false in
      (* The table is asked with the state read from the file, and it leaves a
         settled receipt as it is. The value a worker holds for its own
         request is not changed here. *)
      let* recovered = if active then Ok None else
        match move ~saved:receipt.state receipt Lane_action_laws.Owner_gone with
        | None -> Ok None
        | Some moved ->
            (match receipt.state with
             | Lane_addon_action.Running -> Ok (Some {moved with
                 detail = Some "original worker no longer runs; dispatched outcome is unknown and will not be replayed"})
             | Lane_addon_action.Queued -> Ok (Some {moved with
                 detail = Some "original worker no longer runs; queued request was not dispatched"})
             | Lane_addon_action.Confirmed | Lane_addon_action.Failed_before_effect
             | Lane_addon_action.Outcome_unknown ->
                 Error "the receipt table moved a settled receipt") in
      (match recovered with None -> Ok (Some receipt)
       | Some receipt -> let* () = save_action_unlocked m receipt in Ok (Some receipt))
let action_status m args =
  let* instance_id = request_result (text args "instance_id") in let* request_id = request_result (text args "request_id") in
  Eio.Mutex.use_ro m.action_mutex (fun () ->
    let* receipt = runtime_result (retained_action_unlocked m ~instance_id ~request_id) in
    match receipt with None -> Error (Request_rejected "unknown action request")
    | Some receipt -> Ok (Lane_addon_action.to_json receipt))
type action_reading =
  | Action_held of Lane_addon_action.receipt
  | No_action_held
  | No_instance_record
(* The receipt is read before the binding. [remove_superseded] takes an
   instance's binding before its receipts, so a binding that is on disk after
   a receipt was found missing means the instance never took the request.
   [scheduled_act] also removes a receipt, when a save of its act failed and
   nothing was queued: that request was not taken either. A receipt file
   deleted by hand while its binding stays is outside that order. A binding
   written again after its removal would be too, and [persist] writes none for
   an instance the manager let go ([release_detached]). Read the other way
   round, a removal between the two reads would pass for an instance that never
   took the request. A binding that could not be read shows neither: the open
   can fail on a path that holds no file. *)
let retained_action ~config ~instance_id ~request_id =
  Eio_context.run_on_owner_domain (fun () ->
    let m = manager config in
    Eio.Mutex.use_ro m.action_mutex (fun () ->
      let* receipt = retained_action_unlocked m ~instance_id ~request_id in
      match receipt with
      | Some receipt -> Ok (Action_held receipt)
      | None ->
          let* stored = offload (fun () -> Lane_addon_store.read_binding m.store ~instance_id) in
          (match stored with
           | { Lane_addon_store.readable = []; unreadable = [] } -> Ok No_instance_record
           | { Lane_addon_store.readable = _ :: _; unreadable = _ } -> Ok No_action_held
           | { Lane_addon_store.readable = []; unreadable = issue :: _ } ->
               Error (issue.Lane_addon_store.path ^ ": " ^ issue.detail))))
let patchbay_connection (e : entry) ~action_id ~executor =
  let matching_port = match executor, e.configuration with
    | Package_at_revision expected, Some owner ->
        String.equal owner.revision expected && not (List.mem action_id e.webhook_actions)
    | Host_webhook _, Some _ -> List.mem action_id e.webhook_actions
    | (Package_at_revision _ | Host_webhook _), None -> false in
  match readiness e with
  | Ready connection when e.running && matching_port -> Some connection
  | Ready _ | Unready _ | Gone -> None

let authorize_patchbay_act (e : entry) (owner : configuration_owner) = function
  | Package_at_revision revision ->
      let* () = if String.equal owner.revision revision then Ok ()
        else Error (Policy_rejected "selected Lane package revision changed") in
      let access = Lane_addon_sources.Operator_configuration in
      let keeper_caller = resolve_effective_keeper_caller ~access None in
      require_visibility_for_caller ~access ~keeper_caller
        ~scope:Keeper_access_scope.Private_mutate e.visibility
  | Host_webhook host ->
      (* Only the exact applied operator declaration grants host transport. *)
      let matches_owner = match host.identity, e.visibility with
        | Lane_webhook_config.Keeper name, Keeper_only owner -> String.equal name owner
        | Installation, (Shared | Operator_only) -> true
        | Keeper _, (Shared | Operator_only) | Installation, Keeper_only _ -> false in
      if matches_owner && String.equal owner.revision host.configuration_revision
      then Ok () else Error (Policy_rejected "webhook grant does not own this Lane incarnation")

(* The connection of a worker that takes a scheduled act now. One that is
   starting or leaving takes none. Neither does one whose process ended before
   this runtime noticed: it no longer offers the action port that its package
   declares. *)
let scheduled_connection (e : entry) = match e.connection with
  | Some connection when e.running && e.started && not e.stopping ->
      (match e.package.action_tool, connection.worker.action_schema () with
       | Some _, None -> None
       | Some _, Some _ | None, (Some _ | None) -> Some connection)
  | Some _ | None -> None

(* [action_mutex] is held by the caller. *)
let admit_action_unlocked ?caller ~origin m args =
  let* instance_id = request_result (text args "instance_id") in
  let* incarnation = request_result (text args "expected_incarnation") in let* request_id = request_result (text args "request_id") in
  let* requester = match caller with Some value when String.trim value <> "" -> Ok value
    | _ -> Error (Request_rejected "Lane action requires an authenticated caller") in
  let* () = if incarnation = instance_id then Ok () else Error (Request_rejected "stale action incarnation") in
  let patch_request_id = Result.is_ok (Patchbay_addon_chain.hex_digest_of_request_id request_id) in
  let* host_action = match origin, patch_request_id with
    | (Caller_action | Scheduled_action _), false -> Ok None
    | (Caller_action | Scheduled_action _), true -> Error (Policy_rejected "Patchbay owns this action delivery ID")
    | Patchbay_action _, false -> Error (Request_rejected "invalid Patchbay action delivery ID")
    | Patchbay_action {executor=Package_at_revision _; _}, true -> Ok None
    | Patchbay_action {executor=Host_webhook host; _}, true -> Ok (Some host) in
  let* action = match List.assoc_opt "action" args with Some (`Assoc _ as action) -> Ok action
    | _ -> Error (Request_rejected "action requires an object") in
  let* action = request_result (Lane_addon_action.canonical action) in
  let arguments action = Lane_addon_action.arguments ~instance_id ~request_id ~action in
  let retained_action = match host_action with None -> action | Some host -> host.retained_input in
  let* retained_action = request_result (Lane_addon_action.canonical retained_action) in
  let* retained_arguments = request_result (Lane_addon_action.canonical (arguments retained_action)) in
  let input_sha256 = Lane_addon_action.input_digest retained_arguments in
  let take_turn = match origin with
    | Scheduled_action {take_turn} -> take_turn
    | Caller_action | Patchbay_action _ -> fun record -> Start_recorded (record ()) in
  let* previous = runtime_result (retained_action_unlocked m ~instance_id ~request_id) in
  let authorize (e : entry) =
      match origin, e.configuration with
        | (Caller_action | Scheduled_action _), (Some _ | None) ->
            (match Yojson.Safe.Util.member "action_id" action with
             | `String id when List.mem id e.webhook_actions ->
                 Error (Policy_rejected "the declared outbound webhook port requires a Patchbay delivery")
             | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null | `List _ | `Assoc _ -> Ok ())
        | Patchbay_action target, Some owner when String.equal owner.id target.installation_id
            && String.equal e.run_id target.run_id -> authorize_patchbay_act e owner target.executor
        | Patchbay_action _, (Some _ | None) ->
            Error (Policy_rejected "selected Lane incarnation does not own the Patchbay target") in
  let commit (e : entry) (connection : owned_connection) =
      let c = connection.worker in
      let* () = match host_action with
        | Some _ -> Ok () (* The cable and the selected host own this typed action. *)
        | None ->
            let* name, schema = match e.package.action_tool, c.action_schema () with
              | Some name, Some schema -> Ok (name, schema)
              | (Some _ | None), (Some _ | None) ->
                  Error (Request_rejected "worker has no available advertised action port") in
            let* () = runtime_result (Lane_addon_action.validate_schema schema) in
            let* _ = request_result (Lane_addon_action.validate_input ~schema ~name (arguments action)) in
            Ok () in
      let receipt : Lane_addon_action.receipt = {instance_id; incarnation; request_id; requester;
        executor = None; input_sha256; action = retained_action; state = Queued; result = None; detail = None} in
      let* () = runtime_result (save_action_unlocked m receipt) in
      (* Persistence yields. Detach and host shutdown may have completed while
         the file was written; do not queue against a retired owner. *)
      if not e.running || e.stopping then (
        let* retired = runtime_result (Option.to_result
          ~none:"the receipt table has no move for a request whose worker retired"
          (move ~saved:receipt.state receipt Lane_action_laws.Owner_gone)) in
        let receipt = {retired with
          detail = Some "worker retired before the queued request entered its dispatch loop"} in
        let* () = runtime_result (save_action_unlocked m receipt) in Ok (Admitted (Lane_addon_action.to_json receipt)))
      else (
        Queue.add {receipt; host_action; take_turn} e.action_queue;
        wake ~request:Run_actions e;
        Ok (Admitted (Lane_addon_action.to_json receipt))) in
  let kept, same_caller, same_input = match previous with
    | Some receipt -> true, receipt.requester = requester, receipt.input_sha256 = input_sha256
    | None -> false, false, false in
  match Lane_action_laws.admission_of kept same_caller same_input, previous with
  | Lane_action_laws.Refuse_other_caller, Some _ ->
      Error (Request_rejected "request identity belongs to a different authenticated caller")
  | Lane_action_laws.Refuse_other_input, Some _ ->
      Error (Request_rejected "request_id already names different action input")
  | Lane_action_laws.Return_kept, Some receipt -> Ok (Admitted (Lane_addon_action.to_json receipt))
  (* The table takes a request exactly when no receipt is kept, so no
     request reaches this arm. *)
  | Lane_action_laws.(Refuse_other_caller | Refuse_other_input | Return_kept), None
  | Lane_action_laws.Take_new, Some _ ->
      Error (Runtime_failed "the admission table disagrees with the retained receipt")
  | Lane_action_laws.Take_new, None ->
      (* Reading the retained receipt yielded. Only now, with the action
         mutex held and no prior receipt, can a lost selection be released. *)
      match origin, Hashtbl.find_opt m.entries instance_id with
      | (Patchbay_action _ | Scheduled_action _), None -> Ok Worker_unavailable
      | Patchbay_action target, Some e when
          Option.is_none (patchbay_connection e ~action_id:target.action_id ~executor:target.executor) ->
          Ok Worker_unavailable
      | Caller_action, None -> Error (Request_rejected "unknown active instance")
      | Caller_action, Some e ->
          let* () = authorize e in
          if not e.running || e.stopping then Error (Request_rejected "action worker is stopped or detaching")
          else (match e.connection with
            | Some connection -> commit e connection
            | None -> Error (Request_rejected "action worker initialization pending"))
      | Scheduled_action _, Some e ->
          let* () = authorize e in
          (match scheduled_connection e with
           | Some connection -> commit e connection
           | None -> Ok Worker_unavailable)
      | Patchbay_action target, Some e ->
          let* () = authorize e in
          (* Checking Keeper access can yield. A retired worker still
             owns nothing until [commit] saves its first receipt. *)
          match patchbay_connection e ~action_id:target.action_id ~executor:target.executor with
          | Some connection -> commit e connection
          | None -> Ok Worker_unavailable
let admit_action ?caller ~origin m args =
  Eio.Mutex.use_ro m.action_mutex (fun () -> admit_action_unlocked ?caller ~origin m args)

let enqueue_action ?caller m args =
  let* result = admit_action ?caller ~origin:Caller_action m args in
  match result with
  | Admitted receipt -> Ok receipt
  | Worker_unavailable -> Error (Request_rejected "action worker unavailable")

let dispatch_patchbay_act ~config ~run_id ~installation_id ~action_id ~executor json =
  Eio_context.run_on_owner_domain (fun () ->
    let* fields = request_result (object_ json) in
    admit_action ~caller:patchbay_action_requester
      ~origin:(Patchbay_action {run_id; installation_id; action_id; executor}) (manager config) fields)

type scheduled_act_refusal =
  | Given_up of Lane_action_laws.ending
  | Request_id_reused
  | Action_refused of string
type scheduled_act_error =
  | Scheduled_act_refused of scheduled_act_refusal
  | Scheduled_act_failed of string
type scheduled_act_answer =
  | Act_started of Lane_addon_action.receipt
  | Act_waits of Lane_action_laws.wait
let scheduled_act_refusal_label = function
  | Given_up Lane_action_laws.Declaration_missing -> "declaration_missing"
  | Given_up Lane_action_laws.Declaration_off -> "declaration_disabled"
  | Given_up Lane_action_laws.Start_not_recorded -> "start_not_recorded"
  | Request_id_reused -> "request_id_reused"
  | Action_refused _ -> "action_refused"
let scheduled_installation m ~declaration_id =
  match m.configuration_status with
  | None -> Lane_action_laws.Unread
  | Some reading ->
    match List.find_opt (fun (d : Lane_addon_config.declaration) -> String.equal d.id declaration_id)
            reading.snapshot.declarations with
    | None when not reading.snapshot.complete -> Lane_action_laws.Unread
    | None -> Lane_action_laws.Not_declared
    | Some d when not d.enabled -> Lane_action_laws.Switched_off
    | Some _ ->
      match List.find_opt (fun (e : entry) ->
        Option.is_some (scheduled_connection e)
        && match e.configuration with
           | Some owner -> String.equal owner.id declaration_id
           | None -> false) (entries m) with
      | Some e -> Lane_action_laws.With_worker e
      | None -> Lane_action_laws.Without_worker
(* The schedule ledger is held from the look at it to the record of the start.
   A cancel, a change and an expiry hold it from their own look to their write,
   so an act does not start after one of them, and a change or an expiry does
   not miss a start. A ledger that cannot be read is no sign that the act was
   taken back, so the act starts. *)
let take_scheduled_turn ~config ~request_id record =
  let owed () = match !owed_scheduled_acts ~config with
    | Ok owed -> List.exists (String.equal request_id) owed
    | Error detail ->
        Log.Misc.warn "Lane act %s starts without a reading of its schedule: %s" request_id detail;
        true in
  match Schedule_store.with_ledger_lock_r config (fun () ->
    if owed () then Start_recorded (record ()) else Taken_back) with
  | Ok turn -> turn
  | Error error ->
      match error with
      | Masc_domain.System (Masc_domain.System_error.LockContention _) ->
          Log.Misc.warn "Lane act %s waits for its next turn: the schedule ledger stayed busy" request_id;
          Ledger_busy
      | Masc_domain.System
          ( Masc_domain.System_error.NotInitialized | Masc_domain.System_error.IoError _
          | Masc_domain.System_error.ValidationError _
          | Masc_domain.System_error.StructuredValidation _
          | Masc_domain.System_error.StorageUnavailable _ )
      | Masc_domain.Task _ | Masc_domain.Agent _ | Masc_domain.Auth _ ->
          Start_recorded (Error (Masc_domain.masc_error_to_string error))
let act_state (receipt : Lane_addon_action.receipt) = receipt.state
let act_asked (receipt : Lane_addon_action.receipt) = Option.is_some receipt.executor
(* RFC operator-quiz §4.7. An occurrence keeps one request id with every worker
   it is given to, so its receipts say what became of it. A receipt whose worker
   is gone is settled before it is read. [action_mutex] is held by the caller. *)
let scheduled_receipts_unlocked m ~request_id =
  let* found = offload (fun () -> Lane_addon_store.actions_of_request m.store ~request_id) in
  List.fold_left (fun kept (_folder, json) ->
    let* kept = kept in
    let* (stored : Lane_addon_action.receipt) = Lane_addon_action.of_json json in
    let* receipt = retained_action_unlocked m ~instance_id:stored.instance_id ~request_id in
    let* receipt = Option.to_result ~none:"a Lane action receipt is not in its own instance's folder" receipt in
    Ok (receipt :: kept)) (Ok []) found
let scheduled_act_may_have_started ~config ~request_id =
  Eio_context.run_on_owner_domain (fun () ->
    let m = manager config in
    let* kept = Eio.Mutex.use_ro m.action_mutex (fun () -> scheduled_receipts_unlocked m ~request_id) in
    Ok (List.exists (Lane_action_laws.began act_state act_asked) kept))
(* The answer is [Lane_action_laws.due_act_of] over the receipts. One hold of
   [action_mutex] covers the receipts, the answer and the hand-over: no receipt
   is written without that mutex. *)
let scheduled_act ~config ~access ~requester ~declaration_id ~request_id ~action =
  Eio_context.run_on_owner_domain (fun () ->
    let m = manager config in
    let refused reason = Error (Scheduled_act_refused reason) in
    match Lane_addon_action.canonical action with
    | Error detail -> refused (Action_refused detail)
    | Ok action ->
      Eio.Mutex.use_ro m.action_mutex (fun () ->
        match scheduled_receipts_unlocked m ~request_id with
        | Error detail -> Error (Scheduled_act_failed detail)
        | Ok kept when List.exists (fun (receipt : Lane_addon_action.receipt) ->
            not (String.equal receipt.requester requester && Yojson.Safe.equal receipt.action action)) kept ->
          refused Request_id_reused
        | Ok kept ->
          match Lane_action_laws.due_act_of act_state act_asked
                  (fun (e : entry) (receipt : Lane_addon_action.receipt) ->
                    String.equal e.instance_id receipt.instance_id)
                  kept (scheduled_installation m ~declaration_id) with
          | Lane_action_laws.Over receipt -> Ok (Act_started receipt)
          | Lane_action_laws.Wait wait -> Ok (Act_waits wait)
          | Lane_action_laws.Give_up ending -> refused (Given_up ending)
          | Lane_action_laws.Give_to e ->
            match require_read access e.visibility with
            | Error detail -> refused (Action_refused detail)
            | Ok () ->
              let args = [ "instance_id", `String e.instance_id; "expected_incarnation", `String e.instance_id
                         ; "request_id", `String request_id; "action", action ] in
              match admit_action_unlocked ~caller:requester
                      ~origin:(Scheduled_action {take_turn = take_scheduled_turn ~config ~request_id}) m args with
              | Error (Request_rejected detail | Policy_rejected detail) -> refused (Action_refused detail)
              | Error (Runtime_failed detail) ->
                  (* Nothing was queued, and this worker had no receipt of the
                     act before. A save can fail after its file is in place,
                     and that receipt would say that this worker had the act. *)
                  let detail = match offload (fun () ->
                    Lane_addon_store.remove_action m.store ~instance_id:e.instance_id ~request_id) with
                    | Ok () -> detail
                    | Error left -> detail ^ "; its receipt may still be there: " ^ left in
                  Error (Scheduled_act_failed detail)
              | Ok Worker_unavailable -> Ok (Act_waits Lane_action_laws.Until_a_worker_attaches)
              (* The receipt is stored and, unless the worker retired
                 meanwhile, queued. The next question reads which. *)
              | Ok (Admitted _) -> Ok (Act_waits Lane_action_laws.Until_its_turn)))

let rec fleet_error_to_string = function
  | Fleet_ledger.Invalid_input e | Corrupt e | Io_error e -> e
  | Conflict -> "Broadcast operation contradicts its durable intention"
  | Unknown_operation -> "Broadcast operation was not admitted"
  | Settlement_failed {primary;cleanup} -> fleet_error_to_string primary ^ "; " ^ cleanup
let fleet_result value = Result.map_error fleet_error_to_string value
let fleet_store m = Fleet_ledger.create ~root:(Filename.concat (Lane_addon_store.root m.store) "fleet-delivery")
let observe_fleet_settlement (receipt : Fleet_ledger.receipt) =
  Option.iter (fun detail -> Log.Misc.warn "Lane Fleet durable result has descriptor settlement failure: %s" detail)
    receipt.settlement_error
let admit_fleet m ~config ~caller ~access ~request_id evidence =
  let* backend = match !fleet_backend with Some value -> Ok value
    | None -> Error "Fleet delivery host boundary is unavailable" in
  let* fields=object_ evidence in let* content=text fields "message" in
  let* ()=Workspace_broadcast.validate_deferred_fleet_content content
    |> Result.map_error Workspace_broadcast.broadcast_error_to_string in
  let* artifact_sha256=match List.assoc_opt "keeper_artifact" fields with
    | Some value -> (match Tool_output.normalized_artifact_ref_of_json value with
        | Tool_output.Decoded_normalized_artifact_ref reference -> Ok reference.sha256
        | Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ -> Error "published evidence artifact is invalid")
    | None -> Error "published evidence artifact is missing" in
  let* operation_id=Fleet_ledger.Request_id.of_string request_id in
  let ledger=fleet_store m in
  let* previous=offload (fun () -> Fleet_ledger.find ledger ~caller ~operation_id) |> fleet_result in
  let* sender_authority,recipients=match previous with
    | Some receipt -> Ok (receipt.record.payload.sender_authority,receipt.record.payload.recipients)
    | None -> backend.snapshot ~config ~caller ~access in
  let payload : Fleet_ledger.payload = {sender_authority;caller;operation_id;artifact_sha256;content;recipients} in
  let* receipt=offload (fun () -> Fleet_ledger.admit ledger payload) |> fleet_result in
  observe_fleet_settlement receipt;
  Ok receipt.record
type fleet_commit_error = Fleet_pending_commit of string | Fleet_uncertain_commit of string
let fleet_commit_error_to_string = function Fleet_pending_commit e | Fleet_uncertain_commit e -> e
let commit_fleet m ~config (record : Fleet_ledger.record) =
  let payload=record.payload in
  let request_id=Fleet_ledger.Request_id.to_string record.workspace_request_id in
  let* delivery=match record.workspace with
    | Uncommitted -> Workspace_broadcast.broadcast_once ~fleet_delivery:Workspace_broadcast.Deferred_fleet ~request_id
        config ~from_agent:payload.caller ~content:payload.content
        |> Result.map_error (function
          | Workspace_broadcast.Broadcast_not_persisted e | Broadcast_policy_rejected e -> Fleet_pending_commit e
          | Broadcast_dependency_unavailable e -> Fleet_uncertain_commit e)
    | Committed seq ->
        let* found=Workspace_broadcast.find_broadcast ~request_id config
          ~from_agent:payload.caller ~content:payload.content
          |> Result.map_error (fun e -> Fleet_uncertain_commit (Workspace_broadcast.broadcast_error_to_string e)) in
        (match found with
         | Some delivery when delivery.seq=seq -> Ok delivery
         | Some _ -> Error (Fleet_uncertain_commit "Fleet workspace sequence contradicts durable receipt")
         | None -> Error (Fleet_uncertain_commit "Fleet committed workspace message is unavailable; it was not republished")) in
  let* receipt=offload (fun () -> Fleet_ledger.commit (fleet_store m)
    ~caller:payload.caller ~operation_id:payload.operation_id ~seq:delivery.seq) |> fleet_result
    |> Result.map_error (fun e -> Fleet_uncertain_commit e) in
  observe_fleet_settlement receipt;
  (* The ledger now owns recovery independently of the requesting client. *)
  Ok {delivery with Workspace_broadcast.fanout_state=Fanout_durable_admitted}
(* These tables are owned by the Eio owner domain. Claim before forking and
   retain the claim through the durable acknowledgement, not just projection.
   No shared I/O lock or recipient await belongs to the Pulse consumer. *)
let fork_fleet_job ~sw ~owners ~key ~label work =
  if not (Hashtbl.mem owners key) then begin
    Hashtbl.add owners key ();
    try
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Fun.protect ~finally:(fun () -> Hashtbl.remove owners key) (fun () ->
          let result = try work () with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> Error (Printexc.to_string exn) in
          match result with
          | Ok () -> ()
          | Error detail -> Log.Misc.warn "Lane Fleet %s remains pending: %s" label detail);
        `Stop_daemon)
    with
    | Eio.Cancel.Cancelled _ as exn -> Hashtbl.remove owners key; raise exn
    | exn -> Hashtbl.remove owners key; raise exn
  end

let recover_fleet ~config ~sw = Eio_context.run_on_owner_domain (fun () ->
  let m=manager config in
  let* backend=match !fleet_backend with Some backend -> Ok backend
    | None -> Error "Fleet delivery host boundary is unavailable" in
  let ledger=fleet_store m in
  let* names=offload (fun () -> Fleet_ledger.pending_markers ledger) |> fleet_result in
  let current payload =
    let* found=offload (fun () -> Fleet_ledger.find ledger
      ~caller:payload.Fleet_ledger.caller ~operation_id:payload.operation_id) |> fleet_result in
    match found with
    | Some receipt -> observe_fleet_settlement receipt; Ok receipt.record
    | None -> Error "Fleet admitted operation is unavailable" in
  List.iter (fun marker ->
    fork_fleet_job ~sw ~owners:m.fleet_journals ~key:marker
      ~label:("journal " ^ marker) (fun () ->
        let outcome=offload (fun () -> Fleet_ledger.reconcile ledger marker) |> fleet_result in
        match outcome with
        | Error error ->
            Log.Misc.warn "Lane Fleet journal %s isolated: %s"
              marker error;
            Ok ()
        | Ok Fleet_ledger.Retired -> Ok ()
        | Ok (Fleet_ledger.Settled_with_cleanup receipt) ->
            observe_fleet_settlement receipt;
            Ok ()
        | Ok (Fleet_ledger.Pending receipt) ->
            observe_fleet_settlement receipt;
            let payload=receipt.record.payload in
            let operation=payload.caller,Fleet_ledger.Request_id.to_string payload.operation_id in
            fork_fleet_job ~sw ~owners:m.fleet_operations ~key:operation
              ~label:("operation " ^ snd operation) (fun () ->
                let* record=current payload in
                let* delivery=commit_fleet m ~config record |> Result.map_error fleet_commit_error_to_string in
                List.iter (fun (recipient,state) -> match state with
                  | Fleet_ledger.Accepted -> ()
                  | Pending _ ->
                    fork_fleet_job ~sw ~owners:m.fleet_recipients ~key:(operation,recipient)
                      ~label:("recipient " ^ recipient ^ " operation " ^ snd operation) (fun () ->
                        (* A scan may predate another job's durable acceptance. Read
                           again after claiming this recipient before projecting it. *)
                        let* latest=current payload in
                        match List.assoc_opt recipient latest.recipients with
                        | Some Fleet_ledger.Accepted -> Ok ()
                        | None -> Error "Fleet recipient is outside the admitted audience"
                        | Some (Pending _) ->
                          let result=try backend.project ~config ~sender_authority:payload.sender_authority
                            ~delivery ~recipient with
                            | Eio.Cancel.Cancelled _ as exn -> raise exn
                            | exn -> Error (Printexc.to_string exn) in
                          let next=match result with Ok () -> Fleet_ledger.Accepted
                            | Error detail -> Fleet_ledger.Pending (Some detail) in
                          let* receipt=offload (fun () -> Fleet_ledger.recipient_result ledger
                            ~caller:payload.caller ~operation_id:payload.operation_id ~recipient next)
                            |> fleet_result in
                          observe_fleet_settlement receipt;
                          result)) record.recipients;
                Ok ());
            Ok ())) names;
  Ok ())

let prepare_broadcast m ~base_path ~caller ~access ~keeper_caller ~instance_id ~request_id ~row_ids ~freeze =
  let* () = match access with
    | Lane_addon_sources.Operator_configuration -> Ok ()
    | Keeper keeper when String.equal keeper caller -> Ok ()
    | Keeper _ | Unauthenticated -> Error "Broadcast request is unavailable to this caller" in
  let identity = `Assoc ["caller",`String caller;"instance_id",`String instance_id;
    "row_ids",`List (List.sort String.compare row_ids |> List.map (fun id -> `String id))] in
  let input_digest = Lane_addon_store.digest (Yojson.Safe.to_string identity) in
  let request_digest = Lane_addon_store.digest (Yojson.Safe.to_string
    (`List [`String caller;`String request_id])) in
  (* Workspace request IDs carry 16 bytes, encoded as 32 lowercase hex digits. *)
  let broadcast_id = "wmsg-" ^ String.sub request_digest 0 32 in
  Eio.Mutex.use_ro m.broadcast_mutex (fun () ->
    let* previous = offload (fun () -> Lane_addon_store.load_broadcast m.store ~instance_id ~request_id:broadcast_id) in
    match previous with
    | Some previous ->
        let* fields = object_ previous in
        let* visibility = visibility_of_fields fields in
        let* () =
          Result.map_error
            error_to_string
            (require_visibility_for_caller
               ~access ~keeper_caller ~scope:Keeper_access_scope.Private_read visibility)
        in
        let* digest = text fields "input_digest" in
        let* saved_request = text fields "request_id" in
        if not (String.equal digest input_digest && String.equal saved_request request_id
          && List.assoc_opt "identity" fields = Some identity)
        then Error "Broadcast identity belongs to different evidence"
        else (match List.assoc_opt "evidence" fields with
          | Some (`Assoc _ as evidence) -> Ok (broadcast_id, evidence)
          | _ -> Error "retained Broadcast record has no exact published evidence")
    | None ->
        let* frozen, visibility = freeze () in
        let* evidence = offload (fun () -> Lane_addon_store.publish_for_keeper
          ~base_path m.store frozen) in
        let record = `Assoc ["request_id",`String request_id;"input_digest",`String input_digest;
          "identity",identity;"visibility",visibility_to_json visibility;"evidence",evidence] in
        let* () = offload (fun () -> Lane_addon_store.save_broadcast m.store
          ~instance_id ~request_id:broadcast_id record) in
        Ok (broadcast_id, evidence))

let owner_from_retained_bindings ~installation_id records =
  let pick_unique owners =
    match List.sort_uniq String.compare owners with
    | [] -> Ok None
    | [ keeper ] -> Ok (Some keeper)
    | _ :: _ :: _ -> Error "lane installation keeper ownership is ambiguous"
  in
  let rec scan has_active active detached detached_err = function
    | [] ->
      if has_active
      then pick_unique active
      else
        (match detached_err with
         | Some detail -> Error detail
         | None -> pick_unique detached)
    | `Assoc fields :: rest ->
      (match configuration_of_fields fields with
       | Error detail ->
         if record_is_detached fields
         then scan has_active active detached detached_err rest
         else Error detail
       | Ok None -> scan has_active active detached detached_err rest
       | Ok (Some owner) ->
         if not (String.equal owner.id installation_id)
         then scan has_active active detached detached_err rest
         else if record_is_detached fields
         then
           (match visibility_of_fields fields with
            | Error detail ->
              let next_err = match detached_err with Some _ -> detached_err | None -> Some detail in
              scan has_active active detached next_err rest
            | Ok (Keeper_only keeper) -> scan has_active active (keeper :: detached) detached_err rest
            | Ok (Shared | Operator_only) -> scan has_active active detached detached_err rest)
         else
           (match visibility_of_fields fields with
            | Error detail -> Error detail
            | Ok (Keeper_only keeper) -> scan true (keeper :: active) detached detached_err rest
            | Ok (Shared | Operator_only) -> scan true active detached detached_err rest))
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) :: _ ->
      Error "retained binding must be an object"
  in
  scan false [] [] None records

let installation_keeper_owner ~config ~installation_id =
  if not (Eio_guard.is_ready ())
  then
    let* records = Lane_addon_store.bindings (Lane_addon_store.of_config config) in
    owner_from_retained_bindings ~installation_id records
  else
    Eio_context.run_on_owner_domain (fun () ->
      let m = manager config in
      Eio.Mutex.use_ro m.configuration_mutex (fun () ->
        match
          entries m
          |> List.filter (fun e ->
            match e.configuration with
            | Some owner -> String.equal owner.id installation_id
            | None -> false)
        with
        | [ producer ] ->
          (match producer.visibility with
           | Keeper_only keeper -> Ok (Some keeper)
           | Shared | Operator_only -> Ok None)
        | _ :: _ :: _ -> Error "lane installation identity is ambiguous"
        | [] ->
          (match List.assoc_opt installation_id m.configuration_visibility with
           | Some (Keeper_only keeper) -> Ok (Some keeper)
           | Some (Shared | Operator_only) -> Ok None
           | None ->
             let* records = offload (fun () -> Lane_addon_store.bindings m.store) in
             owner_from_retained_bindings ~installation_id records)))

let installation_keeper_owner_for_provision ~config ~installation_id =
  let* current = installation_keeper_owner ~config ~installation_id in
  let* records = offload (fun () -> Lane_addon_store.bindings (Lane_addon_store.of_config config)) in
  let* retained = owner_from_retained_bindings ~installation_id records in
  match current,retained with
  | Some a,Some b when not (String.equal a b) -> Error "webhook installation retains another private owner"
  | Some owner,(Some _ | None) | None,Some owner -> Ok (Some owner)
  | None,None -> Ok None

let installation_keeper_owner_at_revision ~config ~installation_id ~run_id ~configuration_revision =
  if not (Eio_guard.is_ready ()) then Error "webhook installation runtime is unavailable" else
  Eio_context.run_on_owner_domain (fun () ->
    let m = manager config in
    Eio.Mutex.use_ro m.configuration_mutex (fun () ->
      match entries m |> List.filter (fun e -> match e.configuration with
        | Some owner -> String.equal owner.id installation_id
        | None -> false) with
      | [entry] ->
        (match entry.configuration with
         | Some owner when String.equal owner.revision configuration_revision && String.equal entry.run_id run_id
             && Lifecycle.project entry.state <> Detached && Lifecycle.project entry.state <> Detaching ->
             (match entry.visibility with Keeper_only keeper -> Ok (Some keeper) | Shared | Operator_only -> Ok None)
         | Some _ | None -> Error "webhook installation revision is not active")
      | [] | _::_ -> Error "webhook installation is absent or ambiguous"))

let attach_visibility_multi_account m ~access ~keeper_caller binding =
  let* sources =
    Result.map_error (fun detail -> Request_rejected detail)
      (Lane_addon_sources.parse binding)
  in
  let merge left right = match left, right with
    | Shared, value | value, Shared -> value
    | Keeper_only a, Keeper_only b when String.equal a b -> Keeper_only a
    | Operator_only, _ | _, Operator_only | Keeper_only _, Keeper_only _ -> Operator_only in
  List.fold_left (fun result source ->
    let* current = result in
    let* restriction = match source with
      | Lane_addon_sources.Lane_output { installation_id; _ } ->
          let* visibility =
            match entries m |> List.filter (fun e -> match e.configuration with
                | Some owner -> String.equal owner.id installation_id | None -> false) with
              | [ producer ] -> Ok producer.visibility
              | [] ->
                (match List.assoc_opt installation_id m.configuration_visibility with
                 | Some visibility -> Ok visibility
                 | None ->
                     Error
                       (Request_rejected
                          "upstream installation is unavailable to this caller"))
              | _ ->
                  Error
                    (Request_rejected "upstream installation identity is ambiguous")
          in
          let* () =
            require_visibility_for_caller
              ~access ~keeper_caller ~scope:Keeper_access_scope.Private_mutate
              visibility
          in
          Ok visibility
      | Snapshot_file _ | Msx_capture _ | Dos_capture _ | Browser_document _ -> Ok Shared
    in
    Ok (merge current restriction)) (Ok Shared) sources

let dispatch_attributed ?caller ?(access = Lane_addon_sources.Unauthenticated) ?keeper_caller ?judged_keeper ~config ~operation json = Eio_context.run_on_owner_domain (fun () ->
  let effective_keeper_caller = resolve_effective_keeper_caller ~access keeper_caller in
  let* args = request_result (object_ json) in
  let allowed = match operation with
    | Attach -> ["manifest_path"; "run_id"; "binding"; "expected_execution_revision"]
    | List_live | Inspect_live -> []
    | Inspect -> ["instance_id"]
    | Observe | Detach | Restart | Retain -> ["instance_id"]
    | Slice -> ["run_id"; "instance_id"; "lane_id"; "since"; "until"]
    | Evidence -> ["instance_id"; "row_ids"; "keeper_name"; "broadcast"; "request_id"]
    | Act -> ["instance_id"; "expected_incarnation"; "request_id"; "action"]
    | Action_status -> ["instance_id"; "request_id"] in
  let names = List.map fst args in
  let* () = if List.length names <> List.length (List.sort_uniq String.compare names)
    || List.exists (fun name -> not (List.mem name allowed)) names
    then Error (Request_rejected "duplicate or unknown Lane request field") else Ok () in
  let* () = match operation, access with
    | Retain, Lane_addon_sources.Operator_configuration -> Ok ()
    | Retain, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) ->
        Error (Request_rejected "only the operator takes over a Lane instance's resources")
    | Restart, Lane_addon_sources.Operator_configuration -> Ok ()
    | Restart, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) ->
        Error (Request_rejected "only the operator restarts a declared worker")
    | (Attach | List_live | Inspect | Inspect_live | Observe | Detach | Slice | Evidence | Act | Action_status), _ -> Ok () in
  let m = manager config in
  (* A durable delivery retry must authorize its saved caller before this
     lookup: its original source binding may already be gone. *)
  let* named =
    match
      match operation with
      | List_live | Inspect | Inspect_live | Slice | Attach | Evidence -> None
      | Observe | Action_status -> Some Keeper_access_scope.Private_read
      | Detach | Restart | Act -> Some Keeper_access_scope.Private_mutate
      | Retain -> Some Keeper_access_scope.Operator_admin
    with
    | None -> Ok []
    | Some scope ->
        let* id = request_result (text args "instance_id") in
        let* visibility, installation = match Hashtbl.find_opt m.entries id with
          | Some e -> Ok (e.visibility, installation_name e)
          | None ->
              let* fields = persisted_binding m id in
              let* visibility = runtime_result (visibility_of_fields fields) in
              let* configuration = runtime_result (configuration_of_fields fields) in
              Ok (visibility, name_installation ~instance_id:id configuration) in
        let* () = require_visibility_for_caller
          ~access ~keeper_caller:effective_keeper_caller ~scope visibility in
        Ok [installation] in
  let unattributed answer = Result.map (fun data -> data, []) answer in
  match operation with
  | Act -> unattributed (enqueue_action ?caller m args)
  | Action_status -> Result.map (fun receipt -> receipt, named) (action_status m args)
  | List_live -> Ok (live_listing m ~access)
  | Inspect ->
      let* instance_id = match List.assoc_opt "instance_id" args with
        | None -> Ok None | Some _ -> Result.map Option.some (request_result (text args "instance_id")) in
      runtime_result (snapshot m ~access ~retained:With_retained ?instance_id ())
  | Inspect_live -> runtime_result (snapshot m ~access ~retained:Live_only ())
  | Slice -> slice m ~access args
  (* The answer names retained records by digest and holds none of their text. *)
  | Evidence -> unattributed (
      let* broadcast = match List.assoc_opt "broadcast" args with
        | None | Some (`Bool false) -> Ok false
        | Some (`Bool true) -> Ok true
        | Some _ -> Error (Request_rejected "broadcast requires a boolean") in
      let* destination = match broadcast, judged_keeper, List.assoc_opt "keeper_name" args with
        | true, Some _, (None | Some _) | true, None, Some _ ->
            Error (Request_rejected "choose Broadcast or one Keeper, not both")
        | true, None, None -> Ok To_broadcast
        | false, Some k, (None | Some _) -> Ok (To_keeper k)
        | false, None, (None | Some `Null) -> Ok Preserve_only
        | false, None, Some (`String raw) ->
            (match Keeper_id.Keeper_name.of_string raw with
             | Ok k -> Ok (To_keeper k)
             | Error detail ->
                 Error (Request_rejected (Printf.sprintf "invalid keeper_name %S: %s" raw detail)))
        | false, None, Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
            Error (Request_rejected "keeper_name must be a string") in
      let* broadcast_request_id = match destination, List.assoc_opt "request_id" args with
        | To_broadcast, _ ->
            let* value=request_result (text args "request_id") in
            let* _valid=request_result (Fleet_ledger.Request_id.of_string value) in Ok (Some value)
        | (Preserve_only | To_keeper _), None -> Ok None
        | (Preserve_only | To_keeper _), Some _ -> Error (Request_rejected "request_id is only used with Broadcast") in
      let* id = request_result (text args "instance_id") in
      let* ids = match List.assoc_opt "row_ids" args with
        | Some (`List values) ->
            List.fold_left (fun acc -> function `String id -> let* ids = acc in Ok (id :: ids)
              | _ -> Error (Request_rejected "row_ids must contain strings")) (Ok []) values
        | _ -> Error (Request_rejected "row_ids requires an array") in
      let* () =
        match destination with
        | To_keeper keeper_name ->
          (match
             Keeper_access.judge_named_keeper
               ~caller:effective_keeper_caller
               ~scope:Keeper_access_scope.Private_mutate
               ~allow_unregistered_for_admin:false
               ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
           with
           | Keeper_access.Allowed -> Ok ()
           | Keeper_access.Denied_access ->
             Error (Policy_rejected "caller is not authorized for this Keeper")
           | Keeper_access.Denied_pat_lacks_own_keeper ->
             Error
               (Policy_rejected
                  (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)))
        | Preserve_only | To_broadcast -> Ok ()
      in
      let freeze_with_visibility () =
        let* binding = match Hashtbl.find_opt m.entries id with
          | Some e -> Ok (entry_json e)
          | None -> Result.map (fun fields -> `Assoc fields) (persisted_binding m id) in
        let* fields = runtime_result (object_ binding) in
        let* visibility = runtime_result (visibility_of_fields fields) in
        let* () =
          require_visibility_for_caller
            ~access
            ~keeper_caller:effective_keeper_caller
            ~scope:Keeper_access_scope.Private_read
            visibility
        in
        let* frozen = runtime_result (offload (fun () -> Lane_addon_store.freeze m.store
          ~instance_id:id ~binding ~row_ids:ids)) in
        Ok (frozen, visibility) in
      let freeze () = Result.map fst (freeze_with_visibility ()) in
      (match destination with
       | Preserve_only -> freeze ()
       | To_keeper _ | To_broadcast ->
           let destination_name = match destination with
             | To_keeper _ -> "keeper" | To_broadcast -> "broadcast" | Preserve_only -> "preserve" in
           let deliver () =
             let* caller = match caller with
               | Some value when String.trim value <> "" -> Ok value
               | _ -> Error "evidence delivery requires an authenticated caller" in
             let* broadcast_request, evidence = match destination with
               | To_broadcast ->
                   let* request_id = Option.to_result ~none:"Broadcast request identity is missing" broadcast_request_id in
                   prepare_broadcast m ~base_path:config.base_path ~caller ~access
                     ~keeper_caller:effective_keeper_caller
                     ~instance_id:id ~request_id ~row_ids:ids
                     ~freeze:(fun () -> freeze_with_visibility () |> Result.map_error error_to_string)
                   |> Result.map (fun (id,evidence) -> Some id,evidence)
               | To_keeper _ | Preserve_only ->
                   let* frozen = freeze () |> Result.map_error error_to_string in
                   offload (fun () -> Lane_addon_store.publish_for_keeper
                     ~base_path:config.base_path m.store frozen)
                   |> Result.map (fun evidence -> None,evidence) in
             let* fields = object_ evidence in let* prompt = text fields "message" in
             let receipt = try (match destination with
               | To_keeper keeper_name ->
                   let* handler = match !delivery_handler with
                     | Some handler -> Ok handler | None -> Error "Keeper evidence delivery is unavailable" in
                   handler ~config ~caller ~keeper_caller:effective_keeper_caller ~keeper_name ~prompt
               | To_broadcast ->
                   let* request_id = match broadcast_request with
                     | Some id -> Ok id | None -> Error "Broadcast request identity is missing" in
                   let* operation=match broadcast_request_id with
                     | Some value -> Ok value | None -> Error "Broadcast operation identity is missing" in
                   let* record=admit_fleet m ~config ~caller ~access ~request_id:operation evidence in
                   let* () = if Fleet_ledger.Request_id.to_string record.workspace_request_id<>request_id then
                     Error "Fleet durable identity contradicts prepared evidence" else Ok () in
                   m.fleet_nudge ();
                   let delivery=match commit_fleet m ~config record with
                     | Ok delivery -> delivery
                     | Error (Fleet_pending_commit e) -> raise (Fleet_commit_pending e)
                     | Error (Fleet_uncertain_commit e) -> raise (Fleet_commit_uncertain e) in
                   Ok (Workspace_broadcast.broadcast_delivery_to_yojson delivery)
               | Preserve_only -> Error "evidence preservation has no delivery destination")
                 |> (function Ok receipt -> Delivery_receipt receipt | Error detail -> Delivery_failed detail) with
               | Eio.Cancel.Cancelled _ as exn -> raise exn
               | Fleet_commit_pending detail -> Delivery_pending_commit detail
               | Fleet_commit_uncertain detail -> Delivery_outcome_unknown detail
               | exn -> Delivery_outcome_unknown (Printexc.to_string exn) in
             Ok (evidence, receipt)
           in
           let* published, receipt = match deliver () with
             | Ok result -> Ok result
             | Error message ->
                 let* frozen = freeze () in Ok (frozen, Delivery_failed message) in
           let recipient_fields = match destination with
             | To_keeper name -> ["keeper_name", `String (Keeper_id.Keeper_name.to_string name)]
             | To_broadcast | Preserve_only -> [] in
           let delivery_fields = match receipt with
             | Delivery_receipt receipt -> ["status", `String (match destination with To_broadcast -> "committed"
                   | To_keeper _ | Preserve_only -> "accepted"); "receipt", receipt]
             | Delivery_failed message -> ["status", `String "failed"; "error", `String message]
             | Delivery_pending_commit message -> ["status",`String "pending_commit";"detail",`String message]
             | Delivery_outcome_unknown message -> ["status",`String "outcome_unknown";"error",`String message] in
           let delivery = `Assoc (("destination",`String destination_name) :: recipient_fields @ delivery_fields) in
           let delivery = match broadcast_request_id, delivery with
             | Some request_id, `Assoc fields -> `Assoc (("request_id",`String request_id) :: fields)
             | _ -> delivery in
           let* fields = runtime_result (object_ published) in Ok (`Assoc (("delivery", delivery) :: fields))))
  | Attach -> unattributed (
      let attempt () =
      let* path = request_result (text args "manifest_path") in let* run_id = request_result (text args "run_id") in
      let* binding = match List.assoc_opt "binding" args with Some (`Assoc _ as value) -> Ok value
        | _ -> Error (Request_rejected "binding requires an object") in
      let source_access = match caller, access with
        | None, Lane_addon_sources.Operator_configuration -> Lane_addon_sources.Unauthenticated
        | None, ((Keeper _ | Unauthenticated) as access)
        | Some _, ((Operator_configuration | Keeper _ | Unauthenticated) as access) -> access in
      (* Operator configuration names packages wherever it installed them. A
         Keeper or an unauthenticated caller only reaches a manifest inside the
         workspace, checked before the file is opened. *)
      let* package = offload (fun () ->
          let readable = match source_access with
            | Lane_addon_sources.Operator_configuration -> Some path
            | Keeper _ | Unauthenticated ->
                Lane_addon_manifest.resolve_in_workspace ~workspace:config.Workspace.base_path path in
          match readable with
          | None -> Error (Request_rejected Lane_addon_manifest.outside_workspace)
          | Some path -> Lane_addon_manifest.load ~path |> Result.map_error (function
              | Lane_addon_manifest.Invalid_manifest detail -> Request_rejected detail
              | Io_failure detail -> Runtime_failed detail)) in
      let* () = request_result (authorize_execution ~access:source_access package) in
      (* A catalog path can name a different package by the time the
         operator accepts its preview. Compare against the loaded value
         used below. Clients attaching by path alone still opt into latest. *)
      let* () = match List.assoc_opt "expected_execution_revision" args with
        | None -> Ok ()
        | Some _ ->
            let* revision = request_result (text args "expected_execution_revision") in
            if String.equal (Lane_addon_types.execution_package_revision package) revision
            then Ok ()
            else Error (Request_rejected "Package changed since preview. Refresh the catalog and preview it again.") in
      let* () = request_result (Lane_addon_sources.validate binding) in
      let* () = request_result (match package.binding_schema with
        | None -> Ok ()
        | Some schema -> Lane_addon_action.validate_value ~schema ~name:"lane binding" binding |> Result.map (fun _ -> ())) in
      let* () = request_result (Browser_ego_installation.validate package.worker_service binding) in
      let* sw = match Eio_context.get_root_switch_opt () with
        | Some sw -> Ok sw | None -> Error (Runtime_failed "server background owner unavailable") in
      Eio.Mutex.use_ro m.configuration_mutex (fun () ->
      let* visibility =
        match Runtime_account_access.keeper_access_environment () with
        | Runtime_account_access.Test_operator_access ->
          let* () = request_result (Lane_addon_sources.authorize ~workspace:config.Workspace.base_path ~access:source_access binding) in
          request_result (binding_visibility m ~access:source_access binding)
        | Runtime_account_access.Multi_account_zone _
        | Runtime_account_access.No_keeper_access ->
          attach_visibility_multi_account
            m ~access:source_access ~keeper_caller:effective_keeper_caller binding
      in
      (* A private attachment reads as its Keeper on every later wake.
         Operator authority may attach the binding, but must not remain the
         worker's acquisition authority. *)
      let source_access = match visibility with
        | Keeper_only keeper -> Lane_addon_sources.Keeper keeper
        | Shared | Operator_only -> source_access in
      let* () = request_result (Lane_addon_sources.authorize ~workspace:config.Workspace.base_path ~access:source_access binding) in
      (* A manual Attach has no declaration to name a count. *)
      runtime_result (attach_entry ~sw m ~run_id ~package ~binding ~configuration:None ~webhook_actions:[] ~webhook_outputs:[] ~source_access ~visibility
        ~max_exact_in_flight:Lane_addon_config.one_exact_at_a_time)) in
      let attached = attempt () in
      (match attached with
       | Ok _ -> ()
       | Error error ->
           let given name = match List.assoc_opt name args with Some (`String text) -> Some text | Some _ | None -> None in
           log_manual_attach_refused ~manifest_path:(given "manifest_path") ~run_id:(given "run_id") error);
      attached)
  | Observe -> unattributed (
      let* e = request_result (find m args) in
      if e.stopping then Error (Request_rejected "instance is stopping or detached")
      else if not e.running then
        Error (Request_rejected (match e.configuration with
          | Some _ -> "worker stopped; a later configuration pass attaches its declaration again, or reports an issue when it cannot"
          | None -> "worker stopped; detach and attach again to restart"))
      else (log_observe_requested e; wake e; Ok (entry_json e)))
  | Restart -> unattributed (
      let* e = request_result (find m args) in
      (match e.configuration with
       | None ->
           Error (Request_rejected "instance has no declaration to attach it again; detach it and attach it by hand")
       | Some _ when e.stopping -> Error (Request_rejected "instance is stopping or detached")
       | Some _ ->
           (match e.restart_request with
            | Some _ -> ()
            | None ->
                e.restart_request <- Some { requested_at = Time_compat.now (); held_by = None };
                log_restart e Restart_requested);
           m.configuration_nudge ();
           Ok (`Assoc (restart_request_field e :: entry_fields e))))
  | Retain -> unattributed (retain_unconfirmed m args)
  | Detach -> unattributed (
      let* id = request_result (text args "instance_id") in
      let* sw = match Eio_context.get_root_switch_opt () with
        | Some sw -> Ok sw | None -> Error (Runtime_failed "server background owner unavailable") in
      (* Each owned transition is recoverable from its binding record.
         Cancellation releases the serializer so a later pass can reconcile. *)
      Eio.Mutex.use_ro m.configuration_mutex (fun () ->
        let directory = configuration_directory config in
        (* The declaration is what keeps the worker wanted. It is checked before
           anything stops, so a change made since it was applied is refused with
           the worker still running, and it is removed only after the cleanup is
           confirmed. A cleanup that fails leaves the declaration in place and
           returns the failure. *)
        let check owner = runtime_result (offload (fun () -> check_configuration_removable ~packages:(carried_packages m) ~access ~workspace:m.base_path ~directory owner)) in
        let remove owner = runtime_result (offload (fun () -> remove_configuration_file ~packages:(carried_packages m) ~access ~workspace:m.base_path ~directory owner)) in
        (* The reply carries what happened to the declaration; the server log
           repeats a deletion for whoever looks for the file later. *)
        let answer ~instance_id fields outcome =
          (match outcome with
           | Declaration_removed path ->
               Log.Misc.warn "Lane Add-on Detach of instance %s removed its declaration file %s" instance_id path
           | Not_declared | Declaration_absent | Declaration_kept _ -> ());
          `Assoc (fields @ ["declaration", declaration_outcome_json outcome]) in
        match Hashtbl.find_opt m.entries id with
        | None ->
            let* fields = persisted_binding m id in
            let* state = runtime_result (lifecycle_of_fields fields) in
            let* owner = runtime_result (configuration_of_fields fields) in
            let removing = match state, owner with
              | (Lifecycle.Detached _, None) | (Lifecycle.Attached, None) | (Lifecycle.Observing, None)
              | (Lifecycle.Failed _, None) | (Lifecycle.Detaching _, None) -> Leave_declaration Not_declared
              | (Lifecycle.Detached _, Some _) -> Leave_declaration (Declaration_kept Instance_already_detached)
              | (Lifecycle.Attached, Some owner) | (Lifecycle.Observing, Some owner)
              | (Lifecycle.Failed _, Some owner) | (Lifecycle.Detaching _, Some owner) ->
                  let another_owner = List.exists (fun e -> match e.configuration with
                    | Some current -> current.id = owner.id | None -> false) (entries m) in
                  if another_owner then Leave_declaration (Declaration_kept Applied_by_another_instance)
                  else Remove_declaration owner in
            let* () = match removing with Leave_declaration _ -> Ok () | Remove_declaration owner -> check owner in
            let* detaching, outcome = runtime_result (historical_detach ~sw ~wait:true m fields) in
            let remove_declaration () = match removing with
              | Leave_declaration untouched -> Ok untouched | Remove_declaration owner -> remove owner in
            (match outcome with
             | Already_detached | Finished (Lifecycle.Detached _) ->
                 let* outcome = remove_declaration () in
                 let* detaching = runtime_result (object_ detaching) in
                 Ok (answer ~instance_id:id detaching outcome)
             | Finished (Lifecycle.Failed failed) ->
                 Error (Runtime_failed (Lifecycle.failed_to_string failed))
             | Finished (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _) | Started ->
                 Error (Runtime_failed "cleanup did not finish; the declaration was kept")
             | In_progress ->
                 Error (Request_rejected "cleanup of this instance is already in progress; repeat Detach once it ends"))
        | Some e ->
            let* () = match e.configuration with None -> Ok () | Some owner -> check owner in
            let* _ = runtime_result (detach_entry ~sw m e) in
            let* () = runtime_result (await_settled e) in
            let* outcome = match e.configuration with None -> Ok Not_declared | Some owner -> remove owner in
            Ok (answer ~instance_id:e.instance_id (entry_fields e) outcome))))
let dispatch ?caller ?access ?keeper_caller ?judged_keeper ~config ~operation json =
  Result.map fst (dispatch_attributed ?caller ?access ?keeper_caller ?judged_keeper ~config ~operation json)

(* Why the privacy owner of a declaration's document was not settled.
   [Records_unsettled] and [Owner_write_failed] are faults of what the server
   already holds. [Connection_unresolved] is the connection the declaration
   asks for resolving to no read visibility: an upstream with no declaration,
   a cycle, a webhook that carries another Keeper's identity than the one the
   binding reads as. *)
type document_owner_fault =
  | Records_unsettled of string
  | Connection_unresolved of string
  | Owner_write_failed of string
let document_owner_fault_message = function
  | Records_unsettled message | Connection_unresolved message | Owner_write_failed message -> message

let retain_configured_document_owner m (d : Lane_addon_config.declaration) visibility =
  match visibility with
  | Shared | Operator_only -> offload (fun () ->
      Lane_addon_document_owner.revoke ~root:(Lane_addon_store.root m.store) ~source_path:d.source_path)
  | Keeper_only keeper -> offload (fun () ->
      let* document = Lane_addon_declaration.read ~packages:(carried_packages m) ~workspace:m.base_path ~directory:(Filename.dirname d.source_path)
        ~source_path:d.source_path |> Result.map_error (fun error -> error.Lane_addon_declaration.message) in
      if document.desired_revision <> Some d.revision
      then Error "declaration changed before ownership admission"
      else Lane_addon_document_owner.assign ~root:(Lane_addon_store.root m.store) ~source_path:d.source_path
        ~keeper ~source_revision:document.source_revision)

let configuration_event_packages m previous (current : configuration_reading) =
  let packages (reading : configuration_reading)=
    List.map (fun (d : Lane_addon_config.declaration) -> d.package.id) reading.snapshot.declarations in
  let candidates=packages current @ (match previous with None -> [] | Some reading -> packages reading)
    @ List.map (fun (e : entry) -> e.package.id) (entries m) |> List.sort_uniq String.compare in
  let identity package_id (reading : configuration_reading) =
    reading.directory,reading.snapshot.complete,
    List.filter_map (fun (d : Lane_addon_config.declaration) ->
      if d.package.id=package_id then Some (d.id,d.source_path,d.source_revision,d.revision,d.enabled) else None)
      reading.snapshot.declarations in
  List.filter (fun package_id -> match previous with
    | None -> true | Some before -> identity package_id before <> identity package_id current) candidates
(* The patchbay rack also names the files the load refused
   ([Graphql_patchbay_snapshot.refused_addons] reads [snapshot.issues]), and a file
   that does not parse names no package, so [configuration_event_packages]
   cannot see it. Reconciliation notices live in [reading.issues], not in the
   load's, and the rack does not show them. *)
let configuration_load_changed previous (current : configuration_reading) =
  match previous with
  | None -> current.snapshot.issues <> [] || not current.snapshot.complete
  | Some (before : configuration_reading) ->
      before.snapshot.complete <> current.snapshot.complete
      || before.snapshot.issues <> current.snapshot.issues
(* Whether what stopped a declaration from being applied changed: the Add-ons
   screen shows those reasons beside the declarations. Before the first
   reading it has none to show. *)
let configuration_notices_changed previous (current : configuration_reading) =
  match previous with
  | None -> true
  | Some (before : configuration_reading) ->
      before.issues <> current.issues
let reconcile_configuration ~config ~directory = Eio_context.run_on_owner_domain (fun () ->
  let m = manager config in
  let* (result,changed,load_changed,notices_changed),removal=Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    let snapshot = offload (fun () -> Lane_addon_config.load ~packages:(carried_packages m) ~workspace:m.base_path ~directory) in
    let desired_visibility visiting d =
      declaration_desired_visibility snapshot.declarations visiting d in
    m.configuration_visibility <- declaration_visibilities snapshot.declarations;
    let issues = ref snapshot.issues in
    let add_issue ?id source_path message =
      issues :=
        { Lane_addon_config.source_path; id; kind = Reconciliation_notice; message } :: !issues in
    let owned e id = match e.configuration with
      | Some owner -> String.equal owner.id id | None -> false in
    let live_for id = List.filter (fun e -> owned e id) (entries m) in
    let root_switch = match Eio_context.get_root_switch_opt () with
      | Some sw -> Ok sw | None -> Error "server background owner unavailable" in
    (* The folders are listed before the bindings are
       read, so a folder listed here belongs to a binding this reading holds
       unless that binding is gone. *)
    let folders = offload (fun () -> Lane_addon_store.instance_folders m.store) in
    (* A store whose directory cannot be listed stops reconciliation. A record
       that cannot be read is a fault that holds back the declarations it may
       belong to; every other declaration proceeds. *)
    let reading = read_retained_bindings m in
    let counted = Result.map (fun reading -> reading, superseded_count m reading) reading in
    let superseded = Result.to_option (Result.map snd counted) in
    let removal = match counted with
      | Error _ -> no_removal
      | Ok (reading, count) ->
          let folders = match folders with
            | Ok folders -> folders
            | Error message -> add_issue directory ("Lane instance folders cannot be listed: " ^ message); [] in
          superseded_removal m ~folders ~reading count in
    let past = Result.map (without_live m) reading in
    let histories, faults = match past with
      | Error message -> add_issue directory message; [], []
      | Ok reading ->
          List.filter_map (fun (binding : retained_binding) ->
            Option.map (fun owner -> (owner, binding.binding_fields)) binding.binding_owner) reading.readable,
          reading.faults in
    let own_faults (d : Lane_addon_config.declaration) =
      blocking_faults ~id:d.id ~source_path:d.source_path faults in
    let can_apply = Result.is_ok past && snapshot.complete in
    if not can_apply then
      List.iter (fun (d : Lane_addon_config.declaration) ->
        if not d.enabled then add_issue ~id:d.id d.source_path
          "Off requested; worker cleanup waits for a complete declaration and retained-binding reading") snapshot.declarations;
    (* A failure whose variant says the attempt would only repeat the refusal
       is left alone until its condition holds. That is one cheap read, not a
       cleanup, a persisted write or an event per beat. *)
    let engine_control = backend ~store:m.store ~artifact_store:m.artifact_store () in
    let waiting ~runtime = function
      | Lifecycle.Failed failed ->
          (match Lifecycle.heal failed.cause with
           | Lifecycle.Retry -> false
           | Lifecycle.Wait_until condition -> not (engine_control.condition_met ~runtime condition))
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ -> false in
    let record_waiting fields =
      let runtime = let* package = match List.assoc_opt "package" fields with
        | Some json -> object_ json | None -> Error "missing persisted package" in
        retained_runtime package in
      match lifecycle_of_fields fields, runtime with
      | Ok state, Ok (Some runtime) -> waiting ~runtime state
      | Ok _,Ok None -> false
      | Error _, _ | _, Error _ -> false in
    let retire sw e =
      let blocked = match e.package.execution with
        | Container container -> waiting ~runtime:container.runtime e.state
        | Host_process _ -> false in
      if blocked then () else
      match detach_entry ~sw m e with
      | Ok _ -> ()
      | Error message ->
          let path = Option.fold ~none:directory ~some:(fun o -> o.source_path) e.configuration in
          add_issue path message in
    let retire_past sw (owner, fields) =
      if record_waiting fields then () else
      match historical_detach ~sw m fields with
      | Ok _ -> () | Error message -> add_issue ~id:owner.id owner.source_path message in
    (* Containers a dead server left behind are found by their labels, not by
       a record. Each engine runtime that a declaration or a retained record
       uses is swept on the first beat its engine answers, and again on later
       beats while a refusal in it is one [Lifecycle.heal] says to retry (the
       removal itself failed). A refusal that waits for a condition, such as a
       foreign holder, ends the sweep for this process. An engine that does
       not answer is an issue of this beat. *)
    let runtimes_in_use =
      let declared = List.filter_map (fun (d : Lane_addon_config.declaration) ->
        Lane_addon_types.container_runtime d.package) snapshot.declarations in
      let retained = List.filter_map (fun (_, fields) ->
        Option.bind (List.assoc_opt "package" fields) (fun json ->
          (let* package = object_ json in retained_runtime package) |> Result.to_option |> Option.join)) histories in
      List.sort_uniq Stdlib.compare (declared @ retained) in
    if can_apply then
      List.iter (fun runtime ->
        if not (List.mem runtime m.swept) then
          match engine_control.sweep ~runtime ~is_live_instance:(is_live_instance m) with
          | Ok items ->
              let now = Masc_domain.now_iso () in
              let previous_retries =
                Hashtbl.find_opt m.sweep_retries runtime |> Option.value ~default:[]
              in
              let previous_warned =
                Hashtbl.find_opt m.sweep_warned runtime |> Option.value ~default:[]
              in
              let current_refused =
                List.filter_map
                  (fun (item : Lane_addon_slot.sweep_item) ->
                    match item.verdict with
                    | Lane_addon_slot.Refused failure ->
                        Some (item.container_id, item.instance, failure, item)
                    | Lane_addon_slot.Removed | Lane_addon_slot.Live -> None)
                  items
              in
              let refused_signature =
                current_refused
                |> List.map (fun (id, inst, failure, _) -> (id, inst, failure))
                |> List.sort Stdlib.compare
              in
              if refused_signature = [] then
                Hashtbl.remove m.sweep_warned runtime
              else
                Hashtbl.replace m.sweep_warned runtime refused_signature;
              let next_retries =
                List.filter_map
                  (fun (container_id, instance, failure, _) ->
                    match Lifecycle.heal failure with
                    | Lifecycle.Retry ->
                        let first_refused_at =
                          match
                            List.find_opt
                              (fun (prev : sweep_retry) ->
                                String.equal prev.container_id container_id)
                              previous_retries
                          with
                          | Some prev -> prev.first_refused_at
                          | None -> now
                        in
                        Some { container_id; instance; failure; first_refused_at }
                    | Lifecycle.Wait_until _ -> None)
                  current_refused
              in
              if next_retries = [] then (
                Hashtbl.remove m.sweep_retries runtime;
                m.swept <- runtime :: m.swept)
              else (
                Hashtbl.replace m.sweep_retries runtime next_retries;
                List.iter
                  (fun (retry : sweep_retry) ->
                    add_issue directory
                      (Printf.sprintf
                         "Orphan container sweep retrying container %s (incarnation %s, first refused at %s): %s"
                         retry.container_id
                         (Option.value ~default:"none" retry.instance)
                         retry.first_refused_at
                         (Lifecycle.failure_to_string retry.failure)))
                  next_retries);
              List.iter
                (fun (item : Lane_addon_slot.sweep_item) ->
                  match item.verdict with
                  | Lane_addon_slot.Live -> ()
                  | Lane_addon_slot.Removed ->
                      (match
                         List.find_opt
                           (fun (prev : sweep_retry) ->
                             String.equal prev.container_id item.container_id)
                           previous_retries
                       with
                       | None ->
                           Log.Misc.info "%s" (Lane_addon_slot.sweep_item_to_string item)
                       | Some prev ->
                           Log.Misc.info
                             "%s (resolved after retry since %s)"
                             (Lane_addon_slot.sweep_item_to_string item)
                             prev.first_refused_at)
                  | Lane_addon_slot.Refused failure ->
                      if
                        not
                          (List.mem
                             (item.container_id, item.instance, failure)
                             previous_warned)
                      then
                        Log.Misc.warn "%s" (Lane_addon_slot.sweep_item_to_string item))
                items;
              List.iter
                (fun (prev : sweep_retry) ->
                  let still_present =
                    List.exists
                      (fun (item : Lane_addon_slot.sweep_item) ->
                        String.equal item.container_id prev.container_id)
                      items
                  in
                  if not still_present then
                    Log.Misc.info
                      "Lane Add-on sweep retry resolved for container %s (incarnation %s, first refused at %s): container is gone"
                      prev.container_id
                      (Option.value ~default:"none" prev.instance)
                      prev.first_refused_at)
                previous_retries
          | Error failure ->
              add_issue directory ("Orphan container sweep did not run: " ^ Lifecycle.failure_to_string failure);
              (match Hashtbl.find_opt m.sweep_retries runtime with
               | None -> ()
               | Some retries ->
                   List.iter
                     (fun (retry : sweep_retry) ->
                       add_issue directory
                         (Printf.sprintf
                            "Orphan container sweep retrying container %s (incarnation %s, first refused at %s): %s"
                            retry.container_id
                            (Option.value ~default:"none" retry.instance)
                            retry.first_refused_at
                            (Lifecycle.failure_to_string retry.failure)))
                     retries))
        runtimes_in_use;
    let protected owner =
      List.exists (fun (d : Lane_addon_config.declaration) -> d.id = owner.id) snapshot.declarations
      || List.exists (fun (i : Lane_addon_config.issue) ->
        i.id = Some owner.id || i.source_path = owner.source_path) snapshot.issues in
    (match root_switch with
     | Error message -> add_issue directory message
     | Ok sw when snapshot.complete && can_apply ->
         List.iter (fun e -> match e.configuration with
           | Some owner when not (protected owner) -> retire sw e
           | Some _ | None -> ()) (entries m);
         List.iter (fun ((owner, fields) as history) ->
           if not (protected owner) && not (record_is_detached fields) then retire_past sw history) histories
     | Ok _ -> ());
    (match root_switch with
     | Error _ -> ()
     | Ok sw when can_apply ->
         List.iter (fun (d : Lane_addon_config.declaration) ->
           (* RFC lane-declaration-operator-authority
              3.3. The operator's line is outside the revision. A worker that
              does what only the line allows stops as soon as the file no
              longer carries it, before any check below that could leave a
              worker of this declaration running. *)
           (match d.authority with
            | Lane_addon_config.Operator_marked -> ()
            | Unmarked ->
                List.iter (fun e -> if operator_held e then (
                  (match d.enabled, e.package.execution with
                   | true, Lane_addon_types.Host_process _ ->
                       add_issue ~id:d.id d.source_path (host_process_denied ^ marker_lifts_it)
                   | true, Lane_addon_types.Container _ | false, (Lane_addon_types.Host_process _ | Container _) -> ());
                  retire sw e)) (live_for d.id));
           (* A record that may belong to this declaration and cannot be read
              may hold its running worker or its privacy owner, and neither can
              be checked. The declaration waits for the record to be repaired
              or moved away; a declaration no such record may belong to does
              not wait. A detached record that names this declaration holds no
              worker and does not make it wait. *)
           match d.enabled, own_faults d with
           | true, (_ :: _ as unreadable) ->
               add_issue ~id:d.id d.source_path
                 (Printf.sprintf "Not applied while %d retained bindings that may belong to this declaration cannot be read: %s"
                    (List.length unreadable)
                    (String.concat "; " (List.map blocking_fault_detail unreadable)))
           | false, (_ :: _) ->
               (* A disabled declaration with an unreadable record that may
                  belong to it leaves its privacy owner untouched: the
                  retention decision cannot be made, so nothing is revoked,
                  while the worker cleanup still runs. *)
               List.iter (retire sw) (live_for d.id);
               List.iter (retire_past sw)
                 (List.filter (fun (owner, fields) -> owner.id = d.id && not (record_is_detached fields)) histories)
           | true, [] | false, [] ->
           let retained_visibility =
             let same (owner : configuration_owner) = owner.id = d.id
               && owner.source_path = d.source_path && owner.revision = d.revision in
             let live = live_for d.id |> List.filter_map (fun e ->
               match e.configuration with Some owner when same owner -> Some e.visibility | _ -> None) in
             let past = histories |> List.filter_map (fun (owner, fields) ->
               if same owner then Result.to_option (visibility_of_fields fields) else None) in
             (* An unreadable record that names this same declaration may
                hold its privacy owner, detached records included: they hold
                no worker, but the visibility they would name cannot be
                checked. A record whose read authority is present but cannot
                be read holds the decision; a record with no read authority
                at all holds no privacy owner and passes. *)
             let unreadable, unreadable_hold =
               List.fold_left
                 (fun (visibilities, hold) (fault : retained_fault) ->
                   match fault.fault_owner with
                   | Owned_by owner when same owner && fault.fault_reason <> Read_authority_absent -> (
                       match visibility_of_fields fault.fault_fields with
                       | Ok visibility -> (visibility :: visibilities, hold)
                       | Error _ -> (visibilities, true))
                   | Owned_by _ | Owner_unreadable | Unowned -> (visibilities, hold))
                 ([], false) faults in
             if unreadable_hold
             then Error (Records_unsettled "declaration retains a binding whose read visibility cannot be read")
             else
             match List.sort_uniq Stdlib.compare (live @ past @ unreadable) with
             | [visibility] ->
                 let* () =
                   if d.package.shared_storage then
                     desired_visibility [] d |> Result.map (Fun.const ())
                     |> Result.map_error (fun message -> Connection_unresolved message)
                   else Ok ()
                 in
                 Ok visibility
             | [] -> desired_visibility [] d
                 |> Result.map_error (fun message -> Connection_unresolved message)
             | _ -> Error (Records_unsettled "declaration has ambiguous retained ownership") in
           let document_owner =
             let* visibility = retained_visibility in
             let* visibility = installation_visibility d visibility
                 |> Result.map_error (fun message -> Connection_unresolved message) in
             let* () = retain_configured_document_owner m d visibility
               |> Result.map_error (fun message -> Owner_write_failed message) in
             Ok visibility in
           if not d.enabled then (
             (* Disabling keeps the document and its privacy owner. Cleanup
                must not depend on an upstream connection or an available image. *)
             (match document_owner with
              | Ok _ -> ()
              (* No record of this revision states a read visibility, and the
                 connection the declaration asks for resolves to none. A
                 declaration that is off asks for no worker, so it has not
                 failed to apply that connection; turned on, the same fault is
                 its issue below. The owner record is not touched. One that
                 names other bytes than the file now holds was to be decided
                 again here and was not, and that much is still said. *)
              | Error (Connection_unresolved message) ->
                  (match offload (fun () -> Lane_addon_document_owner.read
                           ~root:(Lane_addon_store.root m.store) ~source_path:d.source_path) with
                   | Ok None -> ()
                   | Ok (Some owner) ->
                       if not (Lane_addon_document_owner.admits owner ~source_revision:d.source_revision)
                       then add_issue ~id:d.id d.source_path
                         ("the document owner on record names other bytes and was not decided again: " ^ message)
                   | Error detail -> add_issue ~id:d.id d.source_path detail)
              | Error (Records_unsettled message | Owner_write_failed message) ->
                  add_issue ~id:d.id d.source_path message);
             List.iter (retire sw) (live_for d.id);
             List.iter (retire_past sw)
               (List.filter (fun (owner, fields) -> owner.id = d.id && not (record_is_detached fields)) histories))
           else
           let admitted =
             let* visibility = document_owner |> Result.map_error document_owner_fault_message in
             let* () = preserve_state_owner ~visibility
               ~configuration:(Some {id=d.id; source_path=d.source_path; revision=d.revision})
               ~package:d.package
               (List.map entry_json (entries m) @ List.map (fun (_,fields) -> `Assoc fields) histories
                @ terminal_fault_records ~id:d.id ~source_path:d.source_path faults) in
             let* _ = validate_connection m ~run_id:d.run_id ~configuration_id:d.id ~binding:d.binding in
             Ok visibility in
           match admitted with
           | Error message ->
               add_issue ~id:d.id d.source_path message;
               (* Do not leave a previously granted worker active through a
                  refused change to its private owner or inputs. *)
               List.iter (fun e -> if e.package.shared_storage then retire sw e) (live_for d.id)
           | Ok visibility -> match declared_authority d.authority visibility with
           | Error message ->
               (* A worker this declaration no longer
                  authorizes stops; it keeps no authority from an earlier pass. *)
               add_issue ~id:d.id d.source_path message;
               List.iter (retire sw) (live_for d.id)
           | Ok authority -> match live_for d.id with
           | [e] ->
               let owner = {id=d.id; source_path=d.source_path; revision=d.revision} in
               (* A worker keeps running only with the
                  read authority and personal webhook grants this pass gives
                  the declaration. A worker started with another one restarts
                  with this one. What only the operator's line allows was
                  checked at the top of this pass, and the same revision runs
                  the same package. *)
               (match Lane_webhook_grant.authorize_declaration ~base_path:config.Workspace.base_path d with
                | Error message ->
                    add_issue ~id:d.id d.source_path message;
                    retire sw e
                | Ok () ->
                    (match e.configuration with
                     | Some applied when applied.revision = d.revision && e.running && not e.stopping
                         && same_access e.source_access authority.reads_as
                         && List.equal String.equal e.webhook_outputs (Lane_webhook_config.inbound_output_ids d.webhooks)
                         && List.equal String.equal e.webhook_actions (Lane_webhook_config.outbound_action_ids d.webhooks) ->
                         let keep () =
                           (* The count is outside the revision: the next pass of this
                              worker reads it. *)
                           e.max_exact_in_flight <- d.max_exact_in_flight;
                           if applied.source_path <> d.source_path then (
                             e.configuration <- Some owner;
                             match persist m e with Ok () -> ()
                             | Error message -> add_issue ~id:d.id d.source_path message) in
                         (match e.restart_request with
                          | None -> keep ()
                          | Some request ->
                              (* The replacement passes the same checks when it
                                 attaches. Asked first, a refusal leaves this
                                 worker running, and it is the request that
                                 waits: the declaration is still applied, so
                                 the refusal is not its issue. *)
                              let replaceable =
                                let* () = admit_declared ~workspace:config.Workspace.base_path
                                  ~configuration:(Some owner) d visibility authority in
                                package_ready m ~package:d.package in
                              match replaceable with
                              | Ok () ->
                                  retire sw e;
                                  (* [retire] leaves a worker that waits for its
                                     engine or slot alone. *)
                                  if e.stopping then log_restart e Restart_stopping
                              | Error reason ->
                                  e.restart_request <- Some { request with held_by = Some reason };
                                  keep ())
                     | Some _ | None -> retire sw e))
           | [] ->
               let pending = List.filter (fun (owner, fields) -> owner.id = d.id && not (record_is_detached fields)) histories in
               if pending <> [] then List.iter (retire_past sw) pending
               else (
                 (* A missing image is reported by [attach_entry] as this
                    declaration's issue, and looked for again on the next beat,
                    so an image built later attaches without a TOML edit. *)
                 let owner = Some {id=d.id; source_path=d.source_path; revision=d.revision} in
                 let attached =
                   (* The same parse that is attached is
                      admitted, with the authority the declaration carries. *)
                   let* () = admit_declared ~workspace:config.Workspace.base_path ~configuration:owner
                     d visibility authority in
                   attach_entry ~sw m ~run_id:d.run_id ~package:d.package ~binding:d.binding ~configuration:owner
                     ~webhook_actions:(Lane_webhook_config.outbound_action_ids d.webhooks)
                     ~webhook_outputs:(Lane_webhook_config.inbound_output_ids d.webhooks)
                     ~source_access:authority.reads_as ~visibility ~max_exact_in_flight:d.max_exact_in_flight in
                 match attached with
                 | Ok _ -> () | Error message -> add_issue ~id:d.id d.source_path message)
           | _ -> add_issue ~id:d.id d.source_path "multiple workers claim this configuration identity") snapshot.declarations
     | Ok _ -> ());
    let exports = entries m |> List.filter_map (fun e ->
      let configured_off = snapshot.complete && match e.configuration with
        | None -> false
        | Some owner -> List.exists (fun (d : Lane_addon_config.declaration) ->
            d.id = owner.id && not d.enabled) snapshot.declarations in
      (* Cleanup failures retain their worker and evidence for retry, but a
         retiring owner cannot supply a usable Skill. An incomplete reading
         does not authorize inferring desired activity for a running owner. *)
      if e.stopping || configured_off then None else
      match e.package.skills_directory, phase_of e with
      | None, _ | Some _, Detached -> None
      | Some _, (Attached | Observing | Failed _ | Detaching) ->
          let owner = skill_export_owner ~instance_id:e.instance_id
            ~installation_id:(Option.map (fun (owner : configuration_owner) -> owner.id) e.configuration) in
          Some {owner; instance_id=e.instance_id; package=e.package})
      |> List.sort (fun a b -> String.compare (skill_source_id a.owner) (skill_source_id b.owner)) in
    (match !skill_export_handler with
     | None when exports <> [] -> add_issue directory "package Skill publisher is unavailable"
     | None -> ()
     | Some publish ->
         (match publish ~config exports with
          | Ok () -> () | Error message -> add_issue directory message));
    let reading={directory;snapshot;issues=List.rev !issues;superseded} in
    let changed=configuration_event_packages m m.configuration_status reading in
    let load_changed=configuration_load_changed m.configuration_status reading in
    let notices_changed=configuration_notices_changed m.configuration_status reading in
    m.configuration_status <- Some reading;
    Ok ((configuration_json m ~access:Lane_addon_sources.Operator_configuration,changed,load_changed,notices_changed),removal)) in
  (* The patchbay rack reads the declarations each time it is asked
     ([Patchbay_offered_jacks.load_addon_config]): which add-ons it offers,
     their jacks, whether they ring and which files were refused follow them.
     [changed] names every package whose declarations this reading found
     different; [load_changed] says the refused files or the load's
     completeness did. It goes out first: the reading is already stored, so
     a later step that raised would leave the next reconcile finding nothing
     changed. *)
  let declared_changed = load_changed || not (List.is_empty changed) in
  if declared_changed then Workspace_dataset_event.announce Workspace_dataset_event.Patchbay;
  if declared_changed || notices_changed
  then Workspace_dataset_event.announce Workspace_dataset_event.Lane_addon_declarations;
  remove_superseded m (keep_owed_receipts m ~config removal);
  List.iter (fun package_id -> publish_owner_event ~root:(Lane_addon_store.root m.store) ~package_id Configuration_observed) changed;
  notify_change m;
  Ok result)

let fleet_services : (string,unit -> unit) Hashtbl.t = Hashtbl.create 4
let start_fleet_service ~config ~sw ~clock =
  let key=Workspace.masc_dir config in
  if not (Hashtbl.mem fleet_services key) then (
    let active=ref true in
    let consumer : (module Pulse.Consumer) = (module struct
      let name="lane-addon-fleet-delivery"
      let should_act _ = !active
      let on_beat _ = recover_fleet ~config ~sw
    end) in
    let interval=Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec () in
    let pulse=Pulse.create ~clock
      ~rhythm:{Pulse.base_s=interval;min_s=interval;max_s=interval;quiet=(0,0)}
      ~consumers:[consumer] in
    let stop ()=active:=false;Pulse.shutdown pulse in
    Hashtbl.add fleet_services key stop;
    let m=manager config in
    m.fleet_nudge<-(fun () -> Pulse.nudge pulse ~reason:"durable Fleet delivery admitted");
    Eio.Switch.on_release sw (fun () -> stop ();Hashtbl.remove fleet_services key;
      m.fleet_nudge<-(fun () -> ()));
    Pulse.run ~sw pulse)

let wake_expired_exact_waits m ~now =
  Eio_context.run_on_owner_domain (fun () ->
    entries m
    |> List.iter (fun e ->
      if (not e.stopping)
         && List.exists
              (fun (wait : exact_wait) ->
                 match wait.reason with
                 | Lane_addon_exact.Lane_unavailable (Every_slot_held { until }) ->
                   Float.compare until now <= 0
                 | Lane_addon_exact.Lane_unavailable
                     ( Lane_unconfigured
                     | Lane_off
                     | No_admitted_slots
                     | Lane_registry_unavailable _ )
                 | Lane_addon_exact.Provider_refused _
                 | Lane_addon_exact.Attempt_in_progress ->
                   false)
              e.host_status.exact_waiting
      then wake_host e))

let configuration_services : (string, unit -> unit) Hashtbl.t = Hashtbl.create 4
let start_configuration_service ~config ~sw ~clock =
  let key = Workspace.masc_dir config in
  if not (Hashtbl.mem configuration_services key) then (
    let directory = configuration_directory config in
    let active = ref true in
    let consumer : (module Pulse.Consumer) = (module struct
      let name = "lane-addon-configuration"
      let should_act _ = !active
      let on_beat _ =
        wake_expired_exact_waits (manager config) ~now:(Eio.Time.now clock);
        Result.map (fun _ -> ()) (reconcile_configuration ~config ~directory)
    end) in
    (* Configuration is maintenance work. Reuse the existing maintenance
       cadence on an independent Pulse, outside Keeper sweeps and turns. *)
    let interval = Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec () in
    let pulse = Pulse.create ~clock
      ~rhythm:{Pulse.base_s=interval; min_s=interval; max_s=interval; quiet=(0,0)}
      ~consumers:[consumer] in
    let stop () = active := false; Pulse.shutdown pulse in
    Hashtbl.add configuration_services key stop;
    let m = manager config in
    m.configuration_nudge <- (fun () -> Pulse.nudge pulse ~reason:"configuration reconciliation requested");
    Eio.Switch.on_release sw (fun () ->
      stop (); Hashtbl.remove configuration_services key;
      m.configuration_nudge <- (fun () -> ()));
    Pulse.run ~sw pulse)

(* A pass attaches a declaration only when no earlier instance of it is left. It
   first cleans that instance up, and a later pass attaches the next worker, so
   after a server start this is the state of every declaration whose instance
   the previous server left behind. A pass that refuses a declaration, or fails
   to attach it, leaves an issue that names it. One that cannot read the records
   of earlier instances attaches nothing and names only their folder. *)
let between_workers m (reading : configuration_reading) (d : Lane_addon_config.declaration) =
  reading.snapshot.complete && d.enabled
  && not (List.exists (fun (e : entry) -> match e.configuration with
       | Some owner -> String.equal owner.id d.id
       | None -> false) (entries m))
  && not (List.exists (fun (issue : Lane_addon_config.issue) ->
       issue.id = Some d.id || String.equal issue.source_path d.source_path) reading.issues)

let still_starting ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt managers (store_directory config) with
  | None -> false
  | Some m ->
      let exports (package : Lane_addon_types.package) =
        serves_public_tools package.worker_service && package.exported_tools <> [] in
      (match m.configuration_status with
       | None -> Hashtbl.mem configuration_services (Workspace.masc_dir config)
       | Some reading ->
           List.exists (fun (d : Lane_addon_config.declaration) ->
             exports d.package && reads_declaration m ~access d.id && between_workers m reading d)
             reading.snapshot.declarations)
      || List.exists (fun (e : entry) ->
           exports e.package && can_read access e.visibility
           && match readiness e with
              | Unready Lane_addon_unready.Starting -> true
              | Ready _ | Unready (Lane_addon_unready.Stopping | Detaching | Failed _) | Gone -> false)
           (entries m))

let nudge_configuration ~config =
  if Eio_guard.is_ready () then
    Eio_context.run_on_owner_domain (fun () ->
      match Hashtbl.find_opt managers (store_directory config) with
      | Some m -> m.configuration_nudge ()
      | None -> ())

(* The binary that
   wrote a native cleanup descriptor settles it, so the next server finds a
   Detached record and attaches instead of retiring the record. Configuration
   maintenance stops first: a settled Detach nudges reconciliation, and an
   enabled declaration would attach a replacement while this server stops. *)
module Shutdown_detach = struct
  type t = {
    instance_id : string;
    package_id : string;
    settlement : (unit, string) result;
    elapsed_s : float;
  }
end
let detach_native_for_shutdown ~config = Eio_context.run_on_owner_domain (fun () ->
  Option.iter (fun stop -> stop ())
    (Hashtbl.find_opt configuration_services (Workspace.masc_dir config));
  let m = manager config in
  m.configuration_nudge <- (fun () -> ());
  match Eio_context.get_root_switch_opt () with
  | None -> Error "server background owner unavailable"
  | Some sw ->
      (* Held until every cleanup settles, as managed Detach holds it: an
         Attach during the wait would start an instance this pass never
         detaches. The cleanup path does not take this mutex. *)
      Eio.Mutex.use_ro m.configuration_mutex (fun () ->
        let started = entries m |> List.filter_map (fun e ->
          match e.package.execution with
          | Container _ -> None
          | Host_process _ when is_detached e.state -> None
          | Host_process _ ->
              let stopwatch = Monotonic_deadline.start () in
              Some (e, stopwatch, detach_entry ~sw m e)) in
        Ok (Eio.Fiber.List.map (fun ((e : entry), stopwatch, detaching) ->
          (* The settled cleanup persists its own terminal state, so a lost
             Detaching write does not change what the next server reads. *)
          (match detaching with
           | Ok (_ : Yojson.Safe.t) -> ()
           | Error message ->
               Log.Misc.warn "Lane Add-on instance %s: its Detaching record was not written at shutdown: %s"
                 e.instance_id message);
          let settlement = await_settled e in
          let elapsed_s = Monotonic_deadline.elapsed_seconds stopwatch in
          {Shutdown_detach.instance_id = e.instance_id; package_id = e.package.id; settlement; elapsed_s})
          started)))

(* RFC operator-quiz §4.6. An answer is a host event (§4.4, event 3); a worker
   that is down lists the question again when it starts and receives the
   answer then. *)
let answer_installation_question ~config ~declaration_id ~ask_id ~submissions ~responder =
  Eio_context.run_on_owner_domain (fun () ->
    let m = manager config in
    let result = offload (fun () ->
      Lane_addon_asks.answer m.store ~declaration_id ~ask_id ~submissions ~responder ~now:(Time_compat.now ())) in
    (match result with
     | Ok _ ->
         List.iter (fun e -> match e.configuration with
           | Some owner when String.equal owner.id declaration_id && uses_host_requests e.package ->
               record_resolved_host_ask e ask_id;
               wake_host e
           | Some _ | None -> ()) (entries m)
     | Error _ -> ());
    result)

let installation_questions ~config =
  Eio_context.run_on_owner_domain (fun () ->
    let m = manager config in
    offload (fun () ->
      let* ids = Lane_addon_asks.declarations m.store in
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | declaration_id :: rest ->
          let* rows = Lane_addon_asks.rows m.store ~declaration_id in
          loop ((declaration_id, rows) :: acc) rest
      in
      loop [] ids))

module For_testing = struct
  type nonrec machine_view = machine_view
  let machine_view_change = machine_view_change
  let with_change_observer observer f =
    let previous = !change_observer in
    change_observer := observer;
    Fun.protect ~finally:(fun () -> change_observer := previous) f
  let with_action_settled_observer observer f =
    let previous = !action_settled_observer in
    action_settled_observer := observer;
    Fun.protect ~finally:(fun () -> action_settled_observer := previous) f
  let browser_source_table = browser_source_table
  type nonrec visibility = visibility = Shared | Operator_only | Keeper_only of string
  type nonrec 'service document_service = 'service document_service =
    | Document_service of 'service
    | No_browser_service
    | Another_installation_serves
    | Browser_narrower_than_consumer
  let choose_document_service = choose_document_service
  let document_route_services = document_route_services
  let await_run_stopped ~config ~instance_id =
    Eio_context.run_on_owner_domain (fun () ->
      let root = store_directory config in
      match Hashtbl.find_opt managers root with
      | None -> ()
      | Some m ->
          match Hashtbl.find_opt m.entries instance_id with
          | None -> ()
          | Some e ->
              let rec wait () =
                if e.running then (Eio.Condition.await_no_mutex e.changed; wait ())
              in wait ())
  let with_tool_change_handler handler f =
    let previous= !tool_change_handler in
    tool_change_handler:=handler;
    Fun.protect ~finally:(fun () -> tool_change_handler:=previous) f
  let with_cleanup_writer writer f = Eio.Fiber.with_binding cleanup_writer_key writer f
  let with_browser_cleanup cleanup f = Eio.Fiber.with_binding browser_cleanup_key cleanup f
  let with_declaration_writer writer f = Eio.Fiber.with_binding declaration_writer_key writer f
  type nonrec host_port = host_port = {
    list_requests : after:string option -> (Yojson.Safe.t, string) result;
    deliver : arguments:Yojson.Safe.t -> (Yojson.Safe.t, string) result;
  }
  type nonrec connection = connection = {
    observe : binding:Yojson.Safe.t -> sources:Yojson.Safe.t -> (output, string) result;
    exported_tools : unit -> Mcp_protocol.Mcp_types.tool list;
    call_exported_tool : on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> on_dispatch:(unit -> unit) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
      (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result;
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
  type nonrec backend = backend = {
    start : sw:Eio.Switch.t -> state_owner:Lane_addon_worker_state.owner option -> instance_id:string -> installation_id:string -> package:package -> binding:Yojson.Safe.t ->
      on_authority:(Lifecycle.authority -> (unit, string) result) ->
      is_live_instance:(string -> bool) ->
      on_created:(connection -> unit) -> (connection, Lifecycle.failure) result;
    acquire : access:Lane_addon_sources.access -> store:Lane_addon_store.t -> package:package ->
      resolve_machine_output:(Machine_lane.t -> (Lane_addon_sources.machine_output, string) result) ->
    resolve_lane_output:(installation_id:string -> (Lane_addon_sources.lane_output, string) result) ->
    read_browser_document:(installation_id:string -> route:Browser_lane.route -> tab_id:int -> (Browser_lane.answer, string) result) ->
      binding:Yojson.Safe.t ->
      (Yojson.Safe.t, string) result;
    recover_stop : state_owner:Lane_addon_worker_state.owner option -> instance_id:string ->
      authority:Lifecycle.authority -> resource:Lifecycle.resource option -> (Lifecycle.release, Lifecycle.failure) result;
    package_ready : package:package -> (unit, string) result;
    condition_met : runtime:runtime -> Lifecycle.condition -> bool;
    sweep : runtime:runtime -> is_live_instance:(string -> bool) ->
      (Lane_addon_slot.sweep_item list, Lifecycle.failure) result;
  }
  let with_backend backend f = let previous = !override in override := Some backend;
    Fun.protect ~finally:(fun () -> override := previous) f
  let with_action_writer write f = Eio.Fiber.with_binding action_writer_key write f
  let with_observation_writer write f = Eio.Fiber.with_binding observation_writer_key write f
  let with_binding_writer write f = Eio.Fiber.with_binding binding_writer_key write f
  let reset () =
    Hashtbl.iter (fun _ stop -> stop ()) configuration_services;
    Hashtbl.clear configuration_services; Hashtbl.clear managers;
    Hashtbl.iter (fun _ stop -> stop ()) fleet_services; Hashtbl.clear fleet_services;
    fleet_backend := None; delivery_handler := None; sampling_factory := None; skill_export_handler := None;
    web_search_runner := None
end
