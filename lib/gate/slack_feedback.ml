type rating =
  | Good
  | Bad

let rating_label = function
  | Good -> "good"
  | Bad -> "bad"

let rating_of_label = function
  | "good" -> Ok Good
  | "bad" -> Ok Bad
  | other -> Error (Printf.sprintf "unknown rating %S" other)

type t =
  { keeper_name : string
  ; turn : Ids.Turn_ref.t
  ; rating : rating
  }

let action_id = "masc_feedback"

(* Slack's limit on a feedback button's [value]. *)
let max_value_length = 2000

let keeper_key = "keeper"
let turn_key = "turn"
let rating_key = "rating"

let value ~keeper_name ~turn rating =
  Yojson.Safe.to_string
    (`Assoc
      [ keeper_key, `String keeper_name
      ; turn_key, Ids.Turn_ref.to_yojson turn
      ; rating_key, `String (rating_label rating)
      ])

let button ~text ~accessibility_label value =
  `Assoc
    [ "text", `Assoc [ "type", `String "plain_text"; "text", `String text ]
    ; "accessibility_label", `String accessibility_label
    ; "value", `String value
    ]

let buttons_block ~keeper_name ~turn =
  let good = value ~keeper_name ~turn Good in
  let bad = value ~keeper_name ~turn Bad in
  if String.length good > max_value_length || String.length bad > max_value_length then
    None
  else
    Some
      (`Assoc
        [ "type", `String "context_actions"
        ; ( "elements"
          , `List
              [ `Assoc
                  [ "type", `String "feedback_buttons"
                  ; "action_id", `String action_id
                  ; ( "positive_button"
                    , button ~text:"Good response"
                        ~accessibility_label:"Rate this answer as good" good )
                  ; ( "negative_button"
                    , button ~text:"Bad response"
                        ~accessibility_label:"Rate this answer as bad" bad )
                  ]
              ] )
        ])

let string_member key fields =
  match List.assoc_opt key fields with
  | Some (`String text) -> Ok text
  | Some _ -> Error (Printf.sprintf "%s is not a string" key)
  | None -> Error (Printf.sprintf "%s is missing" key)

let ( let* ) = Result.bind

let of_value text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error ("value is not JSON: " ^ detail)
  | `Assoc fields ->
    let* keeper_name = string_member keeper_key fields in
    let* turn_text = string_member turn_key fields in
    let* rating_text = string_member rating_key fields in
    let* rating = rating_of_label rating_text in
    (match Ids.Turn_ref.of_string turn_text, String.equal keeper_name "" with
     | Some turn, false -> Ok { keeper_name; turn; rating }
     | None, (true | false) -> Error (Printf.sprintf "turn %S is not a turn ref" turn_text)
     | Some _, true -> Error "keeper is empty")
  | _ -> Error "value is not a JSON object"
