let sha256_hex_parts (parts : string list) : string =
  let total =
    List.fold_left (fun acc s -> acc + String.length s + 12) 0 parts
  in
  let buf = Buffer.create total in
  List.iter
    (fun part ->
      Buffer.add_string buf (string_of_int (String.length part));
      Buffer.add_char buf ':';
      Buffer.add_string buf part;
      Buffer.add_char buf '|')
    parts;
  Agent_core_sha256.(digest_string (Buffer.contents buf) |> to_hex)

let is_volatile_digest_key = function
  | "duration_ms"
  | "timestamp"
  | "ts"
  | "ts_unix"
  | "recorded_at"
  | "updated_at"
  | "event_id"
  | "nonce" ->
      true
  | _ -> false

let rec canonicalize_json_for_digest (json : Yojson.Safe.t) : Yojson.Safe.t =
  match json with
  | `Null | `Bool _ | `Int _ | `Intlit _ | `String _ -> json
  | `Float f ->
      if not (Float.is_finite f) then `Null
      else if f = 0.0 then `Float 0.0
      else `Float f
  | `List items -> `List (List.map canonicalize_json_for_digest items)
  | `Assoc fields ->
      let kept =
        List.filter_map
          (fun (k, v) ->
            if is_volatile_digest_key k then None
            else Some (k, canonicalize_json_for_digest v))
          fields
        |> List.sort (fun (a, _) (b, _) -> String.compare a b)
      in
      `Assoc kept

let task_transition_revision_digest ~task_id ~action_tag
    ~(details : Yojson.Safe.t) : string =
  let canonical = Yojson.Safe.to_string (canonicalize_json_for_digest details) in
  action_tag ^ ":" ^ sha256_hex_parts [ task_id; action_tag; canonical ]

let task_created_action_tag = "created"

let task_created_revision_digest ~task_id =
  task_transition_revision_digest ~task_id ~action_tag:task_created_action_tag
    ~details:`Null
