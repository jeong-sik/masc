(* Pure lifecycle types, enumerations, and transition decisions are proved in
   proofs/goal_phase/GoalPhaseLaws.v and extracted to Goal_phase_laws.
   This module owns the text/Yojson wire codecs and error formatting at the
   unverified boundary while delegating every state-machine rule to
   Goal_phase_laws. *)

type resumable = Goal_phase_laws.resumable =
  | Resume_executing
  | Resume_verifying
  | Resume_awaiting_confirmation

type t = Goal_phase_laws.phase =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused of resumable
  | Blocked of resumable

module Kind = struct
  type t = Goal_phase_laws.Kind.t =
    | Executing
    | Verifying
    | Awaiting_confirmation
    | Completed
    | Dropped
    | Paused
    | Blocked

  let all = Goal_phase_laws.Kind.all

  let to_string = function
    | Executing -> "executing"
    | Verifying -> "verifying"
    | Awaiting_confirmation -> "awaiting_confirmation"
    | Completed -> "completed"
    | Dropped -> "dropped"
    | Paused -> "paused"
    | Blocked -> "blocked"

  let parse raw =
    let raw = String.lowercase_ascii (String.trim raw) in
    List.find_opt (fun kind -> String.equal (to_string kind) raw) all
end

let kind : t -> Kind.t = Goal_phase_laws.kind_of_phase

let to_string phase = Kind.to_string (kind phase)

let of_string = function
  | "executing" -> Some Executing
  | "verifying" -> Some Verifying
  | "awaiting_confirmation" -> Some Awaiting_confirmation
  | "completed" -> Some Completed
  | "dropped" -> Some Dropped
  | _ -> None

let parse s = of_string (String.lowercase_ascii (String.trim s))

let resume_phase : t -> t option = Goal_phase_laws.resume_phase

let to_yojson phase =
  match resume_phase phase with
  | None -> `String (to_string phase)
  | Some target ->
      `Assoc
        [ "state", `String (to_string phase)
        ; "resume_phase", `String (to_string target)
        ]

let decode phase target =
  match phase, target with
  | ("paused" | "blocked"), `String raw ->
      let target =
        match raw with
        | "executing" -> Some Resume_executing
        | "verifying" -> Some Resume_verifying
        | "awaiting_confirmation" -> Some Resume_awaiting_confirmation
        | _ -> None
      in
      (match target with
       | None -> Error "suspended Goal requires a live resume_phase"
       | Some target -> Ok (if phase = "paused" then Paused target else Blocked target))
  | ("paused" | "blocked"), _ -> Error "suspended Goal requires resume_phase"
  | _, `Null ->
      (match parse phase with
       | Some phase -> Ok phase
       | None -> Error ("unknown Goal phase: " ^ phase))
  | _, _ -> Error "only a suspended Goal may carry resume_phase"

let of_yojson = function
  | `String raw -> decode raw `Null
  | `Assoc fields ->
      let open Result.Syntax in
      let* () =
        Json_decode_fields.object_members ~context:"Goal suspension"
          ~required:[ "state"; "resume_phase" ] fields
      in
      (match List.assoc "state" fields with
       | `String ("paused" | "blocked" as phase) -> decode phase (List.assoc "resume_phase" fields)
       | _ -> Error "suspension state must be paused or blocked")
  | _ -> Error "invalid Goal lifecycle value"

let of_fields = function
  | `Assoc fields ->
      (match List.assoc_opt "phase" fields with
       | Some (`String phase) ->
           decode phase
             (match List.assoc_opt "resume_phase" fields with
              | None -> `Null
              | Some target -> target)
       | _ -> Error "Goal phase must be a string")
  | _ -> Error "Goal must be an object"

let all : t list = Goal_phase_laws.all_phases

let admits_self_directed_progress : t -> bool =
  Goal_phase_laws.admits_self_directed_progress

let accepts_task : t -> bool = Goal_phase_laws.accepts_task
let criterion_changed : t -> t = Goal_phase_laws.criterion_changed

type action = Goal_phase_laws.action =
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

let action_to_string = function
  | Request_complete -> "request_complete"
  | Drop -> "drop"
  | Reopen -> "reopen"
  | Pause -> "pause"
  | Resume -> "resume"
  | Block -> "block"
  | Unblock -> "unblock"
  | Record_proof_proven -> "record_proof_proven"
  | Confirm_completion -> "confirm_completion"
  | Record_proof_refuted -> "record_proof_refuted"

let all_actions : action list = Goal_phase_laws.all_actions

let action_of_string raw =
  List.find_opt (fun action -> action_to_string action = raw) all_actions

module Public_action = struct
  type t = Goal_phase_laws.Public_action.t =
    | Request_complete
    | Drop
    | Reopen
    | Pause
    | Resume
    | Block
    | Unblock

  let to_action : t -> action = Goal_phase_laws.Public_action.to_action
  let to_string action = action_to_string (to_action action)
  let all : t list = Goal_phase_laws.Public_action.all
  let of_string raw = List.find_opt (fun action -> to_string action = raw) all
  let parse raw = of_string (String.lowercase_ascii (String.trim raw))
end

type outcome = Goal_phase_laws.outcome =
  | Move_to of t
  | Already of t

let decide_transition ~phase ~(action : action) =
  match Goal_phase_laws.decide_transition phase action with
  | Some outcome -> Ok outcome
  | None ->
      Error
        (Printf.sprintf "invalid goal transition: %s -> %s"
           (to_string phase) (action_to_string action))

let moves_goal ~phase ~action = Goal_phase_laws.moves_goal phase action

let offers_public_action ~phase ~(action : Public_action.t) =
  Goal_phase_laws.offers_public_action phase action
