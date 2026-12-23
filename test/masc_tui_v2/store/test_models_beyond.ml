(* What a choice changes beyond its own step is known before it is saved: how much
   every order reads by then, and what is written down of a model others call. What
   a change took from an order is known once it is saved. *)

open Masc_tui_protocol
open Masc_tui_store
open Wire_models_write
module Fixture = Tui_models_fixture

let settings = Fixture.settings
let mini = "inkling-2-mini"

let line choice =
  match Models_choice.current settings choice with
  | Some line -> line
  | None -> Alcotest.fail "a model is chosen"

let chosen purpose model =
  Models_choice.start settings purpose |> Models_choice.type_text model

let are says expected drops =
  let written ({ order; from; to_ } : Models_beyond.narrowed) = (order, from, to_) in
  Alcotest.(check (list (triple string int int))) says expected (List.map written drops)

let is_narrowed says choice expected =
  are says expected (Models_beyond.narrowed settings choice (line choice))

let at order step : Models_edit.at =
  match Models_edit.step_at settings (In_order order) step with
  | Some now -> { owner = In_order order; step; was = now.spec }
  | None -> Alcotest.fail "the fixture has this step"

let test_an_order_reads_as_much_as_its_narrowest_step () =
  is_narrowed "one step more that reads less"
    (chosen (Add (In_order "main")) mini)
    [ ("main", 400_000, 262_144) ];
  is_narrowed "one that reads more changes nothing"
    (chosen (Add (In_order "main")) "claude-sonnet-5-6")
    [];
  is_narrowed "nor does one in an order that is kept shorter than that"
    (chosen (Add (In_order "quick-answers")) mini)
    [];
  is_narrowed "the narrowest step gives way to a narrower one"
    (chosen (Change (at "reviewers" 1)) mini)
    [ ("reviewers", 272_000, 262_144) ];
  is_narrowed "or to one that reads more"
    (chosen (Change (at "reviewers" 1)) "claude-sonnet-5-6")
    [];
  is_narrowed "a model replaced everywhere narrows each order that called it"
    (chosen (Everywhere { service = "claude-code"; model = "claude-opus-5-6" }) mini)
    [ ("main", 400_000, 262_144); ("reviewers", 272_000, 262_144) ];
  is_narrowed "a new order had no size before" (chosen (First_of None) mini) []

(* The server makes nothing of an account that is off, and counts no step of it. *)
let test_a_step_nobody_calls_holds_no_order_back () =
  let settings =
    let off (a : Wire_models.account) = { a with enabled = false } in
    let without (s : Wire_models.service) =
      if String.equal s.name "workshop" then { s with accounts = List.map off s.accounts }
      else s
    in
    { settings with services = List.map without settings.services }
  in
  let keeps_its_size says purpose =
    let choice = Models_choice.(start settings purpose |> type_text mini) in
    match Models_choice.current settings choice with
    | None -> Alcotest.fail "the model stays on the list"
    | Some line -> are says [] (Models_beyond.narrowed settings choice line)
  in
  keeps_its_size "one step more" (Add (In_order "main"));
  keeps_its_size "in the place of the narrowest step" (Change (at "reviewers" 1));
  keeps_its_size "in the place of a model"
    (Everywhere { service = "claude-code"; model = "claude-opus-5-6" })

let test_a_step_for_a_new_account () =
  let adding says order size expected =
    are says expected
      (Option.to_list (Models_beyond.narrowed_by_adding settings ~order ~size))
  in
  adding "it comes last, and the whole order reads as much as it does" "main"
    (Some 272_000)
    [ ("main", 400_000, 272_000) ];
  adding "one that reads more changes nothing" "main" (Some 1_000_000) [];
  adding "nobody says how much it reads" "main" None []

let test_what_a_change_took () =
  let reads window =
    let sized (o : Wire_models.order) =
      if String.equal o.name "main" then { o with window = Some window } else o
    in
    { settings with orders = List.map sized settings.orders }
  in
  let took says after expected =
    are says expected (Models_beyond.narrowed_since settings after)
  in
  let less = reads 100_000 in
  took "the server says that the order reads less" less [ ("main", 400_000, 100_000) ];
  took "it reads more" (reads 1_000_000) [];
  let is_said says expected edit =
    Alcotest.(check bool) says expected
      (Models_beyond.has_narrowed edit ~before:settings less <> [])
  in
  is_said "whoever wrote the size down knows it" false
    (Limit_order { order = "main"; tokens = Some 100_000 });
  is_said "nor is it news of the default" false (Set (Set_context_cap { tokens = Some 100_000 }));
  is_said "a limit of another order says nothing of this one" true
    (Limit_order { order = "reviewers"; tokens = Some 100_000 });
  is_said "without a limit of its own it goes by another one" true
    (Limit_order { order = "main"; tokens = None })

let test_what_is_written_down_goes_for_every_step () =
  let purpose = Models_choice.Describe { service = "workshop"; model = mini } in
  let asked = Models_choice.start settings purpose in
  let is_new says choice expected =
    Alcotest.(check bool) says true
      (Models_beyond.said_anew settings choice (line choice) = expected)
  in
  is_new "nothing is new while it stands as it was" asked [];
  is_narrowed "and no order changes" asked [];
  let shorter = Models_choice.backspace asked in
  is_new "another number is" shorter [ Size ];
  is_narrowed "nothing is said of the orders until it is all there" shorter [];
  let harder = Models_choice.turn_manner settings 1 (chosen (Add (In_order "main")) mini) in
  is_new "an effort nobody knew of is written down with the step" harder [ Efforts ]

let test_a_service_that_cannot_be_called () =
  let clock : Models_words.clock = { now = Fixture.now; tz_offset_sec = 0 } in
  let away name =
    let is_it (s : Wire_models.service) = String.equal s.name name in
    Models_standing.away ~clock settings (List.find is_it settings.services)
    |> Option.map fst
  in
  let is says expected name = Alcotest.(check bool) says true (away name = expected) in
  is "one of its accounts answers" None "claude-code";
  is "they all rest" (Some Models_standing.Resting) "codex";
  is "its server is not there" (Some Models_standing.Resting) "workshop";
  is "none of them is on" None "deepseek"

let () =
  Alcotest.run "models_beyond"
    [
      ( "before it is saved",
        [
          Alcotest.test_case "what an order reads" `Quick
            test_an_order_reads_as_much_as_its_narrowest_step;
          Alcotest.test_case "a step nobody calls" `Quick
            test_a_step_nobody_calls_holds_no_order_back;
          Alcotest.test_case "a step for a new account" `Quick
            test_a_step_for_a_new_account;
          Alcotest.test_case "what is written down" `Quick
            test_what_is_written_down_goes_for_every_step;
          Alcotest.test_case "who cannot be called" `Quick
            test_a_service_that_cannot_be_called;
        ] );
      ( "once it is saved",
        [ Alcotest.test_case "what a change took" `Quick test_what_a_change_took ] );
    ]
