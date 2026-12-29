type state = Lane_action_laws.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown
[@@deriving enumerate]

let state_name = function
  | Queued -> "queued" | Running -> "running" | Confirmed -> "confirmed"
  | Failed_before_effect -> "failed_before_effect" | Outcome_unknown -> "outcome_unknown"

let state_of_json = function
  | `String name ->
      List.find_opt (fun state -> String.equal name (state_name state)) all_of_state
      |> Option.to_result ~none:"invalid action state"
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error "invalid action state"

open Result.Syntax
let unique fields =
  let names = List.map fst fields in
  if List.length names = List.length (List.sort_uniq String.compare names) then Ok ()
  else Error "duplicate object member"
(* Retained requests are already canonical. Strict key order proves both
   uniqueness and the final order without allocating names or sorting twice.
   Unordered input keeps the original duplicate check and child-error order. *)
let rec strictly_ordered_members = function
  | [] | [_] -> true
  | (left, _) :: (((right, _) :: _) as tail) ->
      String.compare left right < 0 && strictly_ordered_members tail
let rec canonical = function
  | `Assoc fields ->
      let ordered = strictly_ordered_members fields in
      let* () = if ordered then Ok () else unique fields in
      let* fields = Masc_result_list.map (fun (key, value) -> let* value = canonical value in Ok (key, value)) fields in
      Ok (`Assoc (if ordered then fields else List.sort (fun (a, _) (b, _) -> String.compare a b) fields))
  | `List values -> Masc_result_list.map canonical values |> Result.map (fun values -> `List values)
  | `Float value when not (Float.is_finite value) -> Error "non-finite JSON number"
  | `Float value when Float.is_integer value ->
      (* JSON encodings 1 and 1.0 identify the same normalized request. The
         decimal serializer also handles values beyond native integer range. *)
      let encoded = Printf.sprintf "%.0f" value in
      (try Ok (Yojson.Safe.from_string encoded) with Yojson.Json_error message -> Error message)
  | `Intlit value ->
      (try match Yojson.Safe.from_string value with
        | (`Int _ | `Intlit _) as value -> Ok value
        | _ -> Error "invalid JSON integer"
       with Yojson.Json_error message -> Error message)
  | (`Null | `Bool _ | `Int _ | `Float _ | `String _) as value -> Ok value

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
