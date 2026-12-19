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

let equal left right =
  match (left, right) with
  | Triggered_by a, Triggered_by b -> String.equal a b
  | Not_triggered, Not_triggered -> true
  | Triggered_by _, Not_triggered | Not_triggered, Triggered_by _ -> false

let triggered_by_kind = "triggered_by"
let not_triggered_kind = "not_triggered"

let to_yojson = function
  | Triggered_by user_id ->
      `Assoc [ ("kind", `String triggered_by_kind); ("user_id", `String user_id) ]
  | Not_triggered -> `Assoc [ ("kind", `String not_triggered_kind) ]

let of_yojson json =
  let unknown =
    Error "discord_origin: expected {kind: triggered_by, user_id} or {kind: not_triggered}"
  in
  match json with
  | `Assoc fields -> (
      match (List.assoc_opt "kind" fields, List.assoc_opt "user_id" fields) with
      | Some (`String kind), Some (`String user_id) when String.equal kind triggered_by_kind ->
          if String.trim user_id = "" then Error "discord_origin: user_id is blank"
          else Ok (Triggered_by user_id)
      | Some (`String kind), None when String.equal kind not_triggered_kind -> Ok Not_triggered
      | (Some _ | None), (Some _ | None) -> unknown)
  | _ -> Error "discord_origin: expected an object"
