open Keeper_memory_os_types

type coverage = Complete | Partial
type kind = Materialized | Revised | Merged | Reobserved

type event =
  { kind : kind
  ; at : float
  ; turn_refs : Ids.Turn_ref.t list
  }

type t =
  { claim : string
  ; coverage : coverage
  ; events : event list
  }

let coverage_to_string = function Complete -> "complete" | Partial -> "partial"

let kind_to_string = function
  | Materialized -> "recorded"
  | Revised -> "revised"
  | Merged -> "merged"
  | Reobserved -> "confirmed"
;;

let event_to_json event =
  `Assoc
    [ "kind", `String (kind_to_string event.kind)
    ; "at_unix", `Float event.at
    ; "turn_refs", `List (List.map Ids.Turn_ref.to_yojson event.turn_refs)
    ]
;;

let to_json proof =
  `Assoc
    [ "claim", `String proof.claim
    ; "status", `String (coverage_to_string proof.coverage)
    ; "events", `List (List.map event_to_json proof.events)
    ]
;;

let ( let* ) = Result.bind

let list_field decode name fields =
  let* values = wire_list_field name fields in
  let rec parse index acc = function
    | [] -> Ok (List.rev acc)
    | raw :: rest ->
      let* item = wire_at_element name index (decode raw) in
      parse (index + 1) (item :: acc) rest
  in
  parse 0 [] values
;;

let turn_ref_of_json = function
  | `String raw ->
    (match Ids.Turn_ref.of_string raw with
     | Some turn -> Ok turn
     | None -> wire_here (Not_a_turn_ref raw))
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    wire_here Expected_string
;;

let event_of_json = function
  | `Assoc fields ->
    let* () = exact_field_names_result ["kind"; "at_unix"; "turn_refs"] fields in
    let* kind = wire_string_field "kind" fields in
    let* kind = match kind with
      | "recorded" -> Ok Materialized
      | "revised" -> Ok Revised
      | "merged" -> Ok Merged
      | "confirmed" -> Ok Reobserved
      | raw -> wire_fail [Wire_field "kind"] (Unknown_token raw)
    in
    let* at = wire_number_field "at_unix" fields in
    let* () =
      if Float.is_finite at then Ok () else wire_fail [Wire_field "at_unix"] Not_finite
    in
    let* turn_refs = list_field turn_ref_of_json "turn_refs" fields in
    Ok { kind; at; turn_refs }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;

let of_json = function
  | `Assoc fields ->
    let* () = exact_field_names_result ["claim"; "status"; "events"] fields in
    let* claim = wire_string_field "claim" fields in
    let* coverage = wire_string_field "status" fields in
    let* coverage = match coverage with
      | "complete" -> Ok Complete
      | "partial" -> Ok Partial
      | raw -> wire_fail [Wire_field "status"] (Unknown_token raw)
    in
    let* events = list_field event_of_json "events" fields in
    Ok { claim; coverage; events }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;
