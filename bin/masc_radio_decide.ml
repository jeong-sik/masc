(* Keep the original line interface for existing callers. The station
   starts the smaller song interface. A report reads the log locally. *)
let serve greeting answer =
  print_endline greeting;
  let rec loop () =
    match In_channel.input_line stdin with
    | None -> ()
    | Some line ->
        print_endline (answer line);
        loop ()
  in
  loop ()

let report path render =
  match Radio_clock_report.read path with
  | Error reason ->
      Printf.eprintf "Could not read station log %S\n" reason;
      exit 2
  | Ok result ->
      print_string (render result);
      exit (if result.failures = [] then 0 else 1)

let print_source_id () =
  match Radio_source_generated.stamp with
  | Some stamp -> print_endline stamp
  | None ->
      prerr_endline "radio source ID unavailable";
      exit 1

let () =
  match Sys.argv with
  | [| _ |] -> serve Radio_clock_wire.names_line Radio_clock_wire.answer
  | [| _; "--songs" |] -> serve Radio_clock_wire.song_names_line Radio_clock_wire.answer_song
  | [| _; "--source-id" |] -> print_source_id ()
  | [| _; "--report"; path |] -> report path Radio_clock_render.text
  | [| _; "--report"; path; "--json" |] -> report path (fun r -> Radio_clock_render.json r ^ "\n")
  | _ ->
      prerr_endline "usage: masc-radio-decide [--songs | --source-id | --report LOG [--json]]";
      exit 2
