module Directory = Fs_compat_internal.Directory_descriptor
module Text = Radio_station.Text
open Result.Syntax

external mkdir_child : Unix.file_descr -> string -> unit = "masc_install_mkdir_child"

let using fd work = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> work fd)

let rec with_private_directory parent names work =
  let info = Unix.fstat parent in
  if info.st_kind <> Unix.S_DIR || info.st_uid <> Unix.geteuid () || info.st_perm land 0o022 <> 0
  then Error "The radio webhook secret directory must be owner-controlled"
  else match names with
    | [] -> work parent
    | name :: rest ->
      (match mkdir_child parent name with
       | () -> Unix.fsync parent
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      using (Directory.open_child parent name) (fun child -> with_private_directory child rest work)

let publish ~random ~scratch parent =
  let leaf = "signing" in
  if List.mem leaf (Directory.names parent) then Ok ()
  else
    (* The live path can never expose a partially written key. Even a
       concurrent creator wins over this temporary file. *)
    let path, channel = Filename.open_temp_file ~temp_dir:scratch ~perms:0o600 ".signing-" ".tmp" in
    Fun.protect ~finally:(fun () -> close_out_noerr channel;
      try Unix.unlink path with Unix.Unix_error (Unix.ENOENT, _, _) -> ()) (fun () ->
      let bytes = random 32 in
      if String.length bytes <> 32 then Error "The station could not obtain a complete signing key"
      else begin
        String.iter (fun c -> Printf.fprintf channel "%02x" (Char.code c)) bytes;
        flush channel;
        Unix.fsync (Unix.descr_of_out_channel channel);
        close_out channel;
        using (Directory.open_root scratch) (fun from ->
          match Directory.rename_noreplace from (Filename.basename path) parent leaf with
          | () -> Unix.fsync parent; Ok ()
          | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ())
      end)

let provision ~random ~scratch ~workspace ~installation ~bindings =
  let* installation = Text.slug installation in
  let* bindings = Masc_result_list.map (fun output ->
    let* _ = Text.handle output in
    if String.for_all Text.key_character output && String.equal output (String.lowercase_ascii output)
    then Ok output else Error "Use a safe binding name") bindings in
  using (Directory.open_root workspace) (fun root ->
    with_private_directory root [ "secrets"; "lane-webhooks"; installation ] (fun station ->
      Masc_result_list.iter (fun output ->
        with_private_directory station [ output ] (fun dir ->
          let* () = publish ~random ~scratch dir in
          Radio_calls.Line.check_key ~workspace ~installation ~output)) bindings))
