(* The listener-facing receiver asks about public records here. Broadcast
   controls and operator data never use this connection. *)
module Archive = Radio_web.Archive

let serve env ~notes state =
  (* A scripts request carries the current display credits and a listener's
     query. Bound the line including JSON escapes and the envelope. *)
  let max_size = 6 * (Radio_station.Config.most_bytes + 8192) + 1024 in
  let input = Eio.Buf_read.of_flow ~max_size (Eio.Stdenv.stdin env) in
  let send value =
    Eio.Flow.copy_string (Yojson.Safe.to_string value ^ "\n") (Eio.Stdenv.stdout env) in
  let rec next () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line -> send (Archive.answer ?notes ~state line); next () in
  send Archive.protocol;
  next ()

let main ?notes state = Eio_main.run (fun env -> serve env ~notes state)
