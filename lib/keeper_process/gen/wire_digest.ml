(* The digest of the named files' contents, one after the other. *)
let () =
  let files = List.tl (Array.to_list Sys.argv) in
  let digest = Digest.to_hex (Digest.string (String.concat "" (List.map Digest.file files))) in
  Printf.printf "let value = %S\n" digest
;;
