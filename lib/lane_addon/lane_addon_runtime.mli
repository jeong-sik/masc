(** The requests a caller makes of a Lane Add-on instance, from attach to evidence, each checked against who asks.

    Optional observers run in independent server-owned fibers. No Keeper tool
    set, input queue, turn switch or environment owner is replaced. *)

val register_delivery_handler :
  (config:Workspace.config -> caller:string -> keeper_caller:Keeper_access.caller ->
    keeper_name:Keeper_id.Keeper_name.t -> prompt:string ->
    (Yojson.Safe.t, string) result) -> unit

val lookup_action :
  access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller ->
  config:Workspace.config -> instance_id:string -> request_id:string ->
  (Yojson.Safe.t option * string, Lane_addon_operation.error) result
(** The receipt and the installation that owns it, under the same private read
    check as [Action_status]. [None] only after reading the instance binding
    after an absent receipt. Neither a missing binding nor a read failure
    establishes absence. A racing submission can still arrive under this id. *)

val dispatch : ?caller:string -> ?access:Lane_addon_sources.access ->
  keeper_caller:Keeper_access.caller ->
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  config:Workspace.config -> operation:Lane_addon_operation.operation -> Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_operation.error) result
(** [caller] is provenance. An omitted [access] is [Unauthenticated]. *)

val dispatch_attributed : ?caller:string -> ?access:Lane_addon_sources.access ->
  keeper_caller:Keeper_access.caller ->
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  config:Workspace.config -> operation:Lane_addon_operation.operation -> Yojson.Safe.t ->
  (Yojson.Safe.t * string list, Lane_addon_operation.error) result
(** {!dispatch}, with the installations whose text the answer holds: the rows,
    records or receipts that an [Inspect], [Inspect_live], [Slice] or
    [Action_status] shows, and the failure of a running worker that a [Slice] or
    a [List_live] tells. Each goes by the id its worker is started with: its
    declaration's, or its instance's for one attached by hand. Every other
    operation names none. *)

module For_testing : sig
  type machine_view = (string * (Yojson.Safe.t option, Lane_addon_unready.reason) result) list
  (** Each installation offering a machine's screen, with the screen it last
      published or why it cannot serve one. *)

  val machine_view_change :
    previous:Lane_addon_instance.machine_view -> current:Lane_addon_instance.machine_view ->
    [ `Unchanged | `Screen | `Screen_and_seats ]
  (** What the machine's viewers are told between two views. The seats are
      told too when an installation began or stopped showing a screen. *)

  val with_change_observer : (base_path:string -> unit) -> (unit -> 'a) -> 'a
  val with_action_settled_observer :
    (base_path:string -> instance_id:string -> request_id:string -> requester:string -> unit) ->
    (unit -> 'a) -> 'a
  val with_tool_change_handler : (unit -> unit) -> (unit -> 'a) -> 'a
  (** Temporarily observe the original MCP bridge without replacing owner
      subscriptions; restores the preceding handler on exit. *)
  val with_cleanup_writer :
    (store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t option ->
      (unit, string) result) -> (unit -> 'a) -> 'a
  (** Terminal historical cleanup persistence. [None] removes a never-started
      binding; [Some json] persists its final phase. Captured before offload. *)
  val with_browser_cleanup :
    (admission:Native_addon_lease.t -> directory:string -> kept_root:string ->
      (Browser_addon_socket.cleanup_result, string) result) -> (unit -> 'a) -> 'a
  (** What the fibers started by the thunk run in place of
      {!Browser_addon_socket.cleanup}. An Attach binds it for the worker's
      start and a Detach for the stop. Captured before offload. *)
  type host_port = Lane_addon_instance.host_port = {
    list_requests : after:string option -> (Yojson.Safe.t, string) result;
    deliver : arguments:Yojson.Safe.t -> (Yojson.Safe.t, string) result;
  }
  (** A worker's private host request tools. [list_requests] reads one answer:
      the first with [None]. A {!Lane_addon_types.Pages} worker is asked with
      [Some id] for the page after the one whose last request had [id]. *)
  type connection = Lane_addon_instance.connection = {
    observe : binding:Yojson.Safe.t -> sources:Yojson.Safe.t ->
      (Lane_addon_types.output, string) result;
    exported_tools : unit -> Mcp_protocol.Mcp_types.tool list;
    call_exported_tool : on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> on_dispatch:(unit -> (unit, Lane_addon_call_context.host_refusal) result) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal -> model:string option -> name:string -> arguments:Yojson.Safe.t ->
      (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result;
    explain : principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
      (Lane_addon_call_context.explained option, Lane_addon_call_context.invocation_error) result;
    (** What a call of this export stands for. The worker does nothing of it.
        [None]: it does not say. *)
    action_schema : unit -> Yojson.Safe.t option;
    operator_schema : unit -> Yojson.Safe.t option;
    observation_effect : string -> Lane_addon_call_context.observation_effect;
    (** What the worker declared for an export. [Reads_only] lets a successful
        call to it skip the observation that otherwise follows. *)
    call_operator : admit:(unit -> (unit, Lane_addon_instance.operator_error) result) -> arguments:Yojson.Safe.t -> (Yojson.Safe.t, Lane_addon_instance.operator_error) result;
    act : arguments:Yojson.Safe.t -> (Lane_addon_action.package_result, string) result;
    stop : unit -> (Lane_addon_lifecycle.release, Lane_addon_lifecycle.failure) result;
    await_exit : unit -> string;
    (** Waits until the worker process has ended, through [stop] or on its
        own, and says how it ended. It stops and confirms nothing. *)
    resource : Lane_addon_lifecycle.resource;
    resolved_image : Lane_addon_engine.image_identity option;
    (** [Some] is the pre-create container image resolution, retained separately
        from start success. [None] means this is a native host process. *)
    host : host_port option;
    (** [Some] for a package that waits on the host. *)
    browser : Browser_addon_client.t option;
  }
  type backend = Lane_addon_instance.backend = {
    start : sw:Eio.Switch.t -> state_owner:Lane_addon_worker_state.owner option -> instance_id:string -> installation_id:string -> package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
      on_authority:(Lane_addon_lifecycle.authority -> (unit, string) result) ->
      is_live_instance:(string -> bool) ->
      on_created:(connection -> unit) -> (connection, Lane_addon_lifecycle.failure) result;
    (** [on_authority] durably records the container engine or the host-selected
        native admission before starting the payload. A resource observation
        cannot substitute for this authority. *)
    acquire : access:Lane_addon_sources.access -> store:Lane_addon_store.t -> package:Lane_addon_types.package ->
      resolve_machine_output:(Machine_lane.t -> (Lane_addon_sources.machine_output, string) result) ->
    resolve_lane_output:(installation_id:string -> (Lane_addon_sources.lane_output, string) result) ->
    read_browser_document:(installation_id:string -> route:Browser_lane.route -> tab_id:int -> (Browser_lane.answer, string) result) ->
      binding:Yojson.Safe.t -> (Yojson.Safe.t, string) result;
    recover_stop : state_owner:Lane_addon_worker_state.owner option -> instance_id:string ->
      authority:Lane_addon_lifecycle.authority -> resource:Lane_addon_lifecycle.resource option ->
      (Lane_addon_lifecycle.release, Lane_addon_lifecycle.failure) result;
    (** [Ok] names the recorded container engine that confirmed release, or the
        exact native installation and incarnation whose admission settled. *)
    package_ready : package:Lane_addon_types.package -> (unit, string) result;
    condition_met : runtime:Lane_addon_types.runtime -> Lane_addon_lifecycle.condition -> bool;
    (** Whether a waiting failure's condition holds now. False also when it
        cannot be established. *)
    sweep : runtime:Lane_addon_types.runtime -> is_live_instance:(string -> bool) ->
      (Lane_addon_slot.sweep_item list, Lane_addon_lifecycle.failure) result;
    (** Removes the containers of this base path that no live incarnation
        owns; run once per runtime after its engine answers. *)
  }
  val with_backend : backend -> (unit -> 'a) -> 'a
  val with_action_writer :
    (store:Lane_addon_store.t -> instance_id:string -> request_id:string -> Yojson.Safe.t ->
      (unit, string) result) -> (unit -> 'a) -> 'a
  (** Fiber-local persistence replacement captured before filesystem offload.
      Allows the existing strict writer to inject a real post-rename failure. *)
  val with_declaration_writer :
    (packages:string -> workspace:string -> directory:string -> Lane_addon_declaration.write_request ->
      (Lane_addon_declaration.receipt, Lane_addon_declaration.error) result) ->
    (unit -> 'a) -> 'a
  val with_observation_writer :
    (store:Lane_addon_store.t -> instance_id:string -> seq:int ->
      sources:Yojson.Safe.t -> Lane_addon_types.output ->
      (unit, Lane_addon_store.observation_write_error) result) -> (unit -> 'a) -> 'a
  (** Fiber-local staged publication injection captured before offload. *)
  val with_binding_writer :
    (store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t ->
      (unit, Lane_addon_store.binding_write_error) result) -> (unit -> 'a) -> 'a
  (** Fiber-local staged binding replacement captured before offload. *)
  val await_run_stopped : config:Workspace.config -> instance_id:string -> unit
  (** Waits until the original worker run returns from its work and clears
      its running flag, using the existing lifecycle condition. An instance
      already removed has stopped. Does not dispatch Observe or request cleanup. *)
  val reset : unit -> unit
end
