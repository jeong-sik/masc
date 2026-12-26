type t = string Connector_laws.channel_choice

let name = "channel"
let prefix = name ^ ":"

(* A Slack channel's id: [C] for a channel, [G] for an older private one. A DM
   ([D]) is not a channel, and no event of [out.owner_mention] comes from one. *)
let valid_channel_id id =
  String.length id >= 2
  && (Char.equal id.[0] 'C' || Char.equal id.[0] 'G')
  && String.for_all (function 'A' .. 'Z' | '0' .. '9' -> true | _ -> false) id

let of_value raw =
  if String.equal raw "any" then Ok Connector_laws.Every_channel
  else
    let rec parse seen = function
      | [] -> Ok (Connector_laws.These_channels (List.rev seen))
      | id :: _ when not (valid_channel_id id) ->
          Error (Printf.sprintf "%S is not a channel id" id)
      | id :: _ when List.exists (String.equal id) seen ->
          Error (Printf.sprintf "duplicate channel %S" id)
      | id :: rest -> parse (id :: seen) rest
    in
    parse [] (String.split_on_char ',' raw)

let of_string raw =
  let n = String.length prefix in
  if String.starts_with ~prefix raw then
    of_value (String.sub raw n (String.length raw - n))
  else Error "choose channels for this cable"

let to_string = function
  | Connector_laws.Every_channel -> prefix ^ "any"
  | Connector_laws.These_channels ids -> prefix ^ String.concat "," ids
