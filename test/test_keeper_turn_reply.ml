(** A turn's words have two readers. The person who asked gets them all; the
    next turn does not read words said after the answer was already delivered,
    or at a stop where the operation goes on. *)

module Reply = Masc.Keeper_turn_reply
module Outcome = Masc.Keeper_turn_outcome
module Metrics = Masc.Otel_metric_store

let completed = Runtime_agent.Completed { provider_turn_ordinal = 17 }

let yielded =
  Runtime_agent.Yielded_to_durable_stimulus { turns_used = 1; provider_turn_ordinal = 17 }
;;

let input_required question =
  Runtime_agent.InputRequired
    { turns_used = 2
    ; request =
        { Agent_core.Error.request_id = "wire-input-1"
        ; participant_name = Some "operator"
        ; question
        ; schema = None
        ; timeout_s = None
        ; created_at = 1_000.0
        }
    }
;;

let nothing_delivered = Masc.Keeper_tools_agent_core.Terminal_effect_open

let delivered =
  Masc.Keeper_tools_agent_core.Terminal_effect_completed
    (Masc.Keeper_tool_execution.Surface_post_completed Masc.Keeper_surface_post.To_dashboard)
;;

let reply ~text ~stop_reason effect_state =
  match Reply.of_run ~text ~stop_reason effect_state with
  | Ok reply -> reply
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
;;

let outcome =
  Alcotest.testable
    (fun fmt outcome -> Format.pp_print_string fmt (Outcome.to_label outcome))
    Outcome.equal
;;

let check_reply label ~text ~replayed ~expected (reply : Reply.t) =
  Alcotest.(check string) (label ^ ": the person reads") text reply.text;
  Alcotest.(check (option string)) (label ^ ": the next turn reads") replayed
    (Reply.replayed reply);
  Alcotest.check outcome (label ^ ": outcome") expected reply.outcome
;;

let test_both_readers_get_a_plain_answer () =
  let text = "    first line, indented\n    second line  \n\n" in
  reply ~text ~stop_reason:completed nothing_delivered
  |> check_reply "answer" ~text ~replayed:(Some text) ~expected:Outcome.Visible_reply;
  let question = "Which repository should I inspect?" in
  reply ~text:question ~stop_reason:(input_required question) nothing_delivered
  |> check_reply "question" ~text:question ~replayed:(Some question)
       ~expected:Outcome.Visible_reply
;;

let test_a_blank_answer_reaches_neither () =
  reply ~text:"  \n" ~stop_reason:completed nothing_delivered
  |> check_reply "blank" ~text:"" ~replayed:None ~expected:Outcome.No_visible_reply
;;

(* The model stops at [Completed] here like any other answer. Only the effect
   says the reader already has the message. *)
let test_words_after_a_delivery_are_not_replayed () =
  let text = "The approved connector post already went out." in
  reply ~text ~stop_reason:completed delivered
  |> check_reply "delivered" ~text ~replayed:None ~expected:Outcome.Terminal_effect_settled
;;

let test_words_at_a_stop_that_goes_on_are_not_replayed () =
  reply ~text:"Still working." ~stop_reason:yielded nothing_delivered
  |> check_reply "going on" ~text:"" ~replayed:None ~expected:Outcome.Continuation_checkpoint
;;

let test_only_withheld_replies_are_counted () =
  let keeper_name = "turn-reply-count" in
  let counted reason =
    Metrics.metric_value_or_zero
      Keeper_metrics.(to_string WireCaptureResponseSuppressed)
      ~labels:[ "keeper", keeper_name; "reason", reason ]
      ()
  in
  let check label ~goes_on ~settled reply =
    let goes_on_before = counted "control_checkpoint" in
    let settled_before = counted "terminal_effect_settled" in
    Reply.count_withheld ~keeper_name reply;
    Alcotest.(check (float 0.0001)) (label ^ ": goes on") goes_on
      (counted "control_checkpoint" -. goes_on_before);
    Alcotest.(check (float 0.0001)) (label ^ ": delivered") settled
      (counted "terminal_effect_settled" -. settled_before)
  in
  check "answer" ~goes_on:0.0 ~settled:0.0
    (reply ~text:"Done." ~stop_reason:completed nothing_delivered);
  check "stop" ~goes_on:1.0 ~settled:0.0 (reply ~text:"" ~stop_reason:yielded delivered);
  check "delivery" ~goes_on:0.0 ~settled:1.0
    (reply ~text:"Sent." ~stop_reason:completed delivered)
;;

let () =
  Alcotest.run
    "keeper_turn_reply"
    [ ( "readers"
      , [ Alcotest.test_case "both get a plain answer" `Quick
            test_both_readers_get_a_plain_answer
        ; Alcotest.test_case "neither gets a blank answer" `Quick
            test_a_blank_answer_reaches_neither
        ; Alcotest.test_case "words after a delivery are not replayed" `Quick
            test_words_after_a_delivery_are_not_replayed
        ; Alcotest.test_case "words at a stop that goes on are not replayed" `Quick
            test_words_at_a_stop_that_goes_on_are_not_replayed
        ] )
    ; ( "count"
      , [ Alcotest.test_case "only withheld replies are counted" `Quick
            test_only_withheld_replies_are_counted
        ] )
    ]
;;
