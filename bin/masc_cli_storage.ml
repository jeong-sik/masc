open Cmdliner
open Result.Syntax
module Storage = Masc.Keeper_storage
module Name = Keeper_id.Keeper_name

(* Resolve a name once, on the host. Deleting and recreating a Keeper does
   not hand the new Keeper an old grant. A declaration alone has no UID. *)
let grant ~base_path access raw =
  let* keeper = Name.of_string raw in
  let keeper_name = Name.to_string keeper in
  let ownership_root = Common.masc_dir_from_base_path ~base_path in
  let metadata =
    Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Keeper_runtime_root_entry.Metadata)
  in
  match Masc.Keeper_meta_store.read_meta_file_path_read_only ~ownership_root metadata with
  | Ok (Some { name; keeper_id = Some uid; _ }) when String.equal name keeper_name ->
      Ok Storage.{ keeper; uid; access }
  | Ok (Some _ | None) | Error _ ->
      Error (Printf.sprintf "Cannot verify the identity of Keeper %s. Check that it has started in this workspace." keeper_name)
;;

let set base_path name path readers writers =
  let rec collect grants = function
    | [] -> Storage.set ~base_path ~name ~path ~grants:(List.rev grants)
            |> Result.map_error Storage.error_message
    | (access, keeper) :: rest ->
        let* grant = grant ~base_path access keeper in
        collect (grant :: grants) rest
  in
  let* () = collect []
      (List.map (fun k -> Storage.Read, k) readers
       @ List.map (fun k -> Storage.Read_write, k) writers) in
  Printf.printf "Registered %s in %s.\n" name base_path;
  Ok ()
;;

let list base_path =
  let* folders = Storage.list ~base_path |> Result.map_error Storage.error_message in
  let describe (grant : Storage.grant) =
    Printf.sprintf "%s (%s)=%s" (Name.to_string grant.keeper)
      (Keeper_id.Uid.to_string grant.uid) (Storage.access_name grant.access)
  in
  List.iter (fun (folder : Storage.folder) ->
    Printf.printf "%s\t%s\t%s\n" folder.name (Yojson.Safe.to_string (`String folder.path))
      (String.concat ", " (List.map describe folder.grants))) folders;
  Ok ()
;;

let remove base_path name =
  Storage.remove ~base_path ~name |> Result.map_error Storage.error_message
;;

let cmd ~base_path =
  let name = Arg.(required & pos 0 (some string) None & info [] ~docv:"NAME"
                    ~doc:"Lowercase name Keepers use for this shared folder.") in
  let path = Arg.(required & pos 1 (some dir) None & info [] ~docv:"DIRECTORY"
                    ~doc:"Existing folder on the server host, for example a local sync folder.") in
  let keepers option_name doc = Arg.(value & opt_all string [] & info [option_name] ~docv:"KEEPER" ~doc) in
  let readers = keepers "read" "Allow this Keeper to list and copy in files. May be repeated." in
  let writers = keepers "write" "Allow this Keeper to read and add files. May be repeated." in
  let subcommand name doc action =
    let finish = function Ok () -> 0 | Error detail -> prerr_endline detail; 1 in
    Cmd.v (Cmd.info name ~doc) Term.(const finish $ action)
  in
  Cmd.group (Cmd.info "storage" ~doc:"Share host folders with selected Keepers without mounting them in sandboxes.")
    [ subcommand "set" "Register a folder or replace its path and all Keeper permissions."
        Term.(const set $ base_path $ name $ path $ readers $ writers)
    ; subcommand "list" "Print registered folders and stored Keeper names, IDs and permissions."
        Term.(const list $ base_path)
    ; subcommand "remove" "Revoke a registration and leave the directory and its files in place."
        Term.(const remove $ base_path $ name)
    ]
;;
