module Laws = Keeper_fork_laws

type discord_binding = Exact | Parent | Server

type route =
  | Slack of { root : string; sender_team : string option }
  | Discord of { parent : string option; binding : discord_binding }

(* Every Slack conversation is a Keeper's own app's. Its rows carry the tag
   they and their hashes were written with, so they stay readable. A Slack
   row with any other tag does not decode: the store refuses it, naming the
   fork and its Keeper, and other Keepers' rows still read. *)
let slack_app_tag = "dedicated"

type address =
  { route : route
  ; workspace : string
  ; channel : string
  ; speaker : string
  ; receiver : string
  ; message : string
  }

type t =
  { address : address
  ; uid : string
  ; digest : Agent_core_sha256.t
  ; source : Yojson.Safe.t
  }

let ( let* ) = Result.bind
let text x = `String x
let option = function None -> `Null | Some x -> text x
let hash value = Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string value)))
let exact s = s <> "" && String.equal s (String.trim s) && not (String.contains s '\000')
let optional = function
  | `Null -> Ok None
  | `String id when exact id -> Ok (Some id)
  | _ -> Error "invalid optional conversation coordinate"
;;

let address ~route ~workspace ~channel ~speaker ~receiver ~message =
  let valid = match route with
    | Slack {root;sender_team;_} -> exact root && Option.for_all exact sender_team
    | Discord {parent;binding} ->
      (binding <> Parent || Option.is_some parent)
      && Option.for_all (fun p -> exact p && not (String.equal channel p)) parent in
  if valid && List.for_all exact [workspace;channel;speaker;receiver;message]
     && not (String.equal speaker receiver)
  then Ok {route;workspace;channel;speaker;receiver;message}
  else Error "invalid channel, author or receiving bot"
;;

let make address ~uid ~digest ~source =
  match source with
  | `Assoc (_::_) when exact uid -> Ok {address;uid;digest;source}
  | _ -> Error "missing conversation identity"
;;

let network a = match a.route with Slack _ -> "slack" | Discord _ -> "discord"

(* Slack timestamps identify a message within its channel. The event
   envelope and the app_mention copy intentionally name the same input. *)
let slack_prefix = "slack-msg-"
let discord_prefix = "discord-msg-"
let is_channel_operation id =
  String.starts_with ~prefix:slack_prefix id || String.starts_with ~prefix:discord_prefix id
;;

let legacy_slack_operation ~message = slack_prefix ^ message
let discord_operation ~message = discord_prefix ^ message

let slack_operation ~team ~channel ~message =
  slack_prefix ^ hash (`List [text team; text channel; text message])
;;

let slack_message_operation ~team ~channel ~message =
  match team with
  | Some team -> slack_operation ~team ~channel ~message
  | None -> legacy_slack_operation ~message
;;

let operation a = match a.route with
  | Slack _ -> slack_operation ~team:a.workspace ~channel:a.channel ~message:a.message
  | Discord _ -> discord_operation ~message:a.message
;;

let key a = match a.route with
  | Slack {root;_} -> Laws.SlackThread (a.workspace,a.channel,root)
  | Discord _ -> Laws.DiscordChannel (a.workspace,a.channel)
;;

let same_queue a b = Laws.same_conversation String.equal (key a) (key b)

let binding = function
  | Slack {root;sender_team} ->
    `List [text "slack"; text root; option sender_team; text slack_app_tag]
  | Discord {parent;binding} ->
    `List [text "discord"; option parent;
           text (match binding with Exact -> "exact" | Parent -> "parent" | Server -> "server")]
;;

let reader a =
  `List [binding a.route; text a.workspace; text a.channel; text a.speaker; text a.receiver]
;;

(* This value is an index. Confirm all coordinates again after lookup. *)
let audience d = hash (`List [reader d.address; text d.uid])

let to_json d =
  `List [reader d.address; text d.address.message; text d.uid;
         text (Agent_core_sha256.to_hex d.digest); d.source]
;;

let route_of_json = function
  | `List [`String "slack"; `String root; team; `String tag] when String.equal tag slack_app_tag ->
    let* sender_team = optional team in
    Ok (Slack {root;sender_team})
  | `List [`String "discord"; p; `String tag] ->
    let* parent = optional p in
    let* binding = match tag with
      | "exact" -> Ok Exact | "parent" -> Ok Parent | "server" -> Ok Server
      | _ -> Error "unknown Discord binding" in
    Ok (Discord {parent;binding})
  | _ -> Error "invalid conversation route"
;;

let of_json = function
  | `List [`List [encoded; `String workspace; `String channel; `String speaker; `String receiver];
           `String message; `String uid; `String digest; source] ->
    let* route = route_of_json encoded in
    let* target = address ~route ~workspace ~channel ~speaker ~receiver ~message in
    let* digest = Agent_core_sha256.of_hex digest
      |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> "invalid conversation digest") in
    make target ~uid ~digest ~source
  | _ -> Error "invalid conversation envelope"
;;

let receipt d ~answer ~posted =
  if not (exact posted) || String.equal posted d.address.message || String.trim answer = ""
  then Error "unconfirmed conversation reply"
  else
    let stamp = hash (`List [text "dialogue-v1";to_json d;text answer;text posted]) in
    Ok (Yojson.Safe.to_string (`List [text posted;text stamp]))
;;

let verified d ~answer raw =
  match Yojson.Safe.from_string raw with
  | `List [`String posted; `String _] ->
    (match receipt d ~answer ~posted with Ok expected -> String.equal expected raw | Error _ -> false)
  | _ | exception Yojson.Json_error _ -> false
;;
