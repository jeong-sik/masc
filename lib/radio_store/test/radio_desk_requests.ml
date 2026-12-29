(* The part of radio-store-driver that addons/tests/test_radio_desks_in_ocaml.py
   asks. One request is a visit of the operator, with everything they do on the
   pages and what else happens meanwhile. *)

module Desk = Radio_voices.Desk
module Requests = Radio_voice_requests
module Settings = Radio_station.Desk

open Result.Syntax

(* The page sends back what it was told last, which only this side knows. *)
type page = { mutable revision : string; mutable preview : string }

let sent page (asked : Yojson.Safe.t) = match asked with
  | `Assoc fields ->
    `Assoc (List.map (function
      | "revision", `String "the last" -> "revision", `String page.revision
      | "preview_id", `String "the last" -> "preview_id", `String page.preview
      | other -> other) fields)
  | other -> other

let told page (answer : Yojson.Safe.t) = match answer with
  | `Assoc fields ->
    List.iter (function
      | "revision", `String revision -> page.revision <- revision
      | "preview_id", `String preview -> page.preview <- preview
      | _ -> ()) fields
  | _ -> ()

let transfer : Lane_action_laws.transfer -> string = function
  | Not_attempted -> "nothing"
  | Started -> "started"
  | Completed -> "done"

let answered page request ~reads_only ~answer asked =
  match request (sent page asked) with
  | Error reason -> `Assoc [ "refused", `String reason ]
  | Ok request ->
    let changed, answer = Addon_records.Writes.observe (fun writes -> answer writes request) in
    (match answer with
     | Error reason -> `Assoc [ "refused", `String reason; "changed", `String (transfer changed) ]
     | Ok answer ->
       told page answer;
       `Assoc [ "ok", answer; "changed", `String (transfer changed); "reads only", `Bool (reads_only request) ])

let waits_ms = 10

let visit env sw settings steps =
  let* station = Requests.text "station" settings in
  let* most_bytes = Requests.number "most" settings in
  let* live = Result.bind (Requests.maybe "live" settings) Requests.live in
  let frames = ref `Null and page = { revision = ""; preview = "" } in
  let* voices = Requests.voices settings frames in
  let* log = Requests.text "log" settings in
  let reading = Radio_voices.Reading.create env voices in
  let desk =
    Desk.create env ~sw reading ~live ~station ~on_air:Result.ok ~most_bytes:(Float.to_int most_bytes) in
  let ask = answered page Desk.request ~reads_only:Desk.reads_only ~answer:(Desk.answer desk) in
  let rec heard () =
    match ask (`Assoc [ "action", `String "preview_result"; "preview_id", `String "the last" ]) with
    | `Assoc (("ok", `Assoc (("state", `String "pending") :: _)) :: _) ->
      Eio.Time.sleep (Eio.Stdenv.clock env) (Float.of_int waits_ms /. 1000.);
      heard ()
    | answer -> answer in
  let step : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
    | `List [ `String "broadcast"; line ] -> Requests.read_line ~log ~frames reading line
    | `List [ `String "radio_voices"; asked ] -> Ok (ask asked)
    | `List [ `String "radio_settings"; asked ] ->
      Ok (answered page Settings.request ~reads_only:Settings.reads_only
        ~answer:(fun writes -> Settings.answer (Some writes) station) asked)
    | `List [ `String "frames"; said ] -> frames := said; Ok `Null
    | `List [ `String "write"; `String path; `String text ] ->
      Out_channel.with_open_bin path (fun file -> output_string file text);
      Ok `Null
    | `String "hear" -> Ok (heard ())
    | _ -> Error "no such step" in
  Result.map (fun answers -> `List answers) (Masc_result_list.map step steps)

let act db = function
  | `List [ `String "visit"; settings; `List steps ] ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () -> visit env sw settings steps)))
  | request -> Radio_voice_requests.act db request
