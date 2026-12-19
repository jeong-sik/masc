type package_status = Lane_action_laws.package_status =
  | Package_confirmed
  | Package_failed_before_effect
  | Package_outcome_unknown
[@@deriving enumerate]

let status_name = function
  | Package_confirmed -> "confirmed"
  | Package_failed_before_effect -> "failed_before_effect"
  | Package_outcome_unknown -> "outcome_unknown"

let status_json status = `String (status_name status)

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
