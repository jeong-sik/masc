(** Keeper-side shim over the pure Turn FSM ([Turn_fsm], library masc_turn).

    Re-exports the pure FSM surface (states, reasons, [classify_transition],
    labels, TLA symbols) via [include module type of Turn_fsm], and adds the
    keeper-coupled tail: [emit_transition] (telemetry / audit / metrics).
    Dependency direction is Keeper -> Turn.

    Formal contract for the pure core: [specs/keeper-turn-fsm/KeeperTurnFSM.tla]. *)

include module type of Turn_fsm

val emit_transition :
  ?ctx:transition_context ->
  keeper_name:string ->
  turn_id:int ->
  ?prev:_ turn_state ->
  _ turn_state ->
  unit
(** An accepted transition updates the audit record and transition counter.
    A missing [?prev] seeds the phase clock and records ["-"]. A rejected edge
    increments the guard counter and raises before updating phase dwell. *)
