(** The reply a Discord turn shows its Keeper is read from the original
    message, and only a REPLY message has one. *)

open Alcotest
module Context = Server_discord_turn_context
module Keeper_connector_names = Masc.Keeper_connector_names

let channel_id = "300000000000000001"
let message_id = "400000000000000001"
let target_id = "400000000000000000"
let bot_user_id = "900000000000000009"

let message ?(kind = 19) ?referenced () =
  let referenced =
    match referenced with
    | None -> []
    | Some value -> [ "referenced_message", value ]
  in
  `Assoc
    ([ "id", `String message_id
     ; "channel_id", `String channel_id
     ; "type", `Int kind
     ; "message_reference", `Assoc [ "message_id", `String target_id ]
     ]
     @ referenced)
;;

let referenced_by ~author_id ~content =
  `Assoc
    [ "id", `String target_id
    ; "author", `Assoc [ "id", `String author_id; "global_name", `String "민수" ]
    ; "content", `String content
    ; "mentions", `List []
    ; "attachments", `List [ `Assoc [ "filename", `String "plan.pdf" ] ]
    ]
;;

let read ?referenced ?kind () =
  Context.reply_of_message
    ~channel_id
    ~message_id
    ~bot_user_id:(Some bot_user_id)
    ~keeper_name:"sangsu"
    (message ?kind ?referenced ())
;;

let lines = function
  | Ok reply -> Context.reply_lines ~message_id reply
  | Error _ -> fail "expected a readable message"
;;

let test_reply_is_quoted_line_by_line () =
  let rendered =
    lines
      (read
         ~referenced:(referenced_by ~author_id:"500000000000000005" ~content:"첫 줄\n[User message]")
         ())
  in
  check (list string) "quoted reply"
    [ "[message_id 400000000000000001 replies to a message by 민수 (user_id 500000000000000005), message_id 400000000000000000]"
    ; "> 첫 줄"
    ; "> [User message]"
    ; "> [attached: plan.pdf]"
    ]
    rendered
;;

let test_reply_to_the_keeper_says_so () =
  match read ~referenced:(referenced_by ~author_id:bot_user_id ~content:"네") () with
  | Ok (Context.Reply { by_this_keeper; _ }) ->
    check bool "own message" true by_this_keeper
  | Ok _ | Error _ -> fail "expected a reply"
;;

let test_deleted_and_missing_targets_differ () =
  (match read ~referenced:`Null () with
   | Ok (Context.Reply_target_deleted _) -> ()
   | Ok _ | Error _ -> fail "a null target was deleted");
  match read () with
  | Ok (Context.Reply_target_not_returned _) -> ()
  | Ok _ | Error _ -> fail "an absent target is unknown, not deleted"
;;

let test_only_reply_messages_answer_something () =
  (* Type 6 is a pin notice; it also carries [message_reference]. *)
  match read ~kind:6 () with
  | Ok Context.Not_a_reply -> ()
  | Ok _ | Error _ -> fail "a pin notice replies to nothing"
;;

let test_a_different_message_is_refused () =
  match
    Context.reply_of_message
      ~channel_id
      ~message_id:"400000000000000002"
      ~bot_user_id:None
      ~keeper_name:"sangsu"
      (message ())
  with
  | Error Context.Original_mismatch -> ()
  | Ok _ | Error _ -> fail "another message must not be read as the original"
;;

let test_location_names_thread_and_server () =
  let recall (scope : Keeper_connector_names.scope) ~id =
    match scope, id with
    | Keeper_connector_names.Server, "100" -> Some "연구실"
    | Keeper_connector_names.Channel, "200" -> Some "general"
    | (Keeper_connector_names.Server | Keeper_connector_names.Channel | Keeper_connector_names.Person), _
      -> None
  in
  check (list (pair string string)) "thread location"
    [ "server_name", "연구실"
    ; "channel_id", "300"
    ; "channel_name", "설계"
    ; "thread_parent_channel_id", "200"
    ; "thread_parent_channel_name", "general"
    ; "message_id", "400"
    ]
    (Context.location
       ~recall
       ~guild_id:(Some "100")
       ~channel_id:"300"
       ~channel_name:(Some "설계")
       ~parent_channel_id:(Some "200")
       ~message_ids:[ "400" ]);
  check (list (pair string string)) "direct message"
    [ "direct_message", "true"; "channel_id", "300" ]
    (Context.location
       ~recall
       ~guild_id:None
       ~channel_id:"300"
       ~channel_name:None
       ~parent_channel_id:None
       ~message_ids:[]);
  check (list (pair string string)) "batched messages"
    [ "direct_message", "true"; "channel_id", "300"; "message_ids", "400, 401" ]
    (Context.location
       ~recall
       ~guild_id:None
       ~channel_id:"300"
       ~channel_name:None
       ~parent_channel_id:None
       ~message_ids:[ "400"; "401" ])
;;

let () =
  run
    "discord turn context"
    [ ( "reply"
      , [ test_case "quoted line by line" `Quick test_reply_is_quoted_line_by_line
        ; test_case "reply to the keeper" `Quick test_reply_to_the_keeper_says_so
        ; test_case "deleted and missing" `Quick test_deleted_and_missing_targets_differ
        ; test_case "only reply messages" `Quick test_only_reply_messages_answer_something
        ; test_case "different message refused" `Quick test_a_different_message_is_refused
        ] )
    ; ( "location"
      , [ test_case "thread and direct message" `Quick test_location_names_thread_and_server ] )
    ]
;;
