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
  is_narrowed "a new order had no size before" (chosen (New_order { for_everybody = false; chosen = [] }) mini) []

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

let test_who_reads_less_after_moving () =
  let lost says expected (found : Models_movers.lost option) =
    Alcotest.(check (option (triple (pair int int) (option int) int))) says expected
      (Option.map
         (fun ({ only = _; movers; losing; from; to_ } : Models_movers.lost) ->
           ((losing, movers), from, to_))
         found)
  in
  let will says edit expected = lost says expected (Models_movers.will_lose settings edit) in
  let everybody = Models_edit.For_everybody "reviewers" in
  let one = Models_edit.Put_keepers { keepers = [ "planner" ]; order = "reviewers" } in
  will "one that moves" one (Some ((1, 1), Some 400_000, 272_000));
  will "all that move, and those who read less already do not"
    (For_everybody "quick-answers")
    (Some ((41, 41), None, 200_000));
  will "some of them" (Put_keepers { keepers = [ "discord-host"; "planner" ]; order = "trial" })
    (Some ((1, 2), Some 400_000, 272_000));
  will "nobody reads less" (Put_keepers { keepers = [ "discord-host" ]; order = "main" }) None;
  will "nobody moves"
    (Add_step { owner = In_order "main"; call = { spec = (at "main" 0).was; describe = None } })
    None;
  let after order : Wire_models.t =
    let moved (k : Wire_models.keeper) =
      if String.equal k.name "planner" then { k with order = Some order } else k
    in
    { settings with keepers = List.map moved settings.keepers }
  in
  let have says edit after expected =
    lost says expected (Models_movers.have_lost edit ~before:settings after)
  in
  have "once it is saved" one (after "reviewers") (Some ((1, 1), Some 400_000, 272_000));
  have "only of those that are there" everybody (after "reviewers")
    (Some ((1, 1), Some 400_000, 272_000));
  have "not when somebody put it elsewhere" one (after "긴 글") None

let test_which_orders_nobody_uses_any_more () =
  let on order (k : Wire_models.keeper) = { k with order = Some order } in
  let emptied says expected move =
    let after = { settings with keepers = List.map move settings.keepers } in
    Alcotest.(check (list string)) says expected
      (Models_movers.emptied ~before:settings after)
  in
  emptied "one of several leaves" []
    (fun k -> if String.equal k.name "planner" then on "trial" k else k);
  emptied "the last one leaves" [ "긴 글" ]
    (fun k -> if k.order = Some "긴 글" then on "main" k else k);
  emptied "all go to one, and what nobody used before is not told"
    [ "main"; "reviewers"; "quick-answers"; "긴 글" ]
    (on "trial")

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

let test_an_effort_the_new_model_does_not_take () =
  let is_lost says choice expected =
    let effort = Models_choice.manner_lost choice (line choice) in
    Alcotest.(check (option string)) says expected
      (Option.map (fun (it : Masc_tui_core.Say.t) -> it.en) effort)
  in
  let medium = Models_choice.Change (at "main" 0) in
  let max = Models_choice.Change (at "긴 글" 1) in
  is_lost "it has a switch and no efforts" (chosen medium "glm-5.3") (Some "medium");
  is_lost "it takes others" (chosen max "gpt-6.3-astra") (Some "max");
  let on = Models_choice.Change (at "main" 2) in
  is_lost "its thinking was on, and this one has no switch" (chosen on "gpt-6.3-astra")
    (Some "thinking on");
  is_lost "this one has a switch" (chosen on "glm-5.3") None;
  is_lost "it takes this one" (chosen medium "gpt-6.3-astra") None;
  is_lost "another one was chosen" (chosen max "gpt-6.3-astra high") None;
  is_lost "nothing was there before" (chosen (Add (In_order "main")) "glm-5.3") None

(* An account can always be asked for more models, and that line stays on the list. *)
let test_a_name_that_no_model_has () =
  let finds_nothing says expected typed =
    Alcotest.(check bool) says expected
      (Models_choice.finds_nothing settings (chosen (Add (In_order "main")) typed))
  in
  finds_nothing "it names a service that is not there" true "no-such-service gpt-9";
  finds_nothing "it names a model" false "sonnet";
  finds_nothing "nothing was typed yet" false ""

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

(* In the fixture one account rests, and one is kept aside with more left than the rest. *)
let test_the_account_with_the_most_left_speaks_for_its_service () =
  let clock : Models_words.clock = { now = Fixture.now; tz_offset_sec = 0 } in
  let is_it (s : Wire_models.service) = String.equal s.name "claude-code" in
  let service = List.find is_it settings.services in
  let is says expected change =
    let accounts =
      List.map
        (fun (a : Wire_models.account) -> if String.equal a.name "claude-home" then change a else a)
        service.accounts
    in
    Alcotest.(check (option (pair string (float 0.0)))) says expected
      (Models_standing.roomiest ~clock { service with accounts }
       |> Option.map (fun ((a : Wire_models.account), _, used) -> (a.name, used)))
  in
  is "each by the limit it comes to first" (Some ("claude-home", 0.62)) Fun.id;
  is "one that is refused answers nobody" (Some ("claude-team-a", 0.71)) (fun a ->
      { a with standing = Some { state = Blocked; cause = None; until = None } });
  is "one of which nothing is known is not said to have the most" (Some ("claude-team-a", 0.71))
    (fun a -> { a with usage = [] });
  is "a limit that is filled again is not used up" (Some ("claude-home", 0.18)) (fun a ->
      let filled (u : Wire_models.usage) =
        if u.window = Wire_models.Five_hour then { u with resets_at = Some Fixture.now } else u
      in
      { a with usage = List.map filled a.usage })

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
          Alcotest.test_case "an effort that is lost" `Quick
            test_an_effort_the_new_model_does_not_take;
          Alcotest.test_case "a name no model has" `Quick test_a_name_that_no_model_has;
          Alcotest.test_case "who cannot be called" `Quick
            test_a_service_that_cannot_be_called;
          Alcotest.test_case "how much is left of one that can" `Quick
            test_the_account_with_the_most_left_speaks_for_its_service;
        ] );
      ( "once it is saved",
        [
          Alcotest.test_case "what a change took" `Quick test_what_a_change_took;
          Alcotest.test_case "who reads less" `Quick test_who_reads_less_after_moving;
          Alcotest.test_case "which orders are left" `Quick
            test_which_orders_nobody_uses_any_more;
        ] );
    ]
