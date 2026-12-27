let print_source_id () =
  match Radio_source_generated.stamp with
  | Some stamp -> print_endline stamp
  | None ->
      prerr_endline "radio source ID unavailable";
      exit 1

let () =
  match Sys.argv with
  | [| _ |] -> Radio_recording_wire.serve stdin stdout
  | [| _; "--source-id" |] -> print_source_id ()
  | _ ->
      prerr_endline "usage: masc-radio-recording [--source-id]";
      exit 2
