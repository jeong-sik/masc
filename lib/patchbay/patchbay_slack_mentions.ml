type t = { channels : string list; members : string list; generation : string option }

let separator = ";slack_mention:"

let within_id_limit { channels; members; _ } =
  List.for_all Slack_identifier.within_limit channels
  && List.for_all Slack_identifier.within_limit members

let of_value raw =
  match String.split_on_char ':' raw with
  | [ channels; members ] ->
      (match Patchbay_channel_filter.of_value channels with
       | Error reason -> Error reason
       | Ok (Every_channel | These_channels []) ->
           Error "Slack guest mentions need specific channels"
       | Ok (These_channels channels) ->
           let members = String.split_on_char ',' members in
           if not (List.for_all Slack_identifier.member members) then
             Error "choose Slack member ids (U or W) for people and bot users"
           else
             let sorted = List.sort_uniq String.compare members in
             if List.compare_lengths members sorted <> 0 then
               Error "duplicate Slack member id"
             else
               Ok { channels = List.sort String.compare channels; members = sorted; generation = None })
  | _ -> Error "expected slack_mention:<channel ids>:<member ids>"

let to_value { channels; members; _ } =
  String.concat "," channels ^ ":" ^ String.concat "," members

let channels t = t.channels
let members t = t.members

let allows { channels; members; _ } ~channel_id ~user_id =
  Slack_identifier.within_limit channel_id && Slack_identifier.within_limit user_id
  && List.mem channel_id channels && List.mem user_id members

let generation t = t.generation
let selection t = { t with generation = None }

let restore_generation t value =
  Result.map (fun id -> { t with generation = Some id }) (Random_id.parse_uuid_v7 value)
