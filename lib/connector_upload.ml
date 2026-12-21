module Laws = Connector_laws

type provider = Slack | Discord
type t =
  { provider : provider
  ; required : bool
  ; count : int
  ; status : string list option Laws.upload_status }

let checked_references provider ~count ids =
  match provider, ids with
  | _, [] -> None
  | Slack, _ :: _ ->
    let valid id = Result.is_ok (Authz_types.Slack_file_id.of_string id) in
    if List.length ids = count && List.for_all valid ids
       && List.length (List.sort_uniq String.compare ids) = count
    then Some ids
    else None
  | Discord, [id] when Discord_wire.Snowflake.is_valid id -> Some ids
  | Discord, (_ :: _ :: _ | [_]) -> None

let slack ~required ~files:(_, rest) result =
  let count = 1 + List.length rest in
  let status =
    match result with
    | Ok ids -> Laws.Shared (checked_references Slack ~count ids)
    | Error (Slack_rest_client.Staging_failed _) -> Laws.Unshared
    | Error (Sharing_failed error) ->
      (match Slack_rest_client.send_effect error with
       | Not_sent | Refused _ -> Laws.Unshared
       | Maybe_sent -> Laws.Share_unknown)
  in
  { provider = Slack; required; count; status }

let discord_group ~required ~count outcome =
  let status =
    match outcome with
    | Laws.Shared id -> Laws.Shared (checked_references Discord ~count [id])
    | Unshared -> Laws.Unshared
    | Share_unknown -> Laws.Share_unknown
  in
  { provider = Discord; required; count; status }

let discord ~required ~files:(_, rest) result =
  discord_group ~required ~count:(1 + List.length rest)
    (Discord_rest_client.post_status result)

let discord_reports ~required ~files status =
  match files with
  | [] -> []
  | _ :: rest -> [discord_group ~required ~count:(1 + List.length rest) status]

let refused provider ~required =
  { provider; required; count = 1; status = Laws.Unshared }

let interrupted provider ~required ~files:(_, rest) ~in_flight =
  { provider; required; count = 1 + List.length rest
  ; status = Laws.interrupted_upload in_flight }

(* Local resolution checked the content type, size and deduplication.
   Masking can change the labels but cannot split a Slack request. *)
let unprepared_slack ~required ~count =
  let rec collect groups remaining =
    if remaining <= 0 then List.rev groups
    else
      let count = min remaining Slack_rest_client.max_files_per_upload in
      let group = { provider = Slack; required; count; status = Laws.interrupted_upload false } in
      collect (group :: groups) (remaining - count)
  in
  collect [] count

let record prior t = Laws.record_upload t.required prior t.status
let before_post provider ~files =
  match files with
  | [] -> []
  | first :: rest ->
    [interrupted provider ~required:true ~files:(first, rest) ~in_flight:false]

let record_visibility prior t = Laws.record_upload_visibility prior t.status
