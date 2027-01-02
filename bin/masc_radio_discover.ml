(* Dedicated reader. A slow metadata service cannot queue a voice permission
   check, listener submission or playout command behind it. *)
module Database = Radio_store.Database
module Discovery = Radio_web.Discovery
module Web = Radio_outside.Web

let diagnostic stage =
  prerr_endline ("<3>" ^ Yojson.Safe.to_string (`Assoc [ "radio_discover", `String stage ]))

let report = function
  | Discovery.Invalid_request -> diagnostic "invalid_request"
  | Discovery.Invalid_country -> diagnostic "invalid_country"
  | Discovery.Catalogue_read -> diagnostic "catalogue_read"
  | Discovery.Skipped count ->
    let notice = `Assoc [ "radio_discover", `String "unreadable_tracks"; "count", `Int count ] in
    prerr_endline ("<4>" ^ Yojson.Safe.to_string notice)

let serve env db =
  let mono = Eio.Stdenv.mono_clock env in
  let send = Web.search (Web.send (Eio.Stdenv.clock env)) in
  let services = Radio_search.Services.create ~send ~yt_dlp:None
      ~apple:(Fun.const None) ~spotify:(Fun.const None) ~now:(fun () -> Radio_web.Visits.seconds mono) in
  let input = Eio.Buf_read.of_flow ~max_size:Discovery.request_bytes (Eio.Stdenv.stdin env) in
  let write value = Eio.Flow.copy_string (Yojson.Safe.to_string value ^ "\n") (Eio.Stdenv.stdout env) in
  let rec read () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> diagnostic "request_too_large"; 1
    | line -> write (Discovery.exchange ~report db services line); read () in
  write Discovery.protocol;
  read ()

(* A presenter may be looking at a different snapshot from the public
   reader. Receive only the searchable labels in that snapshot's order.
   No database, file path, playback grant or online service is available. *)
let rank () =
  let open Result.Syntax in
  let read_line input =
    match Eio.Buf_read.line input with
    | exception End_of_file -> Ok None
    | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "request_too_large"
    | line ->
      (match Addon_records.Json.of_string line with
       | Ok (`String text) when String.is_valid_utf_8 text -> Ok (Some text)
       | Ok _ | Error _ -> Error "invalid_request") in
  let run env =
    let input = Eio.Buf_read.of_flow ~max_size:Radio_store.Search.rank_line_bytes (Eio.Stdenv.stdin env) in
    let rec labels rev =
      match read_line input with
      | Error _ as why -> why
      | Ok None -> Ok (List.rev rev)
      | Ok (Some text) -> labels (text :: rev) in
    let* first = read_line input in
    let* query = Option.to_result ~none:"missing_query" first in
    let+ labels = labels [] in
    let ordered = Radio_store.Search.positions ~query labels in
    let reply = `Assoc [ "count", `Int (List.length labels);
                         "positions", `List (List.map (fun i -> `Int i) ordered) ] in
    Eio.Flow.copy_string (Yojson.Safe.to_string reply ^ "\n") (Eio.Stdenv.stdout env) in
  match Eio_main.run run with
  | Ok () -> 0
  | Error stage -> diagnostic stage; 1

let main ~state =
  Eio_main.run (fun env ->
      match Database.archive ~state with
      | Error _ -> diagnostic "catalogue_open"; 1
      | Ok db ->
        Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
            Eio.Switch.run (fun sw ->
                Masc_http_client.with_scoped_pool ~sw ~env (fun () -> serve env db))))
