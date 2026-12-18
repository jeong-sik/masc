(** See keeper_identity_attach_answer.mli. *)

type t =
  | Attached of { provider_label : string; tool_count : int }
  | Sign_in_at of { provider_label : string; authorize_url : string; expires_in_sec : float }

let member name fields = List.assoc_opt name fields

let string_member name fields =
  match member name fields with
  | Some (`String value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "the answer has no %s string" name)

let seconds_member name fields =
  match member name fields with
  | Some (`Float value) -> Ok value
  | Some (`Int value) -> Ok (float_of_int value)
  | Some _ | None -> Error (Printf.sprintf "the answer has no %s number" name)

let of_json = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* provider_label = string_member "provider_label" fields in
    (match member "authorize_url" fields, member "attached" fields with
     | Some (`String authorize_url), None ->
       let* expires_in_sec = seconds_member "expires_in" fields in
       Ok (Sign_in_at { provider_label; authorize_url; expires_in_sec })
     | None, Some (`Bool true) ->
       (match member "tool_count" fields with
        | Some (`Int tool_count) -> Ok (Attached { provider_label; tool_count })
        | Some _ | None -> Error "the answer says attached but has no tool_count integer")
     | Some _, Some _ -> Error "the answer has both authorize_url and attached"
     | Some _, None -> Error "the answer's authorize_url is not a string"
     | None, Some _ -> Error "the answer's attached is not true"
     | None, None -> Error "the answer has neither authorize_url nor attached")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "the answer is not a JSON object"

let lines = function
  | Attached { provider_label; tool_count } ->
    [ "provider: " ^ provider_label
    ; "attached: yes"
    ; "tools: " ^ string_of_int tool_count
    ]
  | Sign_in_at { provider_label; authorize_url; expires_in_sec } ->
    [ "provider: " ^ provider_label
    ; "attached: not yet; open the URL below to sign in"
    ; "sign_in_url: " ^ authorize_url
    ; Printf.sprintf "expires_in_sec: %.0f" expires_in_sec
    ]
