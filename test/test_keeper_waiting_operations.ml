(* A turn sees eligible chat work through the carrier its provider actually
   retains. Queue observations never take a message out of the owner store. *)

open Masc

module Waiting = Masc.Keeper_waiting_operations

let waiting queued = Waiting.Waiting { queued }

let equal_waiting left right =
  match left, right with
  | Waiting.Not_waiting, Waiting.Not_waiting -> true
  | Waiting.Waiting { queued = left }, Waiting.Waiting { queued = right } -> Int.equal left right
  | Waiting.Not_waiting, Waiting.Waiting _ | Waiting.Waiting _, Waiting.Not_waiting -> false
;;

let pp_waiting formatter = function
  | Waiting.Not_waiting -> Format.pp_print_string formatter "Not_waiting"
  | Waiting.Waiting { queued } -> Format.fprintf formatter "Waiting %d" queued
;;

let waiting_testable = Alcotest.testable pp_waiting equal_waiting
let projected = Alcotest.result waiting_testable Alcotest.string

let projection ?(store_unavailable = false) ?(has_claimable_queued = true) queued_count =
  Waiting.waiting_of_projection ~store_unavailable ~queued_count ~has_claimable_queued
;;

let check_error label = function
  | Ok _ -> Alcotest.fail (label ^ ": expected an error")
  | Error _ -> ()
;;

let test_a_ready_request_is_waiting_for_the_turn () =
  Alcotest.check projected "three queued, one ready" (Ok (waiting 3)) (projection 3)
;;

let test_requests_that_wait_for_something_else_do_not_wait_for_the_turn () =
  Alcotest.check
    projected
    "all queued ones wait for a gate or a retry time"
    (Ok Waiting.Not_waiting)
    (projection ~has_claimable_queued:false 2)
;;

let test_an_empty_queue_is_not_waiting () =
  Alcotest.check
    projected
    "nothing queued"
    (Ok Waiting.Not_waiting)
    (projection ~has_claimable_queued:false 0)
;;

let test_an_unavailable_store_is_an_error_whatever_its_counts_say () =
  check_error "counts of the last good read" (projection ~store_unavailable:true 3);
  check_error "an empty last read" (projection ~store_unavailable:true ~has_claimable_queued:false 0)
;;

let test_a_projection_that_disagrees_with_itself_is_an_error () =
  check_error "negative count" (projection (-1));
  check_error "ready request in an empty queue" (projection ~has_claimable_queued:true 0)
;;

let test_nothing_waiting_renders_nothing () =
  Alcotest.(check (option string)) "no block" None (Waiting.render Waiting.Not_waiting)
;;

let test_the_block_gives_the_count () =
  List.iter
    (fun queued ->
       match Waiting.render (waiting queued) with
       | None -> Alcotest.fail "a waiting request renders a block"
       | Some text ->
         Alcotest.(check bool)
           (Printf.sprintf "%d queued is in the text" queued)
           true
           (Astring.String.is_infix ~affix:(Printf.sprintf "%d chat request" queued) text))
    [ 1; 17 ]
;;

let told = Alcotest.option waiting_testable

let test_a_count_is_told_once_after_the_model_answered () =
  let tracker = Waiting.create_tracker () in
  Alcotest.check told "round 1" (Some (waiting 2)) (Waiting.next tracker (waiting 2));
  Waiting.confirm tracker;
  Alcotest.check told "round 2 has nothing new" None (Waiting.next tracker (waiting 2))
;;

let test_a_higher_count_is_told_again () =
  let tracker = Waiting.create_tracker () in
  ignore (Waiting.next tracker (waiting 1));
  Waiting.confirm tracker;
  Alcotest.check told "a second request queued" (Some (waiting 3)) (Waiting.next tracker (waiting 3));
  Waiting.confirm tracker;
  Alcotest.check told "and stops once an answer confirmed it" None (Waiting.next tracker (waiting 3))
;;

let test_a_request_that_failed_tells_its_count_again () =
  let tracker = Waiting.create_tracker () in
  Alcotest.check told "round 1" (Some (waiting 2)) (Waiting.next tracker (waiting 2));
  (* No [confirm]: the request failed before the model answered it. *)
  Alcotest.check told "the next request tells it again" (Some (waiting 2)) (Waiting.next tracker (waiting 2))
;;

let test_a_count_that_fell_makes_a_later_rise_news () =
  let tracker = Waiting.create_tracker () in
  ignore (Waiting.next tracker (waiting 3));
  Waiting.confirm tracker;
  Alcotest.check told "fell to one" None (Waiting.next tracker (waiting 1));
  Alcotest.check told "rose to two" (Some (waiting 2)) (Waiting.next tracker (waiting 2));
  Waiting.confirm tracker;
  Alcotest.check told "emptied" None (Waiting.next tracker Waiting.Not_waiting);
  Alcotest.check told "rose to one again" (Some (waiting 1)) (Waiting.next tracker (waiting 1))
;;

let test_an_answer_does_not_confirm_a_count_the_queue_no_longer_holds () =
  let tracker = Waiting.create_tracker () in
  Alcotest.check told "round 1" (Some (waiting 2)) (Waiting.next tracker (waiting 2));
  (* The request that carried the count failed, and the queue emptied before
     the retry. The answer that follows carried no count. *)
  Alcotest.check told "emptied" None (Waiting.next tracker Waiting.Not_waiting);
  Waiting.confirm tracker;
  Alcotest.check told "a new request is news" (Some (waiting 2)) (Waiting.next tracker (waiting 2))
;;

let test_an_answer_with_nothing_asked_confirms_nothing () =
  let tracker = Waiting.create_tracker () in
  Waiting.confirm tracker;
  Alcotest.check told "the first count is news" (Some (waiting 1)) (Waiting.next tracker (waiting 1))
;;

let unexpected reason = Alcotest.fail ("unexpected: " ^ reason)

let test_an_unreadable_queue_gives_no_block_and_forgets_no_count () =
  let tracker = Waiting.create_tracker () in
  let reasons = ref [] in
  let block read =
    Waiting.block tracker ~checkpoint_owner:Runtime_execution.Masc_agent_core
      ~request_only_context:false ~read ~on_unavailable:(fun reason -> reasons := reason :: !reasons)
  in
  (match block (fun () -> Ok (waiting 2)) with
   | None -> Alcotest.fail "round 1 tells the count"
   | Some _ -> ());
  Waiting.confirm tracker;
  Alcotest.(check (option string)) "unreadable" None (block (fun () -> Error "owner unavailable"));
  Alcotest.(check (list string)) "the reason is reported" [ "owner unavailable" ] !reasons;
  Alcotest.(check (option string)) "the count is still known" None (block (fun () -> Ok (waiting 2)));
  Alcotest.(check (list string)) "no further reason" [ "owner unavailable" ] !reasons
;;

let test_an_unreadable_first_round_tells_the_count_on_the_next () =
  let tracker = Waiting.create_tracker () in
  Alcotest.(check (option string))
    "unreadable"
    None
    (Waiting.block tracker ~checkpoint_owner:Runtime_execution.Masc_agent_core
      ~request_only_context:false ~read:(fun () -> Error "owner unavailable") ~on_unavailable:ignore);
  match Waiting.block tracker ~checkpoint_owner:Runtime_execution.Masc_agent_core
      ~request_only_context:false ~read:(fun () -> Ok (waiting 2)) ~on_unavailable:unexpected with
  | None -> Alcotest.fail "the next readable round tells the count"
  | Some _ -> ()
;;

let test_request_carriers () =
  let system =
    match Keeper_turn_system.issue ~held:None ~lane:Keeper_turn_system.Without_basis
        ~render:(fun _ -> "base") ~current:[] ~status:World_constitution_store.Resolved
        ~at:{ World_constitution_store.end_offset = 0; digest = "" }
        ~articles_at:(fun _ -> Ok None) with
    | Ok (system, _) -> system
    | Error () -> Alcotest.fail "unexpected ledger read"
  in
  let tracker = Waiting.create_tracker () in
  let previous = ref None in
  let round ~request_only_context ~queued ~ready =
    let post_tool_round = Option.is_some !previous in
    let checkpoint_owner = Runtime_execution.Masc_agent_core in
    let block =
      Keeper_run_tools_hooks.request_readings tracker ~checkpoint_owner ~usage_line:None
        ~request_only_context ~post_tool_round
        ~arrived:(fun () ->
          if not post_tool_round then Alcotest.fail "the first intake already read events";
          None)
        ~read:(fun () -> projection ~has_claimable_queued:ready queued)
        ~on_unavailable:unexpected
    in
    let request =
      Keeper_run_prompt.request_context ~skill_catalog:None ~checkpoint_owner ~system ~post_tool_round
        ~previous_assembly:!previous ~dynamic_context_partition:None
        ~existing_extra_system_context:None ~memory_block:None
        ~blocks:block
    in
    previous := Some request.assembly;
    Waiting.confirm tracker;
    Alcotest.(check bool) "a count introduces no outside writer" true
      (List.is_empty request.input_writers);
    Alcotest.(check (option string)) "no message body is exposed" None request.extra_outside_context;
    request.extra_system_context
  in
  let check_notice label expected observed =
    Alcotest.(check (option string)) label (Waiting.render expected) observed
  in
  let fresh = round ~request_only_context:true in
  check_notice "already queued when this turn begins" (waiting 17) (fresh ~queued:17 ~ready:true);
  check_notice "the new request cannot read the last request's tail"
    (waiting 17) (fresh ~queued:17 ~ready:true);
  check_notice "a decrease replaces the previous reading" (waiting 3) (fresh ~queued:3 ~ready:true);
  check_notice "gated work cannot start even if we release the slot"
    Waiting.Not_waiting (fresh ~queued:3 ~ready:false);
  let retained = round ~request_only_context:false in
  check_notice "failover to a retained carrier" (waiting 3) (retained ~queued:3 ~ready:true);
  check_notice "no duplicate in retained history" Waiting.Not_waiting (retained ~queued:3 ~ready:true);
  check_notice "nothing is left behind" Waiting.Not_waiting (fresh ~queued:0 ~ready:false);
  let blocks =
    Keeper_run_tools_hooks.request_readings tracker ~usage_line:None
      ~checkpoint_owner:Runtime_execution.Masc_agent_core ~request_only_context:true
      ~post_tool_round:true ~arrived:(fun () -> Some "arrival-673")
      ~read:(fun () -> projection 7) ~on_unavailable:unexpected
  in
  let mixed = Keeper_run_prompt.request_context
      ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core ~system ~post_tool_round:true
      ~previous_assembly:!previous ~dynamic_context_partition:None
      ~existing_extra_system_context:None ~memory_block:None ~blocks in
  check_notice "only the count is host state" (waiting 7) mixed.extra_system_context;
  Alcotest.(check (option string)) "the event stays outside" (Some "arrival-673")
    mixed.extra_outside_context;
  Alcotest.(check bool) "the event still records its writer" false
    (List.is_empty mixed.input_writers);
  (* After tools, the queue and the observed share still occupy one host
     block. The previous event must not become part of the reading. *)
  let started = Mtime_clock.now () in
  let meter = Keeper_turn_meter.observe (Keeper_turn_meter.start ~started)
      ~model:"model-fixture"
      (Some { input_tokens = 100_000; output_tokens = 1;
              cache_read_input_tokens = Some 99_999; cache_creation_input_tokens = Some 1;
              cost_usd = None }) in
  let line = Keeper_turn_meter.render meter ~now:started in
  let blocks =
    Keeper_run_tools_hooks.request_readings tracker ~usage_line:(Some line)
      ~checkpoint_owner:Runtime_execution.Masc_agent_core ~request_only_context:true
      ~post_tool_round:true ~arrived:(fun () -> None)
      ~read:(fun () -> projection 2) ~on_unavailable:unexpected
  in
  let next = Keeper_run_prompt.request_context
      ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core ~system ~post_tool_round:true
      ~previous_assembly:(Some mixed.assembly) ~dynamic_context_partition:None
      ~existing_extra_system_context:None ~memory_block:None ~blocks in
  let meters = List.filter (fun (id, _) -> Prompt_block_id.equal id Prompt_block_id.Meter)
      next.assembly.blocks in
  (match meters, Waiting.render (waiting 2) with
   | [_, text], Some notice ->
     Alcotest.(check string) "one queue reading and one metered request" (notice ^ "\n" ^ line) text;
     Alcotest.(check (option string)) "host context contains just this reading" (Some text)
       next.extra_system_context
   | _ -> Alcotest.fail "expected one host meter");
  Alcotest.(check bool) "a follow-up never replaces the initial capture" true
    (Option.is_none next.captured);
  Alcotest.(check bool) "host readings have no outside writer" true
    (List.is_empty next.input_writers && Option.is_none next.extra_outside_context)
;;

let test_unreadable_retry_confirms_no_count () =
  let tracker = Waiting.create_tracker () in
  let block read = Waiting.block tracker ~checkpoint_owner:Runtime_execution.Masc_agent_core
      ~request_only_context:false ~read ~on_unavailable:ignore in
  let ready () = projection 4 in
  ignore (block ready);
  ignore (block (fun () -> Error "temporarily unreadable"));
  Waiting.confirm tracker;
  Alcotest.(check (option string)) "the retry carried no count"
    (Waiting.render (waiting 4)) (block ready)
;;

let test_client_seed_does_not_read_the_queue () =
  let block = Keeper_run_tools_hooks.request_readings (Waiting.create_tracker ()) ~usage_line:None
      ~checkpoint_owner:Runtime_execution.Official_client ~request_only_context:false
      ~post_tool_round:false ~arrived:(fun () -> Alcotest.fail "no arrived rows")
      ~read:(fun () -> Alcotest.fail "no frozen chat count")
      ~on_unavailable:unexpected in
  Alcotest.(check bool) "no stale notice" true (List.is_empty block)
;;

let () =
  Alcotest.run
    "keeper_waiting_operations"
    [ ( "requests"
      , [ Alcotest.test_case "queue at opening and after tools" `Quick test_request_carriers
        ; Alcotest.test_case "unreadable retry" `Quick test_unreadable_retry_confirms_no_count
        ; Alcotest.test_case "official client" `Quick test_client_seed_does_not_read_the_queue
        ] )
    ; ( "projection"
      , [ Alcotest.test_case "ready request" `Quick test_a_ready_request_is_waiting_for_the_turn
        ; Alcotest.test_case "blocked requests" `Quick test_requests_that_wait_for_something_else_do_not_wait_for_the_turn
        ; Alcotest.test_case "empty queue" `Quick test_an_empty_queue_is_not_waiting
        ; Alcotest.test_case "unavailable store" `Quick test_an_unavailable_store_is_an_error_whatever_its_counts_say
        ; Alcotest.test_case "contradiction" `Quick test_a_projection_that_disagrees_with_itself_is_an_error
        ] )
    ; ( "render"
      , [ Alcotest.test_case "nothing waiting" `Quick test_nothing_waiting_renders_nothing
        ; Alcotest.test_case "the count" `Quick test_the_block_gives_the_count
        ] )
    ; ( "tracker"
      , [ Alcotest.test_case "told once" `Quick test_a_count_is_told_once_after_the_model_answered
        ; Alcotest.test_case "higher count" `Quick test_a_higher_count_is_told_again
        ; Alcotest.test_case "failed request" `Quick test_a_request_that_failed_tells_its_count_again
        ; Alcotest.test_case "fell then rose" `Quick test_a_count_that_fell_makes_a_later_rise_news
        ; Alcotest.test_case "stale answer" `Quick test_an_answer_does_not_confirm_a_count_the_queue_no_longer_holds
        ; Alcotest.test_case "answer without a count" `Quick test_an_answer_with_nothing_asked_confirms_nothing
        ] )
    ; ( "block"
      , [ Alcotest.test_case "unreadable queue" `Quick test_an_unreadable_queue_gives_no_block_and_forgets_no_count
        ; Alcotest.test_case "unreadable first round" `Quick test_an_unreadable_first_round_tells_the_count_on_the_next
        ] )
    ]
;;
