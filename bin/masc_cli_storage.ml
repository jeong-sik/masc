open Cmdliner
open Result.Syntax
module Storage = Masc.Keeper_storage
module Name = Keeper_id.Keeper_name

(* Resolve a name once, on the host. Deleting and recreating a Keeper does
   not hand the new Keeper an old grant. A declaration alone has no UID. *)
let grant ~base_path access raw =
  let* keeper = Name.of_string raw in
  let keeper_name = Name.to_string keeper in
  match Storage.current_uid ~base_path keeper with
  | Some uid -> Ok Storage.{ keeper; uid; access }
  | None ->
      Error (Printf.sprintf "Cannot verify the identity of Keeper %s. Check that it has started in this workspace." keeper_name)
;;

let set base_path name path readers writers unassigned =
  let* () = match unassigned, readers, writers with
    | true, [], [] -> Ok ()
    | true, _, _ -> Error "Use --unassigned alone, without --read or --write."
    | false, [], [] -> Error "Choose --read or --write for a Keeper, or explicitly use --unassigned."
    | false, _, _ -> Ok ()
  in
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
  let describe name_of (grant : _ Storage.granted) =
    Printf.sprintf "%s (%s)=%s" (name_of grant.keeper)
      (Keeper_id.Uid.to_string grant.uid) (Storage.access_name grant.access)
  in
  let describe_refused grant = "Not a Keeper name: " ^ describe Fun.id grant in
  let describe_lane (grant : Storage.lane_grant) =
    Printf.sprintf "Lane %s (%s)=%s" grant.lane.installation_id
      (Agent_core_sha256.to_hex grant.lane.worker_revision)
      (Storage.access_name grant.permission)
  in
  List.iter (fun (folder : Storage.folder) ->
    Printf.printf "%s\t%s\t%s\n" folder.name (Yojson.Safe.to_string (`String folder.path))
      (match List.map (describe Name.to_string) folder.grants
             @ List.map describe_refused folder.refused_grants
             @ List.map describe_lane folder.lane_grants with
       | [] -> "(unassigned)"
       | grants -> String.concat ", " grants)) folders;
  Ok ()
;;

let remove base_path name =
  Storage.remove ~base_path ~name |> Result.map_error Storage.error_message
;;

let cmd =
  let name = Arg.(required & pos 0 (some string) None & info [] ~docv:"NAME"
                    ~doc:"Lowercase name Keepers use for this shared folder.") in
  let path = Arg.(required & pos 1 (some dir) None & info [] ~docv:"DIRECTORY"
                    ~doc:"Existing folder on the server host, for example a local sync folder.") in
  let keepers option_name doc = Arg.(value & opt_all string [] & info [option_name] ~docv:"KEEPER" ~doc) in
  let readers = keepers "read" "Allow this Keeper to list and copy in files. May be repeated." in
  let writers = keepers "write" "Allow this Keeper to read and add files. May be repeated." in
  let unassigned = Arg.(value & flag & info ["unassigned"]
    ~doc:"Register with no access. Clears all Keeper and Lane grants for this name.") in
  let subcommand name doc action =
    let finish = function Ok () -> 0 | Error detail -> prerr_endline detail; 1 in
    Cmd.v (Cmd.info name ~doc) Term.(const finish $ action)
  in
  Cmd.group (Cmd.info "storage" ~doc:"Share host folders with selected Keepers and Lane add-ons without sandbox mounts.")
    [ subcommand "set" "Register a folder or replace its path and all Keeper and Lane permissions."
        Term.(const set $ Masc_cli_workspace.base_path $ name $ path $ readers $ writers $ unassigned)
    ; subcommand "list" "Print registered folders and stored Keeper and Lane permissions."
        Term.(const list $ Masc_cli_workspace.base_path)
    ; subcommand "remove" "Revoke a registration and leave the directory and its files in place."
        Term.(const remove $ Masc_cli_workspace.base_path $ name)
    ]
;;
