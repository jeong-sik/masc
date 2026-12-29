type t = string Connector_laws.channel_choice

let name = "channel"
let prefix = name ^ ":"

let within_id_limit = function
  | Connector_laws.Every_channel -> true
  | Connector_laws.These_channels ids -> List.for_all Slack_identifier.within_limit ids

let of_value raw =
  if String.equal raw "any" then Ok Connector_laws.Every_channel
  else
    let module Ids = Set_util.StringSet in
    let rec parse seen rev = function
      | [] -> Ok (Connector_laws.These_channels (List.rev rev))
      | id :: _ when not (Slack_identifier.channel id) ->
          Error (Printf.sprintf "%S is not a channel id" id)
      | id :: _ when Ids.mem id seen ->
          Error (Printf.sprintf "duplicate channel %S" id)
      | id :: rest -> parse (Ids.add id seen) (id :: rev) rest
    in
    parse Ids.empty [] (String.split_on_char ',' raw)

let of_string raw =
  let n = String.length prefix in
  if not (String.starts_with ~prefix raw) then Error "choose channels for this cable"
  else
    let open Result.Syntax in
    let* choice = of_value (String.sub raw n (String.length raw - n)) in
    if within_id_limit choice then Ok choice
    else Error (Printf.sprintf "channel IDs may be at most %d bytes" Slack_identifier.max_length)

let to_string = function
  | Connector_laws.Every_channel -> prefix ^ "any"
  | Connector_laws.These_channels ids -> prefix ^ String.concat "," ids
