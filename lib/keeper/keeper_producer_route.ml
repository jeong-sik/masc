type t =
  | Keeper of string
  | No_keeper

(* [Keeper_meta_store.read_meta] folds a missing file and a file this binary
   cannot decode into the same [Ok None]. Only the first means there is no
   Keeper; the second is a Keeper whose meta the boot path re-materialises,
   so the presence is read with the two cases kept apart. *)
let resolve_exact ~(config : Workspace_utils_backend_setup.config) producer =
  match
    Keeper_registry_lookup.find_by_name_in_base_path
      ~base_path:config.Workspace.base_path
      producer
  with
  | Some entry -> Ok (Keeper entry.name)
  | None ->
    match Keeper_id.Keeper_name.of_string producer with
    | Error _ -> Ok No_keeper
    | Ok keeper ->
      let name = Keeper_id.Keeper_name.to_string keeper in
      let path =
        Filename.concat (Workspace.keepers_runtime_dir config)
          (Keeper_runtime_root_entry.keeper_basename
             ~keeper_name:name Keeper_runtime_root_entry.Metadata)
      in
      match Keeper_meta_store.read_meta_file_path_read_only
              ~ownership_root:config.base_path path with
      | Ok None -> Ok No_keeper
      | Ok (Some meta) when String.equal meta.Keeper_meta_contract.name name ->
        Ok (Keeper name)
      | Ok (Some _) -> Error ("keeper metadata name does not match producer " ^ name)
      | Error (Keeper_meta_store.Unreadable detail | Invalid_json detail | Not_current detail) ->
        Error (Printf.sprintf "keeper metadata unavailable for producer %s: %s" name detail)
;;

let resolve ~config producer =
  let legacy = String.trim producer in
  if String.equal producer legacy then resolve_exact ~config producer
  else if String.equal legacy "" then Ok No_keeper
  else
    (* Earlier delivery used the trimmed name for metadata lookup.
       Its presence prevents retirement but cannot authorize delivery. *)
    match resolve_exact ~config legacy with
    | Ok No_keeper -> Ok No_keeper
    | Ok (Keeper _) -> Error "ambiguous producer spelling in completion verdict"
    | Error _ as error -> error
;;
