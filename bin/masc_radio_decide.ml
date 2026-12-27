(* With no arguments the station receives the original line-oriented
   worker. A report reads the log locally and never asks a live process. *)
let serve () =
  print_endline Radio_clock_wire.names_line;
  let rec loop () =
    match In_channel.input_line stdin with
    | None -> ()
    | Some line ->
        print_endline (Radio_clock_wire.answer line);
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
  | [| _ |] -> serve ()
  | [| _; "--source-id" |] -> print_source_id ()
  | [| _; "--report"; path |] -> report path Radio_clock_render.text
  | [| _; "--report"; path; "--json" |] -> report path (fun r -> Radio_clock_render.json r ^ "\n")
  | _ ->
      prerr_endline "usage: masc-radio-decide [--source-id | --report LOG [--json]]";
      exit 2
