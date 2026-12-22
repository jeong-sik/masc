(* A change of the Models screen is saved on the settings it was made on, and
   one that is not saved stays with its reason and with what was chosen. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

let observed_at = Clock.Mono.of_ns 1_000_000_000L

let read ?(from = Models_store.empty) settings =
  Models_store.arrived ~now:Fixture.now ~observed_at settings from

let opened settings = fst (read settings)

let request =
  Alcotest.testable
    (fun ppf (request : Models_request.t) ->
      match request with
      | Settings Read -> Format.pp_print_string ppf "read the settings"
      | Settings (Write { expected_revision; changes }) ->
          Yojson.Safe.pretty_print ppf (body ~expected_revision changes)
      | _ -> Format.pp_print_string ppf "something that is not about the settings")
    ( = )

let requests = Alcotest.list request

let order_named (settings : Wire_models.t) name =
  List.find (fun (o : order) -> String.equal o.name name) settings.orders

let specs settings name =
  List.map (fun (s : step) -> s.spec) (order_named settings name).steps

let at settings order step : Models_edit.at =
  { owner = In_order order; step; was = List.nth (specs settings order) step }

(* The settings after somebody saved [steps] for [name]. *)
let saved_as revision ~name ~specs:wanted (settings : Wire_models.t) =
  let every = List.concat_map (fun (o : order) -> o.steps) settings.orders in
  let step spec = List.find (fun (s : step) -> equal_spec s.spec spec) every in
  let orders =
    List.map
      (fun (o : order) ->
        if String.equal o.name name then { o with steps = List.map step wanted } else o)
      settings.orders
  in
  { settings with revision; orders }

let read_them : Models_request.t list = [ Settings Read ]

let writes ?(on = "r1") changes : Models_request.t list =
  [ Settings (Write { expected_revision = on; changes = Edit changes }) ]

let steps_of ?(max_context = None) order steps = Set_order { order; steps; max_context }

let undo_json : Yojson.Safe.t list =
  [ `Assoc [ ("change", `String "set_order"); ("anything", `List [ `Int 1; `Null ]) ] ]

let saved ?(undo = Some undo_json) revision =
  Ok
    (Wire_models_answer.Saved
       {
         revision;
         undo = Option.map undo_of_answer undo;
         warnings = [];
         connected = None;
       })

let first_later settings : Models_save.action =
  Change (Move_step { at = at settings "main" 0; by = Later })

let swapped settings =
  match specs settings "main" with
  | first :: second :: rest -> second :: first :: rest
  | [] | [ _ ] -> Alcotest.fail "the fixture's order has three steps"

let why (store : Models_store.t) =
  match store.save.progress with
  | Stopped { why; _ } -> Some why
  | Quiet | Sending _ | Rereading _ | Settling _ -> None

(* The step that was first, at the end of the order. *)
let first_at_the_end settings =
  match specs settings "main" with
  | first :: rest -> rest @ [ first ]
  | [] -> Alcotest.fail "the fixture's order has three steps"

let test_undo_goes_back_as_it_came () =
  let settings = Fixture.settings in
  let store, sent = Models_store.ask (first_later settings) (opened settings) in
  Alcotest.check requests "the change is sent at once"
    (writes [ steps_of "main" (swapped settings) ])
    sent;
  let store, sent = Models_store.answered (saved "r2") store in
  Alcotest.check requests "the settings are read again" read_them sent;
  let settings = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, sent = read ~from:store settings in
  Alcotest.check requests "nothing else is sent" [] sent;
  let store, sent = Models_store.ask Take_back store in
  Alcotest.check requests "the server's own changes go back, on the new revision"
    [
      Settings
        (Write { expected_revision = "r2"; changes = Undo (undo_of_answer undo_json) });
    ]
    sent;
  let store, _ = Models_store.answered (saved ~undo:None "r3") store in
  Alcotest.(check bool) "a save that cannot be taken back offers nothing" true
    (store.save.undo = None);
  let store, _ = read ~from:store { settings with revision = "r3" } in
  let _, sent = Models_store.ask Take_back store in
  Alcotest.check requests "and sends nothing" [] sent

let test_undo_asks_before_it_writes_over_a_later_change () =
  let settings = Fixture.settings in
  let back on : Models_request.t list =
    let changes = Undo (undo_of_answer undo_json) in
    [ Settings (Write { expected_revision = on; changes }) ]
  in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (saved "r2") store in
  let settings = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, _ = read ~from:store settings in
  let theirs =
    saved_as "r9" ~name:"main" ~specs:(List.rev (specs settings "main")) settings
  in
  let store, _ = read ~from:store theirs in
  let store, sent = Models_store.ask Take_back store in
  Alcotest.check requests "it goes back on what the save left" (back "r2") sent;
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let store, sent = read ~from:store theirs in
  Alcotest.check requests "nothing is written over their change" [] sent;
  Alcotest.(check bool) "the person is asked" true (why store = Some Overtaken);
  let _, sent = Models_store.go_on store in
  Alcotest.check requests "and may still take it back" (back "r9") sent

let test_a_conflict_sends_the_same_change_again () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, sent = Models_store.answered (Ok Revision_conflict) store in
  Alcotest.check requests "the settings are read" read_them sent;
  let elsewhere =
    saved_as "r9" ~name:"reviewers"
      ~specs:(List.rev (specs settings "reviewers"))
      settings
  in
  let store, sent = read ~from:store elsewhere in
  Alcotest.check requests "somebody changed another order: it is sent on theirs"
    (writes ~on:"r9" [ steps_of "main" (swapped settings) ])
    sent;
  let _, sent = Models_store.answered (saved "r10") store in
  Alcotest.check requests "and saved" read_them sent

let test_a_conflict_on_the_same_order_asks () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let theirs =
    match specs settings "main" with
    | first :: _ :: rest -> first :: rest
    | [] | [ _ ] -> Alcotest.fail "the fixture's order has three steps"
  in
  let settings = saved_as "r9" ~name:"main" ~specs:theirs settings in
  let store, sent = read ~from:store settings in
  Alcotest.check requests "nothing is written over their change" [] sent;
  let store, sent = Models_store.go_on store in
  Alcotest.check requests "until the person says so"
    (writes ~on:"r9" [ steps_of "main" (List.rev theirs) ])
    sent;
  let let_go = Models_store.let_go (fst (Models_store.answered (Ok (Refused [])) store)) in
  Alcotest.(check bool) "letting go forgets it" true (let_go.save.progress = Quiet)

let test_a_conflict_that_changed_nothing_ends () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let store, sent = read ~from:store settings in
  Alcotest.check requests "the same revision would be refused again" [] sent;
  Alcotest.(check bool) "so it waits for the person" true
    (why store = Some (Not_saved None))

let test_a_file_changed_outside_is_read_first () =
  let settings = { Fixture.settings with changed_revision = Some "r5" } in
  let store, sent = Models_store.ask (first_later settings) (opened settings) in
  Alcotest.check requests "nothing is saved on a file the server has not read" [] sent;
  let store, sent = Models_store.go_on store in
  Alcotest.check requests "the server is told to read it" (writes ~on:"r5" []) sent;
  let store, _ = Models_store.answered (saved ~undo:(Some []) "r5") store in
  let _, sent =
    read ~from:store { settings with revision = "r5"; changed_revision = None }
  in
  Alcotest.check requests "and then what was held is sent"
    (writes ~on:"r5" [ steps_of "main" (swapped settings) ])
    sent

let test_a_file_that_cannot_be_used_is_read_again () =
  let settings = { Fixture.settings with changed_revision = Some "r5" } in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.go_on store in
  let store, sent = Models_store.answered (Ok (Refused [])) store in
  Alcotest.check requests "what was held is not sent on it" [] sent;
  let corrected = { settings with changed_revision = Some "r6" } in
  let store, _ = read ~from:store corrected in
  let store, sent = Models_store.go_on store in
  Alcotest.check requests "the corrected file is read" (writes ~on:"r6" []) sent;
  let store, _ = Models_store.answered (saved ~undo:(Some []) "r6") store in
  let _, sent =
    read ~from:store { settings with revision = "r6"; changed_revision = None }
  in
  Alcotest.check requests "and what was held follows"
    (writes ~on:"r6" [ steps_of "main" (swapped settings) ])
    sent

let test_changes_wait_for_each_other () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let was = List.nth (specs settings "main") 0 in
  let store, sent =
    Models_store.ask
      (Change (Move_step { at = { owner = In_order "main"; step = 1; was }; by = Later }))
      store
  in
  Alcotest.check requests "the second one waits" [] sent;
  let store, _ = Models_store.answered (saved "r2") store in
  let store, sent = read ~from:store settings in
  Alcotest.check requests "a read that left before the save does not have it" [] sent;
  let last = first_at_the_end settings in
  let settings = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let _, sent = read ~from:store settings in
  Alcotest.check requests "it is made on what the first one left"
    (writes ~on:"r2" [ steps_of "main" last ])
    sent

let test_a_refusal_lands_on_its_line_with_the_choice () =
  let settings = Fixture.settings in
  let choice =
    Models_choice.start settings (Add (In_order "reviewers"))
    |> Models_choice.type_text "gpt-6.2-sol"
    |> Models_choice.turn_manner settings 5
  in
  match Models_decision.decide settings choice with
  | Save edit ->
      let store = Models_store.show (Model choice) (opened settings) in
      let store, _ = Models_store.ask_from (Some (Model choice)) (Change edit) store in
      Alcotest.(check bool) "the list closes while it is saved" true (store.panel = None);
      let refusal =
        Wire_models_answer.Effort_not_taken
          {
            place = { owner = Some (In_order "reviewers"); step = Some 3 };
            takes = [ Effort_low ];
          }
      in
      let store, sent = Models_store.answered (Ok (Refused [ refusal ])) store in
      Alcotest.check requests "nothing is sent" [] sent;
      Alcotest.(check bool) "the refusal is kept" true
        (why store = Some (Refused [ refusal ]));
      Alcotest.(check bool) "the person stands where the step would be" true
        (store.row = Some (Step { owner = In_order "reviewers"; step = 2 }));
      Alcotest.(check bool) "with what was chosen" true
        (store.panel = Some (Model choice))
  | Ask_first _ | Same_as_now | Nothing_chosen | No_window | No_tools ->
      Alcotest.fail "a model of the catalog can be saved"

(* Turning off its only account leaves an order with nobody. *)
let test_a_refusal_of_a_whole_order_lands_on_its_name () =
  let off = Models_edit.Set (Enable_account { account = "workshop"; enabled = false }) in
  let store, _ = Models_store.ask (Change off) (opened Fixture.settings) in
  let place : Wire_models_answer.place = { owner = Some (In_order "spare"); step = None } in
  let store, _ = Models_store.answered (Ok (Refused [ Nobody_answers { place } ])) store in
  Alcotest.(check bool) "the refusal names no step" true (store.row = Some (Order "spare"))

let test_a_missing_number_lands_on_its_account () =
  let leave = Models_edit.Leave_default { job = "workspace_memory_curator"; without = [] } in
  let store, _ = Models_store.ask (Change leave) (opened Fixture.settings) in
  let refused = Ok (Wire_models_answer.Refused [ Count_missing { account = "codex-home" } ]) in
  let store, _ = Models_store.answered refused store in
  Alcotest.(check bool) "it can be set there" true
    (store.row = Some (Account { service = "codex"; account = "codex-home" }))

(* The server passes over such a model while the job follows the order. *)
let test_a_copy_goes_without_a_model_that_cannot_do_the_job () =
  let job = "workspace_memory_curator" in
  let cannot step (spec : spec) : Wire_models_answer.refusal =
    let place : Wire_models_answer.place = { owner = Some (In_job job); step = Some step } in
    Cannot_judge { place; service = spec.service; model = spec.model }
  in
  let refuse specs store =
    Models_store.answered (Ok (Refused (List.mapi cannot specs))) store
  in
  let leave = Models_edit.Leave_default { job; without = [] } in
  let store, _ = Models_store.ask (Change leave) (opened Fixture.settings) in
  let all = specs Fixture.settings "main" in
  let store, asked = refuse (List.take 1 all) store in
  let rest = List.drop 1 all in
  Alcotest.check requests "the others are saved"
    (writes [ Set_job_steps { job; steps = Some rest } ])
    asked;
  let store, asked = refuse rest store in
  Alcotest.check requests "when none can do it there is nothing to save" [] asked;
  Alcotest.(check bool) "and a person reads why" true
    (match store.save.progress with
     | Stopped { why = Refused _; _ } -> true
     | Stopped _ | Quiet | Sending _ | Rereading _ | Settling _ -> false)

let test_an_unknown_window_is_asked_for () =
  let settings = Fixture.settings in
  let choice = Models_choice.start settings (Change (at settings "main" 2)) in
  let store, _ =
    Models_store.ask_from
      (Some (Model choice))
      (Change
         (Change_step
            {
              at = at settings "main" 2;
              call = { spec = List.hd (specs settings "main"); describe = None };
            }))
      (opened settings)
  in
  let refusal =
    Wire_models_answer.Unknown_window
      {
        place = { owner = Some (In_order "main"); step = Some 2 };
        service = "glm-coding";
        model = "glm-6";
      }
  in
  let store, _ = Models_store.answered (Ok (Refused [ refusal ])) store in
  Alcotest.(check bool) "the question is open" true
    (match store.panel with
     | Some (Model choice) -> Option.is_some choice.question
     | Some _ | None -> false)

let test_no_answer_is_not_called_a_failure () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let reason = Say.literal "timed out" in
  let store, sent =
    Models_store.answered (Error { reason; may_be_saved = true }) store
  in
  Alcotest.check requests "the settings are read, so the person sees what is there"
    read_them sent;
  let last = first_at_the_end settings in
  let saved = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, sent = read ~from:store saved in
  Alcotest.check requests "it had been saved, and is not sent by itself" [] sent;
  let _, sent = Models_store.go_on store in
  Alcotest.check requests "the person can still ask for one more"
    (writes ~on:"r2" [ steps_of "main" last ])
    sent

let test_it_reads_once_when_something_comes_back () =
  let store = opened Fixture.settings in
  let before = Fixture.now +. 60.0 and after = Fixture.now +. (31.0 *. 60.0) in
  Alcotest.(check bool) "nothing comes back yet" true
    (Models_store.due ~now:before store = None);
  match Models_store.due ~now:after store with
  | None -> Alcotest.fail "an account is back at 13:40"
  | Some store ->
      Alcotest.(check bool) "it is said once" true
        (Models_store.due ~now:after store = None)

let () =
  Alcotest.run "models save"
    [
      ( "one change",
        [
          Alcotest.test_case "undo" `Quick test_undo_goes_back_as_it_came;
          Alcotest.test_case "undo after somebody else's change" `Quick
            test_undo_asks_before_it_writes_over_a_later_change;
          Alcotest.test_case "a conflict elsewhere" `Quick
            test_a_conflict_sends_the_same_change_again;
          Alcotest.test_case "a conflict on the same order" `Quick
            test_a_conflict_on_the_same_order_asks;
          Alcotest.test_case "a conflict that changed nothing" `Quick
            test_a_conflict_that_changed_nothing_ends;
          Alcotest.test_case "a file changed outside" `Quick
            test_a_file_changed_outside_is_read_first;
          Alcotest.test_case "a file that cannot be used" `Quick
            test_a_file_that_cannot_be_used_is_read_again;
          Alcotest.test_case "no answer" `Quick test_no_answer_is_not_called_a_failure;
        ] );
      ( "several changes",
        [ Alcotest.test_case "wait" `Quick test_changes_wait_for_each_other ] );
      ( "a refusal",
        [
          Alcotest.test_case "on its line" `Quick
            test_a_refusal_lands_on_its_line_with_the_choice;
          Alcotest.test_case "of a whole order" `Quick
            test_a_refusal_of_a_whole_order_lands_on_its_name;
          Alcotest.test_case "of a missing number" `Quick
            test_a_missing_number_lands_on_its_account;
          Alcotest.test_case "of a model that cannot do a job" `Quick
            test_a_copy_goes_without_a_model_that_cannot_do_the_job;
          Alcotest.test_case "asks for the window" `Quick
            test_an_unknown_window_is_asked_for;
        ] );
      ( "reading",
        [
          Alcotest.test_case "when something comes back" `Quick
            test_it_reads_once_when_something_comes_back;
        ] );
    ]
