(** Global Eio context for shared network/clock access.
    Set during server startup (main_eio.ml). *)

type eio_net = [`Generic | `Unix] Eio.Net.ty Eio.Resource.t

val set_net :
  [> `Network | `Platform of [> `Generic | `Unix ]] Eio.Resource.t -> unit
(** Set the global Eio network handle. *)

val set_clock : float Eio.Time.clock_ty Eio.Resource.t -> unit
(** Set the global Eio clock. *)

val set_mono_clock : Eio.Time.Mono.ty Eio.Resource.t -> unit
(** Set the global Eio monotonic clock. *)

val get_mono_clock_opt : unit -> Eio.Time.Mono.ty Eio.Resource.t option
(** Get the global Eio monotonic clock if available. *)

val set_switch : Eio.Switch.t -> unit
(** Set the global Eio switch (server root_sw). Written once at server
    bootstrap; survives until process exit. *)

type snapshot
(** Opaque capture of every global this module owns — net, both clocks,
    the root-switch binding, and net_initialized — taken by
    [snapshot_state] and replayed by [restore_state]. A test harness
    snapshots before a test and restores in a [finally] so a test that
    installs a global (e.g. [set_switch] from a cross-domain fixture)
    cannot leak the binding into later tests; the 2026-09-06
    heartbeat_integration red (#33569) was exactly such a leak. *)

val snapshot_state : unit -> snapshot

val restore_state : snapshot -> unit
(** Restore a [snapshot_state] capture. Also used by [with_test_env]. *)

val get_root_switch_opt : unit -> Eio.Switch.t option
(** Get the server root switch without consulting the fiber-local
    turn-scoped binding. Use only for work that must survive a single
    keeper turn, such as queued background voice playback. *)

val get_owner_root_switch_opt : unit -> Eio.Switch.t option
(** The live server root switch when the caller is on its owner domain.
    Ownership and liveness are evaluated on the same binding. *)

val root_switch_on_current_domain : unit -> bool
(** [true] iff a root switch is installed and the caller is running on the
    domain that installed it. Eio root-switch fork sites reachable from worker
    domains must check this exact ownership boundary before forking. This guard
    does not transfer work to the owner domain. *)

val owner_post : unit -> ((unit -> unit) -> unit) option
(** [Some post] when a root switch is installed and the caller runs on another
    domain; [None] on the owner domain and when no root switch is installed.
    [post task] queues [task] for the owner domain and returns without
    waiting. Each task runs in a fiber of its own under the root switch.
    Tasks start in the order posted, one for each pass of the owner domain's
    run queue. What a task raises is dropped, so a task reports its own
    failure. A task the owner has not started when the root switch ends is
    dropped. *)

val run_on_owner_domain : (unit -> 'a) -> 'a
(** [run_on_owner_domain f] executes [f ()] on the domain that installed the
    root switch via [set_switch]. If called from the owner domain (or when no
    root switch is installed, e.g. in test scopes), [f ()] is executed inline.
    If called from another domain (such as the HTTP serving domain or a domain
    pool worker), the thunk is dispatched to the owner domain's event loop
    and the caller suspends until the result is ready. Exceptions raised by
    [f] on the owner domain are re-raised to the caller. A thunk the owner
    domain has taken still runs when the root switch begins to stop, in a
    fiber that is itself stopping, so the caller gets an answer. *)

val run_on_owner_domain_joined : (unit -> 'a) -> 'a
(** Local publication whose actual owner task must end before its caller.
    Dispatches like [run_on_owner_domain], but forwards caller cancellation to
    the queued/running owner task and joins its result before re-raising the
    caller's cancellation. Cancellation that wins queued entry retires the task
    without entering [f] or waiting for the dispatcher. Once entered, the actual
    owner task is joined; cancellation can still interrupt [f]'s waits. Only
    enqueue and the cancellation join are protected by this port. [f] owns any
    protection required for its local publication and must not dispatch worker/model RPCs.
    Without a root switch or on its owner domain, [f] runs inline. *)

val set_env : Eio_unix.Stdenv.base -> unit
(** Set the global Eio standard environment.  Required by long-lived
    consumers that need more than [net]/[clock] (e.g. piaf
    [Client.create] in [Masc_http_client.Pool]).  Written once at
    server bootstrap. *)

val get_env_opt : unit -> Eio_unix.Stdenv.base option
(** Get the Eio standard environment if available.  Returns [None]
    before [set_env] is called (test setup before [Eio_main.run] or
    pre-bootstrap helper code).  Callers that need [env] must handle
    this gracefully — see [Masc_http_client] for the lazy-init
    pattern. *)

val with_turn_switch : Eio.Switch.t -> (unit -> 'a) -> 'a
(** [with_turn_switch sw f] binds [sw] as the turn-scoped switch on the
    *current fiber* and any fibers forked from inside [f]. Reads of
    [get_switch_opt] / [get_switch] from within that scope return [sw];
    reads from outside the binding (server, dashboard, bootstrap fibers)
    fall through to the global atomic set by [set_switch] (= server
    root_sw).

    Used by [keeper_agent_run.run_turn] to constrain resources opened
    during a single turn to that turn's lifetime: when the outer
    [Eio.Switch.run] closes, those resources are released, preventing
    the FD accumulation observed in the 2026-05-16 ENFILE storm. *)

val with_test_env :
  net:[> `Network | `Platform of [> `Generic | `Unix ]] Eio.Resource.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  mono_clock:Eio.Time.Mono.ty Eio.Resource.t ->
  sw:Eio.Switch.t ->
  (unit -> 'a) -> 'a
(** Temporarily override the global Eio context for a test scope and restore the
    previous values afterwards.
    Callers should keep all spawned work inside the provided structured Eio switch
    so the override does not outlive the test scope. *)

val get_net_opt : unit -> eio_net option
(** Get the Eio network handle if available. *)

val get_clock_opt : unit -> float Eio.Time.clock_ty Eio.Resource.t option
(** Get the Eio clock if available. *)

val get_switch_opt : unit -> Eio.Switch.t option
(** Get the Eio switch if available: the turn's switch inside
    {!with_turn_switch}, otherwise the root switch. [None] when the root
    switch is unset or no longer live. *)

val get_fork_switch_opt : unit -> Eio.Switch.t option
(** Use the current fiber's local turn switch for a fork. Only an
    unbound fiber can fall back to the server root, on its owner domain.
    A closing turn masks a live root. Bind turn switches on their owner
    domain. As with any switch, cancellation can race a later fork. *)

val get_clock : unit -> (float Eio.Time.clock_ty Eio.Resource.t, string) result
(** Get the Eio clock.
    Returns Error if not initialized. *)

module For_testing : sig
  val clear_root_switch : unit -> unit
  (** Clear the root switch binding. Test scopes that install a temporary
      root switch should invoke this in their finalizer to prevent cross-test
      pollution. *)
end
