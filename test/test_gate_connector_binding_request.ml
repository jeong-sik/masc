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
       Printf.sprintf "%s -> %s (%s)" (target_text target) keeper_name (stance_text stance))
;;

let unbind_text = function
  | Error message -> "error: " ^ message
  | Ok ({ subject; expected_keeper_name } : Request.unbind) ->
    let expected = Option.value ~default:"any owner" expected_keeper_name in
    (match subject with
     | Request.Shared_channel_id channel_id ->
       Printf.sprintf "shared %s (%s)" channel_id expected
     | Request.Discord_target target ->
       Printf.sprintf "%s (%s)" (target_text target) expected)
;;

let bind ~connector body = bind_text (Request.parse_bind ~connector_id:connector (json body))
let unbind ~connector body = unbind_text (Request.parse_unbind ~connector_id:connector (json body))

let test_other_connectors_keep_the_channel_form () =
  check string "telegram" "shared C1 -> luna"
    (bind ~connector:"telegram" {|{"channel_id":" C1 ","keeper_name":"luna"}|});
  check string "no channel" "error: channel_id is required"
    (bind ~connector:"telegram" {|{"keeper_name":"luna"}|});
  check string "blank channel" "error: channel_id is required"
    (bind ~connector:"telegram" {|{"channel_id":"  ","keeper_name":"luna"}|});
  check string "no keeper" "error: keeper_name is required"
    (bind ~connector:"telegram" {|{"channel_id":"C1"}|})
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

let test_discord_channel_form_keeps_the_default_stance () =
  check string "legacy body" "channel:1001 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord {|{"channel_id":"1001","keeper_name":"luna"}|});
  check string "kind and id" "channel:1001 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord
       {|{"target_kind":"channel","target_id":"1001","keeper_name":"luna"}|})
;;

let test_discord_server_row_with_a_stance () =
  check string "server" "server:2001 -> luna (trigger=mention_only unmentioned=ignore)"
    (bind ~connector:discord
       {|{"target_kind":"server","target_id":"2001","keeper_name":"luna","trigger":"mention_only","unmentioned":"ignore"}|});
  check string "channel with a trigger" "channel:1001 -> luna (trigger=all unmentioned=passive)"
    (bind ~connector:discord {|{"channel_id":"1001","keeper_name":"luna","trigger":"all"}|});
  check string "wake is asked for by name" "channel:1001 -> luna (trigger=inherit unmentioned=wake)"
    (bind ~connector:discord {|{"channel_id":"1001","keeper_name":"luna","unmentioned":"wake"}|});
  check string "passive by name" "server:2001 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord
       {|{"target_kind":"server","target_id":"2001","keeper_name":"luna","unmentioned":"passive"}|});
  check string "null and blank inherit" "server:2001 -> luna (trigger=inherit unmentioned=passive)"
    (bind ~connector:discord
       {|{"target_kind":"server","target_id":"2001","keeper_name":"luna","trigger":null,"unmentioned":" "}|})
;;

let test_discord_refuses_what_it_cannot_read () =
  let refused expected body =
    check string body ("error: " ^ expected) (bind ~connector:discord body)
  in
  refused "channel_id cannot be combined with target_kind"
    {|{"channel_id":"1001","target_kind":"server","target_id":"2001","keeper_name":"luna"}|};
  refused "target_kind is required with target_id"
    {|{"target_id":"2001","keeper_name":"luna"}|};
  refused "target_id is required" {|{"target_kind":"server","keeper_name":"luna"}|};
  refused "target_kind must be channel or server"
    {|{"target_kind":"guild","target_id":"2001","keeper_name":"luna"}|};
  refused "unmentioned must be ignore, passive or wake"
    {|{"channel_id":"1001","keeper_name":"luna","unmentioned":"silent"}|};
  refused "channel_id is required" {|{"keeper_name":"luna"}|};
  refused "keeper_name is required" {|{"channel_id":"1001"}|};
  refused "channel_id must be a string" {|{"channel_id":12,"keeper_name":"luna"}|};
  refused "body must be a JSON object" {|["1001"]|};
  match Request.parse_bind ~connector_id:discord (json {|{"channel_id":"1001","keeper_name":"luna","trigger":"sometimes"}|}) with
  | Error message ->
    check bool "trigger error names the field" true
      (String.length message > 8 && String.equal (String.sub message 0 8) "trigger:")
  | Ok _ -> fail "an unknown trigger must be refused"
;;

let test_discord_bind_checks_snowflakes () =
  let rejected body =
    check bool (Yojson.Safe.to_string body) true
      (Result.is_error (Request.parse_bind ~connector_id:discord body))
  in
  let body fields = `Assoc (("keeper_name", `String "luna") :: fields) in
  List.iter
    (fun id ->
      rejected (body [ "channel_id", `String id ]);
      List.iter
        (fun kind ->
          rejected (body [ "target_kind", `String kind; "target_id", `String id ]))
        [ "channel"; "server" ];
      rejected (body [ "channel_id", `String "1001"; "trigger", `String ("user_only:" ^ id) ]))
    [ "0"; "001"; "C1"; "-1"; "18446744073709551616" ];
  check string "maximum unsigned ID is exact"
    "channel:18446744073709551615 -> luna (trigger=user_only:18446744073709551615 unmentioned=passive)"
    (bind ~connector:discord
       {|{"channel_id":" 18446744073709551615 ","keeper_name":"luna","trigger":"user_only:18446744073709551615"}|})
;;

let test_persisted_change () =
  let body = json
    {|{"target_kind":"server","target_id":"2001","keeper_name":"luna","trigger":"all","unmentioned":"wake"}|} in
  let request = match Request.parse_bind ~connector_id:discord body with
    | Error detail -> fail detail
    | Ok request -> request
  in
  let status = `Assoc [ "binding_store_read_ok", `Bool false ] in
  let reply = Request.with_committed_change ~connector_id:discord (Bind request) status in
  let field key = Yojson.Safe.Util.(member key (member "binding_change" reply)) in
  check bool "a committed Discord stance is independent of the subsequent read" true
    (field "target_kind" = `String "server" && field "target_id" = `String "2001"
     && field "unmentioned" = `String "wake" && field "trigger" = `String "all"
     && Yojson.Safe.Util.member "binding_store_read_ok" reply = `Bool false)
;;

let test_unbind_forms () =
  List.iter (fun connector_id ->
    List.iter (fun body ->
      check bool "an invalid selector is never an unguarded removal" true
        (Result.is_error (Request.parse_unbind ~connector_id (json body))))
      [ {|{"channel_id":"C1","keeper_name":null}|}
      ; {|{"channel_id":"C1","keeper_name":" "}|}
      ; {|{"channel_id":"C1","keeper":"luna"}|}
      ; {|{"channel_id":"C1","channel_id":"C2"}|}
      ; {|{"channel_id":"C1","keeper_name":"luna","keeper_name":null}|}
      ; {|{"channel_id":"C1","target_kind":null,"target_id":null}|} ])
    [ "telegram"; discord ];
  check string "shared" "shared C1 (any owner)" (unbind ~connector:"telegram" {|{"channel_id":"C1"}|});
  check string "shared owner" "shared C1 (luna)"
    (unbind ~connector:"telegram" {|{"channel_id":"C1","keeper_name":"luna"}|});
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
      , [ test_case "committed stance and later read" `Quick test_persisted_change
        ; test_case "other connectors keep the channel form" `Quick test_other_connectors_keep_the_channel_form
        ; test_case "other connectors refuse Discord fields" `Quick test_other_connectors_refuse_discord_fields
        ; test_case "Discord channel form keeps the default stance" `Quick test_discord_channel_form_keeps_the_default_stance
        ; test_case "Discord server row with a stance" `Quick test_discord_server_row_with_a_stance
        ; test_case "Discord refuses what it cannot read" `Quick test_discord_refuses_what_it_cannot_read
        ; test_case "Discord checks target and trigger snowflakes" `Quick test_discord_bind_checks_snowflakes
        ] )
    ; "unbind", [ test_case "forms" `Quick test_unbind_forms ]
    ]
;;
