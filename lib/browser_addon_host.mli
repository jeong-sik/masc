(** Public host admission for the installed browser Add-ons. The caller
    supplies verified host authority; model arguments cannot select an
    installation. One handle retains every serving browser service, with its
    own advertised tool when it has one, across a workflow. Live clients route
    to their unique publishing service; duplicate client or native Space
    controllers are refused. Owned backends still require one service.
    Calls never retry or fall back to the
    core browser queue. *)
type t
val connect : config:Workspace.config -> access:Lane_addon_sources.access ->
  principal:Lane_addon_call_context.principal -> reserved:string list ->
  (t, Lane_addon_exports.tool_call_error) result
(** [reserved] is the caller's complete host tool namespace, as in ordinary
    Add-on discovery. Visibility and name-collision checks remain authoritative.
    Only no serving browser service at all is refused here; a service that
    advertises no browser tool still counts for its sources and refuses the
    calls that reach it. The refusal for no serving service names the
    browser installations that cannot serve now, then what
    {!Lane_addon_browser_service.browser_unapplied_reading} lists for [access]. *)
val error_result : start_time:Tool_timing.started -> Lane_addon_exports.tool_call_error -> Tool_result.result
val run_call : config:Workspace.config -> access:Lane_addon_sources.access ->
  principal:Lane_addon_call_context.principal -> reserved:string list -> start_time:Tool_timing.started ->
  (t -> Tool_result.result) -> Tool_result.result
(** Run one tool call on a handle acquired for it. When the call is refused as
    unavailable before any effect, wait until no browser installation is coming
    up or leaving, and run it again on a new handle if the installations
    changed since. So a Space that one Keeper opens does not refuse the calls of
    the others, and a call that can be answered never waits. The wait ends after
    {!Browser_lane.default_timeout_sec}. In a process with no Eio clock the
    first answer stands. *)
val snapshot : t -> backend:Browser_lane.Backend.t -> (Yojson.Safe.t, Browser_addon_client.error) result
(** Read-only observation on the service of [backend]. This is not a tool
    invocation and does not select, start or replace a browser. *)
type snapshot_failure = Snapshot_unavailable of string | Snapshot_unreadable of string
(** The worker gave no snapshot, or gave one the host cannot decode. *)
val selection_snapshot : t -> (Browser_addon_observation.published * Browser_selection.snapshot, snapshot_failure) result
(** Every service's [Snapshot] reply, asked side by side, merged as the host
    chooses from it: nonconflicting live clients of every live service. A
    service that did not answer is left out of this choice only; no answer
    at all is the failure. A worker answers only while it serves, so a live
    lane it reports is on. A lost reply leaves the worker serving
    ({!Browser_addon_wire.changes_nothing}). *)
val connection_inventory : config:Workspace.config -> access:Lane_addon_sources.access ->
  (Browser_connection_inventory.t, snapshot_failure) result
(** Read all caller-visible ready services without selecting an export or
    issuing a browser command. Preserve worker failures and unready services
    as inventory issues. With no serving service and no installation that
    cannot serve, the result is unavailable and says what {!connect}'s refusal
    says in that state. With only installations that cannot serve, this
    returns the inventory with their issues and names no declaration, where
    {!connect} refuses and names them. *)
type space_failure =
  | Space_refused of string  (** The request is refused; nothing changed. *)
  | Space_unavailable of string  (** The runtime could not attach; nothing changed. *)
  | Space_failed of string
      (** An installation declares the Space, started by this call or already
          there, and no connection of it can be answered. What this call
          started is detached and its cleanup awaited before this returns,
          and so is an installation a caller opened that turns out to be a
          second controller of its Space; the text says when one was removed
          or could not be. ego may hold the Space. *)
type opened_space = { client : Browser_lane.client_info; already_open : bool; profile : string option;
  installed : Lane_addon_ego_space.opened_ego_space  (** What {!release_space} takes away. *) }
val open_space : config:Workspace.config -> access:Lane_addon_sources.access ->
  principal:Lane_addon_call_context.principal -> reserved:string list ->
  name:string -> profile:string option -> (opened_space, space_failure) result
(** Opens the ego Space [name] in the browser Profile [profile] as one more
    ego installation ({!Lane_addon_ego_space.open_ego_space}) and answers the
    connection that installation lists. Without a [profile], a running
    installation for the name keeps its Profile. A new installation needs
    one unambiguous Profile from the operator's declarations. The answer's
    [profile] is the Profile the Space is declared in. [already_open] says
    an installation that declares the Space was already there. Its worker is
    then asked for the Space's status before its connection is answered, unless
    a caller waits for an answer on that connection, so a Space that ego dropped
    while nobody used it is not answered as open. The look ends within a read's
    window; when ego did not answer it, the listed connection is answered. A
    connection is answered only when no other installation lists the same Space
    and every installation of its browser was observed. The reading waits for
    installations of that browser that come up or leave, and is taken again each time they are
    found changed after a reading that could not be answered. An
    installation that declares the Space and lists no connection, as one
    whose Space ended does, is replaced by a new one when a caller
    opened it. When the new one does not open either and the worker of the old
    one had reported the Space as the operator's, the failure says so. An
    anonymous [principal] is refused before anything starts.
    A Space another installation declares by its number is refused as that
    installation's, whether or not this caller reads it. The call is
    answered within the reply window of a take_over; past it, and when the
    caller is cancelled before the connection is confirmed, the server
    detaches what the call attached. A caller cancelled after that leaves
    the Space open, and the next call for the name is answered it as already
    open. Where
    no clock bounds that wait, outside the running server, nothing is
    started and the Space is unavailable. *)
val release_space : config:Workspace.config -> opened_space -> unit
(** Detaches the installation that serves the Space, when a caller opened it.
    A Space that a caller finished leaves its worker running until the name is
    asked for again, so a caller that does not come back to the name releases
    it. The Space itself is not ended by this. The detach runs on the server's
    own fiber and is not waited for; a failure is logged. *)
val act_route : Browser_selection.preference -> Browser_lane.Action.t -> (unit, string) result
(** Whether a Page action may run on [preference]. Control actions name their
    observed client, and so does open_tab on lane=live; open_tab without a
    lane lets the host choose. take_over alone may leave the client out with
    lane=live, to reopen or reclaim the Space of an installation the operator
    attached, once its worker reported it ended or user-owned. {!issue} and the
    Keeper argument parser answer with this one rule. *)
type receipt = {binding:Browser_binding.t;data:Yojson.Safe.t;
  pictures:Llm_provider.Types.content_block list;
  raw_result:Mcp_protocol.Mcp_types.tool_result}
(** The original successful MCP receipt remains available if a caller's
    observation projection or persistence fails after command completion.
    [pictures] shows the model what a workflow's screenshot steps took (see
    {!Browser_workflow_pictures.receive}); [data] and [raw_result] hold no
    pixels of theirs. *)
val answered_page : Yojson.Safe.t -> Yojson.Safe.t option
(** What the browser answered, read from the data of a failed call: the page
    data, or the whole answer when it names none. [None] when that data holds no
    answer from the browser, such as a selection refusal or a worker that never
    asked it. A read can fail on the host after the page came back, and that
    failure still carries the page. *)
type selection_problem =
  | Unconfirmed_client of Browser_lane.client_id
  | Refused_selection of Browser_lane.selection_error
(** An incomplete inventory cannot establish that a named client disconnected.
    Only [Refused_selection] carries a definite host or worker refusal. *)

val issue : ?selection_message:(selection_problem -> string) ->
  ?reason:Browser_selection.reason -> ?upload_paths:string list -> ?required_actions:Browser_capabilities.operation list ->
  ?store_picture:(string -> (Attachment_store.meta, string) result) ->
  t -> preference:Browser_selection.preference -> Browser_lane.verb ->
  (receipt, Tool_result.result) result
(** [selection_message] lets the tool surface name the calls available to it.
    Views use the operator's connection list. Both receive the same typed
    selection failure, before dispatch or in a refusal from the worker.

    [reason] is why the caller named the route of [preference], when it is not
    that a browser was asked for by its connection. The receipt repeats it; it
    changes no choice.

    Choose the browser from the services' snapshots, invoke the advertised
    tool of the service that serves it once on that route, and decode its
    success receipt. Only the services the preference can reach are asked
    for a snapshot. Duplicate client IDs and multiple controllers of one
    native Ego Space are refused. A handle cannot silently ignore a newly
    visible live service; reacquire it after service topology changes.
    Topology and unready metadata are re-read after snapshot I/O. This does
    not serialize lifecycle changes after admission with command dispatch.
    An automatic choice follows {!Browser_selection.choose}: what is not known
    of one browser does not hold back another. Incomplete observations of a
    browser never authorize a route to it (including an exact
    route), because an unreadable live publisher may still control the same
    native Space. A missing client ID only proves a disconnect when every
    publisher could be observed. Otherwise the refusal carries the requested
    ID and [inventoryComplete=false]. Explicit non-Ego
    clients remain usable; unrelated owned backend failures do not block Ego.
    An explicit owned
    route without [required_actions] needs no snapshot. The receipt names the
    browser the host chose; the worker states no identity. A worker refusal
    after the snapshot (the client left, the lane turned off) is returned as
    given, never sent to another browser. The selected schema hooks remain
    optional; wire decoding remains mandatory. Failed/partial replies preserve
    raw data and effect metadata. Malformed post-dispatch replies have unknown
    effect. [store_picture] keeps each PNG a workflow took, whether the workflow
    finished or stopped: a failure has no content blocks, and its receipt names
    what was kept. *)

(** [upload_paths] must be an exact pending host snapshot batch, not caller
    paths, and the selection an explicit live browser. The host prepares worker-owned copies over the original private
    connection, then uses the ordinary exported tool/hooks once. A failed or
    cancelled call is never replayed. *)
val parse_command : Yojson.Safe.t ->
  (Browser_selection.preference * Browser_lane.verb * Browser_capabilities.operation list * string option, string) result
(** The public command shape, decoded before any browser is chosen. *)
val command : t -> arguments:Yojson.Safe.t -> (Mcp_protocol.Mcp_types.tool_result, Tool_result.result) result
(** The public command shape: [lane] and [clientId] are optional, so a missing
    lane leaves the choice to the host, and [requiredActions] and [uploadId]
    pass as before. The host chooses as {!issue} does and returns the worker's
    result with the chosen browser's [browserSelection] and
    [browserConnection], in success and failure alike. *)
