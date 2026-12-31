(* The Models screen inside the app: when its settings are read, that a change
   goes out and comes back, and which keys stay the app's. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
module Fixture = Tui_models_fixture

let now = Clock.Mono.of_ns 10_000_000_000L

let on_screen ?(auth_session = Rbac.admin_session) () =
  let m = Model.initial ~auth_session ~cols:120 ~rows:40 () in
  {
    m with
    nav = { m.nav with workspace = Nav.Runtime };
    freshness = { m.freshness with last_wall_unix = Fixture.now };
  }

let step msg m = Update.step ~now m msg

let reply answer (m : Model.t) = step (Msg.Http_reply { epoch = m.epoch; reply = answer }) m
let settings_come settings (m : Model.t) =
  reply (Msg.Reply_model_settings (m.runtime.models.settings_generation, Ok settings)) m
let opened () = fst (settings_come Fixture.settings (on_screen ()))

let press key m =
  step (Msg.Key_event { key; mods = { ctrl = false; alt = false; shift = false } }) m

let letter text = press (Keymap.Input.Char text)
let notice event (m : Model.t) =
  step
    (Msg.Sse_event
       {
         epoch = m.epoch;
         event =
           Msg.Sse_observer_delivery
             { cursor = Some 1; decoded = Wire_observer.Event event };
       })
    m

let reads cmds =
  List.length
    (List.filter
       (function
         | Cmd.Http_get { req = Cmd.Get_model_settings _; _ } -> true
         | _ -> false)
       cmds)

let writes cmds =
  List.filter_map
    (function
      | Cmd.Http_post { req = Cmd.Post_models { expected_revision; changes; _ }; _ } ->
          Some (expected_revision, changes)
      | _ -> None)
    cmds

let sent =
  Alcotest.list
    (Alcotest.testable
       (fun ppf (expected_revision, changes) ->
         Yojson.Safe.pretty_print ppf (Wire_models_write.(body (prepare ~expected_revision changes))))
       ( = ))

(* Account 1 of the first service goes after account 2. *)
let change (m : Model.t) =
  let m, _ = press Keymap.Input.Tab m in
  let m, _ = press Keymap.Input.Down m in
  let m, cmds = letter ">" m in
  match writes cmds with
  | [ (revision, changes) ] -> (m, revision, changes)
  | _ -> Alcotest.fail "one key sends one change"

let undo = Wire_models_write.undo_of_answer [ `Assoc [ ("change", `String "set_service") ] ]

let saved revision =
  reply (Msg.Reply_models (Ok (Saved { revision; undo = Some undo; keys_left = []; warnings = []; connected = None })))

let test_opening_reads_the_settings () =
  let asked auth_session =
    reads
      (View_fetches.fetches_for_current_view (on_screen ~auth_session ()))
  in
  Alcotest.(check int) "an operator's screen reads them once" 1 (asked Rbac.admin_session);
  Alcotest.(check int) "nobody else asks for them" 0 (asked Rbac.worker_session)

let test_a_change_and_back () =
  let m, revision, _ = change (opened ()) in
  Alcotest.(check string) "made on what was read" "r1" revision;
  let m, cmds = saved "r2" m in
  Alcotest.(check int) "what was saved is read" 1 (reads cmds);
  let m, _ = settings_come { Fixture.settings with revision = "r2" } m in
  let _, cmds = letter "u" m in
  Alcotest.check sent "the server's own undo goes back as it came"
    [ ("r2", Undo undo) ] (writes cmds)

let test_somebody_saved_first () =
  let m, _, changes = change (opened ()) in
  let m, cmds = reply (Msg.Reply_models (Ok Revision_conflict)) m in
  Alcotest.(check int) "the newer settings are read" 1 (reads cmds);
  let _, cmds = settings_come { Fixture.settings with revision = "r9" } m in
  Alcotest.check sent "the same change is made on them" [ ("r9", changes) ] (writes cmds)

let test_a_new_connection () =
  let m, _, _ = change (opened ()) in
  let m, _ = step (Msg.Server_start_result (Ok ())) m in
  match m.runtime.models.save.progress with
  | Unanswered _ -> ()
  | Quiet | Sending _ | Rereading _ | Settling _ | Stopped _ ->
      Alcotest.fail "an answer that cannot come any more is not waited for"

let test_something_comes_back () =
  let m = opened () in
  let due = Option.get m.runtime.models.wake_at in
  let tick wall_unix = step (Msg.Tick { wall_unix }) in
  let _, early = tick (due -. 1.0) m in
  Alcotest.(check int) "nothing is read before" 0 (reads early);
  let m, on_time = tick (due +. 1.0) m in
  Alcotest.(check int) "read when it is due" 1 (reads on_time);
  let _, later = tick (due +. 2.0) m in
  Alcotest.(check int) "and only once" 0 (reads later)

let test_a_notice () =
  let resolved = Wire_observer.Observation_changed { topic = `Runtime_resolved; scope = `Workspace } in
  let _, cmds = notice resolved (opened ()) in
  Alcotest.(check int) "the screen in front reads again" 1 (reads cmds);
  let patched = Wire_observer.Dataset_changed { dataset = `Patchbay; keeper = None } in
  let _, cmds = notice patched (opened ()) in
  Alcotest.(check int) "also when a patch was saved, which can call an order" 1 (reads cmds);
  let away (m : Model.t) = { m with nav = { m.nav with workspace = Nav.Work } } in
  let hidden, cmds = notice resolved (away (opened ())) in
  Alcotest.(check int) "a hidden one does not" 0 (reads cmds);
  let back = { hidden with nav = { hidden.nav with workspace = Nav.Runtime } } in
  Alcotest.(check int) "but it does when it is opened again" 1
    (reads (View_fetches.fetches_for_current_view back))

(* The Keepers listed to be moved, when that list is in front. *)
let listed (m : Model.t) =
  match Models_store.over m.runtime.models with
  | Some (settings, Keepers finder) ->
      List.map
        (fun (k : Wire_models.keeper) -> k.name)
        (Models_panel.keepers settings finder)
  | Some _ | None -> []

let test_from_a_keeper () =
  let at_a_keeper =
    let m = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
    {
      m with
      nav = { m.nav with workspace = Nav.Keepers; pane_index = 1 };
      fleet = Fleet_roster.select_keeper "triage" m.fleet;
    }
  in
  let m, cmds =
    step
      (Msg.Key_event
         {
           key = Keymap.Input.Char "l";
           mods = { ctrl = true; alt = false; shift = false };
         })
      at_a_keeper
  in
  Alcotest.(check int) "the settings are read" 1 (reads cmds);
  let m, _ = settings_come Fixture.settings m in
  Alcotest.(check (option string)) "and that Keeper is in front" (Some "triage")
    (List.nth_opt (listed m) 0);
  let m, _ = press Keymap.Input.Escape m in
  Alcotest.(check bool) "one Esc closes the list" true
    (listed m = [] && Pane_focus.models_in_front m);
  let m, _ = press Keymap.Input.Escape m in
  Alcotest.(check bool) "the next one goes back to the Keeper" true
    (Nav.equal_workspace m.nav.workspace Nav.Keepers)

let test_text_and_keys () =
  let m = opened () in
  let typing, _ = letter "+" m in
  let typing, _ = letter "6" typing in
  let typing, _ = step (Msg.Paste_text "-astra\n") typing in
  Alcotest.(check bool) "a digit and a paste are text here" true
    (match typing.runtime.models.panel with
     | Some (Model { query = "6-astra"; _ }) -> true
     | Some _ | None -> false);
  Alcotest.(check bool) "and the app does not act on them" true
    (Nav.equal_workspace typing.nav.workspace Nav.Runtime);
  let list, _ = press Keymap.Input.Escape typing in
  let elsewhere, _ = letter "1" list in
  Alcotest.(check bool) "on the list a digit is the app's again" true
    (Nav.equal_workspace elsewhere.nav.workspace Nav.Pulse)

let paste m = fst (step (Msg.Paste_text "copied") m)
let message (m : Model.t) = (Drafts.current_draft m.drafts).text

let over panel (m : Model.t) =
  { m with runtime = { m.runtime with models = Models_store.show panel m.runtime.models } }

(* What was copied can be a key, and the message field would send it. *)
let goes_nowhere what m =
  let m = paste m in
  Alcotest.(check string) what "" (message m);
  Alcotest.(check bool) "and the screen says so" true
    (Option.is_some m.runtime.models.told)

let test_a_paste_stays_out_of_the_message () =
  let m = opened () in
  goes_nowhere "a menu takes no text" (over (Models_panel.open_menu Fixture.settings (Order "main")) m);
  let search = over (Models_panel.find_keeper "") m in
  goes_nowhere "a search takes none while the keys go to the sidebar"
    { search with nav = { search.nav with sidebar_open = Some true; sidebar_focused = true } };
  Alcotest.(check string) "over the list it is a message" "copied" (message (paste m))

(* Whoever copied a key pastes it before the field for it opens, or after it has
   gone out. *)
let test_a_paste_beside_the_field_of_a_key () =
  let m = opened () in
  let get_in entry : Models_panel.t = Get_in { entry; behind = None } in
  let key = Models_entry.key ~page:None (Again "openrouter-home") in
  let list = Models_connect.read Fixture.connections in
  let kept =
    let first = Models_connect.current Fixture.connections { query = ""; cursor = 0 } in
    Option.get (Option.bind first Models_connect.kept)
  in
  let joining : Models_save.joining =
    {
      connection = { target = Of_service { service = "codex"; way_in = Own_login }; call = None };
      label = "Codex";
      suggested = None;
    }
  in
  let why = Say.literal "no answer" in
  let asked =
    Models_check.start ~settings:Fixture.settings ~attempt:1 Got_into (Account "openrouter-home") []
  in
  let without_a_field : (string * Models_panel.t) list =
    [
      ("while what can be connected is read", Connect (Reading None));
      ("when that could not be read", Connect (Unread why));
      ("when the key was sent", get_in (Models_entry.sent (Some 1) key));
      ( "before a login begins",
        get_in
          (fst
             (Option.get
                (Models_entry.login ~settings:(Some Fixture.settings) ~attempt:1 (Again "claude-home")))) );
      ("beside a command", get_in (Models_entry.command "muse login" (Again "muse-team-a")));
      ("while an account is being connected", Joining joining);
      ("while the account is asked", Check asked);
      ("before one is taken out", Models_panel.disconnect Fixture.settings "glm-home");
      ("before a login is removed", Remove_login { kept; behind = list; attempt = None });
    ]
  in
  List.iter (fun (what, panel) -> goes_nowhere what (over panel m)) without_a_field;
  let written = paste (over (get_in key) m) in
  Alcotest.(check bool) "it is written in the field" true
    (written.runtime.models.panel = Some (get_in (Models_entry.type_text "copied" key)));
  Alcotest.(check string) "and nowhere else" "" (message written);
  let writing (m : Model.t) = { m with drafts = Drafts.set_focus true m.drafts } in
  Alcotest.(check string) "a message that is being written takes it" "copied"
    (message (paste (writing (over (get_in key) m))))

let started_login : Masc_tui_protocol.Wire_setup_login.setup_login_receipt =
  { login_id = "l1"; integration_id = "claude-code"; status = "running";
    account = None; account_ref = Some "host-1"; authentication = None }

let login_told told (m : Model.t) =
  step (Msg.Models_told { epoch = m.epoch; attempt = 1; news = Login_told told }) m

(* The field of a login is open whether or not its client asks for something. *)
let test_a_login_ends () =
  let m, _ = press Keymap.Input.Tab (opened ()) in
  let m, _ = press Keymap.Input.Down m in
  let m, _ = letter "l" m in
  let m, _ = reply (Msg.Reply_model_connections (Ok Fixture.connections)) m in
  let m, _ = login_told (Begun started_login) m in
  let holds_a_letter m =
    let m, _ = login_told (Signed_in { login = "l1" }) m in
    Update.holds_input ~now m
      (Msg.Key_event { key = Char "t"; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "the next letter is a key again" false (holds_a_letter m);
  let writing, _ = letter "a" m in
  Alcotest.(check bool) "but not when a code was being written" true
    (holds_a_letter writing)

let test_whether_a_model_was_asked () =
  let m, _ = press Keymap.Input.Tab (opened ()) in
  let m, _ = press Keymap.Input.Down m in
  let m, _ = letter "t" m in
  let may_be_asked err =
    let news = Msg.Check_ended (Error (Msg.Transport err)) in
    let m, _ = step (Msg.Models_told { epoch = m.epoch; attempt = 1; news }) m in
    match m.runtime.models.panel with
    | Some (Check { progress = Broken { may_be_asked; _ }; _ }) -> may_be_asked
    | Some _ | None -> Alcotest.fail "no more answers come"
  in
  Alcotest.(check (pair bool bool)) "it may be when the answer was cut off" (true, false)
    ( may_be_asked (Health.Other_io "the answer was cut off")
    , may_be_asked Health.Connect_refused )

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "update models"
    [
      ( "reading",
        [
          case "when it is opened" test_opening_reads_the_settings;
          case "when something comes back" test_something_comes_back;
          case "after a notice" test_a_notice;
          case "from a Keeper" test_from_a_keeper;
        ] );
      ( "saving",
        [
          case "a change and back" test_a_change_and_back;
          case "after somebody else" test_somebody_saved_first;
          case "over a connection that is gone" test_a_new_connection;
        ] );
      ("asking", [ case "without an answer" test_whether_a_model_was_asked ]);
      ( "keys",
        [
          case "text, and the app's own" test_text_and_keys;
          case "a paste" test_a_paste_stays_out_of_the_message;
          case "a paste beside a key" test_a_paste_beside_the_field_of_a_key;
          case "when a login ends" test_a_login_ends;
        ] );
    ]
