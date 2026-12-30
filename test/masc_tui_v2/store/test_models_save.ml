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
          Yojson.Safe.pretty_print ppf (body (prepare ~expected_revision changes))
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

(* As the server says it, so that nothing is tried that cannot be read. *)
let saved ?(undo : Yojson.Safe.t = `List undo_json) revision =
  let body : Yojson.Safe.t =
    `Assoc
      [
        ("ok", `Bool true);
        ("revision", `String revision);
        ("undo", undo);
        ("keys_left", `List []);
        ("warnings", `List []);
      ]
  in
  match Wire_models_answer.decode_saved ~status:200 (prepare ~expected_revision:"r1" (Edit [])) body with
  | Ok answer -> Ok answer
  | Error reason -> Alcotest.fail reason

let first_later settings : Models_save.action =
  Change (Move_step { at = at settings "main" 0; by = Later })

let swapped settings =
  match specs settings "main" with
  | first :: second :: rest -> second :: first :: rest
  | [] | [ _ ] -> Alcotest.fail "the fixture's order has three steps"

let why (store : Models_store.t) =
  match store.save.progress with
  | Stopped { why; _ } -> Some why
  | Quiet | Sending _ | Rereading _ | Settling _ | Unanswered _ -> None

(* The step that was first, at the end of the order. *)
let first_at_the_end settings =
  match specs settings "main" with
  | first :: rest -> rest @ [ first ]
  | [] -> Alcotest.fail "the fixture's order has three steps"

let goes way (store : Models_store.t) =
  not (List.is_empty (Models_save.ahead way store.save))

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
  let store, sent = Models_store.ask (Go Back) store in
  Alcotest.check requests "the server's own changes go back, on the new revision"
    [
      Settings
        (Write { expected_revision = "r2"; changes = Undo (undo_of_answer undo_json) });
    ]
    sent;
  let store, _ = Models_store.answered (saved ~undo:`Null "r3") store in
  Alcotest.(check (pair bool bool)) "what nothing turns round is not made again"
    (false, false)
    (goes Back store, goes Again store);
  let deed =
    Models_deed.of_edit Fixture.settings
      (Move_step { at = at Fixture.settings "main" 0; by = Later })
  in
  Alcotest.(check bool) "what went back is named" true
    (match store.save.said with
     | Some { what; warnings = _ } -> String.ends_with ~suffix:(deed.en ^ ".") what.en
     | None -> false);
  let store, _ = read ~from:store { settings with revision = "r3" } in
  let _, sent = Models_store.ask (Go Back) store in
  Alcotest.check requests "and sends nothing" [] sent

(* The settings [revision] left, where "main" reads this much. *)
let main_reads window ~revision (settings : Wire_models.t) =
  let sized (o : order) =
    if String.equal o.name "main" then { o with window = Some window } else o
  in
  { settings with revision; orders = List.map sized settings.orders }

let said (store : Models_store.t) =
  Option.map (fun ({ what; warnings = _ } : Models_save.said) -> what) store.save.said

(* A size can be typed and saved in one go, before anybody reads what it does. *)
let test_what_a_change_took_is_said_once_it_is_saved () =
  let settings = Fixture.settings in
  let edit = Models_edit.Move_step { at = at settings "main" 0; by = Later } in
  let with_main window = main_reads window ~revision:"r2" settings in
  let said_with after =
    let store, _ = Models_store.ask (Change edit) (opened settings) in
    let store, _ = Models_store.answered (saved "r2") store in
    said (fst (read ~from:store after))
  in
  let changed = Models_says.saved settings edit in
  Alcotest.(check bool) "an order that reads as much as before is no news" true
    (said_with (with_main 400_000) = Some changed);
  let shorter = with_main 100_000 in
  match Models_beyond.has_narrowed edit ~before:settings shorter with
  | [ took ] ->
      Alcotest.(check bool) "one that reads less is said with the change" true
        (said_with shorter = Some (Say.concat ~sep:" " [ changed; took ]))
  | [] | _ :: _ :: _ -> Alcotest.fail "one order reads less"

let test_what_an_account_took_is_said_too () =
  let settings = Fixture.settings in
  let target = Of_service { service = "claude-code"; way_in = Own_login } in
  let joining : Models_save.joining =
    { connection = { target; call = None }; label = "Team"; suggested = None }
  in
  let said_with window =
    let store, _ = Models_store.ask (Connect joining) (opened settings) in
    let store, _ = Models_store.answered (saved "r2") store in
    said (fst (read ~from:store (main_reads window ~revision:"r2" settings)))
  in
  Alcotest.(check bool) "an order that reads less is said with the account" true
    (said_with 100_000 <> said_with 400_000)

(* Going back and making the change again are the same request. *)
let test_what_going_back_took_is_said_too () =
  let store, _ = Models_store.ask (first_later Fixture.settings) (opened Fixture.settings) in
  let store, _ = Models_store.answered (saved "r2") store in
  let store, _ = read ~from:store (main_reads 400_000 ~revision:"r2" Fixture.settings) in
  let said_with ~revision window =
    let store, _ = Models_store.ask (Go Back) store in
    let store, _ = Models_store.answered (saved "r3") store in
    said (fst (read ~from:store (main_reads window ~revision Fixture.settings)))
  in
  let went_back = said_with ~revision:"r3" 400_000 in
  Alcotest.(check bool) "an order that reads less is said with what went back" true
    (said_with ~revision:"r3" 100_000 <> went_back);
  Alcotest.(check bool) "but not once somebody saved after it" true
    (said_with ~revision:"r9" 100_000 = went_back)

let test_what_somebody_else_took_is_not_said () =
  let settings = Fixture.settings in
  let edit = Models_edit.Move_step { at = at settings "main" 0; by = Later } in
  let sent, _ = Models_store.ask (Change edit) (opened settings) in
  (* Somebody saved after it, and only what both left is ever read. *)
  let theirs =
    saved_as "r3" ~name:"main" ~specs:(swapped settings) settings
    |> main_reads 100_000 ~revision:"r3"
  in
  let only_mine answer =
    let store, _ = Models_store.answered answer sent in
    said (fst (read ~from:store theirs)) = Some (Models_says.saved settings edit)
  in
  Alcotest.(check bool) "nor after the server said it was saved" true (only_mine (saved "r2"));
  let reason = Say.literal "timed out" in
  Alcotest.(check bool) "nor when nobody answered" true
    (only_mine (Error { reason; may_be_saved = true }))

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
  let store, sent = Models_store.ask (Go Back) store in
  Alcotest.check requests "it goes back on what the save left" (back "r2") sent;
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let store, sent = read ~from:store theirs in
  Alcotest.check requests "nothing is written over their change" [] sent;
  Alcotest.(check bool) "the person is asked" true (why store = Some Overtaken);
  let _, sent = Models_store.ask (Go Back) store in
  Alcotest.check requests "asking for it again is no answer" (back "r2") sent;
  let _, sent = Models_store.go_on store in
  Alcotest.check requests "and may still take it back" (back "r9") sent

let offers letter store =
  let { here; anywhere } : Models_keys.hints = Models_keys.hints store in
  List.mem_assoc letter (here @ anywhere)

let test_each_step_goes_on_what_the_one_before_it_left () =
  let settings = Fixture.settings in
  let lands revision store =
    let store, _ = Models_store.answered (saved revision) store in
    fst (read ~from:store { settings with revision })
  in
  let change store = fst (Models_store.ask (first_later settings) store) in
  let store = opened settings |> change |> lands "r2" |> change |> lands "r3" in
  let goes_on revision (action : Models_save.action) store =
    let store, sent = Models_store.ask action store in
    let changes = Undo (undo_of_answer undo_json) in
    Alcotest.check requests ("it goes on " ^ revision)
      [ Settings (Write { expected_revision = revision; changes }) ]
      sent;
    store
  in
  let keys store = (offers "u" store, offers "y" store) in
  let store = store |> goes_on "r3" (Go Back) |> lands "r4" in
  Alcotest.(check (pair bool bool)) "halfway there is a key each way" (true, true) (keys store);
  let store = store |> goes_on "r4" (Go Back) |> lands "r5" in
  Alcotest.(check (pair bool bool)) "at the end only one" (false, true) (keys store);
  store |> goes_on "r5" (Go Again) |> lands "r6" |> goes_on "r6" (Go Again) |> lands "r7"
  |> goes_on "r7" (Go Back) |> ignore

(* Two changes of this screen, and one of somebody else that is seen before or after the
   second. Yes to one of them is no yes to the other. *)
let test_each_step_is_asked_about_on_its_own () =
  let settings = Fixture.settings in
  let sees revision store = fst (read ~from:store { settings with revision }) in
  let lands revision store = sees revision (fst (Models_store.answered (saved revision) store)) in
  let change store = fst (Models_store.ask (first_later settings) store) in
  let goes_back store = Models_store.ask (Go Back) store in
  let on (sent : Models_request.t list) =
    List.filter_map
      (function
        | Models_request.Settings (Write { expected_revision; _ }) -> Some expected_revision
        | _ -> None)
      sent
  in
  let revisions = Alcotest.(list string) in
  let store = opened settings |> change |> lands "r2" |> change |> lands "r3" |> sees "r9" in
  let store, sent = goes_back store in
  Alcotest.check revisions "the last one goes on what it left" [ "r3" ] (on sent);
  let store = sees "r9" (fst (Models_store.answered (Ok Revision_conflict) store)) in
  let store, sent = Models_store.go_on store in
  Alcotest.check revisions "and on what is there after a yes" [ "r9" ] (on sent);
  let store, sent = goes_back (lands "r10" store) in
  Alcotest.check revisions "the one before it does not" [ "r3" ] (on sent);
  let store = sees "r10" (fst (Models_store.answered (Ok Revision_conflict) store)) in
  Alcotest.(check bool) "the person is asked about that one too" true (why store = Some Overtaken);
  let store = opened settings |> change |> lands "r2" |> sees "r9" |> change |> lands "r10" in
  let store, sent = goes_back store in
  Alcotest.check revisions "a change on top of theirs goes back by itself" [ "r10" ] (on sent);
  let _, sent = goes_back (lands "r11" store) in
  Alcotest.check revisions "the one below theirs is still from before it" [ "r2" ] (on sent)

(* A key that is held down asks for it again before the first answer is there. *)
let test_a_held_undo_asks_once () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (saved "r2") store in
  let settings = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, _ = read ~from:store settings in
  let press store = fst (Models_store.ask (Go Back) store) in
  let store = press (press (press store)) in
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let store, sent = read ~from:store { settings with revision = "r9" } in
  Alcotest.check requests "nothing goes on without the person" [] sent;
  Alcotest.(check bool) "the person is asked" true (why store = Some Overtaken);
  Alcotest.(check (pair bool bool)) "and answers with another key" (false, true)
    (offers "u" store, offers "s" store);
  let store, _ = Models_store.go_on store in
  let store, _ = Models_store.answered (saved "r10") store in
  let _, sent = read ~from:store { settings with revision = "r10" } in
  Alcotest.check requests "and what went back is not changed again" [] sent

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
  let store, _ = Models_store.answered (Ok (Refused [])) store in
  let store, sent = Models_store.let_go store in
  Alcotest.check requests "letting go sends nothing" [] sent;
  Alcotest.(check bool) "and forgets it" true (store.save.progress = Quiet)

let test_a_conflict_that_changed_nothing_ends () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let store, sent = read ~from:store settings in
  Alcotest.check requests "the same revision would be refused again" [] sent;
  Alcotest.(check bool) "so it waits for the person" true
    (why store = Some (Not_saved None))

let changed revision : Wire_models.file = Unread { revision; is_running = true }

let test_a_file_changed_outside_is_read_first () =
  let settings = { Fixture.settings with file = changed "r5" } in
  let store, sent = Models_store.ask (first_later settings) (opened settings) in
  Alcotest.check requests "nothing is saved on a file the server has not read" [] sent;
  let store, sent = Models_store.go_on store in
  Alcotest.check requests "the server is told to read it" (writes ~on:"r5" []) sent;
  let store, _ = Models_store.answered (saved ~undo:(`List []) "r5") store in
  let _, sent =
    read ~from:store { settings with revision = "r5"; file = Running }
  in
  Alcotest.check requests "and then what was held is sent"
    (writes ~on:"r5" [ steps_of "main" (swapped settings) ])
    sent

(* The account waits for the file that is read before it, and nobody hears that it was
   read. *)
let test_an_account_that_was_not_sent_is_not_lost () =
  let settings = { Fixture.settings with file = changed "r5" } in
  let account : connection =
    { target = Of_service { service = "claude-code"; way_in = Own_login }; call = None }
  in
  let connects : Models_save.action =
    Connect { connection = account; label = "Team"; suggested = None }
  in
  let store, sent = Models_store.ask connects (opened settings) in
  Alcotest.check requests "the file is read first" (writes ~on:"r5" []) sent;
  let reason = Say.literal "timed out" in
  let store, _ = Models_store.answered (Error { reason; may_be_saved = true }) store in
  let store, _ = read ~from:store { settings with revision = "r5"; file = Running } in
  Alcotest.(check bool) "the account does not count as connected" true
    (Models_save.unsaved store.save = [ connects ]);
  let _, sent = Models_store.go_on store in
  let connect_it : Models_request.t =
    let changes = Connect { account; along = [] } in
    Settings (Write { expected_revision = "r5"; changes })
  in
  Alcotest.check requests "and can still be sent" [ connect_it ] sent

let test_a_file_that_cannot_be_used_is_read_again () =
  let settings = { Fixture.settings with file = changed "r5" } in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.go_on store in
  let store, sent = Models_store.answered (Ok (Refused [])) store in
  Alcotest.check requests "what was held is not sent on it" [] sent;
  let corrected = { settings with file = changed "r6" } in
  let store, _ = read ~from:store corrected in
  let store, sent = Models_store.go_on store in
  Alcotest.check requests "the corrected file is read" (writes ~on:"r6" []) sent;
  let store, _ = Models_store.answered (saved ~undo:(`List []) "r6") store in
  let _, sent =
    read ~from:store { settings with revision = "r6"; file = Running }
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

type event =
  | Cap of int  (** The person chooses another size. *)
  | Undo_key
  | Redo_key
  | Saved  (** The server saves what is out, and the settings are read. *)
  | Changed_nothing  (** They were like that already. *)
  | Declined
  | No_answer
  | Not_there  (** The settings are read, and what got no answer is not in them. *)
  | Send_again  (** The person sends what stopped once more. *)
  | Put_away  (** The person closes what stopped. *)

(* What the server is sent, one after another. What takes a save back is known by the
   number of that save. *)
let goes_out events =
  let settings = Fixture.settings in
  let back number : Yojson.Safe.t = `Assoc [ ("change", `Int number) ] in
  let step (store, sent, number) event =
    let left number =
      if number = 0 then settings
      else { settings with revision = Printf.sprintf "s%d" number }
    in
    let answered number undo =
      let settings = left number in
      let answer = saved ~undo:(`List undo) settings.revision in
      let store, _ = Models_store.answered answer store in
      (read ~from:store settings, number)
    in
    let (store, requests), number =
      match event with
      | Cap tokens ->
          let cap = Set_context_cap { tokens = Some tokens } in
          (Models_store.ask (Change (Set cap)) store, number)
      | Undo_key -> (Models_store.ask (Go Back) store, number)
      | Redo_key -> (Models_store.ask (Go Again) store, number)
      | Saved -> answered (number + 1) [ back (number + 1) ]
      | Changed_nothing -> answered number []
      | Declined -> (Models_store.answered (Ok (Refused [])) store, number)
      | No_answer ->
          let reason = Say.literal "timed out" in
          (Models_store.answered (Error { reason; may_be_saved = true }) store, number)
      | Not_there -> (read ~from:store (left number), number)
      | Send_again -> (Models_store.go_on store, number)
      | Put_away -> (Models_store.let_go store, number)
    in
    let said : Models_request.t -> string option = function
      | Settings
          (Write
             { changes = Edit [ Setting (Set_context_cap { tokens = Some tokens }) ]; _ })
        ->
          Some (string_of_int tokens)
      | Settings (Write { changes; _ }) ->
          Some
            Yojson.Safe.(
              body (prepare ~expected_revision:"" changes) |> Util.member "changes" |> to_string)
      | _ -> None
    in
    (store, sent @ List.filter_map said requests, number)
  in
  let store, sent, _ = List.fold_left step (opened settings, [], 0) events in
  (sent, (goes Back store, goes Again store))

let test_what_goes_out_in_which_order () =
  let back number = Printf.sprintf {|[{"change":%d}]|} number in
  List.iter
    (fun (says, events, sent, ways) ->
      Alcotest.(check (pair (list string) (pair bool bool))) says (sent, ways)
        (goes_out events))
    [
      ( "what waited goes before what is chosen after it",
        [ Cap 1; Cap 2; Declined; Cap 3; Saved; Saved ],
        [ "1"; "2"; "3" ],
        (true, false) );
      ( "a save that changes nothing leaves the one before it to take back",
        [ Cap 1; Cap 1; Saved; Changed_nothing; Undo_key ],
        [ "1"; "1"; back 1 ],
        (true, false) );
      ( "pressed over and over, it goes back once",
        [ Cap 1; Saved; Undo_key; Undo_key; Undo_key; Saved ],
        [ "1"; back 1 ],
        (false, true) );
      ( "also before the change itself is saved",
        [ Cap 1; Undo_key; Undo_key; Saved; Saved ],
        [ "1"; back 1 ],
        (false, true) );
      ( "pressed again once it went back, it takes the save before it back",
        [ Cap 1; Saved; Cap 2; Saved; Undo_key; Saved; Undo_key; Saved; Undo_key ],
        [ "1"; "2"; back 2; back 1 ],
        (false, true) );
      ( "the saves are made again in the order they were made",
        [
          Cap 1; Saved; Cap 2; Saved;
          Undo_key; Saved; Undo_key; Saved;
          Redo_key; Saved; Redo_key; Saved; Undo_key; Saved;
        ],
        [ "1"; "2"; back 2; back 1; back 4; back 3; back 6 ],
        (true, true) );
      ( "a new change leaves nothing to make again",
        [ Cap 1; Saved; Undo_key; Saved; Cap 2; Saved; Redo_key ],
        [ "1"; back 1; "2" ],
        (true, false) );
      ( "one that the server refuses to take back is as far as it goes",
        [ Cap 1; Saved; Cap 2; Saved; Undo_key; Declined; Put_away; Undo_key ],
        [ "1"; "2"; back 2 ],
        (false, false) );
      ( "a change in between is taken back on its own",
        [ Cap 1; Saved; Undo_key; Cap 2; Undo_key; Saved; Saved; Saved ],
        [ "1"; back 1; "2"; back 3 ],
        (false, true) );
      ( "what was refused is not taken back, nor the save before it",
        [ Cap 1; Saved; Cap 2; Undo_key; Undo_key; Declined ],
        [ "1"; "2" ],
        (true, false) );
      ( "nor when no answer came and the person put it away",
        [ Cap 1; Saved; Cap 2; No_answer; Undo_key; Put_away ],
        [ "1"; "2" ],
        (true, false) );
      ( "nor when it turns out not to be there and another is chosen",
        [ Cap 1; Saved; Cap 2; No_answer; Undo_key; Not_there; Cap 3; Saved; Undo_key ],
        [ "1"; "2"; "3"; back 2 ],
        (true, false) );
      ( "nor when it is sent once more",
        [ Cap 1; Saved; Cap 2; No_answer; Undo_key; Not_there; Send_again; Saved ],
        [ "1"; "2"; "2" ],
        (true, false) );
      ( "after a refusal it is what waited that goes back",
        [ Cap 1; Saved; Cap 2; Cap 3; Declined; Undo_key; Undo_key; Saved; Saved ],
        [ "1"; "2"; "3"; back 2 ],
        (true, true) );
      ( "nothing is changed again when somebody else had taken it back",
        [ Cap 1; Saved; Undo_key; Changed_nothing; Redo_key ],
        [ "1"; back 1 ],
        (false, false) );
    ]

(* As a panel says it. *)
let refused_with refusal ~is_earlier : Models_store.setback option =
  Some { what = Change { refusals = [ refusal ]; on = "r1" }; is_earlier }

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
      Alcotest.(check bool) "the person stands where the step would be" true
        (store.place.row = Some (Step (at settings "reviewers" 2)));
      Alcotest.(check bool) "with what was chosen, and why it was not saved" true
        (store.panel = Some (Model choice)
        && store.setback = refused_with refusal ~is_earlier:false);
      let goes_on change = Models_store.change (Model (change choice)) store in
      Alcotest.(check (list bool)) "it is said of that model, and not of the next one"
        [ true; false ]
        (List.map
           (fun (store : Models_store.t) -> Option.is_some store.setback)
           [
             goes_on (Models_choice.turn_manner settings 1);
             goes_on (Models_choice.move settings 1);
           ]);
      let left = Models_store.(move 1 (close store)) in
      let read_again, sent = read ~from:left settings in
      Alcotest.check requests "nothing goes out by itself" [] sent;
      Alcotest.(check bool) "once it is closed it does not come back" true
        (read_again.panel = None && read_again.setback = None
        && read_again.place.row = left.place.row)
  | Make _ | Ask_first _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
      Alcotest.fail "a model of the catalog can be saved"

(* Turning off its only account leaves an order with nobody. *)
let test_a_refusal_of_a_whole_order_lands_on_its_name () =
  let off = Models_edit.Set (Enable_account { account = "workshop"; enabled = false }) in
  let store, _ = Models_store.ask (Change off) (opened Fixture.settings) in
  let place : Wire_models_answer.place = { owner = Some (In_order "spare"); step = None } in
  let store, _ = Models_store.answered (Ok (Refused [ Nobody_answers { place } ])) store in
  Alcotest.(check bool) "the refusal names no step" true (store.place.row = Some (Order "spare"))

(* The server counts the steps as they were sent. *)
let test_a_refusal_of_a_moved_step_lands_on_that_step () =
  let settings = Fixture.settings in
  let refused_at step (store : Models_store.t) =
    let refusal =
      Wire_models_answer.Effort_not_taken
        { place = { owner = Some (In_order "main"); step = Some step }; takes = [] }
    in
    (fst (Models_store.answered (Ok (Refused [ refusal ])) store)).place.row
  in
  let moved = fst (Models_store.ask (first_later settings) (opened settings)) in
  Alcotest.(check bool) "the first step was sent as the second" true
    (refused_at 1 moved = Some (Step (at settings "main" 0)));
  let without = Models_edit.Remove_step (at settings "main" 0) in
  let removed = fst (Models_store.ask (Change without) (opened settings)) in
  Alcotest.(check bool) "the second one was sent as the first" true
    (refused_at 0 removed = Some (Step (at settings "main" 1)))

let refused_step : Wire_models_answer.refusal =
  Effort_not_taken
    { place = { owner = Some (In_order "main"); step = Some 0 }; takes = [ Effort_low ] }

let another_effort settings =
  let at = at settings "main" 0 in
  let choice =
    Models_choice.turn_manner settings 1 (Models_choice.start settings (Change at))
  in
  match Models_decision.decide settings choice with
  | Save edit -> (Models_panel.Model choice, edit)
  | Make _ | Ask_first _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
      Alcotest.fail "another effort is a change"

let test_a_refused_change_does_not_take_the_next_one_along () =
  let settings = Fixture.settings in
  let panel, edit = another_effort settings in
  let store, _ = Models_store.ask_from (Some panel) (Change edit) (opened settings) in
  let reviewers = at settings "reviewers" 0 in
  let store, sent =
    Models_store.ask (Change (Move_step { at = reviewers; by = Later })) store
  in
  Alcotest.check requests "the second change waits" [] sent;
  let store, sent = Models_store.answered (Ok (Refused [ refused_step ])) store in
  let reversed =
    match specs settings "reviewers" with
    | first :: second :: rest -> second :: first :: rest
    | [] | [ _ ] -> Alcotest.fail "the fixture's order has three steps"
  in
  Alcotest.check requests "and is sent all the same"
    (writes [ steps_of "reviewers" reversed ])
    sent;
  Alcotest.(check bool) "while the first one is open again with its reason" true
    (store.panel = Some panel && store.setback = refused_with refused_step ~is_earlier:false)

(* What is open was chosen later, so it stays. *)
let test_a_refusal_does_not_close_what_was_opened_since () =
  let settings = Fixture.settings in
  let panel, edit = another_effort settings in
  let store, _ = Models_store.ask_from (Some panel) (Change edit) (opened settings) in
  let writing = Models_panel.find_keeper "writer" in
  let store, _ =
    Models_store.answered (Ok (Refused [ refused_step ])) (Models_store.show writing store)
  in
  Alcotest.(check bool) "the search is still there" true (store.panel = Some writing);
  Alcotest.(check bool) "and says it is about an earlier change" true
    (store.setback = refused_with refused_step ~is_earlier:true)

let test_the_cursor_goes_along_until_the_person_moves () =
  let settings = Fixture.settings in
  let first = Models_rows.Line (Step (at settings "main" 0)) in
  let on_first = Models_store.stand_on first (opened settings) in
  let lands specs store =
    let store, _ = Models_store.answered (saved "r2") store in
    fst (read ~from:store (saved_as "r2" ~name:"main" ~specs settings))
  in
  let asked = fst (Models_store.ask (first_later settings) on_first) in
  let step_of (store : Models_store.t) = Option.bind store.place.row Models_rows.step in
  Alcotest.(check bool) "it stays on the step that moved" true
    (step_of (lands (swapped settings) asked)
    = Some { (at settings "main" 0) with step = 1 });
  let more = List.nth (specs settings "긴 글") 1 in
  let longer = specs settings "main" @ [ more ] in
  let add = Models_edit.Add_step { owner = In_order "main"; call = { spec = more; describe = None } } in
  let adding = fst (Models_store.ask (Change add) on_first) in
  Alcotest.(check bool) "it goes to a step that was added" true
    (step_of (lands longer adding) = Some { owner = In_order "main"; step = 3; was = more });
  let elsewhere = Models_store.move 5 adding in
  Alcotest.(check bool) "and stays where the person went meanwhile" true
    ((lands longer elsewhere).place.row = elsewhere.place.row)

let test_the_cursor_stays_beside_a_step_that_says_the_same () =
  let with_values = List.hd (specs Fixture.settings "quick-answers") in
  let plain = { with_values with request = [] } in
  let has revision specs =
    let of_order (o : order) =
      if String.equal o.name "quick-answers" then
        let like = List.hd o.steps in
        { o with steps = List.map (fun spec -> { like with spec }) specs }
      else o
    in
    { Fixture.settings with revision; orders = List.map of_order Fixture.settings.orders }
  in
  let settings = has "r1" [ plain; with_values ] in
  let second = at settings "quick-answers" 1 in
  let store = Models_store.stand_on (Line (Step second)) (opened settings) in
  let store, _ = Models_store.ask (Change (Drop_values second)) store in
  let store, _ = Models_store.answered (saved "r2") store in
  let store, _ = read ~from:store (has "r2" [ plain; plain ]) in
  Alcotest.(check bool) "it is on the step whose values went" true
    (store.place.row = Some (Step { second with was = plain }))

let test_a_missing_number_lands_on_its_account () =
  let leave = Models_edit.Leave_default { job = "workspace_memory_curator"; without = [] } in
  let store, _ = Models_store.ask (Change leave) (opened Fixture.settings) in
  let refused = Ok (Wire_models_answer.Refused [ Count_missing { account = "codex-home" } ]) in
  let store, _ = Models_store.answered refused store in
  Alcotest.(check bool) "it can be set there" true
    (store.place.row = Some (Account { service = "codex"; account = "codex-home" }))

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
  Alcotest.(check bool) "the cursor still goes along" true
    (match store.asked with [ (_, { follows; _ }) ] -> follows | [] | _ :: _ -> false);
  let rest = List.drop 1 all in
  Alcotest.check requests "the others are saved"
    (writes [ Set_job_steps { job; steps = Some rest } ])
    asked;
  let store, asked = refuse rest store in
  Alcotest.check requests "when none can do it there is nothing to save" [] asked;
  Alcotest.(check bool) "and a person reads why" true
    (match store.save.progress with
     | Stopped { why = Refused _; _ } -> true
     | Stopped _ | Quiet | Sending _ | Rereading _ | Settling _ | Unanswered _ -> false)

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

let test_a_file_leaves_the_undo_as_it_is () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (saved "r2") store in
  let settings = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, _ = read ~from:store { settings with file = changed "r5" } in
  let store, _ = Models_store.ask Read_file store in
  let store, _ = Models_store.answered (saved ~undo:(`List []) "r5") store in
  let store, _ = read ~from:store { settings with revision = "r5" } in
  let _, sent = Models_store.ask (Go Back) store in
  Alcotest.check requests "the save before it can still be taken back"
    [
      Settings
        (Write { expected_revision = "r2"; changes = Undo (undo_of_answer undo_json) });
    ]
    sent

(* Somebody takes the last save back while the file has changed outside, and says that
   the file may be read first. *)
let undo_on_a_changed_file () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let store, _ = Models_store.answered (saved "r2") store in
  let settings = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, _ = read ~from:store { settings with file = changed "r5" } in
  let store, sent = Models_store.ask (Go Back) store in
  Alcotest.check requests "nothing goes back over a file nobody has read" [] sent;
  let store, sent = Models_store.go_on store in
  Alcotest.check requests "the file is read first" (writes ~on:"r5" []) sent;
  (settings, store)

let test_an_undo_ends_with_a_file_that_is_refused () =
  let settings, store = undo_on_a_changed_file () in
  let store, _ = Models_store.answered (Ok (Refused [])) store in
  Alcotest.(check bool) "it can be asked for again" true (offers "u" store);
  let store, _ = read ~from:store settings in
  Alcotest.check requests "but does not go back when the question is closed" []
    (snd (Models_store.let_go store));
  let store, _ = Models_store.ask (first_later settings) store in
  let store, _ = Models_store.answered (saved "r6") store in
  Alcotest.check requests "nor after the next change" []
    (snd (read ~from:store { settings with revision = "r6" }))

let test_an_undo_is_left_when_a_file_was_read_without_an_answer () =
  let settings, store = undo_on_a_changed_file () in
  let reason = Say.literal "timed out" in
  let store, _ = Models_store.answered (Error { reason; may_be_saved = true }) store in
  let store, sent = read ~from:store { settings with revision = "r5" } in
  Alcotest.check requests "it does not go back by itself" [] sent;
  Alcotest.(check bool) "it can be asked for again" true (offers "u" store);
  Alcotest.check requests "and is the save it was"
    [
      Settings
        (Write { expected_revision = "r2"; changes = Undo (undo_of_answer undo_json) });
    ]
    (snd (Models_store.ask (Go Back) store))

let test_no_answer_is_looked_up () =
  let settings = Fixture.settings in
  let store, _ = Models_store.ask (first_later settings) (opened settings) in
  let reason = Say.literal "timed out" in
  let store, sent =
    Models_store.answered (Error { reason; may_be_saved = true }) store
  in
  let is_known (store : Models_store.t) =
    match store.save.progress with
    | Unanswered { since; _ } -> Some since
    | Quiet | Sending _ | Rereading _ | Settling _ | Stopped _ -> None
  in
  Alcotest.check requests "the settings are read before anything is said of it" read_them
    sent;
  Alcotest.(check bool) "until then nobody knows" true (is_known store = Some Not_read);
  let same, _ = read ~from:store settings in
  Alcotest.(check bool) "it was not saved when they are as before" true
    (is_known same = Some As_before);
  let _, sent = Models_store.go_on same in
  Alcotest.check requests "and the person can send it again"
    (writes [ steps_of "main" (swapped settings) ])
    sent;
  let theirs =
    saved_as "r9" ~name:"reviewers" ~specs:(List.rev (specs settings "reviewers")) settings
  in
  Alcotest.(check bool) "somebody else's change does not answer it" true
    (is_known (fst (read ~from:store theirs)) = Some Moved_on);
  let saved = saved_as "r2" ~name:"main" ~specs:(swapped settings) settings in
  let store, sent = read ~from:store saved in
  Alcotest.check requests "nothing is sent when the settings have it" [] sent;
  Alcotest.(check bool) "and it is said to be saved" true
    (store.save.progress = Quiet && Option.is_some store.save.said)

(* A change that waits was made on the settings of its workspace, and what is
   open can hold a key. *)
let test_another_workspace_starts_empty () =
  let server ?(process = "first") masc_root : Wire_common.workspace_identity =
    { instance_id = Some process; base_path = "/w"; masc_root; workspace_sha256 = None }
  in
  let here = Models_store.in_workspace (server "/w/.masc") (opened Fixture.settings) in
  let store =
    fst (Models_store.ask (first_later Fixture.settings) here)
    |> Models_store.show (Models_panel.find_keeper "writer")
  in
  let is_kept (after : Models_store.t) =
    after.save = store.save && after.panel = store.panel && after.place = store.place
  in
  Alcotest.(check bool) "another process of its server is not another workspace" true
    (is_kept (Models_store.in_workspace (server ~process:"second" "/w/.masc") store));
  let elsewhere = Models_store.in_workspace (server "/elsewhere/.masc") store in
  Alcotest.(check bool) "nothing of the one before is left" true
    (Models_store.rows elsewhere = []
    && elsewhere.save = Models_save.quiet
    && elsewhere.asked = [] && elsewhere.panel = None);
  let _, sent = Models_store.answered (saved "r2") elsewhere in
  Alcotest.check requests "and an answer about it does nothing" [] sent

(* What a provider says of an allowance is over then, whoever it is. *)
let test_it_reads_again_when_an_allowance_starts_over () =
  let settings = Fixture.settings in
  let only_usage (a : account) = { a with standing = None } in
  let quiet (s : service) = { s with accounts = List.map only_usage s.accounts } in
  let store =
    opened { settings with orders = []; keepers = []; services = List.map quiet settings.services }
  in
  Alcotest.(check (option (float 0.0))) "at 13:40" (Some (Fixture.now +. (30.0 *. 60.0)))
    store.wake_at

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
          Alcotest.test_case "what it took" `Quick
            test_what_a_change_took_is_said_once_it_is_saved;
          Alcotest.test_case "what an account took" `Quick
            test_what_an_account_took_is_said_too;
          Alcotest.test_case "what going back took" `Quick
            test_what_going_back_took_is_said_too;
          Alcotest.test_case "what somebody else took" `Quick
            test_what_somebody_else_took_is_not_said;
          Alcotest.test_case "undo after somebody else's change" `Quick
            test_undo_asks_before_it_writes_over_a_later_change;
          Alcotest.test_case "undo and redo, step by step" `Quick
            test_each_step_goes_on_what_the_one_before_it_left;
          Alcotest.test_case "a yes is for one step" `Quick
            test_each_step_is_asked_about_on_its_own;
          Alcotest.test_case "an undo that is held down" `Quick test_a_held_undo_asks_once;
          Alcotest.test_case "a conflict elsewhere" `Quick
            test_a_conflict_sends_the_same_change_again;
          Alcotest.test_case "a conflict on the same order" `Quick
            test_a_conflict_on_the_same_order_asks;
          Alcotest.test_case "a conflict that changed nothing" `Quick
            test_a_conflict_that_changed_nothing_ends;
          Alcotest.test_case "a file changed outside" `Quick
            test_a_file_changed_outside_is_read_first;
          Alcotest.test_case "an account that was not sent" `Quick
            test_an_account_that_was_not_sent_is_not_lost;
          Alcotest.test_case "a file that cannot be used" `Quick
            test_a_file_that_cannot_be_used_is_read_again;
          Alcotest.test_case "a file read after a save" `Quick
            test_a_file_leaves_the_undo_as_it_is;
          Alcotest.test_case "an undo and a file that is refused" `Quick
            test_an_undo_ends_with_a_file_that_is_refused;
          Alcotest.test_case "an undo and a file without an answer" `Quick
            test_an_undo_is_left_when_a_file_was_read_without_an_answer;
          Alcotest.test_case "no answer" `Quick test_no_answer_is_looked_up;
        ] );
      ( "several changes",
        [
          Alcotest.test_case "wait" `Quick test_changes_wait_for_each_other;
          Alcotest.test_case "and their order" `Quick test_what_goes_out_in_which_order;
          Alcotest.test_case "and the cursor" `Quick
            test_the_cursor_goes_along_until_the_person_moves;
          Alcotest.test_case "a step like the one before it" `Quick
            test_the_cursor_stays_beside_a_step_that_says_the_same;
        ] );
      ( "a refusal",
        [
          Alcotest.test_case "on its line" `Quick
            test_a_refusal_lands_on_its_line_with_the_choice;
          Alcotest.test_case "of a whole order" `Quick
            test_a_refusal_of_a_whole_order_lands_on_its_name;
          Alcotest.test_case "of a step that moved" `Quick
            test_a_refusal_of_a_moved_step_lands_on_that_step;
          Alcotest.test_case "with another change behind it" `Quick
            test_a_refused_change_does_not_take_the_next_one_along;
          Alcotest.test_case "with something else open" `Quick
            test_a_refusal_does_not_close_what_was_opened_since;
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
          Alcotest.test_case "when an allowance starts over" `Quick
            test_it_reads_again_when_an_allowance_starts_over;
          Alcotest.test_case "in another workspace" `Quick
            test_another_workspace_starts_empty;
        ] );
    ]
