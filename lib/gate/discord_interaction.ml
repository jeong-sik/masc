type t = {
  interaction_id : string;
  application_id : string;
  token : string;
  initial : Discord_question.initial;
  parent_channel_id : string option;
}

module Wire = Connector_choice.Wire
let ( let* ) = Option.bind

let parent_channel_id t = t.parent_channel_id

let receive ?(parent_of_channel = fun _ -> None) ~application_id ~bot_user_id payload =
  let* interaction_id = Wire.string "id" payload in
  let* token = Wire.string "token" payload in
  let* app = Wire.string "application_id" payload in
  let snowflake s = Result.is_ok (Discord_rest_client.snowflake_of_string s) in
  if not (String.equal app application_id && snowflake interaction_id && snowflake app) then None
  else
    let* initial = Discord_question.parse ~bot_user_id payload in
    let parent_channel_id =
      match initial with
      | Defer submission -> parent_of_channel submission.channel_id
      | Show_modal _ | Refuse -> None
    in
    Some { interaction_id; application_id; token; initial; parent_channel_id }
;;

let ephemeral text =
  `Assoc [ "content", `String text; "flags", `Int (1 lsl 6)
         ; "allowed_mentions", `Assoc [ "parse", `List [] ] ]
;;

let initial_body t =
  match t.initial with
  | Defer _ -> `Assoc [ "type", `Int 6 ]
  | Show_modal data -> `Assoc [ "type", `Int 9; "data", data ]
  | Refuse -> `Assoc [ "type", `Int 4; "data", ephemeral "이 질문에 답할 수 없습니다." ]
;;

type acknowledged =
  | Complete
  | Deferred of Discord_question.submission
  | Unconfirmed

(* The callback token authorizes only the interaction. No bot credentials
   or raw URL, provider errors or exception strings cross this boundary. *)
let post ~clock ~timeout_sec path json =
  let url = Discord_rest_client.api_base ^ path in
  let headers = [ "Content-Type", "application/json"; "User-Agent", Discord_rest_client.user_agent ] in
  Masc_http_client.post_sync ~clock ~timeout_sec ~url ~headers ~body:(Yojson.Safe.to_string json) ()
;;

let confirmed send body =
  match send body with
  | Ok (status, _) -> status >= 200 && status < 300
  | Error _ -> false
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> false
;;

(* Discord requires an initial response within three seconds. A duplicate
   or uncertain ACK is never permission to write an answer a second time. *)
let acknowledge_with ~send t =
  if not (confirmed send (initial_body t)) then Unconfirmed
  else
    match t.initial with
    | Defer submission -> Deferred submission
    | Show_modal _ | Refuse -> Complete
;;

let acknowledge ~clock t =
  let path = Printf.sprintf "/interactions/%s/%s/callback" t.interaction_id (Uri.pct_encode t.token) in
  acknowledge_with ~send:(post ~clock ~timeout_sec:3.0 path) t
;;

let notify ~clock t ~text =
  let path = Printf.sprintf "/webhooks/%s/%s" t.application_id (Uri.pct_encode t.token) in
  confirmed (post ~clock ~timeout_sec:Masc_http_client.default_request_timeout_sec path) (ephemeral text)
;;

module For_testing = struct
  let acknowledge = acknowledge_with
end
