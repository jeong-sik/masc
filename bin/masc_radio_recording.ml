let () =
  match Sys.argv with
  | [| _ |] -> Radio_recording_wire.serve stdin stdout
  | _ ->
      prerr_endline "usage: masc-radio-recording";
      exit 2
