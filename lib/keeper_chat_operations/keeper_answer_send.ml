open Result.Syntax

type answer = { turn_ref : string option }

type t =
  | Not_begun
  | Begun of answer
  | Confirmed of answer

let not_begun = Not_begun

type change =
  | Begin of answer
  | Confirm

let transition state change =
  match state, change with
  | Not_begun, Begin answer -> Ok (Begun answer)
  | Begun answer, Confirm -> Ok (Confirmed answer)
  | (Begun _ | Confirmed _), Begin _ -> Error "the answer's send has already begun"
  | (Not_begun | Confirmed _), Confirm -> Error "no begun send of the answer waits for a confirmation"
;;

let json kind { turn_ref } =
  Some
    (`Assoc
      [ "kind", `String kind
      ; "turn_ref", (match turn_ref with None -> `Null | Some value -> `String value)
      ])
;;

let to_json = function
  | Not_begun -> None
  | Begun answer -> json "begun" answer
  | Confirmed answer -> json "confirmed" answer
;;

let of_json value =
  let* fields =
    Json_decode_fields.object_fields ~context:"answer send" ~required:[ "kind"; "turn_ref" ] value
  in
  let* turn_ref =
    match List.assoc "turn_ref" fields with
    | `Null -> Ok None
    | `String value when not (String.equal (String.trim value) "") -> Ok (Some value)
    | _ -> Error "answer send turn_ref must be null or a nonblank string"
  in
  match List.assoc "kind" fields with
  | `String "begun" -> Ok (Begun { turn_ref })
  | `String "confirmed" -> Ok (Confirmed { turn_ref })
  | _ -> Error "unknown answer send state"
;;
