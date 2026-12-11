open Alcotest
module Request = Gate_connector_binding_request
module Binding = Channel_gate_discord_binding

let discord = Channel_gate_discord_state.connector_id
let json = Yojson.Safe.from_string

let stance_text (stance : Binding.stance) =
  Printf.sprintf
    "trigger=%s unmentioned=%s"
    (match stance.trigger with
     | None -> "inherit"
     | Some policy -> Discord_gateway_state.trigger_policy_to_string policy)
    (Binding.unmentioned_to_string stance.unmentioned)
;;

let target_text target =
  Printf.sprintf "%s:%s" (Binding.target_kind target) (Binding.target_id target)
;;

let bind_text = function
  | Error message -> "error: " ^ message
  | Ok ({ target; keeper_name } : Request.bind) ->
    (match target with
     | Request.Shared_channel channel_id ->
       Printf.sprintf "shared %s -> %s" channel_id keeper_name
     | Request.Discord_row { target; stance } ->
       Printf.sprintf "%s -> %s (%s)" (target_text target) keeper_name (stance_text stance)
     | Request.Slack_direct_messages { team_id } ->
       Printf.sprintf "direct messages %s -> %s" team_id keeper_name)
;;

let unbind_text = function
  | Error message -> "error: " ^ message
  | Ok ({ subject; expected_keeper_name } : Request.unbind) ->
    let expected = Option.value ~default:"any owner" expected_keeper_name in
    (match subject with
     | Request.Shared_channel_id channel_id ->
       Printf.sprintf "shared %s (%s)" channel_id expected
     | Request.Discord_target target ->
       Printf.sprintf "%s (%s)" (target_text target) expected
     | Request.Slack_direct_messages_team team_id ->
       Printf.sprintf "direct messages %s (%s)" team_id expected)
;;

let bind ~connector body = bind_text (Request.parse_bind ~connector_id:connector (json body))
let unbind ~connector body = unbind_text (Request.parse_unbind ~connector_id:connector (json body))

let test_other_connectors_keep_the_channel_form () =
  check string "slack" "shared C1 -> luna"
    (bind ~connector:"slack" {|{"channel_id":" C1 ","keeper_name":"luna"}|});
  check string "no channel" "error: channel_id is required"
    (bind ~connector:"slack" {|{"keeper_name":"luna"}|});
  check string "blank channel" "error: channel_id is required"
    (bind ~connector:"slack" {|{"channel_id":"  ","keeper_name":"luna"}|});
  check string "no keeper" "error: keeper_name is required"
    (bind ~connector:"slack" {|{"channel_id":"C1"}|})
;;

let test_other_connectors_refuse_discord_fields () =
  List.iter
    (fun field ->
       check string field
         (Printf.sprintf "error: %s is not read by the telegram connector" field)
         (bind ~connector:"telegram"
            (Printf.sprintf {|{"channel_id":"C1","keeper_name":"luna","%s":"x"}|} field)))
    [ "target_kind"; "target_id"; "trigger"; "unmentioned" ];
  check string "unbind" "error: target_kind is not read by the telegram connector"
    (unbind ~connector:"telegram" {|{"channel_id":"C1","target_kind":"channel"}|})
;;

(* RFC a-slack-app-is-one-keepers-agent §3.1: Slack names a channel, or every
   direct message of one workspace by team id, and keeps no stance. *)
let test_slack_reads_a_kind_and_no_stance () =
  check string "direct messages" "direct messages T1 -> sol"
    (bind ~connector:"slack"
       {|{"target_kind":"direct_messages","target_id":" T1 ","keeper_name":"sol"}|});
  check string "channel by kind" "shared C2 -> sol"
    (bind ~connector:"slack" {|{"target_kind":"channel","target_id":"C2","keeper_name":"sol"}|});
  check string "no server" "error: target_kind must be channel or direct_messages"
    (bind ~connector:"slack" {|{"target_kind":"server","target_id":"G1","keeper_name":"sol"}|});
  check string "no stance" "error: unmentioned is not read by the slack connector"
    (bind ~connector:"slack"
       {|{"target_kind":"direct_messages","target_id":"T1","keeper_name":"sol","unmentioned":"wake"}|});
  check string "unbind direct messages" "direct messages T1 (sol)"
    (unbind ~connector:"slack"
       {|{"target_kind":"direct_messages","target_id":"T1","keeper_name":"sol"}|});
  check string "never both" "error: channel_id cannot be combined with target_kind"
    (unbind ~connector:"slack" {|{"channel_id":"C1","target_kind":"channel"}|})
;;

let test_discord_channel_form_keeps_the_default_stance () =
  check string "legacy body" "channel:C1 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord {|{"channel_id":"C1","keeper_name":"luna"}|});
  check string "kind and id" "channel:C1 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord
       {|{"target_kind":"channel","target_id":"C1","keeper_name":"luna"}|})
;;

let test_discord_server_row_with_a_stance () =
  check string "server" "server:G1 -> luna (trigger=mention_only unmentioned=ignore)"
    (bind ~connector:discord
       {|{"target_kind":"server","target_id":"G1","keeper_name":"luna","trigger":"mention_only","unmentioned":"ignore"}|});
  check string "channel with a trigger" "channel:C1 -> luna (trigger=all unmentioned=passive)"
    (bind ~connector:discord {|{"channel_id":"C1","keeper_name":"luna","trigger":"all"}|});
  check string "wake is asked for by name" "channel:C1 -> luna (trigger=inherit unmentioned=wake)"
    (bind ~connector:discord {|{"channel_id":"C1","keeper_name":"luna","unmentioned":"wake"}|});
  check string "passive by name" "server:G1 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord
       {|{"target_kind":"server","target_id":"G1","keeper_name":"luna","unmentioned":"passive"}|});
  check string "null and blank inherit" "server:G1 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord
       {|{"target_kind":"server","target_id":"G1","keeper_name":"luna","trigger":null,"unmentioned":" "}|})
;;

let test_discord_refuses_what_it_cannot_read () =
  let refused expected body =
    check string body ("error: " ^ expected) (bind ~connector:discord body)
  in
  refused "channel_id cannot be combined with target_kind"
    {|{"channel_id":"C1","target_kind":"server","target_id":"G1","keeper_name":"luna"}|};
  refused "target_kind is required with target_id"
    {|{"target_id":"G1","keeper_name":"luna"}|};
  refused "target_id is required" {|{"target_kind":"server","keeper_name":"luna"}|};
  refused "target_kind must be channel or server"
    {|{"target_kind":"guild","target_id":"G1","keeper_name":"luna"}|};
  refused "unmentioned must be ignore, passive or wake"
    {|{"channel_id":"C1","keeper_name":"luna","unmentioned":"silent"}|};
  refused "channel_id is required" {|{"keeper_name":"luna"}|};
  refused "keeper_name is required" {|{"channel_id":"C1"}|};
  refused "channel_id must be a string" {|{"channel_id":12,"keeper_name":"luna"}|};
  refused "body must be a JSON object" {|["C1"]|};
  match Request.parse_bind ~connector_id:discord (json {|{"channel_id":"C1","keeper_name":"luna","trigger":"sometimes"}|}) with
  | Error message ->
    check bool "trigger error names the field" true
      (String.length message > 8 && String.equal (String.sub message 0 8) "trigger:")
  | Ok _ -> fail "an unknown trigger must be refused"
;;

let test_unbind_forms () =
  check string "shared" "shared C1 (any owner)" (unbind ~connector:"slack" {|{"channel_id":"C1"}|});
  check string "shared owner" "shared C1 (luna)"
    (unbind ~connector:"slack" {|{"channel_id":"C1","keeper_name":"luna"}|});
  check string "discord legacy" "channel:C1 (any owner)"
    (unbind ~connector:discord {|{"channel_id":"C1"}|});
  check string "discord server owner" "server:G1 (luna)"
    (unbind ~connector:discord {|{"target_kind":"server","target_id":"G1","keeper_name":"luna"}|});
  check string "no stance on unbind" "error: trigger is not part of an unbind"
    (unbind ~connector:discord {|{"channel_id":"C1","trigger":"all"}|});
  check string "no target" "error: channel_id is required" (unbind ~connector:discord {|{}|})
;;

let () =
  run
    "gate_connector_binding_request"
    [ ( "bind"
      , [ test_case "other connectors keep the channel form" `Quick test_other_connectors_keep_the_channel_form
        ; test_case "other connectors refuse Discord fields" `Quick test_other_connectors_refuse_discord_fields
        ; test_case "Slack reads a kind and no stance" `Quick test_slack_reads_a_kind_and_no_stance
        ; test_case "Discord channel form keeps the default stance" `Quick test_discord_channel_form_keeps_the_default_stance
        ; test_case "Discord server row with a stance" `Quick test_discord_server_row_with_a_stance
        ; test_case "Discord refuses what it cannot read" `Quick test_discord_refuses_what_it_cannot_read
        ] )
    ; "unbind", [ test_case "forms" `Quick test_unbind_forms ]
    ]
;;
