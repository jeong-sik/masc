type t =
  | At_atom of string
  | After_history of string
  | Empty_history

let equal left right =
  match left, right with
  | At_atom left, At_atom right | After_history left, After_history right ->
    String.equal left right
  | Empty_history, Empty_history -> true
  | (At_atom _ | After_history _ | Empty_history), _ -> false
;;

let to_json = function
  | At_atom digest -> `Assoc [ "kind", `String "at_atom"; "digest", `String digest ]
  | After_history digest ->
    `Assoc [ "kind", `String "after_history"; "digest", `String digest ]
  | Empty_history -> `Assoc [ "kind", `String "empty_history" ]
;;

let permits_empty = function
  | After_history _ | Empty_history -> true
  | At_atom _ -> false
;;

module Stored = struct
  type witness =
    { message : int
    ; digest : string
    }

  type t =
    | At_atom of witness
    | From_first_atom of witness
    | After_history of witness
    | Empty_history
    | Floor
    | Handoff_list

  let witness_json kind { message; digest } =
    `Assoc [ "kind", `String kind; "message", `Int message; "digest", `String digest ]
  ;;

  let to_json = function
    | At_atom witness -> witness_json "at_atom" witness
    | From_first_atom witness -> witness_json "from_first_atom" witness
    | After_history witness -> witness_json "after_history" witness
    | Empty_history -> `Assoc [ "kind", `String "empty_history" ]
    | Floor -> `Assoc [ "kind", `String "floor" ]
    | Handoff_list -> `Assoc [ "kind", `String "handoff_list" ]
  ;;

  let of_json = function
    | `Assoc fields ->
      let open Result.Syntax in
      let exact required =
        Json_decode_fields.object_members ~context:"model_input_front" ~required fields
      in
      let with_witness make =
        let* () = exact [ "kind"; "message"; "digest" ] in
        match List.assoc "message" fields, List.assoc "digest" fields with
        | `Int message, `String digest
          when message >= 0 && String_util.is_lowercase_sha256_hex digest ->
          Ok (make { message; digest })
        | _ -> Error "model_input_front: invalid message or digest"
      in
      let bare front =
        let+ () = exact [ "kind" ] in
        front
      in
      (match List.assoc_opt "kind" fields with
       | Some (`String "at_atom") -> with_witness (fun w -> At_atom w)
       | Some (`String "from_first_atom") -> with_witness (fun w -> From_first_atom w)
       | Some (`String "after_history") -> with_witness (fun w -> After_history w)
       | Some (`String "empty_history") -> bare Empty_history
       | Some (`String "floor") -> bare Floor
       | Some (`String "handoff_list") -> bare Handoff_list
       | Some _ | None -> Error "model_input_front: invalid kind")
    | _ -> Error "model_input_front: expected an object"
  ;;

  let validate ~transmitted_atoms front =
    if transmitted_atoms < 0
    then Error "model_input_front: invalid atom count"
    else (
      match front with
      | (At_atom _ | From_first_atom _) when transmitted_atoms > 0 -> Ok ()
      | (After_history _ | Empty_history | Floor) when transmitted_atoms = 0 -> Ok ()
      | Handoff_list -> Ok ()
      | At_atom _ | From_first_atom _ | After_history _ | Empty_history | Floor ->
        Error "model_input_front: front does not match the carried atom count")
  ;;
end
