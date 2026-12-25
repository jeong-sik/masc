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
      (* A search that [sw] does not run any more would never be over. *)
      let* () =
        match Eio.Switch.get_error t.sw with
        | None -> Ok ()
        | Some over -> Error (Printexc.to_string over)
      in
      let search, over = Eio.Promise.create () in
      Hashtbl.replace t.open_ id search;
      Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
        let ends_with linked = Hashtbl.remove t.open_ id; Eio.Promise.resolve over linked in
        (match link t ~country ~unavailable id with
         | linked -> ends_with linked
         (* Somebody outside [sw] can still be waiting for it. *)
         | exception (Eio.Cancel.Cancelled _ as cancelled) ->
           ends_with (Error "the search was stopped before its end");
           raise cancelled
         (* One search that fails must not end everything else in [sw]. *)
         | exception failure -> ends_with (Error (Printexc.to_string failure)));
        `Stop_daemon);
      Ok (Some search)
    end

let wait = Eio.Promise.await

let wait_a_little clock ~seconds searches =
  let all () = List.iter (fun search -> ignore (wait search : (Links.linked, string) result)) searches in
  match Eio.Time.with_timeout clock seconds (fun () -> Ok (all ())) with
  | Ok () | Error `Timeout -> ()
