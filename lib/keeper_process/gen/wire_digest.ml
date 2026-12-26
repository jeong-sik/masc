let () =
  let digest = Digest.to_hex (Digest.file Sys.argv.(1)) in
  Printf.printf "let value = %S\n" digest
