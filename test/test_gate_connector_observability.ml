(** Pins the connector outcome vocabulary that Slack and Discord share.

    These strings are metric label values, so changing one is a wire change
    for anything aggregating across connectors. Before
    {!Gate_connector_observability} existed the two modules each declared
    their own copy and [Slack_observability]'s docstring described itself as
    a mirror of Discord's — a mirror the compiler could not check.

    The [same_type_as_*] bindings below are the point of the module: they only
    compile while both connectors name the same constructor of the same type.
    A signature that re-declared the variants without the type equation would
    seal them and break these lines. *)

open Alcotest

module Shared = Gate_connector_observability
module Slack = Slack_observability
module Discord = Discord_observability

let same_type_as_slack : Shared.inbound_outcome = Slack.Reply_sent
let same_type_as_discord : Shared.inbound_outcome = Discord.Reply_sent
let ambient_shared : Shared.ambient_outcome = Slack.Ambient_recorded
let reply_shared : Shared.reply_outcome = Discord.Reply_send_ok
let route_shared : Shared.gateway_route = Slack.Triggered

let test_both_connectors_name_one_type () =
  check
    bool
    "Slack.Reply_sent and Discord.Reply_sent are the same value"
    true
    (same_type_as_slack = same_type_as_discord);
  check
    string
    "and the shared label function accepts either"
    (Discord.inbound_outcome_label same_type_as_slack)
    (Slack.inbound_outcome_label same_type_as_discord);
  check
    string
    "ambient label agrees across connectors"
    (Discord.ambient_outcome_label ambient_shared)
    (Slack.ambient_outcome_label ambient_shared);
  check
    string
    "reply label agrees across connectors"
    (Discord.reply_outcome_label reply_shared)
    (Slack.reply_outcome_label reply_shared);
  check
    string
    "route label agrees across connectors"
    (Discord.gateway_route_label route_shared)
    (Slack.gateway_route_label route_shared)
;;

(* The event vocabularies are deliberately not shared: the two platforms do
   not emit the same events. Pinning them here records that the split is a
   decision, not an oversight. *)
let test_event_vocabularies_stay_separate () =
  check
    string
    "both spell the one event they share the same way"
    (Discord.gateway_event_label Discord.Message_create)
    (Slack.gateway_event_label Slack.Message_create)
;;

let () =
  run
    "gate connector observability"
    [ ( "one vocabulary"
      , [ test_case
            "both connectors name one type"
            `Quick
            test_both_connectors_name_one_type
        ] )
    ; ( "per-connector"
      , [ test_case
            "event vocabularies stay separate"
            `Quick
            test_event_vocabularies_stay_separate
        ] )
    ]
;;
