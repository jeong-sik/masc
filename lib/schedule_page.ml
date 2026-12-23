type key =
  { active : bool
  ; due_at : float
  ; schedule_id : string
  }

let is_active (request : Schedule_domain.schedule_request) =
  not (Schedule_domain.is_terminal request.status)
;;

let key (request : Schedule_domain.schedule_request) =
  { active = is_active request
  ; due_at = request.due_at
  ; schedule_id = request.schedule_id
  }
;;

let compare_keys left right =
  match Bool.compare right.active left.active with
  | 0 ->
    (match Float.compare left.due_at right.due_at with
     | 0 -> String.compare left.schedule_id right.schedule_id
     | order -> order)
  | order -> order
;;

let compare_requests left right = compare_keys (key left) (key right)
let is_after position request = compare_keys (key request) position > 0
let cursor_version = 2

let cursor ~payload_target ~active_only { active; due_at; schedule_id } =
  `Assoc
    [ "version", `Int cursor_version
    ; ( "target"
      , match payload_target with
        | None -> `Null
        | Some target -> `String target )
    ; "active_only", `Bool active_only
    ; "active", `Bool active
    ; "due_at", `Float due_at
    ; "schedule_id", `String schedule_id
    ]
  |> Yojson.Safe.to_string
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
;;

let key_of_fields ~payload_target ~active_only fields =
  let open Option.Syntax in
  let field name = List.assoc_opt name fields in
  let* () =
    match field "version" with
    | Some (`Int version) when Int.equal version cursor_version -> Some ()
    | Some _ | None -> None
  in
  let* target =
    match field "target" with
    | Some `Null -> Some None
    | Some (`String target) -> Some (Some target)
    | Some _ | None -> None
  in
  let* selected_active_only =
    match field "active_only" with
    | Some (`Bool value) -> Some value
    | Some _ | None -> None
  in
  let* active =
    match field "active" with
    | Some (`Bool value) -> Some value
    | Some _ | None -> None
  in
  let* due_at =
    match field "due_at" with
    | Some (`Float due) when Float.is_finite due -> Some due
    | Some (`Int due) -> Some (float_of_int due)
    | Some _ | None -> None
  in
  let* schedule_id =
    match field "schedule_id" with
    | Some (`String id) when not (String.equal id "") -> Some id
    | Some _ | None -> None
  in
  if Option.equal String.equal target payload_target
     && Bool.equal selected_active_only active_only
  then Some { active; due_at; schedule_id }
  else None
;;

let key_of_cursor ~payload_target ~active_only raw =
  let fields =
    match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
    | Error (`Msg _) -> None
    | Ok decoded ->
      (match Yojson.Safe.from_string decoded with
       | `Assoc fields -> Some fields
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
       | exception Yojson.Json_error _ -> None)
  in
  Option.bind fields (key_of_fields ~payload_target ~active_only)
  |> Option.to_result ~none:"invalid schedule page cursor; start again from the first page"
;;
