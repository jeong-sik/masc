module U = Connector_upload

let count_table =
  "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='upload_receipts'"

let ddl = {|
  CREATE TABLE IF NOT EXISTS upload_receipts (
    activity_id TEXT PRIMARY KEY REFERENCES activity(id) ON DELETE CASCADE,
    batches TEXT NOT NULL CHECK (batches <> '')
  ) STRICT;
|}

let insert = {|
  INSERT INTO upload_receipts(activity_id,batches)
  SELECT id,? FROM activity WHERE event_key=?
|}

let select_suffix ~present =
  if present then
    ",u.batches FROM activity LEFT JOIN upload_receipts u ON u.activity_id=activity.id WHERE activity.id=?"
  else ",NULL FROM activity WHERE id=?"

let state = function
  | Connector_laws.Unshared -> "not_sent"
  | Share_unknown -> "unconfirmed"
  | Shared _ -> "confirmed"

let batch ~count ~required status =
  let refs = match status with
    | Connector_laws.Shared (Some ids) ->
      [ "remote_ids", `List (List.map (fun id -> `String id) ids) ]
    | Shared None | Share_unknown | Unshared -> []
  in
  `Assoc (["count", `Int count; "required", `Bool required; "state", `String (state status)] @ refs)

let encode provider groups =
  match groups with
  | [] -> None
  | _ :: _ ->
    if List.for_all (fun (group : U.t) -> group.provider = provider) groups then
      let payload = List.map (fun (group : U.t) ->
        batch ~count:group.count ~required:group.required group.status) groups in
      Some (Yojson.Safe.to_string (`List payload))
    else None

let decode_batch provider = function
  | `Assoc fields ->
    let get key = List.assoc_opt key fields in
    let open Option.Syntax in
    let limit = match provider with
      | U.Slack -> Slack_rest_client.max_files_per_upload
      | U.Discord -> Discord_rest_client.max_files_per_message in
    let* count =
      match get "count" with
      | Some (`Int n) when n > 0 && n <= limit -> Some n
      | Some _ | None -> None
    in
    let* required = match get "required" with
      | Some (`Bool b) -> Some b
      | Some _ | None -> None in
    let* status =
      match get "state", get "remote_ids" with
      | Some (`String "not_sent"), None -> Some Connector_laws.Unshared
      | Some (`String "unconfirmed"), None -> Some Share_unknown
      | Some (`String "confirmed"), None -> Some (Shared None)
      | Some (`String "confirmed"), Some (`List ids) ->
        let rec strings acc = function
          | [] -> Some (List.rev acc)
          | `String id :: rest -> strings (id :: acc) rest
          | _ :: _ -> None in
        let* values = strings [] ids in
        let+ checked = U.checked_references provider ~count values in
        Connector_laws.Shared (Some checked)
      | (Some _ | None), _ -> None
    in
    Some (batch ~count ~required status)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let unreadable provider =
  let service = match provider with U.Slack -> "slack" | U.Discord -> "discord" in
  Log.Keeper.warn "external activity %s upload receipts could not be read" service;
  ["uploads_unreadable", `Bool true]
;;

let decode provider raw =
  let rec read acc = function
    | [] -> ["uploads", `List (List.rev acc)]
    | item :: rest ->
      (match decode_batch provider item with
       | Some value -> read (value :: acc) rest
       | None -> unreadable provider)
  in
  match Gate_rest_json.parse ~context:"upload_receipts" raw with
  | Error _ -> unreadable provider
  | Ok json ->
    match Gate_rest_json.to_yojson json with
    | `List (_ :: _ as groups) -> read [] groups
    | `List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> unreadable provider

let fields ~service ~kind column =
  let read provider = function
    | Sqlite3.Data.TEXT raw -> decode provider raw
    | NULL | NONE -> []
    | INT _ | FLOAT _ | BLOB _ -> unreadable provider
  in
  match service, kind with
  | "slack", ("reply" | "post") -> read U.Slack column
  | "discord", ("reply" | "post") -> read U.Discord column
  | _, _ -> []
