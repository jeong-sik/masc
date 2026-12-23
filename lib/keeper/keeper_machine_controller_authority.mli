(** What this workspace knows about the names at the shared DOS machine.
    {!Machine_pad_laws} decides who may move the machine and who has left. This
    module only reads the facts for it. No emulator state is read or changed
    here.

    Hold the Play seat lock ({!Play_participation.with_lock}) through the
    controller effect; publish events only after releasing it. *)

val eyes :
  lock:Play_participation.lock -> config:Workspace.config -> Machine_pad_laws.eyes
(** Each fact is read when a rule asks for it: the Keeper's phase and file, the
    authorization log ({!Play_seat.account_presence}), the play participation
    of a seat, and the names a pass may reach ({!Play_seat.hand_to_under_lock}).
    A fact that cannot be read is its own answer and is logged. It is never
    read as an absence. *)

val holder_left :
  lock:Play_participation.lock -> config:Workspace.config ->
  string -> Machine_controller_contract.holder_departure option
(** {!Machine_pad_laws.gone} on these facts: why this holder can play no more.
    [None] keeps the holder, also when its status cannot be read. *)
