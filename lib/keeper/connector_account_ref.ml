module Id = Discord_wire.Snowflake

type t = Discord_user of Id.t

let is_discord_snowflake = Id.is_valid

let discord_user user_id = Option.map (fun id -> Discord_user id) (Id.of_string user_id)

let matches_actor (Discord_user id) ~surface ~actor_id =
  match surface, actor_id with
  | Surface_ref.Discord _, Some user_id ->
    String.equal (Id.to_string id) user_id
  | (Surface_ref.Dashboard _ | Discord _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _), _ ->
    false

let discord_user_id (Discord_user id) = Id.to_string id

let kind (Discord_user (_ : Id.t)) = "discord_user"
let version (Discord_user (_ : Id.t)) = 1

let to_json (Discord_user id as account) : Yojson.Safe.t =
  `Assoc
    [ "kind", `String (kind account)
    ; "version", `Int (version account)
    ; "user_id", `String (Id.to_string id)
    ]

let of_json (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields, List.assoc_opt "version" fields with
     | Some (`String "discord_user"), Some (`Int 1) ->
       let open Result.Syntax in
       let* () =
         Json_decode_fields.object_members
           ~context:"connector account key"
           ~required:[ "kind"; "version"; "user_id" ]
           fields
       in
       (match List.assoc "user_id" fields with
        | `String user_id ->
          (match discord_user user_id with
           | Some account -> Ok (Some account)
           | None -> Error "invalid Discord account snowflake")
        | _ -> Error "invalid connector account key")
     | Some (`String kind), Some (`Int version)
       when kind <> "" && String.equal kind (String.trim kind) && version > 0 ->
       let names = List.map fst fields in
       if List.length names = List.length (List.sort_uniq String.compare names)
       then Ok None
       else Error "duplicate connector account key field"
     | _ -> Error "invalid connector account key")
  | _ -> Error "invalid connector account key"
