module Rest = Slack_rest_client

type thread_ts = Thread_ts of string

let is_digits text = text <> "" && String.for_all (fun c -> c >= '0' && c <= '9') text

let thread_ts_of_string raw =
  match String.split_on_char '.' raw with
  | [ seconds; micros ] when is_digits seconds && is_digits micros -> Ok (Thread_ts raw)
  | _ ->
    Error
      (Printf.sprintf
         "thread_ts %S is not a Slack message ts such as 1700000000.000100"
         raw)
;;

let thread_ts_to_string (Thread_ts raw) = raw

let error_code_of_rest_error (error : Rest.error) : Tool_args.error_code =
  match error with
  | Rest.Network _ -> Tool_args.External_service_unavailable
  | Rest.Http_status { code; _ } when code = Rest.http_too_many_requests ->
    Tool_args.Rate_limited
  | Rest.Http_status _ -> Tool_args.External_service_unavailable
  | Rest.Slack_api _ -> Tool_args.Precondition_failed
  | Rest.Other _ -> Tool_args.Internal_error
;;

let message_json (message : Rest.history_message) : Yojson.Safe.t =
  let optional name = function
    | Some value -> [ name, `String value ]
    | None -> []
  in
  `Assoc
    ([ "ts", `String message.Rest.ts ]
     @ optional "user_id" message.Rest.user_id
     @ optional "bot_id" message.Rest.bot_id
     @ optional "subtype" message.Rest.subtype
     @ optional "thread_ts" message.Rest.thread_ts
     (* As a person reads it in Slack, entities decoded and links as Markdown.
        A mention Slack labelled reads as [@label]; one without a label keeps
        its wire form, so the mentioned user's id stays readable. *)
     @ [ ( "text"
         , `String
             (Slack_wire_text.render ~user:(fun ~user_id:_ ~label -> label)
                message.Rest.text) ) ])
;;

let result_fields ~channel_id ~thread_ts (page : Rest.conversations_replies_ok)
  : (string * Yojson.Safe.t) list
  =
  [ "surface", `String "slack"
  ; "mode", `String "thread"
  ; "channel_id", `String channel_id
  ; "thread_ts", `String (thread_ts_to_string thread_ts)
  ; "data", `List (List.map message_json page.Rest.messages)
  ; "data_count", `Int (List.length page.Rest.messages)
  ; "has_more", `Bool page.Rest.has_more
  ; ( "next_cursor"
    , match page.Rest.next_cursor with
      | Some cursor -> `String cursor
      | None -> `Null )
  ]
;;
