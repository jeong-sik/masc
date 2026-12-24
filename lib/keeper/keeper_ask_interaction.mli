(** A native question control never supplies a Keeper, an answer label
    or a command to run. It selects a recorded choice on the original
    message. Only the canonical queue-and-answer operation can close it. *)

type outcome =
  | Recorded
  | Already_answered
  | Withdrawn
  | Not_authorized
  | Not_this_message
  | Invalid_answer
  | Retry
  | Unconfirmed

val notice : outcome -> string
val closed : outcome -> bool

val operator : keeper_name:string -> bool
(** Person Keeper runtimes currently do not admit an Ask_answered wake. *)

val slack :
  base_path:string -> keeper_name:string -> app_team_id:string -> bot_user_id:string option ->
  role:(Keeper_continuation_channel.t -> (Connector_laws.role, unit) result) -> now:float -> Slack_ask_choice.press -> outcome
(** [role] reads the current installation and presser. The queue owner
    calls it again after acquiring the intake lock. An uncertain result
    keeps the question open. *)

val discord :
  base_path:string -> keeper_name:string -> bound:(unit -> (bool, unit) result) -> now:float ->
  Discord_question.submission -> outcome
(** The active channel binding determines [keeper_name]. The saved
    Discord origin alone determines whether this user may answer.
    [bound] rechecks that the route still resolves to this Keeper. *)
