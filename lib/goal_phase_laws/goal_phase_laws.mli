
type resumable =
| Resume_executing
| Resume_verifying
| Resume_awaiting_confirmation

type phase =
| Executing
| Verifying
| Awaiting_confirmation
| Completed
| Dropped
| Paused of resumable
| Blocked of resumable

module Kind :
 sig
  type t =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused
  | Blocked

  val all : t list
 end

module Coq__1 : sig
 type action =
 | Request_complete
 | Drop
 | Reopen
 | Pause
 | Resume
 | Block
 | Unblock
 | Record_proof_proven
 | Confirm_completion
 | Record_proof_refuted
end
include module type of struct include Coq__1 end

module Public_action :
 sig
  type t =
  | Request_complete
  | Drop
  | Reopen
  | Pause
  | Resume
  | Block
  | Unblock

  val to_action : t -> action

  val all : t list
 end

type outcome =
| Move_to of phase
| Already of phase

val kind_of_phase : phase -> Kind.t

val restore : resumable -> phase

val resume_phase : phase -> phase option

val all_phases : phase list

val all_actions : action list

val admits_self_directed_progress : phase -> bool

val accepts_task : phase -> bool

val criterion_changed : phase -> phase

val decide_transition : phase -> action -> outcome option

val moves_goal : phase -> action -> bool

val is_verifying : phase -> bool

val is_public_request_complete : Public_action.t -> bool

val offers_public_action : phase -> Public_action.t -> bool
