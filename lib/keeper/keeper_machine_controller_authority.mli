(** Workspace policy independent of emulator implementation. *)
val holder_left :
  transaction:Auth.credential_transaction -> config:Workspace.config ->
  now:float -> string -> Machine_controller_contract.holder_departure option
(** [None] retains the holder, including when its status cannot be established.
    [Participant_departed]: the current credential generation explicitly left
    through the play-session endpoint. Its bearer stays valid for reconnect.
    Hold [transaction] through the resulting controller effect. *)

type call_refusal =
  | Refused of string
  | Seats_unknown of string

type caller_participation = Legacy_or_non_seat | Verified_account_seat

val participation_refusal :
  transaction:Auth.credential_transaction -> config:Workspace.config ->
  participation:caller_participation -> who:string ->
  call_refusal option
(** Admit the caller's own play session before a controller-taking effect.
    [None] admits; a departed seat is [Refused]; unreadable departure
    evidence and an unreadable auth config are [Seats_unknown]. Principals
    without a play session are admitted. Hold [transaction] through the
    admitted effect. *)

val pass_refusal :
  transaction:Auth.credential_transaction -> config:Workspace.config ->
  target:(string option, string) result -> call_refusal option
(** Check the parsed handoff target while credential publication is excluded.
    [Ok None] is a release with no recipient. [None] permits the handoff;
    it does not authenticate the caller or mutate the machine. *)
