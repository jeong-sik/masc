(** Keeper-side shim over the pure Turn FSM ([Turn_fsm], library masc_turn).

    Re-exports the pure FSM surface (states, reasons, [classify_transition],
    labels and audit symbols) via [include module type of Turn_fsm], and adds the
    keeper-coupled tail: [emit_transition] (telemetry / audit / metrics).
    Dependency direction is Keeper -> Turn.

    Formal contract for the pure core: [proofs/turn_fsm/TurnFsmLaws.v]. *)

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

(** A turn can be interrupted during an outstanding tool call. A typed
    operator interrupt takes precedence over a later supervisor flag. *)
type interruption = Operator | Shutdown | Cooperative

val interruption : exn -> interruption option

type stop = Supervisor | External | Input_request

val stop_of_interruption : stopped:(unit -> bool) -> interruption -> stop

(** Emit from the last drained tool state. A supervisor stop has a
    request edge before the final cancellation. *)
val emit_stop : keeper_name:string -> turn_id:int -> pending:int -> stop -> unit

(** Complete an observed stream. With missing tool returns the audit
    ends at the last observed edge, and the manifest records the gap. *)
val emit_success : keeper_name:string -> turn_id:int -> pending:int -> unit
