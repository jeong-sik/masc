type t =
  | Keeper of string
  | No_keeper

type failure =
  | Undecodable_record of
      { keeper_name : string
      ; detail : string
      }
  | Unresolved of { detail : string }

let metadata_unavailable keeper_name detail =
  Printf.sprintf "keeper metadata unavailable for producer %s: %s" keeper_name detail
;;

let failure_to_string = function
  | Undecodable_record { keeper_name; detail } -> metadata_unavailable keeper_name detail
  | Unresolved { detail } -> detail
;;

(* The Keeper found at a name. [undecoded] is why this binary does not decode
   its record. *)
type found =
  { keeper_name : string
  ; undecoded : string option
  }

(* [Keeper_meta_store.read_meta] folds a missing file and a file this binary
   cannot decode into the same [Ok None]. Only the first means there is no
   Keeper; the second is a Keeper whose meta the boot path re-materialises,
   so the presence is read with the two cases kept apart. *)
let lookup ~(config : Workspace_utils_backend_setup.config) producer =
  match
    Keeper_registry_lookup.find_by_name_in_base_path
      ~base_path:config.Workspace.base_path
      producer
  with
  | Some entry -> Ok (Some { keeper_name = entry.name; undecoded = None })
  | None ->
    match Keeper_id.Keeper_name.of_string producer with
    | Error _ -> Ok None
    | Ok keeper ->
      let name = Keeper_id.Keeper_name.to_string keeper in
      let path =
        Filename.concat (Workspace.keepers_runtime_dir config)
          (Keeper_runtime_root_entry.keeper_basename
             ~keeper_name:name Keeper_runtime_root_entry.Metadata)
      in
      match Keeper_meta_store.read_meta_file_path_read_only
              ~ownership_root:config.base_path path with
      | Ok None -> Ok None
      | Ok (Some meta) when String.equal meta.Keeper_meta_contract.name name ->
        Ok (Some { keeper_name = name; undecoded = None })
      | Ok (Some _) -> Error ("keeper metadata name does not match producer " ^ name)
      | Error (Keeper_meta_store.Invalid_json detail | Not_current detail) ->
        Ok (Some { keeper_name = name; undecoded = Some detail })
      | Error (Keeper_meta_store.Unreadable detail) ->
        Error (metadata_unavailable name detail)
;;

let resolve ~config producer =
  let open Result.Syntax in
  let module P = Keeper_event_queue_transition_laws.VerdictProducer in
  let unresolved detail = Unresolved { detail } in
  let trimmed = String.trim producer in
  let spelling = P.classify String.equal "" producer trimmed in
  (* Earlier delivery used the trimmed name for metadata lookup.
     Its presence prevents retirement but cannot authorize delivery. *)
  let* found =
    (match spelling with
     | Blank -> Ok None
     | Exact | Padded -> lookup ~config trimmed)
    |> Result.map_error unresolved
  in
  match P.resolve spelling found with
  | Deliver { keeper_name; undecoded = None } -> Ok (Keeper keeper_name)
  | Deliver { keeper_name; undecoded = Some detail } ->
    Error (Undecodable_record { keeper_name; detail })
  | No_queue -> Ok No_keeper
  | Ambiguous -> Error (unresolved "ambiguous producer spelling in completion verdict")
;;
