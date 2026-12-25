type t =
  | Triggered_by of string
  | Not_triggered

let of_turn ~(turn_kind : Turn_record.turn_kind) = function
  | Some (Keeper_continuation_channel.Discord { user_id; _ }) -> (
      match turn_kind with
      | Turn_record.Direct -> Some (Triggered_by user_id)
      | Turn_record.Autonomous -> Some Not_triggered)
  | Some
      ( Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Slack _
      | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ )
  | None ->
      None

let kind_field = "kind"
let user_id_field = "user_id"
let triggered_by_kind = "triggered_by"
let not_triggered_kind = "not_triggered"

let to_yojson = function
  | Triggered_by user_id ->
      `Assoc [ (kind_field, `String triggered_by_kind); (user_id_field, `String user_id) ]
  | Not_triggered -> `Assoc [ (kind_field, `String not_triggered_kind) ]

let of_yojson json =
  let unknown =
    Error
      (Printf.sprintf "discord_origin: expected {%s: %s, %s} or {%s: %s}" kind_field
         triggered_by_kind user_id_field kind_field not_triggered_kind)
  in
  let open Result.Syntax in
  match json with
  | `Assoc fields -> (
      let exact required =
        Json_decode_fields.object_members ~context:"discord_origin" ~required fields
      in
      match List.assoc_opt kind_field fields with
      | Some (`String kind) when String.equal kind triggered_by_kind -> (
          let* () = exact [ kind_field; user_id_field ] in
          match List.assoc user_id_field fields with
          | `String user_id when String.trim user_id <> "" -> Ok (Triggered_by user_id)
          | _ -> Error (Printf.sprintf "discord_origin: %s must be a non-blank string" user_id_field))
      | Some (`String kind) when String.equal kind not_triggered_kind ->
          let+ () = exact [ kind_field ] in
          Not_triggered
      | Some _ | None -> unknown)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "discord_origin: expected an object"
