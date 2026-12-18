(** See keeper_identity_attach_answer.mli. *)

type subject =
  { keeper : string
  ; provider : string
  ; account : Keeper_oauth_account.t
  ; provider_label : string
  }

type t =
  | Attached of { subject : subject; tool_count : int; message : string }
  | Sign_in_at of
      { subject : subject
      ; authorize_url : string
      ; attempt_id : string
      ; expires_in_sec : float
      ; registration_client_name : string option
      }

(* Field names, written once for both directions. *)
let keeper_field = "keeper"
let provider_field = "provider"
let account_field = "account"
let provider_label_field = "provider_label"
let attached_field = "attached"
let tool_count_field = "tool_count"
let message_field = "message"
let authorize_url_field = "authorize_url"
let attempt_id_field = "attempt_id"
let expires_in_field = "expires_in"
let registration_client_name_field = "registration_client_name"

let subject_fields { keeper; provider; account; provider_label } =
  [ keeper_field, `String keeper
  ; provider_field, `String provider
  ; account_field, `String (Keeper_oauth_account.to_string account)
  ; provider_label_field, `String provider_label
  ]

let to_json = function
  | Attached { subject; tool_count; message } ->
    `Assoc
      (subject_fields subject
       @ [ attached_field, `Bool true
         ; tool_count_field, `Int tool_count
         ; message_field, `String message
         ])
  | Sign_in_at { subject; authorize_url; attempt_id; expires_in_sec; registration_client_name } ->
    `Assoc
      (subject_fields subject
       @ [ authorize_url_field, `String authorize_url
         ; attempt_id_field, `String attempt_id
         ; expires_in_field, `Float expires_in_sec
         ]
       @
       match registration_client_name with
       | Some name -> [ registration_client_name_field, `String name ]
       | None -> [])

let missing name = Error (Printf.sprintf "the answer has no readable %s" name)

let string_field fields name =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ | None -> missing name

let subject_of fields =
  let open Result.Syntax in
  let* keeper = string_field fields keeper_field in
  let* provider = string_field fields provider_field in
  let* account_text = string_field fields account_field in
  let* account =
    Keeper_oauth_account.of_string account_text
    |> Result.map_error (fun problem -> Printf.sprintf "the answer's %s does not read: %s" account_field problem)
  in
  let* provider_label = string_field fields provider_label_field in
  Ok { keeper; provider; account; provider_label }

let of_json = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* subject = subject_of fields in
    (match List.assoc_opt authorize_url_field fields, List.assoc_opt attached_field fields with
     | Some (`String authorize_url), None ->
       let* attempt_id = string_field fields attempt_id_field in
       let* expires_in_sec =
         match List.assoc_opt expires_in_field fields with
         | Some (`Float seconds) -> Ok seconds
         | Some _ | None -> missing expires_in_field
       in
       let* registration_client_name =
         match List.assoc_opt registration_client_name_field fields with
         | None -> Ok None
         | Some (`String name) -> Ok (Some name)
         | Some _ -> missing registration_client_name_field
       in
       Ok (Sign_in_at { subject; authorize_url; attempt_id; expires_in_sec; registration_client_name })
     | None, Some (`Bool true) ->
       let* tool_count =
         match List.assoc_opt tool_count_field fields with
         | Some (`Int count) -> Ok count
         | Some _ | None -> missing tool_count_field
       in
       let* message = string_field fields message_field in
       Ok (Attached { subject; tool_count; message })
     | Some _, Some _ ->
       Error (Printf.sprintf "the answer has both %s and %s" authorize_url_field attached_field)
     | Some _, None -> missing authorize_url_field
     | None, Some _ -> Error (Printf.sprintf "the answer's %s is not true" attached_field)
     | None, None ->
       Error (Printf.sprintf "the answer has neither %s nor %s" authorize_url_field attached_field))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "the answer is not a JSON object"

let subject_lines { keeper; provider; account; provider_label } =
  [ "keeper: " ^ keeper
  ; Printf.sprintf "provider: %s (%s)" provider_label provider
  ; "account: " ^ Keeper_oauth_account.to_string account
  ]

let lines = function
  | Attached { subject; tool_count; message = _ } ->
    subject_lines subject @ [ "attached: yes"; "tools: " ^ string_of_int tool_count ]
  | Sign_in_at { subject; authorize_url; expires_in_sec; attempt_id = _; registration_client_name = _ } ->
    subject_lines subject
    @ [ "attached: not yet; open the URL below to sign in"
      ; "sign_in_url: " ^ authorize_url
      ; Printf.sprintf "expires_in_sec: %.0f" expires_in_sec
      ]
