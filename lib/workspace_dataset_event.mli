(** Says that one of a workspace's datasets was written (RFC-0480 §3.4).

    The event is
    [{"type":"workspace_dataset_changed","dataset":<name>,"ts_unix":...}],
    with the ["keeper"], ["machine"] or ["instance_id"] scope of a dataset that
    belongs to one such resource, or a Browser target and revision. It goes to
    the observers and carries no dataset rows: a reader that shows the named
    dataset reads it again from its own path.

    The server announces through this type. [Masc_tui_protocol.Wire_observer]
    does not use this module; it decodes the dataset name with
    [Sse_event.Workspace_dataset.kind_of_wire], the reader this type reads
    names with, and passes over a frame whose name that function does not
    know. *)

type browser_view =
  | Read
  | Scene of { scene_view : Browser_lane.scene_view; scope : Browser_lane.node_ref option }
  | Viewport

type browser_scope = {
  source : Browser_lane.Lane_name.t;
  client_id : string option;
  tab_id : int;
  view : browser_view;
}

type browser_observation = { scope : browser_scope; revision : string }

val browser_scope_fields : browser_scope -> (string * Yojson.Safe.t) list
(** The target identity shared by the event and the observer subscription.
    Contains no page contents or image bytes. *)

val browser_scope_query : browser_scope -> string
(** URI-encoded query parameters preserving {!browser_scope_fields}. *)

val browser_scope_of_fields :
  (string * Yojson.Safe.t) list -> (browser_scope, string) result


type dataset =
  | Repositories
      (** The repository catalog, read by [GET /api/v1/repositories]. *)
  | Candle_ledger
      (** A Candle ledger append attempt invalidated economy reads. *)
  | Candle_shop_receipts
      (** The validated receipt projection changed its pages or availability.
          The notification is workspace-wide and carries no buyer or receipt. *)
  | Backlog
      (** The task backlog and the Goal task links, at their commit
          boundary. The TUI's Work, Verification, Goal, Planning, tool
          surface and open source Task reads carry them. The server registers
          an invalidator for the affected Goal projections. A file
          edited outside the server is not announced. *)
  | Verification_requests
      (** The verification request store, read by the Verification queue. *)
  | Keeper_metrics of { keeper : string }
      (** [keeper]'s date-split metrics ledger
          ([.masc/keepers/<keeper>/metrics/]), whose tail the Keeper logs
          view reads. *)
  | Harness_verdicts
      (** The judge verdicts and operator labels [Eval_calibration] records,
          read by GraphQL [Query.harnessHealth] ({!Graphql_api}). *)
  | Goals
      (** The Goal projection: the Goals, the verification ledger and the
          measurements the planning projection and the Goal tree join. *)
  | Runtime_config
      (** What [GET /api/v1/runtime/config/raw] reads may have changed: the
          server attempted a runtime.toml commit, or a server-run account
          login rewrote a credential file whose email it lists. A CLI or a
          hand edit is not announced. *)
  | Keeper_oauth_attempts of { keeper : string }
      (** The OAuth login attempts {!Keeper_oauth_pending} holds for
          [keeper], which [GET /api/v1/keepers/oauth/attempt-status] reads.
          The event names the Keeper only: no provider, attempt id, state,
          code or consent URL. *)
  | Clients
      (** What GraphQL [Query.mcpClients] lists from the workspace: an
          agent record's row ({!Workspace_agent_record}) or a purge. Keeper
          registry rows change with [keeper_row_changed] instead. *)
  | Account_emails
      (** The account emails a server-run login's rewritten credentials hold.
          A login run in a terminal has no writer here and is not
          announced. *)
  | Provider_usage
      (** A provider usage report was recorded: the windows of
          [GET /api/v1/runtime/accounts] and the points of
          [Query.providerUsageHistory] moved. *)
  | Provider_standing
      (** A runtime's quota or rate-limit standing in
          [GET /api/v1/runtime/resolved] changed, a reset passing included,
          or the standing stopped or started building. The history does not
          move with it. *)
  | Runtime_alerts
      (** What [GET /api/v1/runtime/alerts] lists changed: an account began
          or stopped needing a person, or an assignment's walk began or
          stopped having no candidate it may call
          ({!Server_runtime_alerts}). *)
  | Keeper_costs
      (** What [GET /api/v1/dashboard/keeper-costs] answers for its default
          window: a Keeper metrics row other than a heartbeat was written, or
          a kept row or day file left the window. *)
  | Runtime_probe
      (** The server's runtime probe, which [Query.runtimeProbe] answers,
          landed: a probe a forced read asked for, or a periodic one whose
          findings differ from the last probe. *)
  | Runtime_metrics
      (** What [Query.runtimeMetrics] answers: a Keeper decision row or a cost
          ledger row was written, or a kept row or cost day file left its
          24-hour window. *)
  | Machine_live of { machine : Machine_lane.t }
      (** What the machine's viewers can read changed: a worker committed a new
          screen, or an installation that offers the screen came, went or
          failed. No frame bytes travel in this event. *)
  | Memory_health of { keeper : string }
      (** An input of [keeper]'s row in
          [GET /api/v1/dashboard/keeper-memory-health] was written. A reader
          reads that row alone ([?keeper=]); a Keeper that left has no row. *)
  | World_memory
      (** The workspace memory inventory's durable ledger, briefing or
          constituent Keeper memory changed. Readers revalidate the inventory
          after this event rather than using a periodic HTTP read. *)
  | Play_seats
      (** A Play invitation or participation changed, or a machine whose seat
          can be held began or stopped showing a screen. The event carries no
          credential or participant data; readers revalidate their own grant. *)
  | Dashboard_observation of Sse_event.Types.dashboard_observation_changed_payload
      (** A mounted Dashboard reader's input changed. Topics and optional
          Keeper/operation scopes use the shared ATD contract. *)
  | Play_room of { machine : Machine_lane.t }
      (** A public Play room message or public membership changed. [machine]
          is the source, not a filter: the transcript is shared across machines. *)
  | Lane_addons of { instance_id : string }
      (** The open Add-on Inspect of [instance_id] has a newly committed
          observation. The event carries the instance and its reader
          visibility, never its rows. *)
  | Lane_addon_declarations
      (** What the last reading of the Add-on declarations answers changed:
          the declarations themselves, the files it refused, whether it was
          complete, or what stopped a declaration from being applied. Sent by
          {!Lane_addon_runtime.reconcile_configuration}. The event names no
          declaration; an installation's own changes come as [Lane_addons]. *)
  | Browser_observation of browser_observation
      (** The selected browser target has a changed observation revision.
          Carries identity only: no page contents or image bytes. *)
  | Patchbay
      (** The patchbay rack is worth reading again. Sent after a routing
          pass that rang a cable, when a GraphQL patchbay mutation stores or
          removes a patch or a Keeper group, when a group check run starts,
          is first asked to stop, ends, or first fails to have its end
          written ([PatchbayGroup.checkRuns]), when the retention pass removes
          passage day files (the rack counts the passage lines), when a Slack
          guest of a Keeper is let in or out or the account of a person changes
          ({!Patchbay_connector_gate.subscribe_connector_paths_changed}), and
          on every write that invalidates the Keeper declaration snapshots
          [Query.patchbay] reads: a Keeper's settings, its group seat, its
          creation or removal, or a group file the config editor writes. The
          event names no patch, group or Keeper. Not sent for a Keeper file
          edited outside the server (the TUI's Keeper file editor included), a
          server write that skips the invalidation (a prompt preset
          restoring instructions), a member turning busy or idle, a Goal
          change, or a change in the server's own tools the rack offers.
          The Add-on declaration reconcile
          ({!Lane_addon_runtime.reconcile_configuration}) sends it when a
          package's declarations, the files the load refused, or the load's
          completeness changed. A save through the server wakes the
          reconcile; a hand edit waits for the next maintenance beat. *)

val event_type : string

val kind : dataset -> Sse_event.Workspace_dataset.kind
val dataset_to_wire : dataset -> string
val dataset_name : dataset -> string
(** The ["dataset"] value the event carries. *)

val of_fields : (string * Yojson.Safe.t) list -> (dataset, string) result
(** Read the dataset an event's members name. A missing or unknown name is an
    error, as are a missing or empty resource scope and an unknown machine. A
    browser observation that names one member of its target more than once is
    also an error: the list does not say which value the sender meant, and
    reading the first would let a second, contradictory target ride along
    unread. *)

val announce : dataset -> unit
(** Broadcast the event to the observers. A store calls this after its write,
    often under its own lock, so it must not yield and must not raise. An
    exception from [Sse.broadcast_to], a [Cancelled] included, is counted on
    [keeper_sse_broadcast_failures] under the site
    [workspace_dataset_changed:<name>] and logged at WARN; the caller's next
    suspension point still sees a cancellation. *)

val announce_to_observer_sessions : dataset -> unit
(** {!announce} to the observer sessions only: no external subscriber's
    callback runs. For a hook under a writer's lock that keeps external
    callbacks out, as the Goal projection hook does
    ({!Goal_projection_broadcast.changed}). The failure metric and
    non-raising contract match {!announce}. *)

val announce_dashboard_observation :
  scope:Sse_event.Types.dashboard_observation_scope ->
  Sse_event.Types.dashboard_observation_topic -> unit
(** Announce one typed input change through the observer bus.
    It carries no snapshot rows and follows {!announce}'s non-yielding contract. *)

val try_announce : dataset -> (unit, exn) result
(** {!announce} that says whether the broadcast raised. [Ok ()] when it
    returned, and at once for a Keeper name that names no topic. An exception from
    [Sse.broadcast_to] is counted and logged as there, then returned as
    [Error]: the event may have gone out all the same, so a caller that sends
    again sends at most once more. A [Cancelled] is raised again, and is
    neither counted nor logged. For a caller that keeps the last value it
    announced ({!Last_announced}). *)

val try_announce_dashboard_observation :
  scope:Sse_event.Types.dashboard_observation_scope ->
  Sse_event.Types.dashboard_observation_topic -> (unit, exn) result
(** {!try_announce} of the [Dashboard_observation] dataset. *)

val announce_lane_addon : instance_id:string -> visibility:Yojson.Safe.t -> unit
(** Announce an open Add-on with its durable reader visibility. Live and replay
    delivery rejects a missing or malformed visibility instead of exposing the
    instance. The failure metric and non-raising contract match {!announce}. *)

val install_store_observers :
  ?before_backlog_announce:(base_path:string -> committed_tasks_dir:string option -> unit) ->
  unit -> unit
(** Make the stores that live in libraries below this one report their writes
    to {!announce}. A backlog or Goal link commit first calls
    [before_backlog_announce] with the logical workspace and the physical Task directory
    proved by {!Workspace_backlog.install_scoped_committed_observer}, if known.
    If this hook raises an ordinary
    exception, the failure is logged and the committed change is still announced.
    [Eio.Cancel.Cancelled] propagates to the caller.
    {!Repo_store} reports every catalog write attempt, under
    the catalog file lock. {!Keeper_oauth_pending} reports each attempt
    change, under its table lock, as {!Keeper_oauth_attempts}.
    {!Workspace_agent_record} reports a changed roster row as {!Clients}.
    {!Keeper_types_profile} reports each invalidation of its Keeper
    declaration snapshots as {!Patchbay}. *)
