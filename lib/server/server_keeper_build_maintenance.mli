(** The server's storage cleanup loop for Keeper sandboxes. It schedules each
    Keeper's steps, keeps what they returned and publishes it.

    What a step cleans and how it runs are [Keeper_cleanup_step] and
    [Keeper_cleanup_attempt]. The published value is
    [Keeper_cleanup_status.Published].
    Operator guide: [docs/guides/KEEPER-VM-BUILD-CLEANUP.md]. *)

type running
(** The Keepers whose attempt has not returned, and the turn a workspace sweep
    waits for: one runs at a time. *)

val create_running : unit -> running

val schedule :
  sw:Eio.Switch.t ->
  running:running ->
  keeper_name:string ->
  ended:(unit -> unit) ->
  (unit -> unit) ->
  bool
(** Forks the callback for the Keeper and answers [true], unless an earlier
    attempt of that Keeper has not returned: then nothing is forked and the
    answer is [false]. The Keeper is free again when the callback returns or
    unwinds. [ended] runs after a callback that returned, with the Keeper
    already free. *)

val in_turn : running -> Keeper_cleanup_step.t -> (unit -> 'a) -> 'a
(** Runs one step's attempt, a workspace sweep after the one before it has
    ended. *)

val attempt_steps :
  running:running ->
  config:Workspace.config ->
  keeper_name:string ->
  Keeper_cleanup_step.t list ->
  unit ->
  unit
(** Runs the Keeper's steps in the given order. Each attempt is logged and
    recorded; a step does not wait on the one before it. A workspace sweep
    waits for another Keeper's to end. *)

val run_passes : clock:_ Eio.Time.clock -> first_delay_sec:float -> (unit -> float) -> 'a
(** When passes run: waits [first_delay_sec], runs the pass, waits the
    interval the pass returned, and runs it again, without end. *)

val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> config:Workspace.config -> unit
(** Forks the loop under [sw]. The first pass runs one maintenance pulse
    after the start. A pass cleans the operator's Keepers only. *)
