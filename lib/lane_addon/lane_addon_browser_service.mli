(** The browser services that installations serve: which are ready, a command to one, and a document another installation reads. *)

type browser_service = private {instance_id:string;owner:Lane_addon_tool_export.owner;
  installation:Lane_addon_tool_request_owner.installation;
  backend:Browser_lane.Backend.t; caller_opened:bool}
(** A running browser installation: its instance, the owner its export calls
    run under, and the source its package serves. [installation] is the existing
    configured-declaration or manual-instance identity. It selects a durable
    binding; it does not replace the current instance/export-owner authority.
    [caller_opened] says {!Lane_addon_ego_space.open_ego_space} started it for a caller, who opens
    its Space again by that Space's name; the operator installed the others. *)

type browser_reading = { services : browser_service list; unready : Lane_addon_unready.t list }

val browser_service_reading :
  config:Workspace.config -> access:Lane_addon_sources.access -> browser_reading
(** Usable browser services and, from the same read, the visible browser
    installations that cannot serve now. *)

val browser_services :
  config:Workspace.config -> access:Lane_addon_sources.access -> browser_service list
(** The services of {!browser_service_reading}. *)

type browser_unapplied = { unapplied_id : string; unapplied_issues : string list }
(** An enabled browser declaration that no installation stands for, and what
    the last configuration pass recorded under that declaration's id.
    [unapplied_issues] is never empty. *)

val browser_unapplied_reading :
  config:Workspace.config -> access:Lane_addon_sources.access -> browser_unapplied list
(** The enabled browser declarations that hold no installation and have an
    issue recorded under their own id, among the declarations [access] reads
    by the rule Inspect lists declarations by. It is a read of its own, as
    old as the last configuration pass, and is not taken together with
    {!browser_service_reading}.

    Not listed: a declaration that is not in the last reading, which is one
    that did not load or that shares its id with another, whatever is
    recorded under its id; and a declaration with no issue under its id. The
    second is the case when the pass applied nothing because the declaration
    directory or one of its files could not be read or the retained bindings
    could not be listed, and before the first pass after a restart has
    recorded anything. *)

val browser_export_reading :
  config:Workspace.config -> access:Lane_addon_sources.access ->
  Lane_addon_exports.tool_export list
(** The exports of the browser services the caller may read. They are not
    public tools: {!Lane_addon_exports.tool_export_snapshot} leaves them out, so several browser
    installations may export one name. The browser host calls one by the
    identity of the service it chose. *)

type browser_service_status = Browser_ready of browser_service
  | Browser_refresh_needed of browser_service | Browser_unavailable | Browser_retired

val browser_service_status : config:Workspace.config -> access:Lane_addon_sources.access ->
  instance_id:string -> browser_service_status
(** Inventory absence is not retirement. Failed/not-ready workers remain
    unavailable; a worker with failed observations retains its exact connection
    for result settlement. [Observe] requests recovery when its loop is running.
    Stopping/detached authority proves retirement. A retained
    record must be readable, visible and explicitly detached before it can
    retire a client after live handles are gone. *)

val call_browser_service : config:Workspace.config -> access:Lane_addon_sources.access ->
  service:browser_service -> command:Browser_addon_wire.command ->
  (Browser_addon_wire.reply, Browser_addon_client.error) result
(** Trusted host transport boundary, not a Keeper tool. The server first admits
    the caller and pins host registrations to this original handle. Every call
    revalidates visibility and exact connection ownership on the owner domain;
    no replacement lookup or retry. Pending-upload discard remains available on
    that original failed connection for settlement; staging and input do not.
    Selected tool middleware belongs at the
    eventual browser tool bridge, before this low-level transport boundary. *)

val browser_service_of :
  Lane_addon_instance.entry -> Lane_addon_instance.owned_connection -> browser_service option

type 'service document_service =
  | Document_service of 'service
  | No_browser_service  (** No browser Add-on this installation may read serves the route. *)
  | Another_installation_serves
      (** The route is served by a browser Add-on other than the named installation. *)
  | Browser_narrower_than_consumer
      (** The named browser is visible to fewer readers than the consumer's output. *)

val choose_document_service :
  shared_storage:bool -> visibility:Lane_addon_visibility.visibility ->
  installation_id:string ->
  ('service * Lane_addon_tool_request_owner.installation * Lane_addon_visibility.visibility) option ->
  'service document_service
(** Whether a [browser_document] source reads the route's service: only when
    it is the declared installation [installation_id] names and its readers
    include every reader of the consumer's output, the rule [lane_output]
    already follows. *)

val document_route_services :
  services:'service list -> unready:Browser_lane.Backend.t list ->
  backend:('service -> Browser_lane.Backend.t) ->
  clients:('service -> Browser_addon_observation.client_observation) ->
  Browser_lane.route -> ('service option, string) result
(** The browser service a [browser_document] read on a route may go to;
    duplicate client IDs and conflicting native Space controllers are refused,
    so at most one service remains. An unreadable live publisher is unknown,
    not an empty client list, and prevents an Ego document read. Owned
    backend reads remain independent. *)

val read_browser_document :
  Lane_addon_instance.manager -> access:Lane_addon_sources.access ->
  visibility:Lane_addon_visibility.visibility -> shared_storage:bool ->
  installation_id:string -> route:Browser_lane.route -> tab_id:int ->
  (Browser_lane.answer, string) result
