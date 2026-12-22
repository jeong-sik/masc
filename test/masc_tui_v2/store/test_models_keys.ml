(* What a person presses on the Models screen becomes the request that asks for
   it, and a key that is not the screen's stays the app's. *)

open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

let read settings store =
  let observed_at = Masc_tui_core.Clock.Mono.of_ns 1_000_000_000L in
  fst (Models_store.arrived ~now:Fixture.now ~observed_at settings store)

let opened settings = read settings Models_store.empty

let plain key : Keymap.Input.key_event =
  { key; mods = { ctrl = false; alt = false; shift = false } }

let letters text =
  List.init (String.length text) (fun i ->
      plain (Keymap.Input.Char (String.make 1 text.[i])))

let press keys store =
  List.fold_left
    (fun (store, sent) key ->
      match Models_keys.press ~page:10 key store with
      | Some (store, requests) -> (store, sent @ requests)
      | None -> Alcotest.fail "the screen has a use for each of these keys")
    (store, []) keys

let enter = plain Enter
let tab = plain Tab
let down = plain Down
let up = plain Up
let on row settings = Models_store.stand_on row (opened settings)

let open_now (store : Models_store.t) =
  match store.panel with
  | Some panel -> panel
  | None -> Alcotest.fail "something is open over the screen"

let sent =
  Alcotest.list
    (Alcotest.testable
       (fun ppf (request : Models_request.t) ->
         match request with
         | Settings Read -> Format.pp_print_string ppf "read the settings"
         | Settings (Write { expected_revision; changes }) ->
             Yojson.Safe.pretty_print ppf (body ~expected_revision changes)
         | _ -> Format.pp_print_string ppf "something that is not about the settings")
       ( = ))

let writes changes : Models_request.t list =
  [ Settings (Write { expected_revision = "r1"; changes = Edit changes }) ]

let specs (settings : Wire_models.t) name =
  let order = List.find (fun (o : order) -> String.equal o.name name) settings.orders in
  List.map (fun (s : step) -> s.spec) order.steps

let plain_spec ?effort service model : spec =
  { service; model; effort; thinking = None; accounts = None; request = [] }

let test_a_new_order_takes_the_name_of_its_model () =
  let keys = letters "n" @ [ enter ] @ letters "grok-4.7" @ [ enter ] in
  let _, requests = press keys (opened Fixture.settings) in
  Alcotest.check sent "nobody typed a name"
    (writes
       [
         Set_order
           {
             order = "grok-4.7";
             steps = [ plain_spec "openrouter" "x-ai/grok-4.7" ];
             max_context = None;
           };
       ])
    requests

let test_one_model_after_another () =
  let settings = Fixture.settings in
  let keys = letters "+" @ letters "grok-4.7" @ letters "+" in
  let store, requests = press keys (on (Order "main") settings) in
  let steps = specs settings "main" @ [ plain_spec "openrouter" "x-ai/grok-4.7" ] in
  Alcotest.check sent "the first one is saved at once"
    (writes [ Set_order { order = "main"; steps; max_context = None } ])
    requests;
  Alcotest.(check bool) "and the list is open for the next one" true
    (open_now store = Model (Models_choice.start settings (Add (In_order "main"))))

let test_a_job_leaves_the_default_order () =
  let settings = Fixture.settings and job = "workspace_memory_curator" in
  let follows = on (Follows_default job) settings in
  let _, requests = press [ enter ] follows in
  Alcotest.check sent "with the models of the order"
    (writes [ Set_job_steps { job; steps = Some (specs settings "main") } ])
    requests;
  let _, requests = press (letters "+grok-4.7" @ [ enter ]) follows in
  Alcotest.check sent "or with one that somebody chose"
    (writes
       [ Set_job_steps { job; steps = Some [ plain_spec "openrouter" "x-ai/grok-4.7" ] } ])
    requests

let test_a_job_is_first_told_how_long_its_answers_may_be () =
  let name = "librarian_memory" in
  let waits (j : job) =
    if String.equal j.name name then
      { j with steps = No_steps; lacks = Some Output_limit; max_output_tokens = None }
    else j
  in
  let settings = { Fixture.settings with jobs = List.map waits Fixture.settings.jobs } in
  let store = on (Job name) settings in
  let _, requests = press ((enter :: letters "8k") @ [ enter ]) store in
  Alcotest.check sent "one number is all it waits for"
    (writes [ Setting (Limit_job { job = name; max_output_tokens = 8_000 }) ])
    requests;
  Alcotest.(check bool) "before that no model is added to it" true
    (Models_keys.press ~page:10 (plain (Char "+")) store = None)

let test_the_values_of_a_step_go_with_one_key () =
  let settings = Fixture.settings in
  let row = Models_rows.Step { owner = In_order "quick-answers"; step = 0 } in
  let _, requests = press (letters "x") (on row settings) in
  let steps =
    match specs settings "quick-answers" with
    | own :: rest -> { own with request = [] } :: rest
    | [] -> Alcotest.fail "the fixture's order has two steps"
  in
  Alcotest.check sent "its account and its effort stay"
    (writes [ Set_order { order = "quick-answers"; steps; max_context = Some 200_000 } ])
    requests

let test_a_keeper_goes_to_another_order () =
  let keys = letters "wwriter" @ [ enter ] @ letters "rev" @ [ enter ] in
  let _, requests = press keys (opened Fixture.settings) in
  Alcotest.check sent "both were found by a few letters"
    (writes [ Assign { keepers = [ "writer" ]; order = Some "reviewers" } ])
    requests

let test_several_keepers_go_together () =
  let settings = Fixture.settings in
  let keys = letters "w" @ [ tab; tab; enter ] @ letters "long" in
  let store, _ = press keys (on (Order "quick-answers") settings) in
  let subject = Models_panel.Keepers_go [ "discord-host"; "radio-host" ] in
  Alcotest.(check bool) "the Keepers of the order the person stood on are marked" true
    (open_now store = Orders { subject; query = "long"; cursor = 0 })

let test_an_account_moves_in_its_service () =
  let settings = Fixture.settings in
  let row = Models_rows.Account { service = "claude-code"; account = "claude-home" } in
  let _, requests = press (letters ">") (on row settings) in
  Alcotest.check sent "the account kept aside stays aside"
    (writes
       [
         Set_service
           {
             service = "claude-code";
             accounts = [ "claude-team-a"; "claude-home"; "claude-team-b" ];
             start = First;
           };
       ])
    requests

let test_an_order_somebody_uses_is_not_just_removed () =
  let settings = Fixture.settings in
  let store, requests = press (letters "d") (on (Order "긴 글") settings) in
  Alcotest.check sent "nothing is removed yet" [] requests;
  let _, requests = press (letters "main" @ [ enter ]) store in
  Alcotest.check sent "its Keeper goes first"
    (writes [ Assign { keepers = [ "novelist" ]; order = None }; Remove_order { order = "긴 글" } ])
    requests;
  let store, requests = press (letters "d") (on (Order "reviewers") settings) in
  Alcotest.check sent "Fusion names this one, so it stays" [] requests;
  Alcotest.(check bool) "and the reason is said" true (Option.is_some store.told)

let test_the_last_model_stays () =
  let settings = Fixture.settings in
  let row = Models_rows.Step { owner = In_order "spare"; step = 0 } in
  let store, requests = press (letters "d") (on row settings) in
  Alcotest.check sent "an order without a model is not a thing" [] requests;
  Alcotest.(check bool) "and the reason is said" true (Option.is_some store.told)

let test_a_letter_is_text_where_text_is_written () =
  let store, requests = press (letters "wnud+<") (opened Fixture.settings) in
  Alcotest.check sent "nothing is saved" [] requests;
  let subject : Models_panel.keepers_of = { order = Some "main"; marked = [] } in
  Alcotest.(check bool) "every letter is in the search" true
    (open_now store = Keepers { subject; query = "nud+<"; cursor = 0 })

let test_a_whole_name_stands_first () =
  let named name (k : keeper) = { k with name } in
  let settings =
    match Fixture.settings.keepers with
    | first :: second :: _ ->
        { Fixture.settings with
          keepers = [ named "triage-night" first; named "triage" second ] }
    | [] | [ _ ] -> Alcotest.fail "the fixture has Keepers"
  in
  let found query =
    match Models_panel.find_keeper query with
    | Keepers finder ->
        List.map (fun (k : keeper) -> k.name) (Models_panel.keepers settings finder)
    | _ -> Alcotest.fail "a list of Keepers"
  in
  Alcotest.(check (list string)) "part of a name keeps the order of the list"
    [ "triage-night"; "triage" ] (found "tria");
  Alcotest.(check (list string)) "the whole name comes first"
    [ "triage"; "triage-night" ] (found "triage")

let test_nothing_is_picked_before_an_account () =
  let store =
    Models_store.show (Models_panel.find_keeper "triage") (opened Fixture.blank)
  in
  List.iter
    (fun key ->
      Alcotest.(check bool) "there is nothing to pick from, so the app has the key" true
        (Models_keys.press ~page:10 key store = None))
    [ enter; plain (Char "@"); plain Escape ]

let test_the_other_keys_stay_the_apps () =
  let store = on (Order "main") Fixture.settings in
  List.iter
    (fun key ->
      Alcotest.(check bool) "the screen leaves it" true
        (Models_keys.press ~page:10 key store = None))
    (letters "[]b?" @ [ { key = Char "s"; mods = { ctrl = true; alt = false; shift = false } } ])

let test_a_change_that_was_not_saved_waits_for_one_key () =
  let settings = Fixture.settings in
  let store, _ = press (letters "d") (on (Step { owner = In_order "main"; step = 2 }) settings) in
  let reason = Masc_tui_core.Say.literal "connection refused" in
  let store, _ = Models_store.answered (Error { reason; may_be_saved = false }) store in
  let steps =
    match specs settings "main" with
    | [ first; second; _ ] -> [ first; second ]
    | _ -> Alcotest.fail "the fixture's order has three steps"
  in
  let _, requests = press (letters "s") store in
  Alcotest.check sent "it is sent again, without a second question"
    (writes [ Set_order { order = "main"; steps; max_context = None } ])
    requests;
  let store, _ = press [ plain Escape ] store in
  Alcotest.(check bool) "or let go" true (store.save.progress = Quiet)

let test_a_job_waits_for_an_order () =
  let exact = "librarian_exact" and memory = "librarian_memory" in
  let unset (j : job) =
    let lacks = if String.equal j.name memory then Output_limit else Model in
    { j with steps = No_steps; lacks = Some lacks; max_output_tokens = None }
  in
  let settings =
    {
      Fixture.settings with
      default_order = None;
      jobs = List.map unset Fixture.settings.jobs;
    }
  in
  let lines settings = Models_store.rows (opened settings) in
  Alcotest.(check (list bool)) "nobody can stand on one that the first order brings a model"
    [ false; false ]
    (List.map
       (fun name -> List.mem (Models_rows.Job name) (lines { settings with orders = [] }))
       [ exact; memory ]);
  let opens_something name =
    Option.is_some (Models_keys.press ~page:10 enter (on (Job name) settings))
  in
  Alcotest.(check bool) "with an order that is not the default it takes its own" true
    (opens_something exact);
  Alcotest.(check bool) "a limit is not asked for while the server would refuse it" false
    (opens_something memory)

let test_down_reaches_every_line () =
  let store = opened Fixture.settings in
  let rows = List.length (Models_store.rows store) in
  let store, _ = press (List.init (rows - 1) (fun _ -> down)) store in
  Alcotest.(check int) "the last line" (rows - 1) store.index;
  let middle, _ = press [ up; up ] store in
  let last, _ = press [ plain End ] middle in
  Alcotest.(check int) "End goes there from any line" (rows - 1) last.index;
  let first, _ = press [ plain Home ] middle in
  Alcotest.(check int) "and Home to the first" 0 first.index

let test_a_line_that_is_gone_leaves_its_part_open () =
  let settings = Fixture.settings in
  let without gone =
    let stays (o : order) = not (String.equal o.name gone) in
    { settings with orders = List.filter stays settings.orders }
  in
  let after gone = (read (without gone) (on (Order gone) settings)).row in
  Alcotest.(check bool) "the order that took its place" true
    (after "trial" = Some (Order "old-main"));
  Alcotest.(check bool) "after the last order, the order before it and no account" true
    (after "old-main" = Some (Step { owner = In_order "trial"; step = 0 }))

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "models keys"
    [
      ( "a change",
        [
          case "a new order" test_a_new_order_takes_the_name_of_its_model;
          case "one model after another" test_one_model_after_another;
          case "a job" test_a_job_leaves_the_default_order;
          case "a job without a limit" test_a_job_is_first_told_how_long_its_answers_may_be;
          case "the values of a step" test_the_values_of_a_step_go_with_one_key;
          case "a Keeper" test_a_keeper_goes_to_another_order;
          case "several Keepers" test_several_keepers_go_together;
          case "an account" test_an_account_moves_in_its_service;
        ] );
      ( "nothing by accident",
        [
          case "an order somebody uses" test_an_order_somebody_uses_is_not_just_removed;
          case "the last model" test_the_last_model_stays;
          case "text" test_a_letter_is_text_where_text_is_written;
          case "a whole name" test_a_whole_name_stands_first;
          case "no account yet" test_nothing_is_picked_before_an_account;
          case "keys of the app" test_the_other_keys_stay_the_apps;
        ] );
      ( "the screen",
        [
          case "a change that was not saved" test_a_change_that_was_not_saved_waits_for_one_key;
          case "every line" test_down_reaches_every_line;
          case "a line that is gone" test_a_line_that_is_gone_leaves_its_part_open;
          case "a job before its order" test_a_job_waits_for_an_order;
        ] );
    ]
