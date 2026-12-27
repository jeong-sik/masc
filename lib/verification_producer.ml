(** Shared by request capture and the authority's live tools. A name has to
    resolve independently on each visit. The stored evidence remains the
    immutable record of the earlier visit. *)
module Profile = Keeper_types_profile
module Meta = Keeper_meta_contract
module Store = Workspace_verification_store
module E = Keeper_sandbox_profile_laws.Evidence

type t =
  | Host of Store.producer_host * Meta.keeper_meta option
  | Endpoint of Meta.keeper_meta

let message = Profile.keeper_toml_load_error_to_string

(* A declaration can place a workspace producer's files without supplying
   all the instructions needed to boot a Keeper. The fleet index still has
   to agree that the name belongs to that file alone. *)
let declared_profile ~base_path producer (declaration : Profile.keeper_declaration) =
  let profile (defaults : Profile.keeper_profile_defaults) =
    match defaults.sandbox_profile with
    | None -> E.Unresolved "missing sandbox profile"
    | Some p -> E.Declared p in
  match declaration.profile_defaults with
  | Ok defaults -> profile defaults
  | Error _ ->
    let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path producer in
    match Profile.load_keeper_toml path with
    | Error reason -> E.Unresolved (message reason)
    | Ok (name, defaults) ->
      if String.equal producer (Keeper_id.Keeper_name.to_string name) then profile defaults
      else E.Unresolved "declaration changed producer"

let origin (config : Workspace.config) producer =
  let base_path = config.base_path in
  let declaration () =
    let snapshot = Profile.read_keeper_profile_snapshot ~base_path in
    Profile.snapshot_keeper_declaration snapshot producer in
  match Keeper_meta_store.read_meta_presence config producer with
  | Error detail | Ok (Meta_not_current detail) -> E.Unresolved detail
  | Ok Meta_absent ->
    (match declaration () with
     | Ok declared -> declared_profile ~base_path producer declared
     | Error { kind = Declaration_not_found _; failing_path; _ } ->
       (* A missing index entry alone does not prove absence on disk. *)
       (match Safe_ops.read_file_opt_result failing_path with
        | Ok None -> E.Ordinary
        | Ok (Some _) -> E.Unresolved "declaration absent from the captured index"
        | Error e -> E.Unresolved (Safe_ops.read_file_error_to_string e))
     | Error ({ kind = (Read_error | Parse_error | Profile_error _ | Invalid_name
                       | Invalid_file_name | Unknown_deny_tool _); _ } as e) ->
       E.Unresolved (message e))
  | Ok (Meta_present meta) ->
    match Result.bind (declaration ()) (fun declared -> declared.profile_defaults) with
    | Error e -> E.Unresolved (message e)
    | Ok defaults ->
      match Meta.effective_meta_of_profile_defaults defaults meta with
      | Error reason -> E.Unresolved reason
      | Ok effective -> E.Current effective

(* The files of a producer are looked for under its name, so the name is
   parsed before any of them is opened. A workspace agent may have a name that
   no folder can have, such as one with a capital letter. *)
let resolve ~(config : Workspace.config) ~producer =
  match Keeper_id.Keeper_name.of_string producer with
  | Error reason ->
    Error
      (Printf.sprintf
         "this name cannot have a folder of its own, so none of its files is evidence (%s). Use \
          note: or board: references, or submit under a name that can"
         reason)
  | Ok producer_name ->
    let endpoint profile =
      match Keeper_types_profile_sandbox.tree_location_of_profile profile with
      | Shared_mount -> false
      | Endpoint_owned -> true in
    let host meta tree =
      Ok
        (Host
           ( Store.bind_producer_host ~base_path:config.base_path
               ~producer:producer_name tree
           , meta )) in
    let source =
      try origin config producer with
      | (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn ->
        E.Unresolved (Printexc.to_string exn) in
    match E.select endpoint (fun (meta : Meta.keeper_meta) -> meta.sandbox_profile)
            (fun meta -> String.equal producer meta.name) source with
    | E.Agent_tree -> host None Agent_bundle
    | Shared_tree ->
      let meta = match source with
        | E.Current m -> Some m
        | Ordinary | Declared _ | Unresolved _ -> None in
      host meta Docker_mount
    | Endpoint_tree meta -> Ok (Endpoint meta)
    | Refused Missing_snapshot -> Error "endpoint producer has no current snapshot"
    | Refused Wrong_producer -> Error "snapshot names a different producer"
    | Refused (Unknown_profile detail) -> Error detail
;;
