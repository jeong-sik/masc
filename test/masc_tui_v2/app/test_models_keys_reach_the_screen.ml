(* The app takes some letters before the screen in front of it sees them. None
   of those is a key that the Models screen names. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_store
module App = Masc_tui_app.App
module Fixture = Tui_models_fixture

let now = Clock.Mono.of_ns 10_000_000_000L
let step msg m = fst (Update.step ~now m msg)

let plain key : Keymap.Input.key_event =
  { key; mods = { ctrl = false; alt = false; shift = false } }

let letter text = plain (Keymap.Input.Char text)
let press event m = step (Msg.Key_event event) m

let opened =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
  let m =
    {
      m with
      nav = { m.nav with workspace = Nav.Runtime };
      freshness = { m.freshness with last_wall_unix = Fixture.now };
    }
  in
  step
    (Msg.Http_reply
       { epoch = m.epoch; reply = Msg.Reply_model_settings (m.runtime.models.settings_generation, Ok Fixture.settings) })
    m

(* The letters among the keys that are named now, as in "< >" and "Enter". *)
let named (m : Model.t) =
  let hints = Models_keys.hints m.runtime.models in
  List.concat_map
    (fun (shown, _) ->
      List.filter (fun key -> String.length key = 1) (String.split_on_char ' ' shown))
    (hints.here @ hints.anywhere)

let on_each_line =
  let next (m, seen) _ = (press (plain Keymap.Input.Down) m, m :: seen) in
  snd (List.fold_left next (opened, []) (Models_store.rows opened.runtime.models))

let one_key_later m =
  List.map (fun key -> press key m) (plain Keymap.Input.Enter :: List.map letter (named m))

let test_the_app_leaves_the_named_letters () =
  let places = on_each_line @ List.concat_map one_key_later on_each_line in
  let of_the_app m =
    List.filter (fun key -> App.should_toggle_mouse_capture m (letter key)) (named m)
  in
  Alcotest.(check bool) "letters are named here" true (List.concat_map named places <> []);
  Alcotest.(check (list string)) "the app takes none of them" []
    (List.sort_uniq String.compare (List.concat_map of_the_app places))

let () =
  Alcotest.run "Models keys reach the screen"
    [
      ( "letters",
        [
          Alcotest.test_case "a letter the screen names is not the app's" `Quick
            test_the_app_leaves_the_named_letters;
        ] );
    ]
