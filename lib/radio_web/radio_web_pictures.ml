module Notes = Radio_store.Notes
module Reply = Radio_web_reply
module Server = Radio_web_server
module Text = Radio_station.Text
module Visits = Radio_web_visits

open Result.Syntax

type t = {
  notes : Notes.t option;
  visits : Visits.t;
  elapsed : unit -> float;
  now : unit -> float;
  warn : string -> unit;
}

let create ~mono ~now ~warn notes =
  { notes; visits = Visits.create (); elapsed = (fun () -> Visits.seconds mono); now; warn }

let path key =
  let+ key = Text.sha256 key in
  "/notes/pictures/" ^ key

let requests_a_minute = 240
let one_day = 86400.

let serve t key (asked : Server.asked) =
  if not (Visits.allows t.visits ~most:requests_a_minute asked.client ~now:(t.elapsed ())) then
    Reply.problem 429 "Slow down"
  else
    match t.notes with
    | None -> Reply.nothing_here
    | Some shelf ->
      let now = t.now () in
      match Reply.own ~warn:t.warn (Notes.picture shelf ~now key) with
      | Error reply -> reply
      | Ok None -> Reply.nothing_here
      | Ok (Some (image, expires)) ->
        let seconds = int_of_float (Float.min one_day (Float.max 0. (expires -. now))) in
        let headers =
          [ "Content-Type", image.mime;
            "Cache-Control", Printf.sprintf "public, max-age=%d" seconds ] in
        { Reply.status = 200; headers; body = Whole image.data }

let page t path : Server.page =
  match path with
  | [ "notes"; "pictures"; key ] when Result.is_ok (Text.sha256 key) -> Shown (serve t key)
  | _ -> Nothing
