(* The part of radio-store-driver that addons/tests/test_radio_newsroom_in_ocaml.py
   asks. The desk stays from one request to the next, and each request says what
   the station is like by then. *)

module Articles = Radio_reports.Articles
module Config = Radio_station.Config
module Database = Radio_store.Database
module Db = Addon_database
module Desk = Radio_newsroom.Desk
module Feeds = Radio_reports.Feeds
module Signal = Radio_store.Signal
module Story = Radio_store.Story
module Summaries = Radio_newsroom.Summaries

open Result.Syntax

let texts names : Yojson.Safe.t = `List (List.map (fun name -> `String name) names)

(* -- The desk. -- *)

type around = {
  mutable station : Config.t;
  mutable current : bool;
  mutable outputs : string list;
  mutable at : float;
  mutable woken : bool;
  mutable warnings : string list;
  mutable withdrawn : string list;
}

let the_desk : (Desk.t * around) option ref = ref None

let desk db settings station =
  match !the_desk with
  | Some there -> there
  | None ->
    let around = { station; current = true; outputs = []; at = 0.; woken = false; warnings = []; withdrawn = [] } in
    let desk =
      Desk.create ~settings
        { Desk.records = db; config = (fun () -> around.station); current = (fun () -> around.current);
          outputs = (fun () -> around.outputs);
          cancel = (fun db piece -> Radio_news_requests.cancel around.at db piece);
          withdraw = (fun _ story -> around.withdrawn <- story :: around.withdrawn; Ok ());
          wake = (fun () -> around.woken <- true); now = (fun () -> around.at);
          warn = (fun why -> around.warnings <- why :: around.warnings) } in
    the_desk := Some (desk, around);
    desk, around

let arrives db ~settings ~file ~current outputs ~at =
  let* station = Config.load file in
  let+ outputs = Radio_signal_requests.texts outputs in
  let desk, around = desk db settings station in
  around.station <- station;
  around.current <- current;
  around.outputs <- outputs;
  around.at <- at;
  around.woken <- false;
  around.withdrawn <- [];
  around.warnings <- [];
  desk, around

(* What the operator does while the publishers are asked. *)
let meanwhile db settings around = function
  | `Null -> Ok ()
  | `List [ `String file; `Float at; feeds; mode ] ->
    let* station = Config.load file in
    around.station <- station;
    around.at <- at;
    (match feeds with
     | `String text -> Out_channel.with_open_bin settings (fun to_ -> output_string to_ text)
     | _ -> ());
    (match mode with
     | `String mode -> Database.transaction db (fun db -> Database.set_meta db "mode" mode)
     | _ -> Ok ())
  | _ -> Error "nothing that an operator does"

let check (check : Desk.check) : Yojson.Safe.t =
  `List [ `Float check.at; texts check.answered; texts check.silent; `Int check.fresh; `Int check.disputed ]

let look db ~settings desk around answers later =
  let asked = ref [] in
  let fetch (feed : Feeds.t) =
    let* () = if !asked = [] then meanwhile db settings around later else Ok () in
    asked := feed.id :: !asked;
    match List.assoc_opt feed.id answers with
    | Some (`String text) -> Articles.read feed text
    | Some (`Bool false) -> failwith "failure injected at the publisher"
    | Some _ | None -> Error "it does not answer" in
  let+ () = Eio_main.run (fun _ -> Desk.look desk ~fetch) in
  let checked (channel : Config.channel) =
    channel.id, Option.fold (Desk.checked desk channel.id) ~none:`Null ~some:check in
  `Assoc
    [ "config_error", `Bool (Option.is_some (Desk.settings_error desk));
      "asked", texts (List.sort String.compare !asked); "pause", `Float (Desk.pause desk);
      "woken", `Bool around.woken; "withdrawn", texts (List.rev around.withdrawn);
      "checks", `Assoc (List.map checked around.station.channels) ]

let signal_number db number =
  let* ids =
    Database.rows db "SELECT id FROM signals ORDER BY rowid LIMIT 1 OFFSET ?" [ Db.number number ]
      (fun row -> Db.text_at row 0) in
  let* found = match ids with
    | id :: _ -> Signal.find db id
    | [] -> Ok None in
  Option.to_result found ~none:"no such signal"

(* -- Pages of articles. A page stays open until the test says what is on it. -- *)

type reading = { address : string; answers : string option Eio.Promise.u }

let story = function
  | `List [ `String feed; `String url; `Float published_at; `Float until; `String title; replaces ] ->
    let+ replaces = Radio_shift_requests.or_nothing replaces in
    let cr_until = Radio_store.Instant.parts until in
    let credit = { Radio_news_laws.cr_source = feed; cr_publisher = feed; cr_until } in
    { Story.id = url; channel = "main"; kind = Radio_news_laws.Bulletin; author = "station-wire"; title; body = "";
      spoken = None; priority = 1; state = Radio_news_laws.Pending; handled_by = None; piece = None;
      created_at = published_at; updated_at = published_at;
      source = Some { credit; url; published_at; verified_at = None }; others = []; replaces; replaced_by = None }
  | _ -> Error "not a story"

let pages steps =
  Eio_mock.Backend.run_full (fun env ->
    Eio.Switch.run (fun sw ->
      let there = ref [] in
      let fetch publisher ~address ~headline:_ =
        if not (Feeds.is_article publisher address) then Error "this is not the address of an article"
        else begin
          let answer, answers = Eio.Promise.create () in
          let reading = { address; answers } in
          there := !there @ [ reading ];
          let closed () = there := List.filter (fun other -> other != reading) !there in
          let read = Fun.protect ~finally:closed (fun () -> Eio.Promise.await answer) in
          Option.to_result read ~none:"the page is gone"
        end in
      let summaries = Summaries.create ~sw ~fetch ~warn:ignore in
      let step = function
        | `List [ `String "look"; asked; `Float now ] ->
          let+ story = story asked in
          (match Summaries.look summaries story ~now with
           | Checking -> `String "checking"
           | Unavailable -> `String "unavailable"
           | Summary text -> `List [ `String text ])
        | `List [ `String "answer"; `String address; text ] ->
          let+ text = Radio_shift_requests.or_nothing text in
          let asked = List.find_opt (fun reading -> String.equal reading.address address) !there in
          Option.iter (fun reading -> Eio.Promise.resolve reading.answers text) asked;
          `Null
        | `List [ `String "tidy"; `Float now ] ->
          Summaries.tidy summaries ~now;
          Ok `Null
        | _ -> Error "not a step" in
      let step asked =
        let+ said = step asked in
        (* The mock clock only advances when no runnable fiber remains. *)
        Eio.Time.sleep env#clock 1.;
        `List [ said; texts (List.sort String.compare (List.map (fun reading -> reading.address) !there)) ] in
      Result.map (fun said -> `List said) (Masc_result_list.map step steps)))

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "the desk looks"; `String settings; `String file; `List outputs; `Float at; `Assoc answers;
            later ] ->
    let* desk, around = arrives db ~settings ~file ~current:true outputs ~at in
    look db ~settings desk around answers later
  | `List [ `String "an alert"; `String settings; `String file; `Bool current; `List outputs; `Float at;
            `Int number ] ->
    let* desk, around = arrives db ~settings ~file ~current outputs ~at in
    let* alert = signal_number db number in
    let+ decision = Desk.decide desk alert ~at in
    let answer = match decision with
      | Desk.Send -> `Bool true
      | Handled -> `Bool false
      | Check_with_owner -> `String "check with owner" in
    `List [ answer; `Bool around.woken ]
  | `List [ `String "desk warnings" ] ->
    (match !the_desk with
     | None -> Error "no desk"
     | Some (_, around) -> Ok (texts (List.rev around.warnings)))
  | `List [ `String "pages"; `List steps ] -> pages steps
  | request -> Radio_rota_requests.act db request
