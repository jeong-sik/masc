type delivery = Pending | Consumed of { at : float; turn : int }

type t =
  { note_id : string option
  ; text : string
  ; created_at : float
  ; created_by : string
  ; delivery : delivery
  }

let max_bytes = 4 * 1024

let to_json note =
  let consumed_at, consumed_turn =
    match note.delivery with
    | Pending -> `Null, `Null
    | Consumed { at; turn } -> `Float at, `Int turn
  in
  let fields =
    [ "text", `String note.text
    ; "created_at", `Float note.created_at
    ; "created_by", `String note.created_by
    ; "consumed_at", consumed_at
    ; "consumed_turn", consumed_turn
    ]
  in
  match note.note_id with
  | None -> `Assoc fields
  | Some id -> `Assoc (("note_id", `String id) :: fields)

let timestamp = function
  | `Float at when Float.is_finite at && at >= 0. -> Ok at
  | `Int at when at >= 0 -> Ok (float_of_int at)
  | _ -> Error "invalid operator note timestamp"

let of_json (json : Yojson.Safe.t) =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let field key =
      match List.filter (fun (name, _) -> String.equal key name) fields with
      | [ _, value ] -> Ok value
      | [] | _ :: _ -> Error ("missing or repeated operator note field: " ^ key)
    in
    let words key =
      let* value = field key in
      match value with
      | `String text when not (String.equal (String.trim text) "") -> Ok text
      | _ -> Error ("invalid operator note field: " ^ key)
    in
    let* note_id =
      if List.mem_assoc "note_id" fields
      then Result.map Option.some (words "note_id")
      else Ok None
    in
    let* text = words "text" in
    let* () =
      if String.length text > max_bytes then Error "operator note exceeds the size limit"
      else Ok ()
    in
    let* created_by = words "created_by" in
    let* created_at = Result.bind (field "created_at") timestamp in
    let* at = field "consumed_at" in
    let* turn = field "consumed_turn" in
    let* delivery =
      match at, turn with
      | `Null, `Null -> Ok Pending
      | `Null, _ | _, `Null -> Error "incomplete operator note delivery stamp"
      | _ ->
        let* at = timestamp at in
        let* turn = Json_safe_integer.of_json turn in
        if turn < 0 then Error "negative operator note turn" else Ok (Consumed { at; turn })
    in
    Ok { note_id; text; created_by; created_at; delivery }
  | _ -> Error "note is not a JSON object"
