(** Host lifecycle policy; controller state belongs to the attached worker. *)
val release_retired : config:Workspace.config -> keeper_name:string -> by:string -> (unit, string) result
(** Conditionally release [keeper_name] when its Keeper is removed permanently.
    Worker Board events are published after the call completes. No shared DOS
    installation or an unheld controller is a successful no-op; unreadable or
    unconfirmed worker state returns an error. *)

type participation_error = Not_a_seat | Participation_unavailable of string
val set_participation_for_seat : config:Workspace.config -> who:string ->
  role:Masc_domain.agent_role -> Play_participation.t -> (unit, participation_error) result
(** Record [who]'s play session for a caller {!Auth_gate.decide} admitted.
    Departure persists ineligibility and asks the attached worker to release
    this holder; reconnection restores eligibility without taking control.
    Board publication runs after the participation lock is released. A
    [Worker] is an agent's MCP client, not a seat, and is refused with
    [Not_a_seat] before any record is written or controller released. *)
