(* A settings file that the server refuses and that has no order in it: the
   screen says why, and a new order or a model account repairs it. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_domain

let why = "[runtime].default: no order is called \"main\""

(* Of two Keepers, one was given an order the file does not have. *)
let answer ~services =
  Printf.sprintf
    {|{"data": {"modelSettings": {
      "revision": "r1", "running": false, "changedRevision": null, "refusal": %s,
      "contextCap": null, "defaultOrder": null, "spareOrder": null, "orders": [],
      "services": %s,
      "keepers": [
        { "name": "planner", "order": null, "followsDefault": true, "next": null,
          "nextAfter": [], "resumesAt": null, "skipped": [], "lastAnswered": null },
        { "name": "reviewer", "order": null, "followsDefault": false, "next": null,
          "nextAfter": [], "resumesAt": null, "skipped": [], "lastAnswered": null }
      ],
      "jobs": [], "media": [], "patches": []
    }}}|}
    (Yojson.Safe.to_string (`String why))
    services

let an_account =
  {|[{ "name": "codex", "label": "Codex", "kind": "CLIENT", "start": "FIRST",
       "accounts": [{
         "name": "codex", "label": "Codex", "place": 0, "enabled": true,
         "billing": "SUBSCRIPTION", "login": null, "loginCommand": null, "sameLoginAs": [],
         "scopeId": null, "standing": null, "accountFactNotedAt": null, "usage": [],
         "maxConcurrent": null, "listsModels": false
       }],
       "undecided": false, "offers": [], "unknownModelEfforts": null }]|}

let row_text grid y =
  let glyph x =
    match (Cell_grid.get grid ~x ~y).glyph with
    | Cell_grid.Empty | Braille _ -> " "
    | Ascii c -> String.make 1 c
    | Utf8 text -> text
    | Continuation -> ""
  in
  String.concat "" (List.init (Cell_grid.cols grid) glyph)

let read ~services =
  match Wire_models_read.decode (Yojson.Safe.from_string (answer ~services)) with
  | Ok settings -> settings
  | Error message -> Alcotest.fail message

let opened ~services =
  fst
    (Models_store.arrived ~now:0. ~observed_at:Clock.Mono.zero (read ~services)
       Models_store.empty)

let shown store =
  let grid = Cell_grid.create ~cols:160 ~rows:40 in
  Screen_models.draw grid
    ~rect:(Rect.make ~x:0 ~y:0 ~w:160 ~h:40)
    {
      Screen_models.theme = Theme.default;
      lang = Say.Lang_en;
      clock = { Models_words.now = 0.; tz_offset_sec = 0 };
      is_focused = true;
    }
    store;
  String.concat "\n" (List.init (Cell_grid.rows grid) (row_text grid))

let test_it_says_why_and_has_the_keys_that_repair_it () =
  List.iter
    (fun services ->
      let store = opened ~services in
      let text = shown store in
      if not (Astring.String.is_infix ~affix:why text) then
        Alcotest.failf "the reason is missing in:\n%s" text;
      let keys = List.map fst (Models_keys.hints store).anywhere in
      List.iter
        (fun key -> Alcotest.(check bool) (key ^ " is there") true (List.mem key keys))
        [ "a"; "n" ])
    [ "[]"; an_account ]

let test_the_first_order_repairs_the_file () =
  let sent changes =
    Yojson.Safe.to_string (Wire_models_write.(body (prepare ~expected_revision:"r1" (Edit changes))))
  in
  let spec = Models_edit.plain ~service:"codex" { model = "sol"; effort = None } in
  let repair : Wire_models_write.change list =
    [
      Set_order { order = "main"; steps = [ spec ]; max_context = None };
      Setting (Set_default { order = "main" });
      Assign { keepers = [ "reviewer" ]; order = None };
    ]
  in
  Alcotest.(check string) "with the first account" (sent repair)
    (sent (Models_edit.begun_with (read ~services:"[]") spec));
  match
    Models_edit.changes (read ~services:an_account)
      (New_order
         {
           name = Models_edit.first_order; first = { spec; describe = None }; next = [];
           limit = None; for_everybody = false;
         })
  with
  | Ok changes -> Alcotest.(check string) "and with n" (sent repair) (sent changes)
  | Error _ -> Alcotest.fail "the first order cannot be made"

(* The file is corrected on disk after the server refused it. Where it has a table
   MASC does not read, the settings cannot be read at all. *)
let test_one_key_has_the_corrected_file_read_in () =
  let could_not =
    Models_store.failed
      (Observed.failure ~reason:"no such table" ~retryable:true ~at:Clock.Mono.zero)
  in
  let refused = opened ~services:an_account in
  let running =
    let settings = { (read ~services:an_account) with Wire_models.file = Running } in
    fst (Models_store.arrived ~now:0. ~observed_at:Clock.Mono.zero settings Models_store.empty)
  in
  let changed ~is_running : Wire_models.file = Unread { revision = "r2"; is_running } in
  let press_r store =
    let key : Keymap.Input.key_event =
      { key = Char "r"; mods = { ctrl = false; alt = false; shift = false } }
    in
    match Models_keys.press ~page:1 key store with
    | Some (store, [ Models_request.Settings Read ]) -> store
    | Some _ | None -> Alcotest.fail "r does not read the settings"
  in
  let arrives file store =
    snd
      (Models_store.arrived ~now:1. ~observed_at:Clock.Mono.zero
         { (read ~services:an_account) with Wire_models.file }
         store)
  in
  let taken_in : Models_request.t list =
    [ Settings (Write { expected_revision = "r2"; changes = Edit [] }) ]
  in
  List.iter
    (fun (name, store) ->
      Alcotest.(check bool) (name ^ ": the server takes it in") true
        (arrives (changed ~is_running:false) (press_r store) = taken_in);
      Alcotest.(check bool) (name ^ ": not one that runs") true
        (arrives (changed ~is_running:true) (press_r store) = []);
      Alcotest.(check bool) (name ^ ": not by itself, long after that") true
        (arrives (changed ~is_running:false) (could_not (press_r store)) = []))
    [
      ("refused", refused);
      ("not read", could_not Models_store.empty);
      ("not read again", could_not running);
    ]

let () =
  Alcotest.run "Models of a refused file"
    [
      ( "the screen",
        [
          Alcotest.test_case "it says why and has the keys that repair it" `Quick
            test_it_says_why_and_has_the_keys_that_repair_it;
          Alcotest.test_case "the first order repairs the file" `Quick
            test_the_first_order_repairs_the_file;
          Alcotest.test_case "one key has the corrected file read in" `Quick
            test_one_key_has_the_corrected_file_read_in;
        ] );
    ]
