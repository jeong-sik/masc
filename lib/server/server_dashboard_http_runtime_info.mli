(** The Runtime probe the dashboard shows, and the list of Runtimes it covers.

    [Server_dashboard_http] includes this module. *)

val dashboard_runtime_probe_http_json :
  ?force:bool -> unit -> Yojson.Safe.t
(** Returns the dashboard runtime-probe envelope with the probe loop's latest
    value ({!start_dashboard_runtime_probe_loop}). No read runs a probe.

    [?force:true] (the dashboard "Live probe" button) serves a value younger
    than [dashboard_runtime_probe_force_min_refresh_sec] as it is; past that
    window it wakes the loop and serves the value it has. The probe it asked
    for is announced as [runtime_probe] when it lands.

    Output fields:
    - [cache_hit]: the value is inside the window the read asked for.
    - [refresh_state]: one of [fresh] (younger than the TTL), [recent]
      (force=1 inside the recent window), [served_stale] (older than the
      window: the loop is probing, or this forced read woke it), or
      [warming_up] (no probe has landed since the server started). *)

val dashboard_runtime_probe_view :
  ?force:bool -> unit -> Runtime_probe_view.envelope
(** The value {!dashboard_runtime_probe_http_json} writes as JSON: the probe
    loop's latest probe and how this read stands against it. [?force] is the
    same as there. *)

val dashboard_runtime_probe_failure_envelope_of_exn :
  exn -> Runtime_probe_view.probe
(** Pure builder for the failure envelope persisted to the cache when a
    probe raises ([probe_ok=false], status [unreachable], the
    exception message in [errors]). Exposed so the failure-visibility contract
    is unit-testable independent of the cache/atomic plumbing. *)

val start_dashboard_runtime_probe_loop : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
(** Probes the runtimes now, then every [dashboard_runtime_probe_cache_ttl_sec]
    and whenever a forced read asks, keeping the latest value for
    {!dashboard_runtime_probe_http_json}. A probe a read asked for is announced
    as [runtime_probe]; a periodic one when what it found differs from the
    last probe, the times it was checked aside. A probe that raises keeps
    {!dashboard_runtime_probe_failure_envelope_of_exn} as the value. *)

val dashboard_runtime_probe_of_runtimes :
  ?default_id:string -> Runtime_instance.t list -> Runtime_probe_view.probe
(** Pure reachability-probe projection over an explicit [Runtime_instance.t list].
    Exactly one metadata request is made per provider; its observation is
    projected onto each model/runtime row so callers keep the runtime-shaped
    schema without multiplying identical endpoint probes.
    Static authentication and non-auth headers come from the selected HTTP
    execution; admission uses the same runtime's captured credential authority.
    This observation does not reselect Env/File credentials. Fresh selection
    belongs to runtime materialization or explicit model discovery. Vertex
    native-auth and official-client probes retain their stated skips.
    [auth_kind] describes the declared credential reference; [auth_present]
    observes the selected request headers.
    [run_dashboard_runtime_probe] calls this with the live runtime fleet;
    exposed directly (rather than via a [_for_tests] alias) so tests can drive
    it with synthetic runtimes. HTTP execution is supplied by the production
    GET path or, in tests, {!set_dashboard_runtime_provider_http_get_for_tests}. *)

val dashboard_runtime_probe_payload_json_of_runtimes :
  ?default_id:string -> Runtime_instance.t list -> Yojson.Safe.t
(** {!dashboard_runtime_probe_of_runtimes} written as the [probe] JSON the
    dashboard reads. *)

val admission_json : Runtime_admission.t -> Yojson.Safe.t
(** Serialize a captured endpoint and credential admission observation. *)

val runtime_inventory_json : unit -> Yojson.Safe.t
(** HTTP runtime rows expose [provider_admission]: [declared_max] and
    [enforced_for_runtime] describe this runtime's admission policy; [snapshot]
    is current process-local endpoint/credential scheduler state, or [null]
    if none has been observed. A bypassing config can share an identity with
    another config's scheduler. Shared snapshots across rows must not be summed.
    Official-client runtime rows expose [provider_admission=null]. *)
(** Returns the materialized runtime.toml inventory loaded by
    {!Runtime.init_default}. This is the dashboard-compatible projection for
    the legacy [/api/v1/providers] route; it does not execute providers or
    infer defaults outside the Runtime SSOT. The envelope includes
    [assignment_status] so operators can see explicit keeper-runtime
    assignment blast radius without the dashboard parsing TOML independently. *)

(** {1 Runtime-probe test seams} *)

val set_dashboard_runtime_probe_runner_for_tests :
  (unit -> Runtime_probe_view.probe) -> unit
(** Installs a synthetic runner that supplies a
    deterministic probe payload.  Test-only seam — the
    production runner forks a sub-process. *)

val clear_dashboard_runtime_probe_runner_for_tests :
  unit -> unit
(** Removes the test runner installed by
    {!set_dashboard_runtime_probe_runner_for_tests}. *)

val set_dashboard_runtime_provider_http_get_for_tests :
  (url:string ->
   headers:(string * string) list ->
   timeout_sec:float ->
   (int * (string * string) list * string, string) result) ->
  unit
(** Installs a deterministic HTTP GET hook used by the provider reachability
    probe.  The hook receives the final probe URL and in-memory headers; callers
    must not persist header values in assertion failure messages. *)

val clear_dashboard_runtime_provider_http_get_for_tests :
  unit -> unit
(** Removes the provider HTTP GET hook installed by
    {!set_dashboard_runtime_provider_http_get_for_tests}. *)

val clear_dashboard_runtime_probe_cache_for_tests :
  unit -> unit
(** Drops the cached runtime-probe value AND clears the
    refresh-in-flight gate so the next call observes a
    fresh state machine. *)

val set_dashboard_runtime_probe_cache_for_tests :
  probe:Runtime_probe_view.probe -> age_sec:float -> unit -> unit
(** Seeds the runtime-probe cache with [probe], aged [age_sec] seconds. Drives
    the fresh ([age_sec] < TTL, non-force) / recent ([age_sec] < force window,
    force=1) / stale (older than both) branches of
    {!dashboard_runtime_probe_http_json} deterministically, since unit tests
    have no Eio switch for a real background refresh. *)
