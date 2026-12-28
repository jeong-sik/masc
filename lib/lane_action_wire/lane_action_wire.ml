type package_status = Lane_action_laws.package_status =
  | Package_confirmed
  | Package_failed_before_effect
  | Package_outcome_unknown
[@@deriving enumerate]

type transfer = Lane_action_laws.transfer =
  | Not_attempted
  | Started
  | Completed

let status_name = function
  | Package_confirmed -> "confirmed"
  | Package_failed_before_effect -> "failed_before_effect"
  | Package_outcome_unknown -> "outcome_unknown"

let status_json status = `String (status_name status)

let required_output_marker = "x-io.github.jeong-sik/masc.requires-exact-output"

let worker_answer transfer ~result ~output =
  let status = Lane_action_laws.worker_status transfer (Result.is_ok result) in
  `Assoc [ "status", status_json status; "result", Result.fold ~ok:Fun.id ~error:Fun.id result;
           "output", output ]

let refused = Error "action result requires an explicit package outcome"

(* Reading goes through the same names as writing, so the two cannot
   drift apart. *)
let status_of_json = function
  | `String name ->
    (match List.find_opt (fun status -> String.equal (status_name status) name)
             all_of_package_status with
     | Some status -> Ok status
     | None -> refused)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> refused
