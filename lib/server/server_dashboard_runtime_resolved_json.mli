(** JSON builder for [GET /api/v1/runtime/resolved] — the single resolved
    runtime document (bugs #14/#15/#36): every configured runtime's effective
    max-context and which source produced it, effective image admission and
    the model's optional image declaration, every configured lane in its
    declared candidate order, and the
    full keeper fleet joined against [\[runtime.assignments\]] with the
    [\[runtime\].default] rider made explicit. This is the sole document the
    Settings surface consumes; it replaces the dashboard's divergent
    [Query.runtimeDefaults] projections. *)

val of_view : generated_at_iso:string -> Runtime_resolved_view.t -> Yojson.Safe.t
(** Serialize a captured view. Publishing a new answer or reloading the
    runtime after capture cannot change the document. *)

val build_at : now:float -> generated_at_iso:string -> config:Workspace.config -> Yojson.Safe.t
(** Render every runtime's quota and rate-limit state at the same observation
    time, including the provider-declared Retry-After boundary. Admission
    observations use the same set of resolved runtimes. Each runtime carries
    its [standing] ({!Runtime_standing.to_json}) and [last_success]
    ({!Runtime_standing.answered_to_json}). [exact_lanes] lists the Exact
    lanes with the runtime ids each walks
    ({!Standalone_lane_projection.lane_runtime_ids}), or says the
    registry could not be read. {!standing} leaves it out. *)

val build : generated_at_iso:string -> config:Workspace.config -> Yojson.Safe.t
(** [build ~generated_at_iso ~config] renders the resolved document from the
    live [Runtime] singleton state. [config] supplies the full keeper name
    list (bug #14: an assignments-only listing misses keepers riding
    [\[runtime\].default] with no explicit [\[runtime.assignments\]] entry). *)

val build_accounts : generated_at_iso:string -> Yojson.Safe.t
(** The admin account read [GET /api/v1/runtime/accounts] (RFC
    operator-quota-under-accounts §4.2): one row per quota scope with the
    provider-reported usage windows, where its credential lives
    ([credential_source], a reference and never the secret) and the ids of the
    runtimes that use it. [/api/v1/runtime/resolved] carries none of this.
    Each row's [standing] is the account's, from its runtimes' standings in
    the same read; [null] for a scope with no runtime. The account lacks a key
    only when none of its runtimes has one: a scope several providers share
    takes their best credential state. *)

val standing : now:float -> config:Workspace.config -> Yojson.Safe.t
(** Project comparable standing, excluding read timestamps, admission
    counters, the last answer's time and the time the account last said what
    blocks it. *)

val next_standing_change_at : now:float -> float option
(** The earliest future time a runtime's standing in {!standing} can change
    with no write: the end of its quota rest (a stated window, or an
    observation without a reset at its fallback cap) or of its rate limit's
    rest (the provider's wait, or the throttle floor without one). *)

