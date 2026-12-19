let secret_root ~base_path ~keeper_name =
  Filename.concat
    (Filename.concat (Filename.concat base_path ".masc") "secrets")
    keeper_name
;;

let read_trimmed path =
  if not (Sys.file_exists path)
  then None
  else
    let channel = open_in_bin path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () -> Some (String.trim (In_channel.input_all channel)))
;;

(* The real reader keeps the secret store's [env/] files and read references
   to [names]; this stub has files only. *)
let env_entries_named ~base_path ~keeper_name ~names =
  let env_dir = Filename.concat (secret_root ~base_path ~keeper_name) "env" in
  Ok
    (List.filter_map
       (fun name ->
          Option.map (fun value -> name, value) (read_trimmed (Filename.concat env_dir name)))
       names)
;;
