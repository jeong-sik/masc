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

let recall (scope : Keeper_connector_names.scope) ~id =
  match scope, id with
  | Keeper_connector_names.Server, "100" -> Some "연구실"
  | Keeper_connector_names.Channel, "200" -> Some "general"
  | Keeper_connector_names.Role, "600" -> Some "ops"
  | ( ( Keeper_connector_names.Server | Keeper_connector_names.Channel
      | Keeper_connector_names.Role | Keeper_connector_names.Person )
    , _ ) -> None
;;

let read_json json =
  Context.message_of_json
    ~recall
    ~channel_id
    ~message_id
    ~bot_user_id:(Some bot_user_id)
    ~keeper_name:"sangsu"
    json
;;

let read ?referenced ?kind () = read_json (message ?kind ?referenced ())

let lines = function
  | Ok read -> Context.message_lines ~message_id read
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

(* The bot account posts for more than this Keeper, so the line does not claim
   the Keeper wrote it. *)
let test_reply_to_the_bot_account_does_not_claim_authorship () =
  match
    lines (read ~referenced:(referenced_by ~author_id:bot_user_id ~content:"네") ())
  with
  | header :: _ ->
    check string "bot account header"
      "[message_id 400000000000000001 replies to a message this bot account posted (it may \
       be yours, an operator's or another Keeper's), message_id 400000000000000000]"
      header
  | [] -> fail "expected a reply header"
;;

let test_every_line_break_keeps_the_quote_prefix () =
  let content = "a\r\nb\rc\xe2\x80\xa8d\xc2\x85e" in
  match
    lines (read ~referenced:(referenced_by ~author_id:"500000000000000005" ~content) ())
  with
  | _ :: quoted ->
    check (list string) "quoted lines"
      [ "> a"; "> b"; "> c"; "> d"; "> e"; "> [attached: plan.pdf]" ]
      quoted
  | [] -> fail "expected a reply"
;;

let test_a_reply_without_a_target_or_a_type () =
  let read_fields fields =
    read_json
      (`Assoc
          ([ "id", `String message_id; "channel_id", `String channel_id ] @ fields))
  in
  (match read_fields [ "type", `Int 19 ] with
   | Ok { Context.reply = Context.Reply_target_unnamed; _ } -> ()
   | Ok _ | Error _ -> fail "a reply without a reference has an unnamed target");
  match read_fields [] with
  | Error Context.Original_untyped -> ()
  | Ok _ | Error _ -> fail "a message without a type is not read as a plain message"
;;

let test_deleted_and_missing_targets_differ () =
  (match read ~referenced:`Null () with
   | Ok { Context.reply = Context.Reply_target_deleted _; _ } -> ()
   | Ok _ | Error _ -> fail "a null target was deleted");
  match read () with
  | Ok { Context.reply = Context.Reply_target_not_returned _; _ } -> ()
  | Ok _ | Error _ -> fail "an absent target is unknown, not deleted"
;;

let test_only_reply_messages_answer_something () =
  (* Type 6 is a pin notice; it also carries [message_reference]. *)
  match read ~kind:6 () with
  | Ok { Context.reply = Context.Not_a_reply; _ } -> ()
  | Ok _ | Error _ -> fail "a pin notice replies to nothing"
;;

let test_a_different_message_is_refused () =
  match
    Context.message_of_json
      ~recall
      ~channel_id
      ~message_id:"400000000000000002"
      ~bot_user_id:None
      ~keeper_name:"sangsu"
      (message ())
  with
  | Error Context.Original_mismatch -> ()
  | Ok _ | Error _ -> fail "another message must not be read as the original"
;;

let test_mentions_carry_their_ids () =
  let json =
    `Assoc
      [ "id", `String message_id
      ; "channel_id", `String channel_id
      ; "type", `Int 0
      ; ( "content"
        , `String
            ("<@500000000000000005> <@" ^ bot_user_id
             ^ "> <@&600> <#200> <#201> <@500000000000000005>") )
      ; ( "mentions"
        , `List
            [ `Assoc
                [ "id", `String "500000000000000005"; "global_name", `String "민수" ]
            ; `Assoc [ "id", `String bot_user_id; "username", `String "bot" ]
            ] )
      ]
  in
  check (list string) "mention line"
    [ "[message_id 400000000000000001 mentions: 민수 (user_id 500000000000000005), role \
       ops (role_id 600), #general (channel_id 200), channel_id 201]"
    ]
    (lines (read_json json))
;;

let test_location_names_thread_and_server () =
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
       ~message_id:(Some "400"));
  check (list (pair string string)) "direct message"
    [ "direct_message", "true"; "channel_id", "300" ]
    (Context.location
       ~recall
       ~guild_id:None
       ~channel_id:"300"
       ~channel_name:None
       ~parent_channel_id:None
       ~message_id:None)
;;

let () =
  run
    "discord turn context"
    [ ( "reply"
      , [ test_case "quoted line by line" `Quick test_reply_is_quoted_line_by_line
        ; test_case "reply to the bot account" `Quick
            test_reply_to_the_bot_account_does_not_claim_authorship
        ; test_case "every line break is quoted" `Quick
            test_every_line_break_keeps_the_quote_prefix
        ; test_case "no target or no type" `Quick test_a_reply_without_a_target_or_a_type
        ; test_case "deleted and missing" `Quick test_deleted_and_missing_targets_differ
        ; test_case "only reply messages" `Quick test_only_reply_messages_answer_something
        ; test_case "different message refused" `Quick test_a_different_message_is_refused
        ] )
    ; "mentions", [ test_case "ids kept" `Quick test_mentions_carry_their_ids ]
    ; ( "location"
      , [ test_case "thread and direct message" `Quick test_location_names_thread_and_server ] )
    ]
;;
