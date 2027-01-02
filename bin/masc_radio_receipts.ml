(* Only public receipts can be requested here. Broadcast controls and
   operator data never use this connection. *)
module Database = Radio_store.Database
module Receipts = Radio_web.Receipts

let invalid = `Assoc [ "invalid", `Bool true ]

let answer ~folder db line =
  if not (String.is_valid_utf_8 line) then invalid
  else match Addon_records.Json.of_string line with
    | Ok (`List [ `String "follow"; `Float now; `Assoc body ]) -> Receipts.read ~folder db ~now body
    | Ok (`List [ `String "follow"; `Int at; `Assoc body ]) ->
      Receipts.read ~folder db ~now:(float_of_int at) body
    | Ok _ | Error _ -> invalid

let serve env state db =
  let folder = Filename.concat state "audio" in
  (* The station admits a 4 KiB POST. Allow for JSON escaping on this pipe
     and a small envelope containing the station's time. *)
  let input = Eio.Buf_read.of_flow ~max_size:(6 * 4096 + 1024) (Eio.Stdenv.stdin env) in
  let send value =
    Eio.Flow.copy_string (Yojson.Safe.to_string value ^ "\n") (Eio.Stdenv.stdout env) in
  let rec next () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line -> send (answer ~folder db line); next () in
  send Receipts.protocol;
  next ()

let main state =
  Eio_main.run (fun env ->
    match Database.archive ~state with
    | Error _ -> prerr_endline "The radio archive is unavailable"; 1
    | Ok db -> Fun.protect ~finally:(fun () -> Database.close db) (fun () -> serve env state db))
