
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

module Kind =
 struct
  type t =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused
  | Blocked

  (** val all : t list **)

  let all =
    Executing :: (Verifying :: (Awaiting_confirmation :: (Completed :: (Dropped :: (Paused :: (Blocked :: []))))))
 end

module Coq__1 = struct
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
include Coq__1

module Public_action =
 struct
  type t =
  | Request_complete
  | Drop
  | Reopen
  | Pause
  | Resume
  | Block
  | Unblock

  (** val to_action : t -> action **)

  let to_action = function
  | Request_complete -> Coq__1.Request_complete
  | Drop -> Coq__1.Drop
  | Reopen -> Coq__1.Reopen
  | Pause -> Coq__1.Pause
  | Resume -> Coq__1.Resume
  | Block -> Coq__1.Block
  | Unblock -> Coq__1.Unblock

  (** val all : t list **)

  let all =
    Request_complete :: (Drop :: (Reopen :: (Pause :: (Resume :: (Block :: (Unblock :: []))))))
 end

type outcome =
| Move_to of phase
| Already of phase

(** val kind_of_phase : phase -> Kind.t **)

let kind_of_phase = function
| Executing -> Kind.Executing
| Verifying -> Kind.Verifying
| Awaiting_confirmation -> Kind.Awaiting_confirmation
| Completed -> Kind.Completed
| Dropped -> Kind.Dropped
| Paused _ -> Kind.Paused
| Blocked _ -> Kind.Blocked

(** val restore : resumable -> phase **)

let restore = function
| Resume_executing -> Executing
| Resume_verifying -> Verifying
| Resume_awaiting_confirmation -> Awaiting_confirmation

(** val resume_phase : phase -> phase option **)

let resume_phase = function
| Executing -> None
| Verifying -> None
| Awaiting_confirmation -> None
| Completed -> None
| Dropped -> None
| Paused target -> Some (restore target)
| Blocked target -> Some (restore target)

(** val all_phases : phase list **)

let all_phases =
  Executing :: (Verifying :: (Awaiting_confirmation :: (Completed :: (Dropped :: ((Paused
    Resume_executing) :: ((Paused Resume_verifying) :: ((Paused
    Resume_awaiting_confirmation) :: ((Blocked Resume_executing) :: ((Blocked
    Resume_verifying) :: ((Blocked
    Resume_awaiting_confirmation) :: []))))))))))

(** val all_actions : action list **)

let all_actions =
  Request_complete :: (Drop :: (Reopen :: (Pause :: (Resume :: (Block :: (Unblock :: (Record_proof_proven :: (Confirm_completion :: (Record_proof_refuted :: [])))))))))

(** val admits_self_directed_progress : phase -> bool **)

let admits_self_directed_progress = function
| Executing -> true
| Verifying -> true
| Awaiting_confirmation -> false
| Completed -> false
| Dropped -> false
| Paused _ -> false
| Blocked _ -> false

(** val accepts_task : phase -> bool **)

let accepts_task = function
| Executing -> true
| Verifying -> true
| Awaiting_confirmation -> true
| Completed -> false
| Dropped -> false
| Paused _ -> true
| Blocked _ -> true

(** val criterion_changed : phase -> phase **)

let criterion_changed = function
| Executing -> Executing
| Verifying -> Executing
| Awaiting_confirmation -> Executing
| Completed -> Executing
| Dropped -> Dropped
| Paused _ -> Paused Resume_executing
| Blocked _ -> Blocked Resume_executing

(** val decide_transition : phase -> action -> outcome option **)

let decide_transition p a =
  match p with
  | Executing ->
    (match a with
     | Request_complete -> Some (Move_to Verifying)
     | Drop -> Some (Move_to Dropped)
     | Reopen -> Some (Already Executing)
     | Pause -> Some (Move_to (Paused Resume_executing))
     | Resume -> Some (Already Executing)
     | Block -> Some (Move_to (Blocked Resume_executing))
     | Unblock -> Some (Already Executing)
     | Record_proof_proven -> None
     | Confirm_completion -> None
     | Record_proof_refuted -> None)
  | Verifying ->
    (match a with
     | Request_complete -> Some (Already Verifying)
     | Drop -> Some (Move_to Dropped)
     | Reopen -> Some (Move_to Executing)
     | Pause -> Some (Move_to (Paused Resume_verifying))
     | Resume -> Some (Already Verifying)
     | Block -> Some (Move_to (Blocked Resume_verifying))
     | Unblock -> Some (Already Verifying)
     | Record_proof_proven -> Some (Move_to Awaiting_confirmation)
     | Confirm_completion -> None
     | Record_proof_refuted -> Some (Move_to Executing))
  | Awaiting_confirmation ->
    (match a with
     | Request_complete -> Some (Already Awaiting_confirmation)
     | Drop -> Some (Move_to Dropped)
     | Reopen -> Some (Move_to Executing)
     | Pause -> Some (Move_to (Paused Resume_awaiting_confirmation))
     | Resume -> Some (Already Awaiting_confirmation)
     | Block -> Some (Move_to (Blocked Resume_awaiting_confirmation))
     | Unblock -> Some (Already Awaiting_confirmation)
     | Record_proof_proven -> None
     | Confirm_completion -> Some (Move_to Completed)
     | Record_proof_refuted -> None)
  | Completed ->
    (match a with
     | Request_complete -> Some (Already Completed)
     | Drop -> Some (Move_to Dropped)
     | Reopen -> Some (Move_to Executing)
     | Pause -> None
     | Resume -> None
     | Block -> None
     | Unblock -> None
     | Record_proof_proven -> None
     | Confirm_completion -> Some (Already Completed)
     | Record_proof_refuted -> None)
  | Dropped ->
    (match a with
     | Request_complete -> None
     | Drop -> Some (Already Dropped)
     | Reopen -> Some (Move_to Executing)
     | Pause -> None
     | Resume -> None
     | Block -> None
     | Unblock -> None
     | Record_proof_proven -> None
     | Confirm_completion -> None
     | Record_proof_refuted -> None)
  | Paused target ->
    (match a with
     | Request_complete -> None
     | Drop -> Some (Move_to Dropped)
     | Reopen -> Some (Move_to Executing)
     | Pause -> Some (Already (Paused target))
     | Resume -> Some (Move_to (restore target))
     | Block -> Some (Move_to (Blocked target))
     | Unblock -> None
     | Record_proof_proven -> None
     | Confirm_completion -> None
     | Record_proof_refuted -> None)
  | Blocked target ->
    (match a with
     | Request_complete -> None
     | Drop -> Some (Move_to Dropped)
     | Reopen -> Some (Move_to Executing)
     | Pause -> Some (Move_to (Paused target))
     | Resume -> None
     | Block -> Some (Already (Blocked target))
     | Unblock -> Some (Move_to (restore target))
     | Record_proof_proven -> None
     | Confirm_completion -> None
     | Record_proof_refuted -> None)

(** val moves_goal : phase -> action -> bool **)

let moves_goal p a =
  match decide_transition p a with
  | Some o -> (match o with
               | Move_to _ -> true
               | Already _ -> false)
  | None -> false

(** val is_verifying : phase -> bool **)

let is_verifying = function
| Executing -> false
| Verifying -> true
| Awaiting_confirmation -> false
| Completed -> false
| Dropped -> false
| Paused _ -> false
| Blocked _ -> false

(** val is_public_request_complete : Public_action.t -> bool **)

let is_public_request_complete = function
| Public_action.Request_complete -> true
| Public_action.Drop -> false
| Public_action.Reopen -> false
| Public_action.Pause -> false
| Public_action.Resume -> false
| Public_action.Block -> false
| Public_action.Unblock -> false

(** val offers_public_action : phase -> Public_action.t -> bool **)

let offers_public_action p pa =
  if is_verifying p
  then if is_public_request_complete pa
       then true
       else moves_goal p (Public_action.to_action pa)
  else moves_goal p (Public_action.to_action pa)
