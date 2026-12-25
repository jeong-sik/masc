module Database = Radio_store.Database
module Links = Radio_search_links
module Recordings = Radio_store.Recordings
module Services = Radio_search_services
module Track = Radio_station.Track

open Result.Syntax

type search = (Links.linked, string) result Eio.Promise.t

type t = {
  sw : Eio.Switch.t;
  db : Database.t;
  services : Services.t;
  now : unit -> float;
  open_ : (Track.t, search) Hashtbl.t;
}

let create ~sw db services ~now = { sw; db; services; now; open_ = Hashtbl.create 8 }

let link t ~country ~unavailable id =
  Links.link t.db (Services.for_catalog t.services ~country) ~country ~unavailable ~by:None ~now:t.now id

let start t ~country ~unavailable id =
  match Hashtbl.find_opt t.open_ id with
  | Some _ as search -> Ok search
  | None ->
    let* due = Recordings.due t.db id ~now:(t.now ()) in
    if not (due && Services.can_ask t.services) then Ok None
    else begin
      let search, over = Eio.Promise.create () in
      Hashtbl.replace t.open_ id search;
      Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
        let linked = link t ~country ~unavailable id in
        Hashtbl.remove t.open_ id;
        Eio.Promise.resolve over linked;
        `Stop_daemon);
      Ok (Some search)
    end

let wait = Eio.Promise.await

let wait_a_little clock ~seconds searches =
  let all () = List.iter (fun search -> ignore (wait search : (Links.linked, string) result)) searches in
  match Eio.Time.with_timeout clock seconds (fun () -> Ok (all ())) with
  | Ok () | Error `Timeout -> ()
