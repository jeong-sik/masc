(* Keep data files out of the OCaml lexer, including quotes, newlines and
   raw string terminators. The consumers parse the exact published bytes. *)
let () =
  match Sys.argv with
  | [| _; path |] ->
    Printf.printf "let text = %S\n" (In_channel.with_open_bin path In_channel.input_all)
  | _ -> invalid_arg "embed expects one radio data file"
