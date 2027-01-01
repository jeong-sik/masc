(* An account is connected on the Models screen, somebody gets into it, it is
   asked for an answer, and it is taken out again. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

(* {1 A person at the screen} *)

let read settings store =
  let observed_at = Clock.Mono.of_ns 1_000_000_000L in
  Models_store.arrived ~now:Fixture.now ~observed_at settings store

let opened settings = fst (read settings Models_store.empty)

let plain key : Keymap.Input.key_event =
  { key; mods = { ctrl = false; alt = false; shift = false } }

let letters text =
  List.init (String.length text) (fun i ->
      plain (Keymap.Input.Char (String.make 1 text.[i])))

let enter = plain Enter
let down = plain Down
let escape = plain Escape

let ctrl letter : Keymap.Input.key_event =
  { key = Char letter; mods = { ctrl = true; alt = false; shift = false } }

let press keys store =
  List.fold_left
    (fun (store, sent) key ->
      match Models_keys.press ~page:10 key store with
      | Some (store, requests) -> (store, sent @ requests)
      | None -> Alcotest.fail "the screen has a use for each of these keys")
    (store, []) keys

let told step store = fst (step store)

let paste text store =
  match Models_keys.paste text store with
  | Taken store -> store
  | Nothing_open | Not_taken -> Alcotest.fail "what is open takes text"

(* The window to connect an account, with what the server found. *)
let looking settings =
  fst (press (letters "a") (opened settings))
  |> told (Models_joining.connections (Ok Fixture.connections))

let pick query = press (letters query @ [ enter ]) (looking Fixture.settings)
let account ~service name = Models_rows.Account { service; account = name }
let on row = Models_store.stand_on (Line row) (opened Fixture.settings)

let open_now (store : Models_store.t) =
  match store.panel with
  | Some panel -> panel
  | None -> Alcotest.fail "a window is open over the screen"

let entry store =
  match open_now store with
  | Get_in { entry; _ } -> entry
  | _ -> Alcotest.fail "the window to get into an account is open"

let typed store =
  match (entry store).way with
  | Key { text; _ } -> text
  | Command _ | Login _ -> Alcotest.fail "a key"

let checked store =
  match open_now store with
  | Check check -> check
  | _ -> Alcotest.fail "the window that asks for an answer is open"

let shown : Models_request.t -> string = function
  | Settings Read -> "read the settings"
  | Read_key_settings { attempt; before } -> Printf.sprintf "read for key %d after %s" attempt before
  | Settings (Write { expected_revision; changes }) ->
      Yojson.Safe.to_string (body (prepare ~expected_revision changes))
  | Connections -> "read what can be connected"
  | Ask { attempt; revision; steps } ->
      Printf.sprintf "ask %d on %s: %s" attempt revision (Yojson.Safe.to_string (steps_json steps))
  | Sign_in { attempt; into = New_account name | Account { account = name; _ } } ->
      Printf.sprintf "sign in %d: %s" attempt name
  | Hang_up -> "hang up"
  | Write_to_login { attempt; login; _ } -> Printf.sprintf "write to %d, %s" attempt login
  | Look_up_login { attempt; started } -> Printf.sprintf "look %d up, %s" attempt started.login_id
  | Stop_login { attempt; login } -> Printf.sprintf "stop %d, %s" attempt login
  | Replace_key { attempt; account; _ } ->
      Printf.sprintf "replace %d: the key of %s" attempt account
  | Remove_login { attempt; service; login } ->
      Printf.sprintf "remove %d: %s of %s" attempt login service
  | List_models request -> "list the models of " ^ request.account
  | Open_page page -> "open " ^ (page :> string)
  | Copy text -> "copy " ^ text

let requests =
  Alcotest.list
    (Alcotest.testable (fun ppf r -> Format.pp_print_string ppf (shown r)) ( = ))

let connects ?(on = "r1") ?call ?(along = []) service way_in : Models_request.t list =
  let account = { target = Of_service { service; way_in }; call } in
  [ Settings (Write { expected_revision = on; changes = Connect { account; along } }) ]

let refused refusals = told (Models_store.answered (Ok (Refused refusals)))

let undo = undo_of_answer [ `Assoc [ ("change", `String "disconnect_account") ] ]

(* The account was connected, and nothing that has it is read yet. *)
let joined name ~orders store =
  let places : Wire_models_answer.places = { orders; jobs = []; seats = [] } in
  let answer =
    Wire_models_answer.Saved
      {
        revision = "r2";
        undo = Some undo;
        keys_left = []; warnings = [];
        connected = Some { account = name; places };
      }
  in
  let store, sent = Models_store.answered (Ok answer) store in
  Alcotest.check requests "the settings are read" [ Settings Read ] sent;
  store

(* The settings that have it are read, too. *)
let connected ?settings ~service name ~orders store =
  let settings =
    Option.value settings ~default:(Fixture.with_account ~service name Fixture.settings)
  in
  read settings (joined name ~orders store)

let order name =
  List.find (fun (o : order) -> String.equal o.name name) Fixture.settings.orders

let steps_of name = List.map (fun (s : step) -> s.spec) (order name).steps

(* All three orders follow the accounts of this service in the fixture. *)
let codex_orders = [ "main"; "reviewers"; "trial" ]

(* {1 Connecting} *)

let test_a_login_that_is_here () =
  let store, sent = pick "second@example" in
  Alcotest.check requests "one key connects it" (connects "codex" (Kept_login "codex-2"))
    sent;
  let store, sent = connected ~service:"codex" "codex-2" ~orders:codex_orders store in
  let first = List.hd (steps_of "main") in
  Alcotest.check requests "its first step is asked, on the new account alone"
    [ Ask { attempt = 1; revision = "r2"; steps = [ { first with accounts = Some [ "codex-2" ] } ] } ]
    sent;
  Alcotest.(check bool) "the person stands on the account" true
    (store.place.row = Some (account ~service:"codex" "codex-2"));
  let answered : Wire_model_check.outcome =
    Answered { account = "codex-2"; model = None; seconds = 2.0 }
  in
  let store =
    told (Models_joining.check_told ~attempt:1 { step = 0; outcome = answered }) store
  in
  Alcotest.(check bool) "and what came of it is on its line" true
    (List.map
       (fun (l : Models_check.line) -> l.outcome = Some answered)
       (checked store).lines
     = [ true ]);
  let _, sent = press (letters "u") store in
  Alcotest.check requests "one key takes the connection back"
    [ Hang_up; Settings (Write { expected_revision = "r2"; changes = Undo undo }) ]
    sent

(* Something was changed while the account was on its way. *)
let test_only_the_connection_goes_back () =
  let cap = Set_context_cap { tokens = Some 100_000 } in
  let connecting, _ = press [ escape ] (fst (pick "second@example")) in
  let store, _ = Models_store.ask (Change (Set cap)) connecting in
  let store, _ = connected ~service:"codex" "codex-2" ~orders:codex_orders store in
  let goes_back store = snd (press (letters "u") store) in
  let checking = checked store in
  Alcotest.check requests "the change is not taken back while it is saved" []
    (goes_back store);
  let settings = Fixture.with_account ~service:"codex" "codex-2" Fixture.settings in
  let changed = { settings with revision = "r3"; context_cap = Some 100_000 } in
  let undo_cap = undo_of_answer [ `Assoc [ ("change", `String "set_context_cap") ] ] in
  let answer : Wire_models_answer.answer =
    Saved { revision = "r3"; undo = Some undo_cap; keys_left = []; warnings = []; connected = None }
  in
  let store, sent = read changed (fst (Models_store.answered (Ok answer) store)) in
  Alcotest.check requests "the earlier check is stopped" [ Hang_up ] sent;
  Alcotest.(check bool) "the check of the old file is closed" true
    (Option.is_none store.panel);
  Alcotest.check requests "no connection undo from the earlier check" []
    (goes_back (Models_store.show (Check checking) store));
  Alcotest.check requests "ordinary undo now takes back only the cap"
    [ Settings (Write { expected_revision = "r3"; changes = Undo undo_cap }) ]
    (goes_back store)

(* The settings with the new account could not be read at first. *)
let test_an_account_that_is_seen_late () =
  let store = joined "codex-2" ~orders:codex_orders (fst (pick "second@example")) in
  let failure =
    Observed.failure ~reason:"no answer" ~retryable:true ~at:(Clock.Mono.of_ns 2L)
  in
  let settings = Fixture.with_account ~service:"codex" "codex-2" Fixture.settings in
  let store, sent = read settings (Models_store.failed failure store) in
  let first = List.hd (steps_of "main") in
  Alcotest.check requests "it is asked for an answer when they are"
    [ Ask { attempt = 1; revision = "r2"; steps = [ { first with accounts = Some [ "codex-2" ] } ] } ]
    sent;
  let store, _ = press [ escape ] store in
  Alcotest.check requests "and only once" [] (snd (read settings store))

let test_only_the_committed_account_is_checked () =
  let pending = fst (pick "second@example") in
  let made = joined "codex-2" ~orders:codex_orders pending in
  let waiting store =
    let failure = Observed.failure ~reason:"offline" ~retryable:true ~at:(Clock.Mono.of_ns 2L) in
    Models_store.failed failure store
  in
  let saved = Fixture.with_account ~service:"codex" "codex-2" Fixture.settings in
  let no_call store settings =
    let stopped, requests_sent = read settings store in
    Alcotest.check requests "the replacement is not asked" [] requests_sent;
    Alcotest.(check bool) "no test window or deferred check" true
      (Option.is_none stopped.panel && Option.is_none stopped.unseen && Option.is_some stopped.told);
    Alcotest.check requests "restoring the original cannot restart the test" []
      (snd (read saved stopped))
  in
  let wrong_service = Fixture.with_account ~service:"deepseek" "codex-2" Fixture.settings in
  List.iter
    (fun store ->
      List.iter (no_call store)
        [ { saved with revision = "r3" };
          { saved with file = Unread { revision = "r3"; is_running = true } };
          { saved with services = Fixture.settings.services };
          { saved with services = wrong_service.services };
          Fixture.with_account ~service:"deepseek" "codex-2" saved ])
    [ made; waiting made ];
  no_call (joined "codex-2" ~orders:[ "main" ] pending) saved;
  no_call (joined "codex-2" ~orders:("trial" :: codex_orders) pending) saved;
  let old = joined "codex-home" ~orders:codex_orders pending in
  let is_open_again (store : Models_store.t) =
    match open_now store, store.setback with
    | ( Connect (Open _)
      , Some { what = Account (Unconfirmed Existing_account); is_earlier = false } ) ->
        true
    | _ -> false
  in
  let says = Models_notice.in_panel Fixture.settings in
  let reason = Say.literal "it took too long" in
  let no_reply =
    told (Models_store.answered (Error { Models_save.reason; may_be_saved = true })) pending
  in
  Alcotest.(check bool) "an existing account leads back to the window" true (is_open_again old);
  Alcotest.(check bool) "which does not say that no reply came" true
    (says old <> [] && says old <> says no_reply);
  let after, sent = read saved old in
  Alcotest.check requests "no automatic check or second connection" [] sent;
  Alcotest.(check bool) "and the reason is still said" true
    (is_open_again after && says after = says old)

let deepseek_model = "deepseek-v4.1"

let test_a_service_no_order_calls () =
  let store, sent = pick "deepseek" in
  Alcotest.check requests "it asks where first" [] sent;
  let way_in = Variable "DEEPSEEK_API_KEY" in
  let call = { order = "main"; model = deepseek_model; effort = Some Effort_high } in
  let _, sent = press [ enter ] store in
  Alcotest.check requests "the default order is offered" (connects "deepseek" way_in ~call)
    sent;
  let store, sent = press [ plain End; enter ] store in
  Alcotest.check requests "or none for now" (connects "deepseek" way_in) sent;
  let store, sent = connected ~service:"deepseek" "deepseek-2" ~orders:[] store in
  let spec : spec =
    {
      service = "deepseek";
      model = deepseek_model;
      effort = Some Effort_high;
      thinking = None;
      accounts = Some [ "deepseek-2" ];
      request = [];
    }
  in
  Alcotest.check requests "it is asked with the model that suits it"
    [ Ask { attempt = 1; revision = "r2"; steps = [ spec ] } ]
    sent;
  let store, sent = press [ enter ] store in
  Alcotest.check requests "nobody waits for the answer any more" [ Hang_up ] sent;
  match open_now store with
  | Model ({ purpose = Add (In_order "main"); _ } as choice) ->
      let settings = Fixture.with_account ~service:"deepseek" "deepseek-2" Fixture.settings in
      Alcotest.(check (option string)) "and the order waits for that model"
        (Some deepseek_model)
        (Option.map Models_items.model_of (Models_choice.current settings choice))
  | _ -> Alcotest.fail "the list of models is open for the default order"

(* A step that names its accounts goes on calling only those. *)
let test_a_service_that_is_called_by_name () =
  let by_name (step : step) =
    if String.equal step.spec.service "openrouter" then
      { step with spec = { step.spec with accounts = Some [ "openrouter-home" ] } }
    else step
  in
  let named (order : order) = { order with steps = List.map by_name order.steps } in
  let leads_to settings =
    open_now (fst (press (letters "openrouter" @ [ enter ]) (looking settings)))
  in
  let is_asked_where (panel : Models_panel.t) =
    match panel with
    | Connect (Open { page = Placing placing; connections }) ->
        Alcotest.(check (option int)) "it is known how much the model reads" (Some 500_000)
          (Models_connect.size_of connections placing);
        true
    | _ -> false
  in
  let settings = Fixture.settings in
  Alcotest.(check bool) "an order calls whichever account answers" false
    (is_asked_where (leads_to settings));
  Alcotest.(check bool) "none does, so it is asked where to put the new one" true
    (is_asked_where (leads_to { settings with orders = List.map named settings.orders }))

let test_where_the_step_for_a_new_account_is () =
  let number account (put : Models_save.put) orders =
    Models_check_words.step_added Fixture.settings account ~put orders
  in
  let is says expected found = Alcotest.(check (option int)) says expected found in
  is "it is the last one of the order" (Some 3)
    (number "glm-home" (At_the_end_of "main") [ "main" ]);
  is "nothing comes before the first one" None
    (number "workshop" (At_the_end_of "spare") [ "spare" ]);
  is "the first order was made with it" None (number "glm-home" Began [ "main" ]);
  is "several orders call the account" None
    (number "glm-home" (At_the_end_of "main") [ "main"; "reviewers" ])

let test_only_a_login_is_renewed () =
  let wants ?(cause = Wire_runtime_standing.Cause_credential) kind billing =
    let refused : Wire_runtime_standing.t =
      { state = Blocked_account; cause = Some cause; until = None }
    in
    let service = List.hd Fixture.settings.services in
    let account = { (List.hd service.accounts) with billing; standing = Some refused } in
    Models_standing.wants { service with kind } account
  in
  Alcotest.(check bool) "a client that spends a key has nobody to sign in" true
    ([ wants Client Subscription; wants Client Api_key; wants Api Api_key ]
    = Models_standing.[ Some New_login; Some Its_environment; Some New_key ]);
  Alcotest.(check bool) "and nobody gives it a key here either" true
    ([ wants ~cause:Cause_key_missing Client Api_key; wants ~cause:Cause_key_missing Api Api_key ]
    = Models_standing.[ Some Its_environment; Some New_key ])

(* Neither can be given a key from here, and a person looks for something else. *)
let test_no_key_is_not_a_refused_key () =
  let service = List.hd Fixture.settings.services in
  let said causes =
    let account nth cause : account =
      let refused : Wire_runtime_standing.t =
        { state = Blocked_account; cause = Some cause; until = None }
      in
      let name = Printf.sprintf "key-%d" nth in
      { (List.hd service.accounts) with name; billing = Api_key; standing = Some refused }
    in
    let service = { service with accounts = List.mapi account causes } in
    Models_headline.everybody { Fixture.settings with services = [ service ] }
  in
  let missing = Wire_runtime_standing.Cause_key_missing in
  let refused = Wire_runtime_standing.Cause_credential in
  let count causes = List.length (said causes) in
  Alcotest.(check int) "each is said on its own"
    (count [ missing; missing ] + 1)
    (count [ missing; refused ]);
  Alcotest.(check bool) "and not in the same words" true
    (said [ missing ] <> said [ refused ])

let test_a_workspace_without_a_model_begins_with_the_window () =
  let empty = { Fixture.blank with file = No_model_yet } in
  let arrives settings before =
    Models_connect_keys.at_the_first_read ~before settings (fst (read settings before))
  in
  let first, sent = arrives empty Models_store.empty in
  Alcotest.check requests "what there is to connect is looked up" [ Connections ] sent;
  ignore (open_now first);
  let closed = told (press [ escape ]) first in
  let later, sent = arrives { empty with revision = "r2" } closed in
  Alcotest.(check bool) "what a person has closed stays closed" true
    (later.panel = None && sent = []);
  let with_accounts = { empty with services = Fixture.settings.services } in
  Alcotest.check requests "nor does it open where an account is connected" []
    (snd (arrives with_accounts Models_store.empty))

(* Nothing is connected on this screen yet, and there are two Keepers. *)
let test_the_first_account () =
  let connect settings = press (letters "claude" @ [ enter ]) (looking settings) in
  let waits (k : keeper) =
    if List.mem k.name [ "planner"; "novelist" ] then
      Some
        {
          k with
          order = None; follows_default = true; next = None; next_after = []; skipped = [];
        }
    else None
  in
  let blank =
    { Fixture.blank with keepers = List.filter_map waits Fixture.settings.keepers }
  in
  let store, sent = connect blank in
  let first =
    {
      service = "claude-code";
      model = "claude-opus-5-6";
      effort = Some Effort_high;
      thinking = None;
      accounts = None;
      request = [];
    }
  in
  let along =
    [
      Set_order { order = "main"; steps = [ first ]; max_context = None };
      Setting (Set_default { order = "main" });
    ]
  in
  Alcotest.check requests "the first order goes along for all of them"
    (connects "claude-code" Own_login ~along)
    sent;
  let had_one =
    let store, sent = Models_store.answered (Ok Revision_conflict) store in
    Alcotest.check requests "when the settings moved on they are read" [ Settings Read ] sent;
    snd (read { blank with revision = "r3"; orders = Fixture.settings.orders } store)
  in
  Alcotest.check requests "and an order that is there by then stays as it is"
    (connects "claude-code" Own_login ~on:"r3")
    had_one;
  let name = "claude-code" in
  let settings =
    let main = order "main" in
    let step = { (List.hd main.steps) with spec = first; calls = [] } in
    let without_accounts (s : service) =
      if String.equal s.name name then Some { s with accounts = [] } else None
    in
    Fixture.with_account ~service:name name
      {
        blank with
        default_order = Some "main";
        orders = [ { main with steps = [ step ] } ];
        services = List.filter_map without_accounts Fixture.settings.services;
      }
  in
  let store, sent = connected ~settings ~service:name name ~orders:[ "main" ] store in
  Alcotest.check requests "the model is asked, on the new account"
    [ Ask { attempt = 1; revision = "r2"; steps = [ { first with accounts = Some [ name ] } ] } ]
    sent;
  Alcotest.(check bool) "and the window says that there is an order now" true
    (match (checked store).since with
     | Connected { put; _ } -> put = Models_save.Began
     | Asked_for | Got_into -> false)

let test_a_key () =
  let store, sent = pick "openrouter" in
  Alcotest.check requests "the key is asked for" [] sent;
  let store = paste "k-t1u\n" store in
  let store, sent = press [ enter ] store in
  Alcotest.check requests "and it is sent without the end of its line"
    (connects "openrouter" (Pasted_key "k-t1u"))
    sent;
  let store, _ = connected ~service:"openrouter" "openrouter-2" ~orders:[ "quick-answers" ] store in
  Alcotest.(check bool) "it is not kept once it was taken" true (store.asked = [])

(* Until the account is connected its key is written nowhere else. *)
let test_a_key_stays_until_it_is_taken () =
  let sent, _ = press [ enter ] (paste "k-t1u" (fst (pick "openrouter"))) in
  Alcotest.(check bool) "nothing can be written while it is on its way" true
    (Models_keys.paste "k-t2u" sent = Not_taken);
  let reason = Say.literal "it took too long" in
  let no_answer = Error { Models_save.reason; may_be_saved = true } in
  let is_there says comes_back =
    let is_back over store =
      Alcotest.(check string) (says ^ over) "k-t1u" (typed store);
      Alcotest.(check bool) "with the reason" true (Option.is_some store.setback);
      Alcotest.(check string) "and another one takes its place" "k-t2u"
        (typed (paste "k-t2u" store))
    in
    is_back "" (comes_back sent);
    is_back ", also when nobody waited" (comes_back (fst (press [ escape ] sent)))
  in
  is_there "a refused key is still there" (refused [ Key_refused ]);
  is_there "so is one without an answer" (told (Models_store.answered no_answer));
  is_there "and one the server never got" (Models_joining.lost ~reason)

let test_a_reason_stays_in_its_window () =
  let store, _ = press [ enter ] (paste "k-t1u" (fst (pick "openrouter"))) in
  let store = refused [ Key_refused ] store in
  let is_said (store : Models_store.t) = Option.is_some store.setback in
  let writing = paste "k-t2u" store in
  Alcotest.(check bool) "it can be read while another key is written" true (is_said writing);
  let back, _ = press [ escape ] writing in
  Alcotest.(check bool) "but it is not about the list one goes back to" false (is_said back);
  let closed, _ = press [ escape ] back in
  let after, sent = read Fixture.settings closed in
  Alcotest.check requests "nor does anything go out later" [] sent;
  Alcotest.(check bool) "or open again" true (after.panel = None)

(* {1 A login} *)

(* "Claude Code" is found on this computer too, and stands before the service. *)
let claude_login () =
  press (letters "claude" @ [ down; enter ]) (looking Fixture.settings)

let started_login : Wire_setup_login.setup_login_receipt =
  { login_id = "l1"; integration_id = "claude-code"; status = "running";
    account = None; account_ref = Some "host-1"; authentication = None }

let says told_ = told (Models_joining.login_told ~attempt:1 told_)
let page = Option.get (External_url.of_string "https://example.test/login")

let test_a_login () =
  let store, sent = claude_login () in
  Alcotest.check requests "the server opens it"
    [ Sign_in { attempt = 1; into = New_account "claude-code" } ]
    sent;
  let store, _ = press (letters "early") store in
  let store = says (Begun started_login) store in
  let address = Wire_model_login.Page { address = Some page; code = None } in
  let store, sent = Models_joining.login_told ~attempt:1 address store in
  Alcotest.check requests "a page hint opens nothing" [] sent;
  let store, sent = Models_joining.login_told ~attempt:1 address store in
  Alcotest.check requests "repeated hints open nothing either" [] sent;
  Alcotest.check requests "Tab opens the link on the screen" [ Open_page page ]
    (snd (press [ plain Tab ] store));
  let write sequence input =
    Models_request.Write_to_login { attempt = 1; sequence; login = "l1"; input }
  in
  let store, sent = press (letters "ab-1" @ [ enter; enter; down ]) store in
  Alcotest.check requests "only one outstanding text or key"
    [ write 1 (Setup_login_text "ab-1") ] sent;
  let store, sent = press [ enter ] (says Input_taken store) in
  Alcotest.check requests "the next Enter goes through after delivery"
    [ write 2 (Setup_login_key Login_key_enter) ] sent;
  let unchanged, sent =
    Models_joining.login_told ~attempt:1 (Signed_in { login = "other" }) store
  in
  Alcotest.(check bool) "another login cannot connect this account" true
    (sent = [] && unchanged == store);
  let store, sent =
    Models_joining.login_told ~attempt:1 (Signed_in { login = "l1" }) store
  in
  Alcotest.check requests "who signed in is connected"
    (connects "claude-code" (Finished_login "l1"))
    sent;
  let store, sent =
    Models_store.answered (Ok (Refused [ Login_not_finished ])) store
  in
  Alcotest.check requests "a refusal leads back to the list, with this login on it by then"
    [ Connections ] sent;
  let store = told (Models_joining.connections (Ok Fixture.connections)) store in
  Alcotest.(check bool) "which says why nothing was connected" true
    (match open_now store, store.setback with
     | Connect (Open { page = Choosing _; _ }), Some { what = Account _; _ } -> true
     | _ -> false)

let test_a_login_that_shows_a_code () =
  let store = says (Begun started_login) (fst (claude_login ())) in
  Alcotest.(check bool) "what the client asks for can be written" true
    (Models_store.types_text store);
  let guide = Option.get (External_url.of_string "https://example.test/help") in
  let store = says (Page { address = Some guide; code = None }) store in
  let store, sent = Models_joining.login_told ~attempt:1
      (Page { address = Some page; code = Some "WXYZ-12345" }) store in
  Alcotest.check requests "a device hint opens nothing" [] sent;
  let tab = plain Tab in
  let back = { tab with mods = { tab.mods with shift = true } } in
  Alcotest.check requests "copy the page named with the code"
    [ Copy (page :> string) ] (snd (press [ back ] store));
  Alcotest.check requests "only Tab opens the page" [ Open_page page ]
    (snd (press [ plain Tab ] store));
  Alcotest.(check bool) "a code is written on its page, and nothing here" false
    (Models_store.types_text store);
  let _, sent = press [ enter ] store in
  Alcotest.check requests "but the client still gets its Enter"
    [ Write_to_login { attempt = 1; sequence = 1; login = "l1"; input = Setup_login_key Login_key_enter } ]
    sent

let test_what_is_written_for_a_client () =
  let store = says (Begun started_login) (fst (claude_login ())) in
  let store, _ = press (letters "ab-1" @ [ enter ]) store in
  let text store =
    match (entry store).way with
    | Login { text; _ } -> text
    | Key _ | Command _ -> Alcotest.fail "a login"
  in
  Alcotest.(check string) "the field is empty for the next answer" "" (text store);
  let answer ?(login = "l1") ?(sequence = 1) outcome =
    told (Models_joining.login_took ~attempt:1 ~login ~sequence outcome)
  in
  Alcotest.(check string) "a refused answer can be corrected" "ab-1"
    (text (answer Declined store));
  let edited, _ = press (letters "x") store in
  Alcotest.(check string) "a refusal cannot splice two drafts" "x"
    (text (answer Declined edited));
  let waiting = answer Admitted edited in
  Alcotest.check requests "admission is not delivery" [] (snd (press [ enter ] waiting));
  let lost = answer Unknown_admission edited in
  Alcotest.check requests "an uncertain input is not sent again" []
    (snd (press [ enter; down ] lost));
  let second, sent = press [ enter ] (says Input_taken lost) in
  Alcotest.check requests "a later delivery lets the next line through"
    [ Write_to_login { attempt = 1; sequence = 2; login = "l1"; input = Setup_login_text "x" } ]
    sent;
  Alcotest.(check bool) "late admission and a different login leave the new line alone"
    true (answer Declined second == second
          && answer ~sequence:2 ~login:"other" Declined second == second);
  Alcotest.(check string) "only that submission can restore its text" "x"
    (text (answer ~sequence:2 Declined second))

let test_a_login_that_is_given_up () =
  let store, _ = claude_login () in
  let closed, sent = press [ escape ] store in
  Alcotest.check requests "nothing can be stopped before it has a name" [] sent;
  Alcotest.check requests "so it is stopped when it gets one"
    [ Stop_login { attempt = 1; login = "l1" } ]
    (snd (Models_joining.login_told ~attempt:1 (Begun started_login) closed));
  let store, sent = press [ escape ] (says (Begun started_login) store) in
  Alcotest.check requests "and at once after that"
    [ Stop_login { attempt = 1; login = "l1" }; Hang_up ]
    sent;
  let store, sent = press [ enter ] store in
  Alcotest.check requests "the next one is another"
    [ Sign_in { attempt = 2; into = New_account "claude-code" } ]
    sent;
  let after, sent =
    Models_joining.login_told ~attempt:1 (Signed_in { login = "l1" }) store
  in
  Alcotest.check requests "what comes late of the first is nothing to it" [] sent;
  Alcotest.(check bool) "and changes nothing" true (open_now after = open_now store)

let test_a_login_nobody_finished () =
  let store, _ = claude_login () in
  let store = says (Not_signed_in "the page expired") store in
  let failed store =
    match (entry store).way with
    | Login { failed; _ } -> failed
    | Key _ | Command _ -> None
  in
  let why = failed store in
  Alcotest.(check bool) "it says why" true (Option.is_some why);
  let store = told (Models_joining.login_ended ~attempt:1 (Ok ())) store in
  Alcotest.(check bool) "and the end of the stream is not another reason" true
    (failed store = why);
  let _, sent = press [ enter ] store in
  Alcotest.check requests "one key tries again"
    [ Sign_in { attempt = 2; into = New_account "claude-code" } ]
    sent

let test_a_login_whose_end_is_lost () =
  let is_over store =
    match (entry store).way with
    | Login { failed; _ } -> Option.is_some failed
    | Key _ | Command _ -> false
  in
  let opening, _ = claude_login () in
  let ends = Models_joining.login_ended ~attempt:1 (Ok ()) in
  Alcotest.(check bool) "nobody can be signed in before it began" true
    (is_over (told ends opening));
  let store, sent = ends (says (Begun started_login) opening) in
  Alcotest.check requests "after that the server is asked"
    [ Look_up_login { attempt = 1; started = started_login } ]
    sent;
  let known state = Models_joining.login_known ~attempt:1 ~login:"l1" state store in
  Alcotest.check requests "a status read for another login cannot connect this one" []
    (snd (Models_joining.login_known ~attempt:1 ~login:"other" (Ok Somebody_got_in) store));
  Alcotest.check requests "whoever signed in is connected"
    (connects "claude-code" (Finished_login "l1"))
    (snd (known (Ok Somebody_got_in)));
  Alcotest.(check bool) "nobody is waited for when nobody did" true
    (is_over (fst (known (Ok Nobody_got_in))));
  let stopped, sent = known (Ok Still_runs) in
  Alcotest.check requests "one that still runs is stopped"
    [ Stop_login { attempt = 1; login = "l1" } ]
    sent;
  Alcotest.check requests "so that another can begin"
    [ Sign_in { attempt = 2; into = New_account "claude-code" } ]
    (snd (press [ enter ] stopped));
  let unknown, sent = known (Error (Say.literal "it took too long")) in
  Alcotest.(check bool) "nor when the server does not say" true (is_over unknown);
  Alcotest.check requests
    "it is stopped if it runs, and can be among those on this computer now"
    [ Stop_login { attempt = 1; login = "l1" }; Connections ]
    sent;
  let stopped, sent = known (Ok Nobody_knows) in
  Alcotest.(check bool) "nor for one that was stopped" true (is_over stopped);
  Alcotest.check requests "and there is nothing to stop then" [ Connections ] sent;
  let store = told (Models_joining.connections (Ok Fixture.connections)) unknown in
  Alcotest.(check bool) "which are behind this window" true
    (open_now (fst (press [ escape ] store))
    = Connect (Models_connect.read Fixture.connections))

let test_what_a_client_writes () =
  let login, _ =
    Option.get (Models_entry.login ~settings:(Some Fixture.settings) ~attempt:1 (Again "claude-home"))
  in
  let shown wrote =
    match login.way with
    | Login login -> Models_entry.shown (wrote login)
    | Key _ | Command _ -> Alcotest.fail "a login"
  in
  let line ~is_screen = Models_entry.wrote ~is_screen in
  Alcotest.(check (list string)) "pieces of a line are one line"
    [ "Open this page"; "Code:" ]
    (shown (fun login ->
         line ~is_screen:false "Open th" login
         |> line ~is_screen:false "is page\n\n"
         |> line ~is_screen:false "Code:"));
  let many = String.concat "\n" (List.init 40 (Printf.sprintf "line %d")) in
  Alcotest.(check (list string)) "a screen takes the place of the last one, a blank one does not"
    [ "Choose:"; " 1. A"; " 2. B" ]
    (shown (fun login ->
         line ~is_screen:true many login
         |> line ~is_screen:true "Choose:\n\n 1. A\n 2. B\n\n\n"
         |> line ~is_screen:true "\n\n"));
  Alcotest.(check (option string)) "the end of a long one is what is asked" (Some "line 39")
    (List.nth_opt (List.rev (shown (line ~is_screen:true many))) 0)

(* {1 Getting in again} *)

(* The field for another key, on the line of the account. *)
let key_field ?(from = opened Fixture.settings) name =
  let row = account ~service:"openrouter" name in
  press (letters "l") (Models_store.stand_on (Line row) from)

let test_another_key () =
  let store, sent = key_field "openrouter-home" in
  Alcotest.check requests "only the page where keys are made is looked up" [ Connections ]
    sent;
  let store = paste "k-" store in
  let store = told (Models_joining.connections (Ok Fixture.connections)) store in
  Alcotest.(check string) "a key can be pasted meanwhile" "k-" (typed store);
  Alcotest.(check bool) "and the page is there when it is known" true
    (Option.is_some (Models_entry.page_of (entry store)));
  let store, sent = press (letters "t2u" @ [ enter ]) store in
  Alcotest.check requests "it takes the place of the old one"
    [
      Replace_key
        {
          attempt = 1;
          account = "openrouter-home";
          key = "k-t2u";
          revision = "r1";
        };
    ]
    sent;
  let replaced = Models_joining.key_replaced ~attempt:1 ~before:"r1" in
  let store', sent = replaced (Error (Say.literal "it is refused")) store in
  Alcotest.(check bool) "one that is refused can be corrected" true
    (Models_entry.takes_text (entry store') && String.equal (typed store') "k-t2u");
  Alcotest.check requests "on the settings as they are by then" [ Settings Read ] sent;
  let unconfirmed, reads =
    Models_joining.check_key_before_retry ~attempt:1 (Say.literal "outcome unknown") store in
  Alcotest.check requests "no verification call or replacement replay after a lost reply"
    [ Settings Read ] reads;
  Alcotest.(check bool) "discard only the sent secret" true
    (Option.is_none unconfirmed.panel && Option.is_some unconfirmed.told);
  let waiting, sent = replaced (Ok "r2") store in
  Alcotest.check requests "read settings before asking the account"
    [ Read_key_settings { attempt = 1; before = "r1" } ] sent;
  Alcotest.(check string) "the submitted key is discarded before the read" "" (typed waiting);
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let m = { initial with runtime = { initial.runtime with models = waiting } } in
  let post model ?(attempt = 1) result =
    Update_models.key_settings ~now:Clock.Mono.zero ~attempt ~before:"r1" result model
  in
  let asks commands =
    List.filter_map (function
      | Cmd.Http_post_stream { req = Cmd.Stream_model_check { steps; _ }; _ } -> Some steps
      | _ -> None) commands
  in
  let saved = { Fixture.settings with revision = "r2"; file = Running } in
  let passive model settings =
    Update_models.arrived ~now:Clock.Mono.zero ~generation:0 (Ok settings) model
  in
  let passive_read, commands = passive m saved in
  Alcotest.(check bool) "a passive read cannot release the check" true
    (asks commands = [] && Option.is_some passive_read.runtime.models.key_revision_check);
  let other, commands = post m ~attempt:2 (Ok saved) in
  Alcotest.(check bool) "another attempt cannot consume this receipt" true
    (asks commands = [] && other.runtime.models == waiting);
  let moved, _ = passive m { saved with revision = "r3" } in
  let blocked model result =
    let next, commands = post model result in
    Alcotest.(check bool) "no check and no replay when the receipt cannot be confirmed" true
      (asks commands = [] && Option.is_none next.runtime.models.panel
       && Option.is_none next.runtime.models.key_revision_check
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands))
  in
  blocked m (Error (Msg.Transport Health.Stream_eof));
  blocked m (Ok { saved with revision = "r3" });
  blocked m (Ok { saved with file = Unread { revision = "r3"; is_running = true } });
  blocked m (Ok { saved with file = Rejected "not running" });
  blocked moved (Ok saved);
  let changed, _ = passive m { saved with file = Unread { revision = "r3"; is_running = true } } in
  blocked changed (Ok saved);
  let checked, commands = post m (Ok saved) in
  Alcotest.(check bool) "only this read asks the intended account once" true
    (match asks commands with
     | [ [ { accounts = Some [ "openrouter-home" ]; _ } ] ] -> true
     | _ -> false);
  Alcotest.(check bool) "a repeated reply cannot ask a provider twice" true
    (asks (snd (post checked (Ok saved))) = []);
  let now = Clock.Mono.zero in
  let ordinary = Cmd.Get_model_settings 0 in
  let read = Cmd.read_of_get ~epoch:m.epoch ~now ordinary in
  let reserved = Models_store.reserve ~generation:0 read waiting in
  let m = { m with runtime = { m.runtime with models = reserved } } in
  let deliver ~generation result (m : Model.t) =
    Update.step ~now m (Msg.Http_reply
      { epoch = m.epoch; reply = Msg.Reply_model_settings (generation, result) })
  in
  let revision (m : Model.t) =
    Option.map (fun (settings : Wire_models.t) -> settings.revision)
      (Observed.to_option m.runtime.models.settings)
  in
  let check_reading label (m : Model.t) expected =
    Alcotest.(check bool) label expected
      (match m.runtime.models.settings with
       | Value { reading = Reading _; _ } -> true
       | _ -> false)
  in
  let checked, _ = post m (Ok saved) in
  check_reading "the key read leaves the ordinary read pending" checked true;
  let late = [ Ok Fixture.settings; Error (Msg.Transport Health.Stream_eof) ] in
  List.iter (fun result ->
    let next, commands = deliver ~generation:0 result checked in
    Alcotest.(check (option string)) "the newer settings stay visible" (Some "r2") (revision next);
    Alcotest.(check bool) "the superseded read settles without error or follow-up" true
      (commands = []
       && match next.runtime.models.settings with
          | Value { reading = Idle; _ } -> true
          | _ -> false))
    late;
  let notified = Models_store.invalidate checked.runtime.models in
  let retired = Models_store.discard_settings_reply ~generation:0 notified in
  Alcotest.(check bool) "retiring an old read keeps a newer notice and observation" true
    (Observed.is_stale retired.settings
     && match retired.settings with
        | Value { reading = Idle; data; observed_at; _ } ->
            String.equal data.revision "r2" && Clock.Mono.equal observed_at now
        | _ -> false);
  let generation = checked.runtime.models.settings_generation in
  let reserved = Models_store.reserve ~generation read checked.runtime.models in
  let refreshed = { checked with runtime = { checked.runtime with models = reserved } } in
  let next, _ = deliver ~generation:0 (Ok Fixture.settings) refreshed in
  check_reading "an older reply cannot settle a newer ordinary read" next true;
  let next, _ = deliver ~generation (Ok { saved with revision = "r3" }) next in
  Alcotest.(check (option string)) "the newer ordinary read remains usable"
    (Some "r3") (revision next)

let test_a_key_waits_for_a_file_nobody_read () =
  let settings = Fixture.settings in
  let settings = { settings with file = Unread { revision = "r5"; is_running = true } } in
  let store, _ = key_field ~from:(opened settings) "openrouter-home" in
  let store, sent = press [ enter ] (paste "k-1" store) in
  Alcotest.check requests "it could go to another address than the one on the screen" []
    sent;
  Alcotest.(check (pair string bool)) "the key stays, and the reason is said" ("k-1", true)
    (typed store, Option.is_some store.told)

(* The answer about one key comes when another one is being written. *)
let test_a_late_answer_about_a_key () =
  let sent, _ = press [ enter ] (paste "k-1" (fst (key_field "openrouter-home"))) in
  let late = Models_joining.key_replaced ~attempt:1 ~before:"r1" (Error (Say.literal "it is refused")) in
  let another, _ = key_field ~from:(fst (press [ escape ] sent)) "openrouter-home" in
  let another = paste "k-2" another in
  let detached, _ =
    Models_joining.check_key_before_retry ~attempt:1 (Say.literal "outcome unknown") another in
  Alcotest.(check string) "an older unknown reply leaves a new key alone" "k-2" (typed detached);
  let after, reads = late another in
  Alcotest.check requests "the settings can have moved on" [ Settings Read ] reads;
  Alcotest.(check bool) "nothing is said in the window of the other one" true
    (open_now after = open_now another && after.told = another.told);
  let waits, _ = press [ enter ] another in
  Alcotest.(check bool) "nor does that one stop waiting" true
    (open_now (fst (late waits)) = open_now waits);
  let closed, _ = press [ escape ] sent in
  Alcotest.(check bool) "over the list it is said" true
    (Option.is_some (fst (late closed)).told)

let signs_in ~attempt ~revision scope : Models_request.t list =
  let into = Wire_model_login.Account { account = "claude-home"; scope_id = Some scope; revision } in
  [ Sign_in { attempt; into } ]

(* The file has another login for the account than the one on the screen. *)
let test_an_account_that_is_another_one_by_now () =
  let settings = Fixture.settings in
  let line = Models_rows.Account { service = "claude-code"; account = "claude-home" } in
  let store, _ = press (letters "l") (Models_store.stand_on (Line line) (opened settings)) in
  let refused = Error (Say.literal "it is another one") in
  let store, sent = Models_joining.login_ended ~attempt:1 refused store in
  Alcotest.check requests "the settings are read" [ Settings Read ] sent;
  let moved (a : account) =
    if String.equal a.name "claude-home" then { a with scope_id = Some "another" } else a
  in
  let services =
    List.map
      (fun (s : service) -> { s with accounts = List.map moved s.accounts })
      settings.services
  in
  let store, _ = read { settings with revision = "r2"; services } store in
  let _, sent = press [ enter ] store in
  Alcotest.check requests "and the next one is for the login that is on the screen then"
    (signs_in ~attempt:2 ~revision:"r2" "another") sent

let test_an_account_checked_after_login () =
  let name = "claude-home" in
  let launch = Models_store.sign_in (Again name) ~behind:None in
  let started = { started_login with integration_id = name } in
  let opened_for_account, sent = launch (opened Fixture.settings) in
  Alcotest.check requests "the server receives both selectors"
    (signs_in ~attempt:1 ~revision:"r1" "scope-of-claude-home") sent;
  let started = says (Begun started) opened_for_account in
  let change_scope scope_id =
    let service (s : service) =
      let set (a : account) = if a.name = name then { a with scope_id } else a in
      { s with accounts = List.map set s.accounts }
    in
    { Fixture.settings with services = List.map service Fixture.settings.services }
  in
  let uses_keyring = change_scope None in
  Alcotest.check requests "a known row can use the default keyring"
    [ Sign_in { attempt = 1; into = Account { account = name; scope_id = None; revision = "r1" } } ]
    (snd (launch (opened uses_keyring)));
  let missing = { Fixture.settings with services = [] } in
  let unread = { Fixture.settings with file = Unread { revision = "r2"; is_running = true } } in
  List.iter
    (fun settings ->
      Alcotest.check requests "missing account or stale file only triggers a read"
        [ Settings Read ] (snd (launch (opened settings))))
    [ missing; unread ];
  let live = Models_joining.login_told ~attempt:1 (Signed_in { login = "l1" }) in
  let recovered = Models_joining.login_known ~attempt:1 ~login:"l1" (Ok Somebody_got_in) in
  List.iter
    (fun finish ->
      let _, sent = finish started in
      let opus = List.nth (steps_of "main") 1 in
      Alcotest.check requests "check the account that just signed in"
        [ Settings Read;
          Ask { attempt = 2; revision = "r1"; steps = [ { opus with accounts = Some [ name ] } ] } ]
        sent;
      List.iter
        (fun settings ->
          let moved, _ = read settings started in
          let (done_ : Models_store.t), sent = finish moved in
          Alcotest.check requests "settings changed during login, only read" [ Settings Read ] sent;
          Alcotest.(check bool) "no check of the replacement" true
            (Option.is_none done_.panel && Option.is_some done_.told))
        [ { Fixture.settings with revision = "r2" }; change_scope (Some "moved"); missing; unread ])
    [ live; recovered ]

let test_another_login () =
  let again ?(settings = Fixture.settings) row =
    press (letters "l") (Models_store.stand_on (Line row) (opened settings))
  in
  let home = account ~service:"claude-code" "claude-home" in
  let _, sent = again home in
  Alcotest.check requests "the server opens the one of this account"
    (signs_in ~attempt:1 ~revision:"r1" "scope-of-claude-home")
    sent;
  let store, sent = again (account ~service:"muse_code" "muse-team-a") in
  Alcotest.check requests "or a person types what the server says" [] sent;
  Alcotest.(check bool) "which is shown" true
    ((entry store).way = Models_entry.Command "muse login");
  let _, sent = press [ enter ] store in
  let ember = List.hd (steps_of "긴 글") in
  Alcotest.check requests "and says when that is done"
    [ Ask { attempt = 1; revision = "r1"; steps = [ { ember with accounts = Some [ "muse-team-a" ] } ] } ]
    sent;
  let spends_a_key (service : service) =
    let accounts = List.map (fun (a : account) -> { a with billing = Api_key }) service.accounts in
    { service with accounts }
  in
  let settings = Fixture.settings in
  let settings = { settings with services = List.map spends_a_key settings.services } in
  let store, sent = again ~settings home in
  Alcotest.check requests "one that spends a key has no login" [] sent;
  Alcotest.(check bool) "and the reason is said" true
    (store.panel = None && Option.is_some store.told)

let test_a_program_that_is_not_here () =
  let missing : Wire_runtime_standing.t =
    { state = Blocked_account; cause = Some Cause_program_missing; until = None }
  in
  let without_it (service : service) =
    let accounts =
      List.map (fun (a : account) -> { a with standing = Some missing }) service.accounts
    in
    if String.equal service.name "claude-code" then { service with accounts } else service
  in
  let settings =
    { Fixture.settings with services = List.map without_it Fixture.settings.services }
  in
  let said settings = List.length (Models_headline.everybody settings) in
  Alcotest.(check int) "it is said once, not of each of its accounts"
    (said Fixture.settings + 1) (said settings);
  let places settings = List.length (Models_headline.places settings) in
  Alcotest.(check int) "and is one place to go to"
    (places Fixture.settings + 1) (places settings);
  let home = account ~service:"claude-code" "claude-home" in
  let guide = Option.get (External_url.of_string "https://example.test/install") in
  (* As a client that keeps one login, and has it. *)
  let on_the_computer misdirected_accounts installed : Wire_model_connections.t =
    let of_claude : Wire_model_connections.connectable -> Wire_model_connections.connectable =
      function
      | Service ({ name = "claude-code"; _ } as service) ->
          Service
            { service with
              installed = Some installed;
              misdirected_accounts;
              page = Some guide;
              takes_another = false;
            }
      | (Service _ | Own_server _) as other -> other
    in
    { Fixture.connections with
      connectable = List.map of_claude Fixture.connections.connectable }
  in
  let found ?(misdirected = []) installed =
    told (Models_joining.connections (Ok (on_the_computer misdirected installed)))
  in
  let looks : Models_request.t list = [ Settings Read; Connections ] in
  let store, sent = press (letters "l") (Models_store.stand_on (Line home) (opened settings)) in
  Alcotest.check requests "nobody is signed in to it, and the window opens" looks sent;
  let window = found false store in
  let _, sent = press [ enter ] window in
  Alcotest.check requests "at the line that knows how to install it" [ Open_page guide ] sent;
  let store, sent = press [ plain Tab ] window in
  Alcotest.check requests "once it is there, the accounts are judged again" looks sent;
  let after = fst (read Fixture.settings (found true store)) in
  let settings_now = Option.get (Observed.to_option after.settings) in
  Alcotest.(check int) "and nothing says any more that it is not there"
    (said Fixture.settings) (said settings_now);
  let led ?misdirected settings =
    let store = found ?misdirected true (fst (press [ plain Tab ] window)) in
    let store = fst (press [ enter ] (fst (read settings store))) in
    (store.place.row, store.told)
  in
  Alcotest.(check bool) "settings from before it was there change nothing in the window" true
    (led settings = led Fixture.settings);
  let row, says = led ~misdirected:[ "claude-team-a" ] Fixture.settings in
  Alcotest.(check bool) "of several accounts, the one whose command points nowhere is shown"
    true
    (row = Some (account ~service:"claude-code" "claude-team-a"));
  Alcotest.(check bool) "and nobody is told to sign in to it" true
    (Option.is_some says && says <> snd (led Fixture.settings))

(* A client that keeps one login would sign the other account out. *)
let test_a_client_with_one_login () =
  let one_login : Wire_model_connections.connectable -> Wire_model_connections.connectable =
    function
    | Service ({ name = "muse_code"; _ } as service) ->
        Service { service with takes_another = false }
    | (Service _ | Own_server _) as other -> other
  in
  let connections =
    { Fixture.connections with
      connectable = List.map one_login Fixture.connections.connectable }
  in
  let store =
    fst (press (letters "a") (opened Fixture.settings))
    |> told (Models_joining.connections (Ok connections))
  in
  let store, sent = press (letters "muse" @ [ enter ]) store in
  Alcotest.check requests "nothing is begun" [] sent;
  Alcotest.(check bool) "the person is led to the account, and told why" true
    (store.panel = None
     && store.place.row = Some (account ~service:"muse_code" "muse-home")
     && Option.is_some store.told)

(* {1 Asking for an answer} *)

let test_an_order_is_asked () =
  let store, sent = press (letters "t") (on (Order "main")) in
  Alcotest.check requests "each step is asked"
    [ Ask { attempt = 1; revision = "r1"; steps = steps_of "main" } ]
    sent;
  let silent : Wire_model_check.outcome =
    Silent { account = "glm-home"; why = Key_refused; message = "refused"; detail = None }
  in
  let receive step outcome = told (Models_joining.check_told ~attempt:1 { step; outcome }) in
  let ended = told (Models_joining.check_ended ~attempt:1 ~may_be_asked:true (Ok ())) in
  let broken store =
    match (checked store).progress with
    | Broken { may_be_asked = true; _ } -> true
    | Broken { may_be_asked = false; _ } | Over | Asking -> false
  in
  let reply account : Wire_model_check.outcome = Answered { account; model = None; seconds = 1. } in
  let finish first =
    store |> receive 2 silent |> receive 0 (reply first) |> receive 1 (reply "claude-home")
  in
  let all = finish "codex-home" in
  Alcotest.(check bool) "order does not matter" true ((checked (ended all)).progress = Over);
  Alcotest.(check bool) "a reply for a different account is not complete" true
    (broken (ended (finish "codex-other")));
  Alcotest.(check bool) "conflicting duplicates cannot replace the original result" true
    (broken (ended (receive 2 (reply "glm-home") all)));
  let changed = { Fixture.settings with revision = "r2" } in
  let unread = { Fixture.settings with file = Unread { revision = "r2"; is_running = true } } in
  let waiting, hung_up = read unread store in
  Alcotest.check requests "unloaded file invalidates the old check" [ Hang_up ] hung_up;
  Alcotest.check requests "no call before reading the replacement" []
    (snd (Models_store.try_out Asked_for (Order "main") waiting));
  let next, stop = read changed store in
  Alcotest.check requests "changing the file stops a running check" [ Hang_up ] stop;
  let late = receive 2 silent next in
  Alcotest.(check bool) "late answer cannot reopen it" true (Option.is_none late.panel);
  let done_, stop = read changed (ended all) in
  Alcotest.check requests "no running check to stop" [] stop;
  Alcotest.(check bool) "finished answers also belong to the old file" true
    (Option.is_none done_.panel);
  let asking = receive 2 silent store in
  let store = ended asking in
  Alcotest.(check bool) "an early EOF is not completion" true (broken store);
  Alcotest.(check (list bool)) "an answer finds its step" [ false; false; true ]
    (List.map
       (fun (l : Models_check.line) -> Option.is_some l.outcome)
       (checked store).lines);
  let used_up : Wire_model_check.outcome =
    Silent { account = "codex-home"; why = Used_up; message = "used up"; detail = None }
  in
  Alcotest.(check bool) "a late step cannot fill in an ended check" true
    ((checked (receive 0 used_up store)).lines = (checked store).lines);
  let resting = ended (receive 0 used_up asking) in
  Alcotest.check requests "an account that only rests is not signed in to again" []
    (snd (press (letters "l") resting));
  let store, _ = press [ down; down ] store in
  let _, sent = press (letters "l") store in
  Alcotest.check requests "a new key can be given right there" [ Hang_up; Connections ] sent;
  let store, sent = press (letters "t") store in
  Alcotest.check requests "and all can be asked again"
    [ Ask { attempt = 2; revision = "r1"; steps = steps_of "main" } ]
    sent;
  let _, sent = press [ escape ] store in
  Alcotest.check requests "closing the window stops it" [ Hang_up ] sent

let test_a_step_is_asked_on_each_account () =
  let opus = List.nth (steps_of "main") 1 in
  let at : Models_edit.at = { owner = In_order "main"; step = 1; was = opus } in
  let _, sent = press (letters "t") (on (Step at)) in
  Alcotest.check requests "one line for one account"
    [
      Ask
        {
          attempt = 1;
          revision = "r1";
          steps =
            List.map
              (fun name -> { opus with accounts = Some [ name ] })
              [ "claude-home"; "claude-team-a"; "claude-team-b" ];
        };
    ]
    sent

(* {1 Taking an account out} *)

let takes_out ?(on = "r1") account ~with_steps : Models_request.t list =
  [
    Settings
      (Write
         {
           expected_revision = on;
           changes = Edit [ Setting (Disconnect_account { account; with_steps }) ];
         });
  ]

(* What nobody else answers in the settings of the tests. *)
let only_glm =
  [
    In_an_order { order = "main"; step = 2 };
    In_an_order { order = "reviewers"; step = 2 };
    In_an_order { order = "old-main"; step = 1 };
    In_a_job { job = "librarian_exact"; step = 1 };
    In_a_job { job = "librarian_memory"; step = 0 };
    In_a_job { job = "board_attention_exact"; step = 0 };
  ]

let nobody_answers owner step : Wire_models_answer.refusal =
  Nobody_answers { place = { owner = Some owner; step } }

let test_an_account_is_taken_out () =
  let store, sent = press (letters "d") (on (account ~service:"glm-coding" "glm-home")) in
  Alcotest.check requests "it asks first" [] sent;
  let store, sent = press [ enter ] store in
  Alcotest.check requests "then it is taken out, with the steps that were listed"
    (takes_out "glm-home" ~with_steps:only_glm)
    sent;
  let store =
    refused
      [
        nobody_answers (In_order "main") (Some 2);
        nobody_answers (In_job "librarian_memory") (Some 0);
        nobody_answers (In_seat Reads_images) None;
      ]
      store
  in
  let store, sent = press ((enter :: letters "s") @ [ enter ]) store in
  Alcotest.check requests "a key that is held down since before agrees to nothing" [] sent;
  let store, sent = press (letters "y") store in
  Alcotest.check requests "when the server names others, those go once somebody says so"
    (takes_out "glm-home"
       ~with_steps:
         [
           In_an_order { order = "main"; step = 2 };
           In_a_job { job = "librarian_memory"; step = 0 };
           In_a_seat Reads_images;
         ])
    sent;
  let store =
    refused
      [
        nobody_answers (In_order "spare") (Some 0); nobody_answers (In_order "spare") None;
      ]
      store
  in
  let agrees = enter :: letters "y" in
  let _, sent = press agrees store in
  Alcotest.check requests "but not the last step of an order" [] sent;
  let _, sent = press (letters "d" @ agrees) (on (account ~service:"workshop" "workshop")) in
  Alcotest.check requests "nor when the settings already tell that it is the last" [] sent;
  let _, sent =
    press (letters "d" @ [ enter ]) (on (account ~service:"claude-code" "claude-home"))
  in
  Alcotest.check requests "one that others stand in for takes nothing with it"
    (takes_out "claude-home" ~with_steps:[])
    sent

(* Another step can call the account by the time somebody agrees. *)
let test_only_what_was_read_goes_along () =
  let main = nobody_answers (In_order "main") (Some 2) in
  let newer = { Fixture.settings with revision = "r9" } in
  let glm = account ~service:"glm-coding" "glm-home" in
  let asked, _ = press (letters "d" @ [ enter ]) (on glm) in
  let store = refused [ main ] asked in
  let changed, sent = read newer store in
  Alcotest.check requests "nothing goes out by itself" [] sent;
  let asks_anew = takes_out ~on:"r9" "glm-home" ~with_steps:only_glm in
  Alcotest.check requests "nor for a key that is held down, as the list is another now" []
    (snd (press [ enter ] changed));
  Alcotest.check requests "on newer settings what they tell of is agreed to" asks_anew
    (snd (press (letters "y") changed));
  let listed, _ = press (letters "d") (on glm) in
  let enter_after settings = snd (press [ enter ] (fst (read settings listed))) in
  Alcotest.check requests "the list that was read is still agreed to when it is the same"
    asks_anew (enter_after newer);
  let another_model =
    let to_53 (step : step) =
      if String.equal step.spec.model "glm-5.4" then
        { step with spec = { step.spec with model = "glm-5.3" } }
      else step
    in
    let in_main (o : order) =
      if String.equal o.name "main" then { o with steps = List.map to_53 o.steps } else o
    in
    { newer with orders = List.map in_main newer.orders }
  in
  Alcotest.check requests "but not when another model stands at one of its places" []
    (enter_after another_model);
  let late = refused [ main ] (fst (read newer asked)) in
  Alcotest.(check bool) "steps of the settings of before are not asked about" true
    (match open_now late with
     | Disconnect { cost = Steps { steps; _ }; _ } -> steps = only_glm
     | _ -> false);
  Alcotest.check requests "nor when they are named after newer ones were read" asks_anew
    (snd (press [ enter ] late));
  let store, sent = press (letters "y") store in
  let main_too = In_an_order { order = "main"; step = 2 } in
  Alcotest.check requests "somebody agrees"
    (takes_out "glm-home" ~with_steps:[ main_too ])
    sent;
  let store, _ = Models_store.answered (Ok Revision_conflict) store in
  let store, sent = read newer store in
  Alcotest.check requests "that was for the settings of before" [] sent;
  Alcotest.(check bool) "no window opens by itself" true (Option.is_none store.panel);
  let is_for_nothing key = Option.is_none (Models_keys.press ~page:10 key store) in
  Alcotest.(check bool) "so the key that is still held down agrees to nothing" true
    (List.for_all is_for_nothing (letters "y"));
  let store, sent = press (letters "d" @ [ enter ]) store in
  Alcotest.check requests "and the question starts over" asks_anew sent;
  let long = nobody_answers (In_order "긴 글") in
  let store = refused [ main; long (Some 0); long (Some 1) ] store in
  let store, _ = press [ down; down; down ] store in
  Alcotest.(check (option (pair int int))) "the list is as long as it is now" (Some (3, 2))
    (match open_now store with
     | Disconnect { cost = Steps { steps; cursor }; _ } -> Some (List.length steps, cursor)
     | _ -> None);
  let long_too step = In_an_order { order = "긴 글"; step } in
  Alcotest.check requests "and may go once it was read"
    (takes_out ~on:"r9" "glm-home" ~with_steps:[ main_too; long_too 0; long_too 1 ])
    (snd (press (letters "y") store))

(* {1 Removing a login} *)

let test_a_login_no_account_is_on () =
  let list = looking Fixture.settings in
  let removes = [ ctrl "d" ] in
  let store, sent = press (letters "second@example" @ removes) list in
  Alcotest.check requests "it asks first" [] sent;
  let store, sent = press [ enter ] store in
  Alcotest.check requests "then it is removed"
    [ Remove_login { attempt = 1; service = "codex"; login = "codex-2" } ]
    sent;
  let why = Say.literal "an account is on it" in
  let answered = Models_joining.login_removed ~attempt:1 (Error why) in
  let after, sent = answered store in
  Alcotest.check requests "the list is read again, whatever came of it" [ Connections ] sent;
  Alcotest.(check bool) "with what kept it here" true (after.told = Some why);
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let m = { initial with runtime = { initial.runtime with models = store } } in
  let missing = Msg.Http_error { status = 404; body = ""; api_error = None } in
  let post result = Update_models.login_removed ~now:Clock.Mono.zero ~attempt:1 result m in
  let not_found, _ = post (Error missing) in
  Alcotest.(check bool) "an HTTP 404 is a refusal, not a removal" true
    (not_found.runtime.models.told = Some (Msg.http_error_reason missing));
  let lost, _ = post (Error (Msg.Decode_error "broken reply")) in
  let matched, _ =
    post
      (Wire_model_kept_login.decode_removed ~service:"codex" ~login:"codex-2"
        (`Assoc [ "ok", `Bool true; "service", `String "codex";
                  "kept_login", `String "codex-2"; "removed", `String "account_home" ])
       |> Result.map_error (fun why -> Msg.Decode_error why))
  in
  Alcotest.(check bool) "unknown and refused are both distinct from success" true
    (Option.is_some matched.runtime.models.told
     && lost.runtime.models.told <> matched.runtime.models.told
     && not_found.runtime.models.told <> matched.runtime.models.told);
  let closed, _ = press [ escape ] store in
  Alcotest.(check bool) "a late removal cannot write into the next panel" true
    (fst (answered closed) == closed);
  Alcotest.check requests "but not when nobody looks at it any more" []
    (snd (answered closed));
  let own, _ = press (letters "me@example") list in
  Alcotest.(check bool) "the login of the client itself is not removed" true
    (Models_keys.press ~page:10 (ctrl "d") own = None)

(* {1 The models of a server} *)

let on_the_server =
  let says ?window ?takes_tools ?efforts model : Wire_model_listing.model =
    { model; window; takes_tools; takes_images = None; efforts; thinking_switch = false }
  in
  [
    says "x-ai/grok-4.7" ~window:500_000 ~takes_tools:true;
    says "x-ai/grok-9" ~window:2_000_000 ~takes_tools:true ~efforts:[ Effort_high ];
    says "x-ai/grok-9-draws" ~window:64_000 ~takes_tools:false;
    says "x-ai/grok-9-mini";
  ]

let choice store =
  match open_now store with
  | Model choice -> choice
  | _ -> Alcotest.fail "the list of models is open"

let under_cursor store =
  match Models_choice.under_cursor Fixture.settings (choice store) with
  | Some (Line line) -> Models_items.model_of line
  | Some (More { account; _ }) -> account.name
  | None -> Alcotest.fail "the cursor is on a line"

(* Somebody looks for a model the catalog does not know. *)
let named () = fst (press (letters "+x-ai/grok-9") (on (Order "main")))
let asked () = press [ down; enter ] (named ())
let waiting account store =
  match List.assoc_opt account (choice store).listings with
  | Some (Asked request) -> request
  | Some (Checking_settings _ | Answered _ | Not_answered _) | None ->
      Alcotest.fail "waiting for this account"

let answers result store =
  let request = waiting "openrouter-home" store in
  told (Models_joining.listed ~request result) store

let test_a_server_is_asked () =
  Alcotest.check requests "typing a model does not choose the first account" []
    (snd (press [ enter ] (named ())));
  let second, sent = press [ down; down; enter ] (named ()) in
  let other = waiting "workshop" second in
  Alcotest.check requests "the second server can be chosen" [ List_models other ] sent;
  let store, sent = asked () in
  let request = waiting "openrouter-home" store in
  Alcotest.check requests "the server of an account is asked" [ List_models request ] sent;
  Alcotest.(check string) "the file in use" Fixture.settings.revision request.source_revision;
  Alcotest.check requests "one pending read" [] (snd (press [ enter ] store));
  let store = answers (Ok (Models on_the_server)) store in
  Alcotest.(check string) "the cursor is on the first one it lists" "x-ai/grok-9"
    (under_cursor store);
  let _, sent = press [ enter ] store in
  let edit : Models_edit.t =
    Add_step
      {
        owner = In_order "main";
        call =
          {
            spec =
              {
                service = "openrouter"; model = "x-ai/grok-9"; effort = None; thinking = None;
                accounts = None; request = [];
              };
            describe =
              Some
                {
                  max_context = 2_000_000; tools_support = Some true; efforts = None;
                  images_support = None; listing = Listed_on Fixture.settings.revision;
                };
          };
      }
  in
  Alcotest.check requests "what the server said of it is saved with it"
    [
      Settings
        (Write
           {
             expected_revision = "r1";
             changes = Edit (Result.get_ok (Models_edit.changes Fixture.settings edit));
           });
    ]
    sent;
  let store, _ = press [ down ] store in
  Alcotest.(check string) "one that takes no tools is not for an order" "x-ai/grok-9-mini"
    (under_cursor store);
  let store, sent = press [ enter ] store in
  Alcotest.check requests "and what the server does not say is asked first" [] sent;
  Alcotest.(check bool) "in the window" true (Option.is_some (choice store).question)

let test_a_listing_cannot_cross_a_save_conflict () =
  let original = Fixture.settings in
  let store = answers (Ok (Models on_the_server)) (fst (asked ())) in
  let edit, call =
    match Models_decision.decide original (choice store) with
    | Save (Add_step { call; _ } as edit) -> (edit, call)
    | _ -> Alcotest.fail "the selected model can be added"
  in
  let moved = { original with revision = "r2" } in
  let saving, sent = Models_save.ask original (Change edit) Models_save.quiet in
  Alcotest.(check int) "once on its original settings" 1 (List.length sent);
  let waiting, _ = Models_save.answered original (Ok Revision_conflict) saving in
  let stopped, commands, landed = Models_save.read moved waiting in
  Alcotest.(check bool) "neither sent again nor reported as saved" true
    (commands = [] && Option.is_none landed);
  Alcotest.(check bool) "the account has to be asked again" true
    (match stopped.progress with Stopped { why = Obstacle Listing_changed; _ } -> true | _ -> false);
  let first : Models_edit.call = { call with describe = None } in
  let order : Models_edit.t =
    New_order { name = "another"; first; next = [ call ]; limit = None; for_everybody = false }
  in
  Alcotest.(check bool) "a later step can also carry a listing" true
    (Models_edit.changes moved order = Error Listing_changed);
  let typed : Models_edit.t = Add_step { owner = In_order "main"; call = first } in
  Alcotest.(check bool) "edits without a listing can still follow other changes" true
    (Result.is_ok (Models_edit.changes moved typed))

let test_notice_while_the_listing_is_in_flight () =
  let store = fst (asked ()) in
  let request = waiting "openrouter-home" store in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let model = { initial with runtime = { initial.runtime with models = store } } in
  let stale, _ = Update_models.changed model in
  let reply model =
    Update_models.listed ~now:Clock.Mono.zero ~request (Ok (Models on_the_server)) model
  in
  let late, commands = reply stale in
  let held = late.runtime.models in
  let unavailable store =
    Option.is_none (Models_choice.current Fixture.settings (choice store))
    && not (Models_choice.awaits Fixture.settings ~request (choice store))
  in
  Alcotest.(check bool) "consume the reply without publishing it" true
    (commands = [] && unavailable held);
  Alcotest.check requests "on stale settings Enter asks only for settings" [ Settings Read ]
    (snd (press [ enter ] held));
  let generation = held.settings_generation in
  let now = Clock.Mono.zero in
  let reading = Cmd.read_of_get ~epoch:model.epoch ~now (Cmd.Get_model_settings generation) in
  let pending = Models_store.reserve ~generation reading held in
  Alcotest.check requests "Enter waits for the read in progress" []
    (snd (press [ enter ] pending));
  let duplicate =
    told (Models_joining.listed ~request (Ok (Models []))) pending
  in
  let usable store =
    Alcotest.(check string) "unchanged file confirms the original answer" "x-ai/grok-9"
      (under_cursor store);
    Alcotest.(check bool) "Enter can use the confirmed list" true
      (match snd (press [ enter ] store) with
       | [ Models_request.Settings (Write { expected_revision; _ }) ] ->
           String.equal expected_revision Fixture.settings.revision
       | _ -> false)
  in
  usable (fst (read Fixture.settings duplicate));
  (* The same notification and reply may arrive in the opposite order. *)
  let same = fst (read Fixture.settings stale.runtime.models) in
  let answered, _ = reply { stale with runtime = { stale.runtime with models = same } } in
  usable answered.runtime.models;
  let again = fst (read Fixture.settings (Models_store.invalidate pending)) in
  Alcotest.(check bool) "a notice during the read needs a newer confirmation" true
    (Observed.is_stale again.settings && unavailable again);
  usable (fst (read Fixture.settings again));
  let failed =
    Models_store.failed (Observed.failure ~reason:"offline" ~retryable:true ~at:now) pending
  in
  Alcotest.check requests "retry the settings read after failure" [ Settings Read ]
    (snd (press [ enter ] failed));
  usable (fst (read Fixture.settings failed));
  List.iter
    (fun settings ->
      let moved = fst (read settings pending) in
      let back = fst (read Fixture.settings moved) in
      Alcotest.(check bool) "a changed or unread file retires the answer permanently" true
        ((choice back).listings = [] && unavailable back);
      Alcotest.check requests "Enter after a revision change writes nothing" []
        (snd (press [ enter ] back)))
    [ { Fixture.settings with revision = "r2" };
      { Fixture.settings with file = Unread { revision = "r2"; is_running = true } } ]

let test_conflict_requests_the_current_settings_once () =
  let store, _ = asked () in
  let request = waiting "openrouter-home" store in
  let conflict = Models_joining.listed ~request (Ok Settings_changed) in
  let fresh = fst (asked ()) in
  Alcotest.check requests "a conflict from a closed window asks nothing" [] (snd (conflict fresh));
  let changed, sent = conflict store in
  Alcotest.check requests "ask for settings, not another old listing" [ Settings Read ] sent;
  Alcotest.(check bool) "an older settings read cannot answer it" true
    (changed.settings_generation > store.settings_generation);
  Alcotest.check requests "one read per attempt" [] (snd (conflict changed));
  let stale = told (Models_joining.listed ~request (Ok (Models on_the_server))) changed in
  Alcotest.check requests "a late success cannot be used" [] (snd (press [ enter ] stale));
  let newer = { Fixture.settings with revision = "new" } in
  let next, _ = read newer stale in
  let next, sent = press [ down; enter ] next in
  let request = waiting "openrouter-home" next in
  Alcotest.(check string) "the next lookup uses the new settings" newer.revision request.source_revision;
  Alcotest.check requests "one fresh lookup" [ List_models request ] sent

let test_listed_steps_in_an_unfinished_order () =
  let original = Fixture.settings in
  let newer = { original with revision = "new" } in
  let picker chosen =
    let request = Wire_model_listing.prepare ~revision:original.revision ~account:"openrouter-home" in
    let choice =
      Models_choice.start original (New_order { for_everybody = false; chosen })
      |> Models_choice.type_text "x-ai/grok-9"
      |> Models_choice.look_at original ~service:"openrouter" ~request
    in
    Models_store.show (Model choice) (opened original) |> answers (Ok (Models on_the_server))
  in
  let first, commands = press (letters "+") (picker []) in
  Alcotest.check requests "the new order waits for its last model" [] commands;
  let staged =
    match Models_choice.ready (choice first) with
    | Some (picked, []) -> picked
    | _ -> Alcotest.fail "one listed model is in the unfinished order"
  in
  Alcotest.(check bool) "same revision lets the person complete the order" true
    (List.length (snd (press [ enter ] (fst (read original first)))) = 1);
  let retired store =
    let moved = fst (read newer store) in
    let back = fst (read original moved) in
    List.iter
      (fun store ->
        Alcotest.check requests "Enter after losing the selection is not completion" []
          (snd (press [ enter ] store));
        Alcotest.(check bool) "not a finished order" true
          (Option.is_none (Models_choice.ready (choice store))))
      [ moved; back ];
    choice back
  in
  let lost = retired first in
  Alcotest.(check bool) "a staged listing is retired even after + cleared the list" true
    (match lost.purpose with New_order { chosen = []; _ } -> true | _ -> false);
  let direct = { staged with call = { staged.call with describe = None } } in
  let kept = retired (picker [ direct ]) in
  Alcotest.(check bool) "an earlier independent step stays in the draft" true
    (match kept.purpose with New_order { chosen; _ } -> chosen = [ direct ] | _ -> false);
  let kept = Models_store.show (Model kept) (opened original) in
  let reviewing, sent = press [ plain Tab ] kept in
  Alcotest.check requests "reviewing the remaining draft sends nothing" [] sent;
  Alcotest.(check bool) "review only the surviving step" true
    (Models_choice.ready (choice reviewing) = Some (direct, []));
  Alcotest.(check bool) "only a separate Enter makes this order" true
    (match snd (press [ enter ] reviewing) with
     | [ Models_request.Settings (Write _) ] -> true
     | _ -> false)

let test_no_reviving_a_listing_in_the_save_queue () =
  let original = Fixture.settings in
  let selected = answers (Ok (Models on_the_server)) (fst (asked ())) in
  let edit =
    match Models_decision.decide original (choice selected) with
    | Save edit -> edit
    | _ -> Alcotest.fail "can save the listed model"
  in
  let sending, _ = Models_save.ask original (Change edit) Models_save.quiet in
  let queued, sent = Models_save.ask original (Change edit) sending in
  Alcotest.(check bool) "second edit queued, not sent" true
    (sent = [] && List.length queued.waiting = 1);
  let expired (save, commands) =
    Alcotest.(check bool) "the old capabilities never go on the wire again" true
      (commands = [] &&
       match (save : Models_save.t).progress with
       | Stopped { why = Obstacle Listing_changed; _ } -> true
       | _ -> false)
  in
  let moved, _, _ = Models_save.read { original with revision = "other" } queued in
  let back, _, _ = Models_save.read original moved in
  let stopped, _ =
    Models_save.answered original
      (Error { reason = Say.literal "not saved"; may_be_saved = false }) back
  in
  expired (Models_save.go_on original stopped);
  expired (Models_save.let_go original stopped)

let test_an_offer_that_is_unique_only_before_a_reply () =
  let blank =
    let back = List.map (fun _ -> plain Backspace) (letters "x-ai/grok-9") in
    fst (press back (fst (asked ())))
  in
  let model = "gpt-6.3-astra" in
  let listed : Wire_model_listing.model =
    { model; window = Some 272_000; takes_tools = Some true; takes_images = None;
      efforts = None; thinking_switch = false }
  in
  let from_account store = answers (Ok (Models [ listed ])) store in
  let typed = fst (press (letters model) blank) in
  let service store =
    Option.map (fun line -> (Models_items.service_of line).name)
      (Models_choice.current Fixture.settings (choice store))
  in
  Alcotest.(check (option string)) "one exact match at first" (Some "codex") (service typed);
  let no_guess store =
    Alcotest.(check (option string)) "there is no automatic choice" None (service store);
    Alcotest.check requests "Enter sends nothing" [] (snd (press [ enter ] store))
  in
  no_guess (from_account blank);
  no_guess (from_account typed);
  let held = from_account (Models_store.invalidate typed) in
  no_guess (fst (read Fixture.settings held));
  let chosen = fst (press [ down; plain Up ] typed) in
  let kept = from_account chosen in
  Alcotest.(check (option string)) "a person chose this service" (Some "codex") (service kept);
  Alcotest.(check bool) "the explicit choice can be saved" true
    (match snd (press [ enter ] kept) with
     | [ Models_request.Settings (Write { changes = Edit _; _ }) ] -> true
     | _ -> false)

let test_a_partial_result_cannot_replace_the_named_model () =
  let pending, _ = asked () in
  let only_longer =
    List.filter (fun (m : Wire_model_listing.model) -> String.equal m.model "x-ai/grok-9-mini")
      on_the_server
  in
  let received = answers (Ok (Models only_longer)) pending in
  let waiting, sent = press [ enter ] received in
  Alcotest.check requests "nothing is sent for a partial name" [] sent;
  Alcotest.(check bool) "a question about a different model did not open" true
    (Option.is_none (choice waiting).question);
  let selected, _ = press [ down; enter ] waiting in
  Alcotest.(check bool) "the person can explicitly ask about that model" true
    (Option.is_some (choice selected).question)

let test_a_server_that_does_not_answer () =
  let asks_again store =
    Alcotest.(check string) "the cursor stays on the account" "openrouter-home"
      (under_cursor store);
    let again, sent = press [ enter ] store in
    let request = waiting "openrouter-home" again in
    Alcotest.check requests "it can be asked again" [ List_models request ] sent
  in
  let store = fst (asked ()) in
  asks_again (answers (Ok (Declined [ Key_refused ])) store);
  asks_again (answers (Error (Say.literal "it took too long")) store);
  asks_again (Models_joining.lost ~reason:(Say.literal "the server changed") store)

let test_late_and_replaced_listings () =
  let first = fst (asked ()) in
  let old = waiting "openrouter-home" first in
  let next = fst (asked ()) in
  let request = waiting "openrouter-home" next in
  Alcotest.(check bool) "each opening has a new request" false
    (String.equal old.listing_id request.listing_id);
  let late = told (Models_joining.listed ~request:old (Ok (Models on_the_server))) next in
  Alcotest.(check string) "a late list does not answer the current request"
    request.listing_id (waiting "openrouter-home" late).listing_id;
  let current = answers (Ok (Models on_the_server)) late in
  Alcotest.(check string) "still selected after a read of the same file" "x-ai/grok-9"
    (under_cursor (fst (read Fixture.settings current)));
  List.iter
    (fun settings ->
      let cleared store =
        let store, _ = read settings store in
        let store = told (Models_joining.listed ~request (Ok (Models on_the_server))) store in
        let panel = choice store in
        Alcotest.(check bool) "the old account has no pending or completed list" true
          (panel.listings = [] && Option.is_none panel.question);
        Alcotest.(check bool) "the cursor did not move to a replacement" true
          (Option.is_none (Models_choice.current settings panel));
        Alcotest.check requests "Enter cannot save from the retired list" []
          (snd (press [ enter ] store))
      in
      cleared next;
      cleared current)
    [ { Fixture.settings with revision = "r2" };
      { Fixture.settings with file = Unread { is_running = true; revision = "r2" } } ]

let test_a_model_that_cannot_do_the_work () =
  let settings = Fixture.settings in
  let account = "openrouter-home" in
  let unfit choice name =
    Models_choice.unfit settings (Models_choice.type_text name choice)
    |> List.map (fun ({ service; accounts = _ } : Models_items.unfit) -> service.name)
  in
  let names = Alcotest.(check (list string)) in
  let for_an_order = Models_choice.start settings (Add (In_order "main")) in
  let draws = Models_choice.start settings (Add (In_seat Makes_images)) in
  names "one without tools is not for an order" [ "openrouter" ]
    (unfit for_an_order "x-ai/grok-image-2");
  names "a part of its name does not mean it" [] (unfit for_an_order "grok-image");
  names "where images are made it is on the list" [] (unfit draws "x-ai/grok-image-2");
  let listed =
    let request = Wire_model_listing.prepare ~revision:settings.revision ~account in
    for_an_order
    |> Models_choice.ask_account settings ~request
    |> Models_choice.heard settings ~request (Ok on_the_server)
  in
  names "so is what a server says of one the catalog does not know" [ "openrouter" ]
    (unfit listed "x-ai/grok-9-draws")

(* A step can call either account, so what is written down of the model has to hold
   for both. *)
let test_two_accounts_that_say_different_things () =
  let settings =
    let with_another (service : service) =
      match service.accounts with
      | home :: _ when String.equal service.name "openrouter" ->
          let team = { home with name = "openrouter-team"; label = "팀 A" } in
          { service with accounts = service.accounts @ [ team ] }
      | _ :: _ | [] -> service
    in
    { Fixture.settings with services = List.map with_another Fixture.settings.services }
  in
  let hear account models choice =
    let request = Wire_model_listing.prepare ~revision:settings.revision ~account in
    Models_choice.ask_account settings ~request choice
    |> Models_choice.heard settings ~request (Ok models)
  in
  let of_the_team : Wire_model_listing.model list =
    [
      {
        model = "x-ai/grok-9"; window = Some 256_000; takes_tools = Some true;
        takes_images = Some true; efforts = Some [ Effort_low; Effort_high ];
        thinking_switch = true;
      };
      {
        model = "x-ai/grok-9-mini"; window = None; takes_tools = Some false;
        takes_images = None; efforts = None; thinking_switch = false;
      };
    ]
  in
  let home =
    Models_choice.start settings (Add (In_order "main"))
    |> hear "openrouter-home" on_the_server
  in
  let team = "openrouter-team" in
  let request = Wire_model_listing.prepare ~revision:settings.revision ~account:team in
  let empty =
    Models_choice.look_at settings ~service:"openrouter" ~request home
    |> Models_choice.heard settings ~request (Ok [])
  in
  Alcotest.(check bool) "an empty answer does not select another account's model" true
    (Option.is_none (Models_choice.current settings empty));
  let incomplete =
    hear team [ { (List.hd of_the_team) with window = None } ] home
    |> Models_choice.type_text "x-ai/grok-9"
  in
  Alcotest.(check bool) "a window one server does not report must be asked for" true
    (match Models_decision.decide settings incomplete with Ask_first _ -> true | _ -> false);
  let choice = hear team of_the_team home in
  let typed name = Models_choice.type_text name choice in
  let grok = typed "x-ai/grok-9" in
  let both : Wire_model_listing.model =
    {
      model = "x-ai/grok-9"; window = Some 256_000; takes_tools = Some true;
      takes_images = None; efforts = Some [ Effort_high ]; thinking_switch = false;
    }
  in
  (match Models_choice.current settings grok with
  | Some (Listed { model = said; _ } as line) ->
      Alcotest.(check bool) "the smaller size, and what both can do" true
        (said = both);
      Alcotest.(check (list string)) "it was found on both"
        [ "openrouter-home"; "openrouter-team" ]
        (Models_items.found_on grok.listings line)
  | Some (Offered _ | Written _) | None -> Alcotest.fail "the model is on the list");
  Alcotest.(check (list (list string))) "the account that cannot use one is named"
    [ [ "openrouter-team" ] ]
    (Models_choice.unfit settings (typed "x-ai/grok-9-mini")
    |> List.map (fun ({ accounts; service = _ } : Models_items.unfit) ->
           List.map (fun (a : account) -> a.name) accounts))

(* {1 The connection to the server} *)

(* Nothing says yet which models it has. *)
let with_a_server name =
  let settings = Fixture.settings in
  let named (service : service) =
    let account (a : account) = { a with name; label = name } in
    {
      service with
      name; label = name; offers = []; accounts = List.map account service.accounts;
    }
  in
  let is_a_server (service : service) = String.equal service.name "workshop" in
  let server = named (List.find is_a_server settings.services) in
  { settings with revision = "r2"; services = settings.services @ [ server ] }

let test_a_server_of_ones_own () =
  let window, _ = press [ plain End; enter ] (looking Fixture.settings) in
  let sent typed = press (typed @ [ enter ]) window in
  let connects label : Models_request.t list =
    let target = At_address { address = "http://127.0.0.1:8000/v1"; key = None; label } in
    let changes = Connect { account = { target; call = None }; along = [] } in
    [ Settings (Write { expected_revision = "r1"; changes }) ]
  in
  let nothing says address = Alcotest.check requests says [] (snd (sent (letters address))) in
  nothing "it has to be an address" "127.0.0.1:8000";
  nothing "with nobody's login in it" "http://somebody@127.0.0.1:8000";
  let address = letters "http://127.0.0.1:8000/v1" in
  Alcotest.check requests "a name can be given" (connects "lab")
    (snd (sent (address @ [ plain Tab ] @ letters "lab")));
  let label = "127.0.0.1:8000" in
  let store, sent = sent address in
  Alcotest.check requests "or it is called where it is" (connects label) sent;
  let settings = with_a_server label in
  let store, sent = connected ~settings ~service:label label ~orders:[] store in
  Alcotest.check requests "there is no model to ask yet" [] sent;
  Alcotest.check requests "nor to ask again" [] (snd (press (letters "t") store));
  let store, sent = press [ enter ] store in
  let request = waiting label store in
  Alcotest.check requests "so its server is asked which ones it has"
    [ Hang_up; List_models request ] sent;
  let on_top store =
    match Models_choice.items settings (choice store) with
    | Line line :: _ -> Some ((Models_items.service_of line).name, Models_items.model_of line)
    | More _ :: _ | [] -> None
  in
  let its model = Some (label, model) in
  let listed =
    told (Models_joining.listed ~request (Ok (Models on_the_server))) store
  in
  Alcotest.(check bool) "they stand before the ones of every other service" true
    (on_top listed = its "x-ai/grok-4.7");
  let silent = Models_joining.listed ~request (Error (Say.literal "no list")) in
  let typed, _ = press (letters "grok-image-2") (told silent store) in
  Alcotest.(check bool) "and so does one that is typed when it gives no list" true
    (on_top typed = its "grok-image-2")

let test_a_new_connection () =
  let lost = Models_joining.lost ~reason:(Say.literal "the server changed") in
  let reading = fst (press (letters "a") (opened Fixture.settings)) in
  Alcotest.(check bool) "a list that will not come is not waited for" true
    (match open_now (lost reading) with
     | Connect (Unread _) -> true
     | _ -> false);
  let asking = fst (press (letters "t") (on (Order "main"))) in
  Alcotest.(check bool) "nor an answer" true
    (match (checked (lost asking)).progress with
     | Broken _ -> true
     | Asking | Over -> false);
  let removes = letters "second@example" @ [ ctrl "d"; enter ] in
  Alcotest.(check bool) "nor a login to be gone" true
    (match open_now (lost (fst (press removes (looking Fixture.settings)))) with
     | Connect (Unread _) -> true
     | _ -> false);
  let login = says (Begun started_login) (fst (claude_login ())) in
  Alcotest.(check bool) "nor somebody who signs in" true
    (match (entry (lost login)).way with
     | Login { failed = Some _; _ } -> true
     | Login { failed = None; _ } | Key _ | Command _ -> false)

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "models connect"
    [
      ( "connecting",
        [
          case "a login that is here" test_a_login_that_is_here;
          case "taken back, and nothing else" test_only_the_connection_goes_back;
          case "one that is seen late" test_an_account_that_is_seen_late;
          case "only the committed account" test_only_the_committed_account_is_checked;
          case "a service no order calls" test_a_service_no_order_calls;
          case "a service that is called by name" test_a_service_that_is_called_by_name;
          case "where its step is" test_where_the_step_for_a_new_account_is;
          case "a workspace without a model begins with the window"
            test_a_workspace_without_a_model_begins_with_the_window;
          case "the first one there is" test_the_first_account;
          case "a key" test_a_key;
          case "a key that is not taken" test_a_key_stays_until_it_is_taken;
          case "why it was not" test_a_reason_stays_in_its_window;
          case "a server of one's own" test_a_server_of_ones_own;
          case "a client with one login" test_a_client_with_one_login;
        ] );
      ( "a login",
        [
          case "from its start to its end" test_a_login;
          case "given up" test_a_login_that_is_given_up;
          case "nobody finished" test_a_login_nobody_finished;
          case "nobody heard the end" test_a_login_whose_end_is_lost;
          case "a code to write on the page" test_a_login_that_shows_a_code;
          case "what is written for the client" test_what_is_written_for_a_client;
          case "what the client writes" test_what_a_client_writes;
        ] );
      ( "getting in again",
        [
          case "check only the same account after login" test_an_account_checked_after_login;
          case "another key" test_another_key;
          case "a key waits for a file nobody read"
            test_a_key_waits_for_a_file_nobody_read;
          case "a late answer about a key" test_a_late_answer_about_a_key;
          case "another login" test_another_login;
          case "an account that is another one by now"
            test_an_account_that_is_another_one_by_now;
          case "a login or a key" test_only_a_login_is_renewed;
          case "a program that is not here" test_a_program_that_is_not_here;
          case "no key or a refused one" test_no_key_is_not_a_refused_key;
        ] );
      ( "asking",
        [
          case "an order" test_an_order_is_asked;
          case "a step" test_a_step_is_asked_on_each_account;
        ] );
      ( "taking one out",
        [
          case "an account" test_an_account_is_taken_out;
          case "with what was read" test_only_what_was_read_goes_along;
          case "a login" test_a_login_no_account_is_on;
        ] );
      ( "the models of a server",
        [
          case "are listed" test_a_server_is_asked;
          case "retire old listings" test_late_and_replaced_listings;
          case "a notice waits for the settings" test_notice_while_the_listing_is_in_flight;
          case "late catalogue ambiguity" test_an_offer_that_is_unique_only_before_a_reply;
          case "a partial model name still needs a choice" test_a_partial_result_cannot_replace_the_named_model;
          case "a listing conflict reads settings" test_conflict_requests_the_current_settings_once;
          case "the steps of an unfinished order" test_listed_steps_in_an_unfinished_order;
          case "lost listings do not come back in the queue" test_no_reviving_a_listing_in_the_save_queue;
          case "do not retry listings across files" test_a_listing_cannot_cross_a_save_conflict;
          case "are not" test_a_server_that_does_not_answer;
          case "cannot all do the work" test_a_model_that_cannot_do_the_work;
          case "are told of differently" test_two_accounts_that_say_different_things;
        ] );
      ("the server", [ case "another connection" test_a_new_connection ]);
    ]
