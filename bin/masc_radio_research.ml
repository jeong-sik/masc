(* Only the station has this pipe. A public request never joins the queue.
   The station database is read-only. Collected references and illustrations
   have a separate file, retained across restarts. *)
module Database = Radio_store.Database
module Desk = Radio_search.Desk
module Notes = Radio_store.Notes
module Research = Radio_search.Research
module Web = Radio_outside.Web

let serve env ~sw ~state ~directory ~language =
  let clock = Eio.Stdenv.clock env in
  let now () = Eio.Time.now clock in
  let path = Filename.concat directory "station.toml" in
  let last = ref language in
  let language () =
    (* Keep the last working selection during a failed settings reload. *)
    (match Radio_station.Config.load path with
     | Ok station -> last := station.language
     | Error _ -> ());
    !last in
  match Database.archive ~state with
  | Error _ -> prerr_endline "Cannot read the station catalogue"; 1
  | Ok db ->
    Eio.Switch.on_release sw (fun () -> Database.close db);
    match Notes.open_ ~directory with
    | Error reason -> prerr_endline ("Cannot open the song notes: " ^ reason); 1
    | Ok shelf ->
      Eio.Switch.on_release sw (fun () -> Notes.close shelf);
      let send = Web.metadata (Web.send clock) in
      let researcher = Research.create shelf ~mono:(Eio.Stdenv.mono_clock env) ~language ~send
          ~fetch_picture:(Web.picture clock) in
      let queue = Research.queue researcher in
      let input = Eio.Buf_read.of_flow ~max_size:(1024 * 1024) (Eio.Stdenv.stdin env) in
      let write value =
        Eio.Flow.copy_string (Yojson.Safe.to_string value ^ "\n") (Eio.Stdenv.stdout env) in
      let rec read () =
        match Eio.Buf_read.line input with
        | exception End_of_file -> 0
        | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
        | line -> write (Desk.answer db queue ~now:(now ()) line); read () in
      let run () =
        let report _ = prerr_endline "Song research could not complete a lookup" in
        match Research.run researcher db ~clock ~now ~report with
        | Ok () -> 0
        | Error _ -> prerr_endline "Song research stopped"; 1 in
      write Desk.protocol;
      Eio.Fiber.first read run

let main ~state ~directory ~language =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        serve env ~sw ~state ~directory ~language)))
