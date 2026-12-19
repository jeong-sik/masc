(** Tells patchbay readers when a group member's lamp changes (RFC
    a-notice-names-the-read-that-changed §3.8, server 1).

    A lamp is what {!Patchbay_runtime.keeper_status} answers for a member:
    idle, busy or stopped. It moves with the Keeper's registry entry (phase,
    lifecycle, turn), its shutdown fence and its event queue, and routing
    announces none of these. One worker per workspace reads every group's
    lamps after an input that can move one, and announces the [patchbay]
    dataset when they differ from the lamps it last announced.

    The heartbeat's wake flags ([fiber_wakeup], [cycle_before_turn]) also move
    a lamp, and no input reports them. The worker hears their writes in the
    process instead ({!Keeper_wake_flag.subscribe}, RFC
    a-notice-names-the-read-that-changed §4.6, decision (가)). The members are the ones routing reads
    ({!Patchbay_runtime.load_rosters}). Routing leaves out a Keeper whose
    owner may not run it ({!Runtime_account_access.engine_keeper_admission});
    the patchbay read still shows that Keeper, and its lamp is not watched.

    Any Keeper's input reads every lamp again: telling a member from the
    others takes the same read of the group files. The change spacing bounds
    how often that read runs. *)

val can_move_a_lamp : Server_observation_input.t -> bool
(** Whether the input can change a member's lamp: the Keeper's phase, row,
    composite (a turn's start and finish) or turn, its event queue, or a
    Keeper made or removed. The [patchbay] dataset is not one, so the worker's
    own notice does not wake it. *)

val follow_wake_flags :
  sw:Eio.Switch.t -> base_path:string -> (unit -> unit) -> unit
(** Call the function after each change to a wake flag of a Keeper in the
    workspace [base_path], until [sw] is released. The function runs on the
    writer's fiber and must not block or yield. *)

val equal_lamps :
  Patchbay_engine.group_roster list -> Patchbay_engine.group_roster list -> bool

val watch :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  changes:unit Eio.Stream.t ->
  read:(unit -> Patchbay_engine.group_roster list) ->
  announce:(unit -> (unit, exn) result) ->
  unit
(** Read the lamps once, then again after a signal on [changes], and call
    [announce] when they differ from the lamps last announced. Signals that
    arrive during a read make one more read. The first lamps are announced.
    A notice that fails goes out with the next read, whatever its lamps
    ({!Last_announced.offer}). *)

val install :
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  unit
(** Start the worker for the current workspace and for each replacement. A
    replaced workspace's worker is cancelled with its scope. *)
