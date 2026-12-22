let canonical_key = "canonical_turn_id"
let bridged_key = "masc.bridged_turn_ref"

(* A turn start reads these keys on every message of its history, so they are
   compared as strings: [List.assoc_opt] compares any type. *)
let rec value_of key = function
  | [] -> None
  | (name, value) :: _ when String.equal name key -> Some value
  | (_ : string * Yojson.Safe.t) :: rest -> value_of key rest
;;

let nonblank_string key (message : Agent_core.Types.message) =
  match value_of key message.metadata with
  | Some (`String value) when not (String.equal (String.trim value) "") ->
    Some (Ids.Turn_id.of_string value)
  | Some _ | None -> None
;;

let turn_of_message message =
  match nonblank_string canonical_key message with
  | Some _ as named -> named
  | None -> nonblank_string bridged_key message
;;

let turn_number_of_message message =
  let open Option.Syntax in
  let* turn = turn_of_message message in
  let+ turn_ref = Ids.Turn_ref.of_string (Ids.Turn_id.to_string turn) in
  Ids.Turn_ref.absolute_turn turn_ref
;;
