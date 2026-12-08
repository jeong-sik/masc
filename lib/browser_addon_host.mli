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
  (t, Lane_addon_runtime.tool_call_error) result
(** [reserved] is the caller's complete host tool namespace, as in ordinary
    Add-on discovery. Visibility and name-collision checks remain authoritative.
    Only no serving browser service at all is refused here; a service that
    advertises no browser tool still counts for its sources and refuses the
    calls that reach it. The refusal for no serving service names the
    browser installations that cannot serve now, then what
    {!Lane_addon_runtime.browser_unapplied_reading} lists for [access]. *)
val call : t -> backend:Browser_lane.Backend.t -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_runtime.tool_call_error) result
(** Calls the service of [backend] through the ordinary exported-tool path,
    including installation-selected middleware and host mediation. The
    original result and failure metadata are returned without rewriting or
    promoting a partial effect. *)
val error_result : start_time:Tool_timing.started -> Lane_addon_runtime.tool_call_error -> Tool_result.result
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
type opened_space = { client : Browser_lane.client_info; already_open : bool; profile : string option }
val open_space : config:Workspace.config -> access:Lane_addon_sources.access ->
  principal:Lane_addon_call_context.principal -> reserved:string list ->
  name:string -> profile:string option -> (opened_space, space_failure) result
(** Opens the ego Space [name] in the browser Profile [profile] as one more
    ego installation ({!Lane_addon_runtime.open_ego_space}) and answers the
    connection that installation lists. Without a [profile] the runtime
    takes the one the operator's ego Space is declared in; the answer's
    [profile] is the Profile the Space is declared in. [already_open] says
    an installation that declares the Space was already there. The connection is answered
    only when no other installation lists the same Space and every ego
    installation was observed. The reading waits for installations that come
    up or leave, and is taken again each time they are found changed after a
    reading that could not be answered. An
    installation that declares the Space and lists no connection, as one
    whose Space was finished does, is replaced by a new one when a caller
    opened it. An anonymous [principal] is refused before anything starts.
    A Space another installation declares by its number is refused as that
    installation's, whether or not this caller reads it. The call is
    answered within the reply window of a take_over; past it, and when the
    caller is cancelled before the connection is confirmed, the server
    detaches what the call attached. A caller cancelled after that leaves
    the Space open, and the next call for the name is answered it as already
    open. Where
    no clock bounds that wait, outside the running server, nothing is
    started and the Space is unavailable. *)
val act_route : Browser_selection.preference -> Browser_lane.Action.t -> (unit, string) result
(** Whether a Page action may run on [preference]. Control actions name their
    observed client, and so does open_tab on lane=live; open_tab without a
    lane lets the host choose. take_over alone may leave the client out with
    lane=live, to reopen or reclaim the Space its worker reported missing or
    user-owned. {!issue} and the Keeper argument parser answer with this one
    rule. *)
type receipt = {binding:Browser_binding.t;data:Yojson.Safe.t;
  raw_result:Mcp_protocol.Mcp_types.tool_result}
(** The original successful MCP receipt remains available if a caller's
    observation projection or persistence fails after command completion. *)
val goal_space : t -> goal_id:string -> (Browser_goal_space.t option, Browser_goal_space.error) result
val bind_goal_space : t -> goal_id:string -> client_id:Browser_lane.client_id ->
  (Browser_goal_space.commit, Browser_goal_space.error) result
(** Bind only the Space metadata of an observed Ego connection on this exact
    installation, with one current publishing service. A configured declaration
    retains its typed installation identity across worker reattachment; a manual
    installation retains its instance. No browser command, claim, takeover or
    Page read is issued. *)
val issue : ?goal_space:Browser_goal_space.t -> ?upload_paths:string list -> ?required_actions:Browser_capabilities.operation list ->
  t -> preference:Browser_selection.preference -> Browser_lane.verb ->
  (receipt, Tool_result.result) result
(** [goal_space] applies only to initial automatic discovery/open. Its original
    installation and numeric Space ID must resolve in the dispatch snapshot;
    missing or duplicate installation publishers never fall back. Its current
    instance and export owner still authorize dispatch. It cannot redirect an explicit route
    or a bound Page command.

    Choose the browser from the services' snapshots, invoke the advertised
    tool of the service that serves it once on that route, and decode its
    success receipt. Only the services the preference can reach are asked
    for a snapshot. Duplicate client IDs and multiple controllers of one
    native Ego Space are refused. A handle cannot silently ignore a newly
    visible live service; reacquire it after service topology changes.
    Topology and unready metadata are re-read after snapshot I/O. This does
    not serialize lifecycle changes after admission with command dispatch.
    Incomplete live observations never authorize an automatic fallback or an
    Ego route (including an exact or Goal-bound route), because an unreadable
    live publisher may still control the same native Space. Explicit non-Ego
    clients remain usable; unrelated owned backend failures do not block Ego.
    An explicit owned
    route without [required_actions] needs no snapshot. The receipt names the
    browser the host chose; the worker states no identity. A worker refusal
    after the snapshot (the client left, the lane turned off) is returned as
    given, never sent to another browser. The selected schema hooks remain
    optional; wire decoding remains mandatory. Failed/partial replies preserve
    raw data and effect metadata. Malformed post-dispatch replies have unknown
    effect. *)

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
val list_spaces : t -> (Yojson.Safe.t, Tool_result.result) result
(** Every browser Profile ([id], [name], [isDefault]) and every task Space
    ([id], [name], [profileId], [ownership]) the ego browser lists, read once
    through one ego connection of the snapshot: each ego connection of one
    browser lists the same. The connection asked is the first that shows no
    command in flight, and [readThrough] names it. When every ego connection
    is answering another command the call is refused at once and nothing is
    sent: calls to one worker go out one at a time, and nothing bounds the
    wait behind one. A command that reaches the chosen connection just
    before the listing can still hold it. A listing that fails says that the
    read changed nothing and can be asked again.

    A Space carries the [clientId] of the connection this caller's snapshot
    shows serving it, and null otherwise. Null does not prove that nothing
    serves the Space: an installation the caller cannot read, a Space two
    connections claim, and a worker that did not answer its snapshot all
    leave it null.

    Each of the two lists stands alone. One that ego did not give is null
    and its reason is among [issues]; the other is still answered, and with
    neither the call fails. A row that lacks a field this server reads is
    not shown among the rows and not dropped: it is passed as it came under
    [unreadableProfiles] or [unreadableSpaces].

    Nothing is opened, claimed or selected. The worker answers while the
    operator holds its Space and after the Space was finished, and the read
    is sent while another ego installation cannot be observed: a second
    controller of a Space matters to a command that acts in the Space, and
    this one acts in none. It is a command of the asked connection all the
    same. It shows there among the commands in flight, and it does not
    become the caller's last activity on that connection. The listing is
    not stored: it is ego's, read again on each call. With no ego
    connection observed the call is refused before any command. *)
