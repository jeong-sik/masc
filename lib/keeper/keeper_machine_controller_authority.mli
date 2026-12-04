(** Workspace policy independent of emulator implementation. *)
val holder_left :
  lock:Play_participation.lock -> config:Workspace.config ->
  string -> Machine_controller_contract.holder_departure option
(** [None] retains the holder, including when its status cannot be established.
    A stopped Keeper has left. A holder that is no Keeper is judged by
    {!Play_seat.account_presence}: a name the authorization log does not know
    has [No_credential], an invited player whose credentials all expired has
    [Credential_expired], and a seated person or player whose browser session
    explicitly left has [Participant_departed]; its credential stays valid for
    reconnect. Hold [lock] through the resulting controller effect. *)

type call_refusal =
  | Refused of string
  | Seats_unknown of string

(** Whether the route already verified the caller as a seat. An
    [Unverified_caller] (an MCP call) is a seat when the authorization log
    says so. *)
type caller_participation = Unverified_caller | Verified_account_seat

val participation_refusal :
  lock:Play_participation.lock -> config:Workspace.config ->
  participation:caller_participation -> who:string ->
  call_refusal option
(** Admit the caller's own play session before a controller-taking effect.
    [None] admits; a departed seat is [Refused]; unreadable departure
    evidence, an unreadable auth config and an unreadable account zone are
    [Seats_unknown]. An [Unverified_caller] is a seat when
    {!Play_seat.account_presence} finds a browser seat under its name;
    callers without a play session are admitted. Hold [lock] through
    the admitted effect. *)

val pass_refusal :
  lock:Play_participation.lock -> config:Workspace.config ->
  target:(string option, string) result -> call_refusal option
(** Check the parsed handoff target under the Play seat lock.
    [Ok None] is a release with no recipient. [None] permits the handoff;
    it does not authenticate the caller or mutate the machine. *)
