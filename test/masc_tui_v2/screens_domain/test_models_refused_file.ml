(* A settings file that the server refuses and that has no order in it: the
   screen says why, above the offer of a first model. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_domain

let why = "[runtime].default: no order is called \"main\""

let answer ~services =
  Printf.sprintf
    {|{"data": {"modelSettings": {
      "revision": "r1", "running": false, "changedRevision": null, "refusal": %s,
      "contextCap": null, "defaultOrder": null, "spareOrder": null, "orders": [],
      "services": %s,
      "keepers": [{
        "name": "planner", "order": null, "followsDefault": true, "outsideOrders": false,
        "next": null, "nextAfter": [], "resumesAt": null, "skipped": [], "lastAnswered": null
      }],
      "jobs": [], "media": []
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

let shown ~services =
  let settings =
    match Wire_models_read.decode (Yojson.Safe.from_string (answer ~services)) with
    | Ok settings -> settings
    | Error message -> Alcotest.fail message
  in
  let store, _ =
    Models_store.arrived ~now:0. ~observed_at:Clock.Mono.zero settings Models_store.empty
  in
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

let test_the_refusal_comes_first () =
  List.iter
    (fun (services, offer) ->
      let text = shown ~services in
      let place words = Astring.String.find_sub ~sub:words text in
      match place why, place offer with
      | Some reason, Some offer -> Alcotest.(check bool) "why comes first" true (reason < offer)
      | None, _ | _, None -> Alcotest.failf "the reason or %S is missing in:\n%s" offer text)
    [ ("[]", "No model account is connected yet"); (an_account, "make the first one") ]

let () =
  Alcotest.run "Models of a refused file"
    [
      ( "the screen",
        [ Alcotest.test_case "the refusal comes first" `Quick test_the_refusal_comes_first ] );
    ]
