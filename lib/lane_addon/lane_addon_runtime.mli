(** Optional observers run in independent server-owned fibers. No Keeper tool
    set, input queue, turn switch or environment owner is replaced. *)
type operation = Attach | List_live | Inspect | Inspect_live | Observe | Detach | Restart | Retain | Slice | Evidence | Act | Action_status
(** [List_live] names the instances that run now and the declarations, without
    their packages, rows or detached predecessors: those are read one instance
    at a time with [Inspect].

    [Inspect_live] is [Inspect] without an instance id and without the retained
    instances. It fails where [Inspect] fails.

    [Restart] is the operator's alone. It records on a declared worker that the
    worker is to be replaced, wakes the configuration pass and returns without
    waiting. The pass stops the worker the way it stops one whose declaration
    changed, and a later pass attaches the replacement from the same
    declaration. The declaration file is not changed. Before it stops the
    worker the pass asks whether the declaration is admitted and the package is
    ready. While either is refused the worker keeps running and the request
    waits; it ends with the worker. A check that only the attach makes can
    still refuse after the stop: the declaration then has an issue, and each
    pass tries again. The reply and a live instance carry the request as
    [restart_request]. A live instance also carries [stopping]: a worker that
    is stopping is refused, and its phase can still read [failed]. A worker
    without a declaration is refused: nothing would attach it again.

    [Retain] is the operator's alone. It takes over the resources of a native
    instance that failed because its cleanup was not confirmed, once the host
    confirms its admission and browser child claims settled. The instance
    becomes detached with [Native_retained], its leftover files stay in place
    (files for the Keeper an earlier cleanup moved stay in the store's
    [kept-files]), and its declaration may start a new instance. Any other caller, state or
    authority is refused without a change. *)
type error =
  | Request_rejected of string
  | Policy_rejected of string
      (** A Keeper-access refusal ([Keeper_access] denied or PAT lacks the
          keeper). Carried as its own constructor so classifiers never
          re-derive policy from the rendered message: tool results map it
          to [Policy_rejection] and HTTP to 403 exactly here. *)
  | Runtime_failed of string
val error_to_string : error -> string

(** Live operator-only declarations that opted in to shared folders. Use
    only on administrator paths, never as a worker-supplied identity. *)
val storage_installations : config:Workspace.config -> Keeper_storage.lane list

val register_delivery_handler :
  (config:Workspace.config -> caller:string -> keeper_caller:Keeper_access.caller ->
    keeper_name:Keeper_id.Keeper_name.t -> prompt:string ->
    (Yojson.Safe.t, string) result) -> unit
val register_exact_runner : authorize_request:Lane_addon_exact.execution_authority -> Lane_addon_exact.runner -> unit(** Server-owned runner and mandatory host execution authority for packages'
    exact-output requests, registered together before
    configuration maintenance. The authority binds the pure output validator
    and typed admission class to the original request; worker data cannot select
    provider priority. Without it a declared installation's exact
    request ends its host request cycle with [no_exact_runner]. Retirement
    cancels its current exact call independently of worker cleanup; a pending
    provider outcome is not replayed and no later request is dispatched. *)
val register_web_search_runner :
  (access:Lane_addon_sources.access -> query:string -> limit:int option ->
   (Lane_addon_search_result.result, string) result) -> unit
(** Server-owned secret-free web-search runner for packages' [web_search]
    requests, registered before configuration maintenance. The runner wraps
    the host tool's provider chain — credentials, cache identity and rate
    limit stay host-side; the envelope the port carries has no secret.
    [access] is the installation's source, which decides whether the keys
    of the host are sent.
    Without it a declared installation's web-search request ends its cycle
    with [no_web_search_runner]. *)
val authorize_captured_exact_dispatch : store:Lane_addon_store.t -> declaration_id:string ->
  package_id:string -> configuration_revision:string ->
  (unit, Lane_addon_exact.dispatch_veto) result
(** On the existing Runtime owner, confirm a complete fresh enabled declaration,
    its semantic revision and the live configured incarnation before a new host
    Exact provider effect. [Declaration_replaced] when the fresh reading is
    complete, exactly one declaration has this id, it is enabled and of this
    package, exactly one entry that is not stopping holds a connection made
    from that declaration's file for the revision the file has now and runs
    the package the file names, and that revision is not
    [configuration_revision]. An entry holds its connection from the moment
    its worker is created. The guards that call this run in the host cycle of
    a worker that finished starting, and one installation has one entry at a
    time, so the entry found is the caller's own. Every other refusal is
    [Not_now]: a declaration that is off, unreadable or of another package,
    and a file that was edited while its worker is not attached yet.
    Inspect under the configuration serializer only;
    never reacquire the action serializer or hold either across provider work.
    The runner calls this again after admission/measurement yields and before
    each dispatch. Does not revalidate or discard a returned provider answer,
    and is never required for local retained-terminal recovery while Off.
    Raw source-byte revision is provenance, not this semantic authority. *)
val register_github_reader : Lane_addon_records.github -> unit
(** Server-owned GitHub access for [github_pulls] record grants, registered
    before configuration maintenance. Until then such a read waits as
    [source_unavailable]. *)
val register_sampling_factory :
  (sw:Eio.Switch.t -> store:Lane_addon_store.t -> instance_id:string ->
    package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
    (Lane_addon_sampling.t, string) result) -> unit
(** Server-owned model boundary, registered before configuration maintenance.
    Construction must perform no I/O, credential resolution, provider call or
    store write: it validates the exact instance, package, binding and host route
    and returns a closure. It is called before the entry is persisted with the
    root switch; that validation closure is discarded. Worker startup constructs
    its actual callback again with the worker lifetime switch. Disabled packages
    do not request a callback. Construction refuses stores outside the registered
    workspace. Invocation must retain model requests before invoking a provider. *)
type fleet_backend = {
  snapshot : config:Workspace.config -> caller:string -> access:Lane_addon_sources.access ->
    (Lane_addon_broadcast_delivery.sender_authority * string list,string) result;
  project : config:Workspace.config ->
    sender_authority:Lane_addon_broadcast_delivery.sender_authority ->
    delivery:Workspace_broadcast.broadcast_delivery -> recipient:string -> (unit,string) result;
}
val register_fleet_backend : fleet_backend -> unit
val recover_fleet : config:Workspace.config -> sw:Eio.Switch.t -> (unit,string) result
val start_fleet_service : config:Workspace.config -> sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
val dispatch : ?caller:string -> ?access:Lane_addon_sources.access ->
  ?keeper_caller:Keeper_access.caller ->
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  config:Workspace.config -> operation:operation -> Yojson.Safe.t ->
  (Yojson.Safe.t, error) result
(** [caller] is provenance. An omitted [access] is [Unauthenticated]. *)
type patchbay_host_action = {
  identity : Lane_webhook_config.identity;
  configuration_revision : string;
  retained_input : Yojson.Safe.t;
  perform : max_reply_bytes:int -> Lane_addon_action.package_result * string;
}
type 'a patchbay_executor = Package_at_revision of string | Host_webhook of 'a
(** The package and host ports have distinct authorities. A package requires
    the exact execution revision for both selection and admission. *)
type patchbay_admission = Worker_unavailable | Admitted of Yojson.Safe.t
(** [Worker_unavailable] proves no Lane receipt was stored. A queued or
    failed action remains [Admitted] and belongs to the original worker. *)

val patchbay_action_requester : string
val dispatch_patchbay_act :
  config:Workspace.config -> run_id:string -> installation_id:string ->
  action_id:string -> executor:patchbay_host_action patchbay_executor ->
  Yojson.Safe.t ->
  (patchbay_admission, error) result
(** Only the engine's typed Act ingress can queue a host action. Its selected
    installation must own the named live incarnation. A live declaration
    must still agree with the executor selected before the first offer.
    Its typed input and authority are written to the same Lane receipt before
    [perform] can run. Other actions use the package's original schema. A stopped incarnation is recovered by {!retained_action}. *)

val notify_activity : config:Workspace.config -> activity:Lane_addon_sources.activity -> unit
val authorize_retained_read
  :  ?keeper_caller:Keeper_access.caller
  -> bindings:Yojson.Safe.t list
  -> access:Lane_addon_sources.access
  -> Yojson.Safe.t
  -> (unit, string) result
(** Pure read authorization of one retained record against the full binding
    snapshot. The record's own durable [visibility] and [source_access] decide;
    a record that carries neither, or an incarnation that is absent or ambiguous
    in the snapshot, is refused. Under [Multi_account_zone], a [Keeper_only]
    record is judged with [?keeper_caller] via {!Keeper_access} instead of the
    single-user [access] gate. The supplied access is host-owned; no request
    field can set it. No stored bytes are changed. *)

type retained_image_error =
  | Image_instance_unavailable
      (** No instance of that id, one whose record cannot be read, or one this
          caller may not read. They are not told apart. *)
  | Image_observation_uncommitted of { committed : int }
      (** [seq] is outside 1 through [committed]. *)
  | Image_not_in_observation
      (** No row of that observation names the picture as evidence. *)
  | Image_missing  (** The row names it; the store holds no file for it. *)
  | Image_too_large
  | Image_unreadable of string

val read_retained_image
  :  ?keeper_caller:Keeper_access.caller
  -> config:Workspace.config
  -> access:Lane_addon_sources.access
  -> instance_id:string
  -> seq:int
  -> max_bytes:int
  -> Lane_addon_types.evidence
  -> (string, retained_image_error) result
(** The bytes of one picture ({!Lane_addon_store.png_blob_reference_of_uri})
    that a row of observation [seq], past ones included, names as evidence.
    [access] must read the instance as it does for [Slice], and
    {!authorize_retained_read} must admit [?keeper_caller]. Under
    [Multi_account_zone] an omitted [?keeper_caller] reads only [Shared]
    instances. [max_bytes] bounds the picture. *)

val installation_keeper_owner
  :  config:Workspace.config
  -> installation_id:string
  -> (string option, string) result
(** Resolve the [Keeper_only] owner of a declared Lane Add-on [installation_id]
    from live entries, current configuration visibility, active retained
    bindings, and (when no active binding remains) detached retained bindings so
    detaching an instance does not drop the Keeper guard on surviving schedules.
    Returns [Ok None] when the installation is shared, operator-only, or not yet
    attached; returns [Error] when bindings are unreadable or name conflicting
    Keeper owners. *)

val installation_keeper_owner_for_provision : config:Workspace.config -> installation_id:string -> (string option, string) result
(** Reconciles current ownership with retained ownership before a personal
    connection grant. A pending declaration cannot conceal another retained owner. *)

val installation_keeper_owner_at_revision : config:Workspace.config ->
  installation_id:string -> run_id:string -> configuration_revision:string ->
  (string option, string) result
(** Current non-detached installation only, at the exact applied declaration
    revision and run. [None] is its shared/operator identity; absence, stale
    revision, unreadable ownership and conflicting instances are errors. *)

val register_tool_change_handler : (unit -> unit) -> unit
(** Server notification bridge. Callbacks signal clients to refresh their
    authorized inventories and must not acquire worker lifecycle locks. *)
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

type tool_export = Lane_addon_tool_export.t = private
  { owner : Lane_addon_tool_export.owner; instance_id : string; tool : Mcp_protocol.Mcp_types.tool }
type tool_call_error = Unavailable of string | Outcome_unknown of string
  | Host_refusal of Lane_addon_call_context.host_refusal
type operator_error = Lane_addon_worker_protocol.operator_error =
  Operator_unavailable | Operator_rejected | Operator_outcome_unknown
val operator_schema : config:Workspace.config -> access:Lane_addon_sources.access ->
  instance_id:string -> expected_incarnation:string -> (Yojson.Safe.t option, operator_error) result
val call_operator : config:Workspace.config -> access:Lane_addon_sources.access ->
  instance_id:string -> expected_incarnation:string -> arguments:Yojson.Safe.t ->
  (Yojson.Safe.t, operator_error) result
(** Admin-only private control, pinned to the original live incarnation and
    generative connection owner. No tool receipt, trace callback, raw failure
    detail or retained observation receives its arguments/result. The source
    credential must be [Operator_configuration]; caller strings confer no
    authority. Neither entrypoint starts or adopts a worker.
    A successful call requests a new observation unless the worker's reply
    explicitly declares [Reads_only] via
    {!Lane_addon_call_context.inspect_operator_reply}. *)
type export_snapshot = {
  exports : tool_export list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
(** The usable exports, the names left out because they are claimed twice, and,
    from the same read, every visible non-detached installation that cannot
    serve now. A caller that finds no export for a name reports its conflict
    or its declaring [unready] installations instead of absence. *)
val tool_export_snapshot : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export_snapshot
(** Reads initialized live workers only; does not start or recover installations.
    The caller supplies the complete reserved host namespace. A name that two
    visible installations export, or that a host tool already has, is left out
    of [exports] and listed in [conflicts]; every other export stays usable.
    Visibility follows verified caller authority; an installation the caller
    cannot read is in no list. Public tools only: the exports and unready
    installations of MCP tool packages. Browser services are read with
    {!browser_service_reading}. *)
val webhook_exports : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> route:Lane_addon_tool_export.webhook_route ->
  Lane_addon_tool_export.snapshot
(** Host-directed delivery only. Restrict the visible public exports to
    the original installation before checking for name collisions. *)

val webhook_availability : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> route:Lane_addon_tool_export.webhook_route ->
  Lane_addon_tool_export.webhook_availability
(** Classify a directed route and any replacement using one live inventory. *)

val retain_tool_request_owner : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:tool_export -> scope:string -> request_id:string -> summary:Yojson.Safe.t ->
  request:Yojson.Safe.t -> (unit, tool_call_error) result
(** Trusted host consumer boundary, before any RPC for an original request.
    Durably binds its scope/ID and captured request to this logical installation,
    package and tool. A restarted worker on that installation retains ownership;
    a replacement installation cannot claim absence and cause redispatch.
    Current export authority is checked here and still rechecked by each call.
    This binding neither executes work nor uses an observer receipt as authority. *)
type tool_request_destination = private {
  installation_id : string;
  package_id : string;
  tool : string;
  source_revision : string;
  configuration_revision : string;
  max_reply_bytes : int;
  (** The destination package's declared worker frame. Arguments the host
      sends this destination must measure at most this many
      {!Lane_addon_host_delivery.arguments_bytes}. *)
}
val with_tool_request_destination : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:tool_export ->
  publish:(tool_request_destination -> ('a, tool_call_error) result) ->
  ('a, tool_call_error) result
(** Trusted host publication of new configured work. Hold configuration then
    action serialization; strictly reread the actual complete declaration set
    and revalidate its enabled state, semantic revision, package and live export
    before invoking [publish]. A committed Off/save cannot borrow a stale cached
    reconciliation. The callback may yield only for local original journal
    publication/recovery, never call Runtime or execute a worker/model/domain
    effect. It runs cancellation-protected after lock acquisition; exceptions
    release the locks without poisoning the shared action serializer. Caller
    cancellation joins the actual owner task through local publication and
    lock release before returning, including calls from a pool worker. An error
    may follow publication, requiring strict original recovery. The destination
    is not authority for an effect after the callback returns. *)
val capture_tool_request_owner : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:tool_export -> scope:string -> request_id:string ->
  capture:(tool_request_destination -> ('a * Yojson.Safe.t * Yojson.Safe.t, string) result) ->
  ('a, tool_call_error) result
(** New configured work only. Under the shared configuration/action serializers,
    revalidate the live export and freshly read enabled declaration, invoke the pure host
    capture factory with its original destination/revisions, and durably retain
    the request and summary it returns, in that order after the host value,
    before returning the host value. The callback must not yield,
    perform effects or call Runtime. A failed publication may already be visible;
    discover the original ID rather than minting another one. This does not
    dispatch, commit or authorize a later RPC. Manual/missing/conflicting
    configuration is refused rather than supplying invented revisions. *)
val call_checked_webhook :
  route:Lane_addon_tool_export.webhook_route ->
  on_complete:(unit -> unit) -> on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) ->
  authorize:Lane_addon_call_context.mediation -> principal:Lane_addon_call_context.principal ->
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, tool_call_error) result
(** Trusted host dispatch with a confirmed delivery and a mandatory
    recipient check at the worker. Ordinary calls keep global isolation. *)

val call_exported_tool_with_authority :
  on_complete:(unit -> unit) -> on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal option ->
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, tool_call_error) result
(** Trusted host boundary only: principal must come from host admission,
    never from caller-supplied tool arguments. [access] still controls visibility.
    [on_result] records replies under worker RPC serialization. [on_complete]
    runs on the owner domain after mediation unwinds, including cancellation;
    caller cancellation alone does not run it. Both callbacks must be synchronous
    and must not publish effects or acquire credential admission. A completed
    worker reply also schedules observation and, when this worker has host
    requests, a host cycle. This includes worker error replies that may follow
    a durable state change; host admission refusals do not trigger a cycle. *)
val call_captured_tool_request : config:Workspace.config ->
  access:Lane_addon_sources.access -> reserved:string list -> export:tool_export ->
  installation_id:string -> package_id:string -> tool:string ->
  configuration_revision:string -> original:Lane_addon_tool_request_owner.Record.t ->
  prepare_arguments:(max_reply_bytes:int -> (Yojson.Safe.t, string) result) ->
  (Mcp_protocol.Mcp_types.tool_result, tool_call_error) result
(** Call the original configured tool while holding the existing configuration
    and action serializers from fresh complete declaration verification through
    the worker RPC. Validate the immutable logical destination and semantic
    configuration revision, plus the original owner record, before the call.
    The record of that ID is read again and must name the same installation,
    package, tool, digest and summary; an absent record or one naming anything
    else is [Unavailable]. Then [prepare_arguments] purely prepares the wire
    command on the I/O executor, using this same declaration's current reply
    frame. Its refusal is a pre-dispatch [Host_refusal]. It must not mutate
    state or perform I/O. The request body is neither read nor written here.
    Raw source revision stays original provenance; formatting does not transfer
    an original request. The host caller still restores physical input authority
    and publishes its dispatch intent first. No model is called by this port;
    the request worker only retains or reads its original host request. *)
val reconcile_captured_exact_replacement : config:Workspace.config ->
  access:Lane_addon_sources.access -> reserved:string list -> export:tool_export ->
  original:Lane_addon_tool_request_owner.Record.t -> request:Lane_addon_exact.request ->
  (Lane_addon_exact.replacement_reconciliation, tool_call_error) result
(** Trusted ending-only host boundary. Under the actual complete configured
    destination's configuration/action serializers, confirm this original's
    logical owner, ID, retained record and complete Exact body through the
    registered host authority. The complete request must hold its captured
    schema; there is no current-package schema fallback. The current declaration
    may be a new semantic revision of that same installation/package/tool. After releasing those
    serializers, reconcile under the real Exact claim and freshly recheck the
    original's physical owner, input binding and Runtime replacement authority.
    No worker RPC, runner or model is invoked. No caller-supplied current
    revision or refusal payload grants an ending. Existing unknowns and actual
    terminals keep their evidence; no Memory or source ACK is authorized. *)

val call_exported_tool_with_principal : principal:Lane_addon_call_context.principal option ->
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, tool_call_error) result
(** Trusted host boundary only: principal must come from verified credentials,
    never from caller-supplied tool arguments. [access] still controls visibility. *)
type browser_service = private {instance_id:string;owner:Lane_addon_tool_export.owner;
  installation:Lane_addon_tool_request_owner.installation;
  backend:Browser_lane.Backend.t; caller_opened:bool}
(** A running browser installation: its instance, the owner its export calls
    run under, and the source its package serves. [installation] is the existing
    configured-declaration or manual-instance identity. It selects a durable
    binding; it does not replace the current instance/export-owner authority.
    [caller_opened] says {!open_ego_space} started it for a caller, who opens
    its Space again by that Space's name; the operator installed the others. *)
type browser_reading = { services : browser_service list; unready : Lane_addon_unready.t list }
val browser_service_reading : config:Workspace.config -> access:Lane_addon_sources.access -> browser_reading
(** Usable browser services and, from the same read, the visible browser
    installations that cannot serve now. *)
val browser_services : config:Workspace.config -> access:Lane_addon_sources.access -> browser_service list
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
val browser_export_reading : config:Workspace.config -> access:Lane_addon_sources.access -> tool_export list
(** The exports of the browser services the caller may read. They are not
    public tools: {!tool_export_snapshot} leaves them out, so several browser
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
type opened_ego_space = private { ego_service : browser_service; attached : bool; ego_profile : string option }
(** The installation that serves an ego Space a caller asked for. [attached]
    says this call attached it; otherwise an installation that declares the
    Space was already there. *)

type ego_space_error = Ego_space_not_started of error | Ego_space_start_failed of string
(** [Ego_space_not_started] is a call that changed nothing a caller could
    use: the request was refused, or the runtime could not attach.
    [Ego_space_start_failed] is a call that started an installation, or
    stopped one that served or was about to, and has no serving one to
    answer; ego may have made the Space before its worker failed.

    The text is what any caller may read. Why an installation failed, was
    not attached or was not removed holds host facts (paths, worker errors)
    that are the operator's ({!Lane_addon_unready.message}); it goes to the
    server log under the instance the text names. *)

val open_ego_space : replacing:string option -> config:Workspace.config -> access:Lane_addon_sources.access ->
  name:string -> profile:string option -> (opened_ego_space, ego_space_error) result
(** Trusted host boundary, not a Keeper tool
    (RFC-browser-ego-spaces 4.3). Attaches one more installation of the ego
    package, with the binding [space = { name, profile }], and returns once
    its worker serves, or with an error once the installation is known not
    to serve. What the call attached and cannot answer for is detached, and
    its cleanup awaited, before the error returns. [access] is a Keeper or
    the operator. The caller's cancellation reaches the wait.

    The package, and so the command that starts on the host, comes from an
    ego installation the operator attached whose worker runs, never from one
    opened here; only the Space name and the Profile id come from the
    caller. Without a [profile] the Space is opened in the Profile the
    operator's ego Spaces are declared in, when the installations this
    caller reads declare exactly one; otherwise the request is refused,
    naming the Profiles declared. [ego_profile] is the Profile the answered
    installation's Space is declared in. The new installation has no declaration, reads as [access]
    and is read by whoever reads the installation its package came from.
    Nothing is started while an ego installation the operator attached is
    failed and stays so: the host refuses every ego command until it is
    replaced, this Space's too.

    One name is one installation. Calls are served one at a time under the
    lock every Attach and Detach holds, so a second call for a name finds the
    first one's installation and waits for the same start. The lock is released
    before that wait, and before the wait for an installation that is being
    replaced to be cleaned up; the name is then looked for again.
    - An installation that declares the name in the same Profile and serves,
      comes up, or observes again after a failure a command reported is
      returned with [attached = false] once it serves. It is never replaced
      while its worker may serve: the caller that asks may not be the one
      that uses it.
    - One that declares it in another Profile is refused: a Space stays in the
      Profile it was made in.
    - One that ended or is being detached is replaced when a caller opened
      it, and refused when the operator attached it. Asking for the Space is
      how a caller replaces its ended installation, as the configuration
      pass replaces a failed declaration.

    A name is not one caller's. Whoever reads the installation and asks for
    its name is answered its connection: the runtime records that a caller
    opened an installation, not which one.
    - One this caller does not read is refused. That the name is taken is
      what ego's own Space list says to every caller.
    - [replacing] names an installation the host found serving no connection:
      its Space was finished or is gone. If it still declares the name it is
      replaced when a caller opened it, and refused when the operator
      attached it.

    An installation opened here is detached when it ends: a start that
    failed, a worker that ended, an observation of its own that failed, or a
    caller that left before its worker served. One left standing would count
    as a live controller nobody can observe and refuse every ego command. A
    failure a command reports while the worker lives, an outcome it could
    not learn, is not an end: the observation that follows it leaves it
    behind, or fails and ends the installation. A worker that never answers
    its start is waited for until the caller is cancelled; the host bounds
    that wait ([Browser_addon_host.open_space]). What a cancelled call
    attached is detached, also when the cancellation arrived after the wait
    was over and only the answer was lost.

    An installation opened here that ended and is still attached, under any
    name, is detached before a worker is started: while it stays the host
    refuses every ego command of the callers that read it. When its cleanup
    cannot be confirmed the call answers that and starts nothing; each later
    call tries the removal again, and the operator can detach it.

    Nothing is stored beyond the installation itself: after a server restart
    the Space is opened again by its name. *)

val await_ego_installations_settled : config:Workspace.config -> unit
(** Returns once no ego installation is coming up, observing again after a
    failure, or being detached. Until
    then a reading of the browser services cannot tell who controls which
    Space. An installation a caller opened that ended is detached here when
    its own watcher has not done so yet. An installation that is failed and
    stays is not waited for. The caller's cancellation reaches the wait. *)

val ego_space_declared_by_number : config:Workspace.config -> except:string -> int -> bool
(** Whether an ego installation other than [except] is told to serve the
    Space of this number ([agent_space_id], [operator_space_id]), in its
    binding or by [runtime.toml]. Every installation is looked at, whoever
    reads it. The host asks this when a Space is opened by name. An
    installation that declares the same Space by number and is attached
    afterwards is not looked for: the runtime does not know the number of a
    Space opened by name, and the operator who attaches it reads ego's Space
    list, which shows the Space as an agent's. *)

val abandon_ego_space : config:Workspace.config -> opened_ego_space -> (bool, error) result
(** Detaches the installation when a caller opened it, waits for its cleanup
    and answers [true]. An installation the operator attached, and one that
    is gone, is left alone and answers [false]. A caller cancelled before
    the detach began or while this waits leaves the detach to the server, as
    {!discard_ego_space} does. *)

val discard_ego_space : config:Workspace.config -> opened_ego_space -> unit
(** {!abandon_ego_space} for a caller that is leaving: the detach runs on
    the server's own fiber and is not waited for, so it is not cut short by
    the caller's cancellation. A failure is logged. *)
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
val call_exported_tool : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, tool_call_error) result
(** Revalidates the exact installation and schema at invocation. Reattachment
    cannot redirect a handle retained by an earlier Keeper turn. *)

type skill_export_owner = Declaration of string | Instance of string
type skill_export = {
  owner : skill_export_owner;
  instance_id : string;
  package : Lane_addon_types.package;
}
val skill_source_id : skill_export_owner -> string
val register_skill_export_handler :
  (config:Workspace.config -> skill_export list -> (unit, string) result) -> unit
(** Server publication bridge for package-declared Skills. The callback receives
    applied package state, including manual installations. It never becomes a
    Keeper turn prerequisite. Bodies are not inserted into Keeper instructions. *)

(** Reconcile a complete TOML declaration inventory with owned observers.
    Returned declaration metadata includes the exact [source_revision] and a
    typed [application] observation, plus the optional current [ui_category].
    Category-only manifest edits preserve worker identity and authority. Each
    worker's package and retained history preserve its original category;
    current-installation grouping reads the matching current declaration,
    never an older worker when the declaration is unavailable.
    Operator Inspect recomputes this observation
    from live and retained owners without triggering reconciliation or cleanup.
    Non-operator callers receive an Unknown application observation; new worker
    identity/error details are operator-only.
    Malformed declarations and incomplete reads preserve the last applied
    configuration. Confirmed declaration removal detaches its owned observer.
    The directory is explicit for isolated feature tests. *)
val reconcile_configuration : config:Workspace.config -> directory:string ->
  (Yojson.Safe.t, string) result
val filter_visible_declarations :
  access:Lane_addon_sources.access ->
  Lane_addon_config.declaration list ->
  Lane_addon_config.declaration list
(** Filter declarative add-on definitions by caller read visibility, reusing the
    same desired-visibility resolution and [can_read] gate as
    {!reconcile_configuration}. [Operator_configuration] sees every declaration;
    non-operator callers see only declarations whose resolved desired visibility
    admits them (unresolved upstream dependencies or cycles fail closed). *)
val configuration_directory : Workspace.config -> string
type superseded_reading = { root : string; eligible : string list; kept : string list }
val superseded_reading : config:Workspace.config -> (superseded_reading, string) result
(** Read once at server start: the store root, the superseded instances to
    delete, and every other readable binding's instance. One whole reading
    with the instances this process holds now, outside the configuration
    lock. A binding without an instance id is in neither list. The error is
    a store that cannot be listed. *)
type configuration_owner = { id : string; source_path : string; revision : string }
type inventory_presence = Live | Retained
type inventory_instance = {
  instance_id : string; incarnation : string; run_id : string;
  package_id : string; title : string; package_revision : string;
  ui_category : Lane_addon_category.t option;
  (** The original worker package's navigation category, not the current
      declaration's category and never an execution decision. *)
  configuration : configuration_owner option;
  presence : inventory_presence; phase : Lane_addon_types.phase;
}
(** Why one retained binding record cannot be read. [Store_unreadable] is a
    file or directory the store could not read; the others describe a record
    that was read and does not parse. *)
type retained_fault_reason =
  | Store_unreadable of string
  | Read_authority_absent
  | Visibility_invalid
  | Source_access_invalid
  | Record_invalid of string
val retained_fault_message : retained_fault_reason -> string
val check_retained_binding : Yojson.Safe.t -> (unit, string) result
(** The reads configuration application, Inspect and restart recovery make of
    one retained binding record (its instance id and sequence, then
    [parse_retained_binding]), judged as configuration application judges a
    fault. A record that names its declaration and is detached is [Ok] even
    when it does not parse: no declaration waits on it and its fields stay
    evidence. A per-instance read of that one instance (Inspect by id, Observe,
    Detach, the evidence freeze) still refuses it. Reads and writes nothing. *)
val check_inventory_record : path:string -> Yojson.Safe.t -> (unit, string) result
(** The record decoder {!inventory} applies to the retained binding file at
    [path], including its filename identity, with the same exemption for a
    detached record that names its declaration. Reads and writes nothing. *)
val native_claims_directory : string
(** The directory below the Lane Add-on store root that holds the native claim
    slots. *)
val is_installation_slot : string -> bool
(** Whether a directory name below {!native_claims_directory} is an
    installation's claim slot as this module creates it. The host recovering
    an installation reads its cleanup descriptor through
    {!Browser_addon_socket}. *)
type retained_owner = Owned_by of configuration_owner | Unowned | Owner_unreadable
(** Whose record it is. [Unowned] is a manual attach, which belongs to no
    declaration. [Owner_unreadable] is a record whose configuration cannot be
    read, so it could belong to any declaration. *)
type inventory_issue = {
  issue_path : string;
  issue_owner : retained_owner;
  issue_terminal : bool;
  issue_reason : retained_fault_reason;
}
(** One retained record the inventory could not list. [issue_owner] is the
    owner the record names. [issue_terminal] is true for a detached record that
    names its declaration: it holds no worker, so nothing waits on it. *)
type configuration_application = {
  owner : configuration_owner;
  source_revision : string;
  enabled : bool;
  application : Lane_addon_application.t;
}
(** Application observed against the original reconciled declaration, including
    its file bytes and desired package/binding revision. A newer file must not
    borrow this observation merely because its installation ID is unchanged. *)
type inventory = {
  owner_present : bool;
  instances : inventory_instance list;
  issues : inventory_issue list;
  complete : bool;
  applications : configuration_application list;
}
val inventory : config:Workspace.config -> inventory
(** Operator-only metadata source; the HTTP caller must enforce CanAdmin.
    Runs live reads on the existing owner domain and offloads retained file reads.
    Does not create a manager/store, start workers, reconcile or clean resources.
    [owner_present=false] means no manager has been observed in this process,
    not that there are no retained bindings or declarations. *)

type inventory_change = Observation_commit | Configuration_changed | Retained_changed

val install_inventory_change_observer :
  (base_path:string -> inventory_change -> unit) -> unit
(** Install the server projection bridge after a durable visible change.
    Observation commits carry no rows or image bytes. *)

val inventory_live : config:Workspace.config -> inventory
(** Read only live, in-memory instance metadata. No retained file read or
    reconciliation is performed. *)

val configuration_applications :
  config:Workspace.config -> inventory:inventory -> configuration_application list
(** Project the last reconciled declarations against the supplied live and
    retained inventory without rereading that inventory. *)
val read_declaration : ?access:Lane_addon_sources.access -> config:Workspace.config -> Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_declaration.error) result
val save_declaration : ?access:Lane_addon_sources.access -> config:Workspace.config -> Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_declaration.error) result
val save_declaration_receipt : ?access:Lane_addon_sources.access -> config:Workspace.config -> Yojson.Safe.t ->
  (Lane_addon_declaration.receipt, Lane_addon_declaration.error) result
(** {!save_declaration} before its receipt is turned into JSON. *)
(** Declaration reads and writes use the same explicit authority boundary as
    [dispatch]; an omitted [access] grants no private authority. *)
(** HTTP and Keeper editors share the configuration serializer with reconcile
    and managed Detach. Saving bytes only nudges the existing maintenance owner;
    its receipt never claims that a worker has already applied the change. *)
(** Start independent server-owned configuration maintenance using the existing
    maintenance cadence. Runs once at startup and after owned cleanup completes. *)
val start_configuration_service : config:Workspace.config -> sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock -> unit
val still_starting : config:Workspace.config -> access:Lane_addon_sources.access -> bool
(** Whether tools that [access] reads are still coming after a server start:
    configuration maintenance has not ended its first pass, an enabled
    declaration waits for the cleanup of its previous worker, or a worker has
    not finished starting. Only MCP tool packages that export a tool count. A
    worker that failed, stops or detaches does not, nor does a declaration the
    last pass left an issue for. A cleanup or a start that never ends keeps this
    true, and so do records of earlier instances that cannot be read, so the
    caller bounds its wait. A pass that met a declaration file while it was being
    saved attaches nothing and answers false until the next pass. *)
val nudge_configuration : config:Workspace.config -> unit
(** Request an immediate configuration reconciliation pass on the workspace's
    existing maintenance owner, e.g. after a Keeper owner provisions a webhook
    credential. Safe no-op if configuration maintenance is not running. *)

(** One native instance this server detached while stopping. [settlement] is
    [Ok ()] once its cleanup settled Detached, or the reason it did not. *)
module Shutdown_detach : sig
  type t = {
    instance_id : string;
    package_id : string;
    settlement : (unit, string) result;
    elapsed_s : float;
  }
end

(** Graceful stop. Stop
    this workspace's configuration maintenance, Detach every live native
    instance that is not Detached and wait for each cleanup to settle. The
    configuration mutex is held for the whole wait. A settled instance leaves
    a Detached record, so the next server's reconciliation attaches its
    declaration instead of retiring the record. The new attach still reopens
    the installation claim slot when one remains, and that slot's cleanup
    descriptor is read then. Container instances are left to the next server's
    label sweep. The caller bounds the wait; an instance it cuts short stays
    Detaching or attached and the next server recovers it from its binding.
    [Error] means the server background owner is unavailable and nothing was
    detached. *)
val detach_native_for_shutdown : config:Workspace.config ->
  (Shutdown_detach.t list, string) result

val answer_installation_question :
  config:Workspace.config -> declaration_id:string -> ask_id:string ->
  submissions:(string * Keeper_ask.response) list -> responder:Keeper_ask.responder ->
  (Keeper_ask.answer list, Lane_addon_asks.answer_failure) result
(** Records the operator's answer to an installation's question (RFC
    operator-quiz §4.6) and, when it is recorded, starts a host request cycle
    of the installation's live instance. A worker that is down receives the
    answer when it lists the question again. *)

(** Why a scheduled action was not handed over (RFC operator-quiz §4.7). *)
type scheduled_act_refusal =
  | Declarations_unread
      (** This process has not read the declarations yet. *)
  | Declarations_incomplete
      (** A declaration, or a retained record that may be this declaration's,
          could not be read, so an earlier receipt may be unseen. *)
  | Declaration_missing
  | Declaration_disabled
  | No_live_instance
      (** Declared and enabled, and no worker is running. *)
  | Request_id_reused
      (** A receipt with this request id holds another requester or action. *)
  | Action_refused of string
      (** The worker's action port, its schema or the caller's access refused it. *)
type scheduled_act_error =
  | Scheduled_act_refused of scheduled_act_refusal
  | Scheduled_act_failed of string  (** A store read or write failed. *)
val scheduled_act_refusal_label : scheduled_act_refusal -> string

val scheduled_act :
  config:Workspace.config -> access:Lane_addon_sources.access -> requester:string ->
  declaration_id:string -> request_id:string -> action:Yojson.Safe.t ->
  (Lane_addon_action.receipt, scheduled_act_error) result
(** Hands [action] to the declaration's live worker through the [Act]
    operation, with [request_id] as the receipt's request id. A receipt with
    the same request id under any instance the declaration owned is returned
    instead, after the read writes its terminal when no live worker owns it. *)


(** What the store shows for one request under one instance. *)
type action_reading =
  | Action_held of Lane_addon_action.receipt
      (** The instance holds a receipt for the request. *)
  | No_action_held
      (** No receipt, and the instance's binding record was read from disk.
          A receipt is stored before its action is queued, this module
          removes an instance's receipts only after its binding, and it
          saves the state of an instance it let go no more. So the instance
          never took the request, unless a receipt file was deleted by hand
          while its binding stayed. *)
  | No_instance_record
      (** No receipt and no binding record. Either the instance's records
          were removed, with any receipt it held, or no such instance ever
          attached; the store does not tell the two apart. *)

val retained_action :
  config:Workspace.config -> instance_id:string -> request_id:string ->
  (action_reading, string) result
(** Reads what [instance_id] holds for [request_id]. An [Error] is a read that
    failed and says nothing about the request; a binding record that could not
    be read is one. A live worker retains ownership
    through evidence publication,
    so a poll still reads [Running] while that publication is in progress.
    Like [Action_status], the read repairs a failed terminal write or settles
    an orphaned request. Until that repair is durable, the same manager keeps
    the original outcome and result for this instance and request even after
    detach. A failed repair returns an error and leaves that outcome pending.
    Operator-only source: no caller is checked
    here, so the caller must already act with operator authority. *)

val install_action_settled_observer :
  (base_path:string -> instance_id:string -> request_id:string -> requester:string -> unit) -> unit
(** Install the one observer told when a request that [Act] answered as queued
    reaches a terminal state: the worker finished it, or the worker's lifetime
    ended first. It is called after that receipt is saved, on the worker's own
    fiber and with no mutex held, so it must return quickly. A terminal that
    could not be saved is not announced; {!retained_action} reads it later. *)

val install_observation_committed_observer :
  (base_path:string -> run_id:string -> installation_id:string -> instance_id:string ->
   seq:int -> output_ids:string list -> unit) -> unit
(** Install the one observer told when a declared installation commits an
    observation: the binding that names sequence [seq] of [instance_id] is
    written. It is called on the committing fiber after the write's mutex is
    released, so it must return quickly. [output_ids] are the package's
    declared outputs whose selected rows differ from the instance's
    observation before this one ({!Lane_addon_types.changed_outputs}); the
    first observation of an instance is compared with no rows. An observation
    that changed no output is not announced. An instance attached with no
    declaration is not announced, and a commit whose fiber is cancelled in the
    write is not announced either. *)

val installation_questions :
  config:Workspace.config -> ((string * Lane_addon_asks.row list) list, string) result
(** Every declaration's questions, by declaration id, in the order asked. *)

val exported_tool_names : config:Workspace.config -> string list
(** Deduplicated names of public tools exported by live ready MCP tool
    installations under [config]. Returns [[]] when no manager is active. *)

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

type exact_wait = {
  request_id : string;
  output : string;
  reason : Lane_addon_exact.not_final;
}
(** An original exact request waiting at the last host cycle. This is an
    observation, never authority to retry or declare its result. *)
type tool_execution = {
  export : tool_export;
  installation_id : string option;
  (** [None] for a manual attachment with no declaration owner. *)
  package_id : string;
  configuration_revision : string option;
  (** [None] for a manual attachment; otherwise the applied semantic revision. *)
  exact_waiting : exact_wait list;
  last_cycle_at : float option;
  (** [None] until a host cycle has completed. *)
  host_issue : host_issue option;
  (** [None] if the last cycle reported no host issue, including before its
      first cycle; this is not evidence of a successful provider call. *)
}
type tool_execution_snapshot = {
  serving : tool_execution list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
val tool_execution_snapshot : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> tool_execution_snapshot
(** The same live export admission as {!tool_export_snapshot}, with the
    original package/installation and typed last-cycle waits. Reads only the
    existing manager on its owner domain; no retained-store scan, worker RPC,
    reconciliation or model call. A later invocation still checks authority. *)

val tool_execution_skill_owner : tool_execution -> skill_export_owner
(** The owner the installation serving this export publishes its package
    Skills under ({!skill_source_id}): its declaration, or the instance itself
    for a manual attachment. *)

val host_issue_to_json : host_issue -> Yojson.Safe.t
(** The [issue] of an instance's [host_requests] in the inspect payload. *)

module For_testing : sig
  val machine_live_changed : previous:Yojson.Safe.t option -> current:Yojson.Safe.t -> bool
  val with_inventory_change_observer :
    (base_path:string -> inventory_change -> unit) -> (unit -> 'a) -> 'a
  val with_action_settled_observer :
    (base_path:string -> instance_id:string -> request_id:string -> requester:string -> unit) ->
    (unit -> 'a) -> 'a
  val browser_source_table :
    Browser_configuration.t option -> backend:Browser_lane.Backend.t ->
    'table Browser_configuration.source -> ('table, string) result
  (** The table a browser worker starts its source from: [Error] when no
      runtime.toml was loaded or it has no table for that source. *)
  type visibility = Shared | Operator_only | Keeper_only of string
  type 'service document_service =
    | Document_service of 'service
    | No_browser_service  (** No browser Add-on this installation may read serves the route. *)
    | Another_installation_serves
        (** The route is served by a browser Add-on other than the named installation. *)
    | Browser_narrower_than_consumer
        (** The named browser is visible to fewer readers than the consumer's output. *)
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
  val choose_document_service :
    shared_storage:bool -> visibility:visibility -> installation_id:string ->
    ('service * Lane_addon_tool_request_owner.installation * visibility) option ->
    'service document_service
  (** Whether a [browser_document] source reads the route's service: only when
      it is the declared installation [installation_id] names and its readers
      include every reader of the consumer's output, the rule [lane_output]
      already follows. *)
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
  type host_port = {
    list_requests : after:string option -> (Yojson.Safe.t, string) result;
    deliver : arguments:Yojson.Safe.t -> (Yojson.Safe.t, string) result;
  }
  (** A worker's private host request tools. [list_requests] reads one answer:
      the first with [None]. A {!Lane_addon_types.Pages} worker is asked with
      [Some id] for the page after the one whose last request had [id]. *)
  type connection = {
    observe : binding:Yojson.Safe.t -> sources:Yojson.Safe.t ->
      (Lane_addon_types.output, string) result;
    exported_tools : unit -> Mcp_protocol.Mcp_types.tool list;
    call_exported_tool : on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> on_dispatch:(unit -> unit) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
      (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result;
    action_schema : unit -> Yojson.Safe.t option;
    operator_schema : unit -> Yojson.Safe.t option;
    observation_effect : string -> Lane_addon_call_context.observation_effect;
    (** What the worker declared for an export. [Reads_only] lets a successful
        call to it skip the observation that otherwise follows. *)
    call_operator : admit:(unit -> (unit, operator_error) result) -> arguments:Yojson.Safe.t -> (Yojson.Safe.t, operator_error) result;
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
  type backend = {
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

type export_observation = {
  instance_id : string;
  observation_seq : int;
  max_bytes : int;
  refreshing : bool;
  output : Lane_addon_types.output;
}
(** Why the observation of an export cannot be read now. *)
type export_refusal =
  | Unready_installations of Lane_addon_unready.t * Lane_addon_unready.t list
      (** The visible installation exporting the name cannot serve, or every
          one that does is detaching with no replacement serving. *)
  | Not_yet_observed of { installation : string; package_id : string }
      (** The serving installation has not completed an observation yet. *)
  | Ambiguous_installations of string list
      (** More than one visible installation serves the name. *)
val export_refusal_message : export_refusal -> string
(** The refusal for any caller; see {!Lane_addon_unready.message}. *)
val export_refusal_operator_message : export_refusal -> string
(** The refusal with each failure rendered, for a surface that serves the
    operator alone; see {!Lane_addon_unready.operator_message}. *)
val observation_for_export :
  config:Workspace.config -> access:Lane_addon_sources.access -> name:string ->
  (export_observation option, export_refusal) result
(** Read the last completed observation of the visible installation exporting
    [name], without an RPC or starting a worker. No installation is [None];
    the refusal tells a starting or failed installation from one that is
    serving and not yet observed, and from an ambiguous name. *)
type browser_observation = {
  backend : Browser_lane.Backend.t;
  observation : (export_observation option, export_refusal) result;
}
val browser_observations : config:Workspace.config -> access:Lane_addon_sources.access ->
  browser_observation list
(** The cached observations of each browser installation the caller may
    read, found by its package's service. Each installation keeps its own
    producer identity; live clients are merged only after identity checks. A released
    installation is left out, and a detaching incarnation gives way to its
    replacement. Runs on the Lane
    Add-on owner domain and waits for no browser command. *)

val kept_files_dirname : string
(** The directory native kept files sit in below the Lane add-on store. *)
