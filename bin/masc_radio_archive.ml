(* The listener-facing receiver asks about public records here. Broadcast
   controls and operator data never use this connection. *)
module Archive = Radio_web.Archive

let serve env ~notes state =
  (* The station admits a 4 KiB POST. Allow for JSON escaping on this pipe
     and a small envelope containing the station's time. *)
  let input = Eio.Buf_read.of_flow ~max_size:(6 * 4096 + 1024) (Eio.Stdenv.stdin env) in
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
