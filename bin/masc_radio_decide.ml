(* Answers the radio worker: one channel state per line in, the action the
   Rocq-proved clock picks per line out. The first line out names every
   field and value, so the worker can refuse a program whose names differ
   from its own. Reads until standard input closes. *)
let () =
  print_endline Radio_clock_wire.names_line;
  let rec loop () =
    match In_channel.input_line stdin with
    | None -> ()
    | Some line ->
        print_endline (Radio_clock_wire.answer line);
        loop ()
  in
  loop ()
