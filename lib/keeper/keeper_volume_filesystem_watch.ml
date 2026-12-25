module Fs = Keeper_volume_filesystem
module Volume_map = Map.Make (String)

type volume_kind =
  | Work
  | Build

type volume =
  { name : string
  ; kind : volume_kind
  }

type failure =
  | Volume_absent
  | Inspect_refused of string
  | Inspect_unparsed of Fs.inspect_failure
  | Image_unreadable of
      { source : string
      ; failure : Fs.read_failure
      }

type reading =
  { source : string
  ; state : Fs.state
  }

type observation =
  { volume : string
  ; observed_at : float
  ; result : (reading, failure) result
  }

let latest_by_volume : observation Volume_map.t Atomic.t = Atomic.make Volume_map.empty

type selection =
  | Established of volume list
  | Not_established of
      { tried_at : float
      ; detail : string
      ; known : volume list
      }

let latest_by_keeper : selection Volume_map.t Atomic.t = Atomic.make Volume_map.empty

let image_backed (meta : Keeper_meta_contract.keeper_meta) =
  match meta.sandbox_profile, meta.microvm_backend with
  | Keeper_types_profile.Micro_vm, Some Keeper_microvm_backend.Apple_container -> true
  | ( Keeper_types_profile.Micro_vm
    , (None | Some (Keeper_microvm_backend.Microsandbox | Keeper_microvm_backend.Nerdctl_kata
                  | Keeper_microvm_backend.Firecracker)) )
  | ( (Keeper_types_profile.Docker | Keeper_types_profile.Remote_ssh)
    , ( None
      | Some
          ( Keeper_microvm_backend.Apple_container
          | Keeper_microvm_backend.Microsandbox
          | Keeper_microvm_backend.Nerdctl_kata
          | Keeper_microvm_backend.Firecracker ) ) ) -> false
;;

let volumes_of_meta ~list ~base_path (meta : Keeper_meta_contract.keeper_meta) =
  if not (image_backed meta)
  then Ok []
  else
    Keeper_sandbox_microvm.resolve_apple_volume_names_with
      ~list ~base_path ~keeper_name:meta.name ~created_at:meta.created_at
    |> Result.map (function
      | `Legacy (work, build) | `Workspace_scoped (work, build) ->
        [ { name = work; kind = Work }; { name = build; kind = Build } ])
;;

(* Two workspaces in one process can each run a Keeper of the same name. *)
let keeper_key ~base_path ~keeper_name =
  Keeper_sandbox_microvm.base_path_volume_hash ~base_path ^ "/" ^ keeper_name
;;

let latest_selection ~base_path ~keeper_name =
  Volume_map.find_opt (keeper_key ~base_path ~keeper_name) (Atomic.get latest_by_keeper)
;;

let known_volumes = function
  | Established volumes -> volumes
  | Not_established { known; _ } -> known
;;

(* Only the map changes inside the CAS: a retry re-runs this, so the listing
   and the clock stay outside. *)
let rec record_selection ~key ~now answer =
  let current = Atomic.get latest_by_keeper in
  let previous = Volume_map.find_opt key current in
  let selection =
    match answer with
    | Ok volumes -> Established volumes
    | Error detail ->
      let known = Option.fold ~none:[] ~some:known_volumes previous in
      Not_established { tried_at = now; detail; known }
  in
  if Atomic.compare_and_set latest_by_keeper current (Volume_map.add key selection current)
  then previous, selection
  else record_selection ~key ~now answer
;;

let select ~now ~list ~base_path (meta : Keeper_meta_contract.keeper_meta) =
  let volumes =
    Result.bind
      (Keeper_meta_contract.effective_meta_result ~base_path meta)
      (volumes_of_meta ~list ~base_path)
  in
  record_selection ~key:(keeper_key ~base_path ~keeper_name:meta.name) ~now volumes
;;

let work_volume_name volumes =
  List.find_map
    (fun volume ->
       match volume.kind with
       | Work -> Some volume.name
       | Build -> None)
    volumes
;;

let selected_work_volume ~base_path ~keeper_name =
  match latest_selection ~base_path ~keeper_name with
  | None -> Error "the server has not read this Keeper's volumes yet"
  | Some selection ->
    (match work_volume_name (known_volumes selection), selection with
     | Some name, (Established _ | Not_established _) -> Ok name
     | None, Not_established { detail; _ } -> Error detail
     | None, Established _ ->
       Error "the last volume read found no image-backed work volume")
;;

(* Only the map changes inside the CAS: a retry re-runs this, so the read and
   the clock stay outside. *)
let rec record observation =
  let current = Atomic.get latest_by_volume in
  let next = Volume_map.add observation.volume observation current in
  if Atomic.compare_and_set latest_by_volume current next
  then Volume_map.find_opt observation.volume current
  else record observation
;;

let latest ~volume = Volume_map.find_opt volume (Atomic.get latest_by_volume)

(* A volume's image path does not change while the volume exists, so only the
   first read, or the one after a failed read, asks the container CLI. *)
let image_source ~inspect ~volume =
  match latest ~volume with
  | Some { result = Ok { source; _ }; _ } -> Ok source
  | Some
      { result = Error (Volume_absent | Inspect_refused _ | Inspect_unparsed _ | Image_unreadable _)
      ; _
      }
  | None ->
    (match inspect ~volume with
     | Error detail -> Error (Inspect_refused detail)
     | Ok None -> Error Volume_absent
     | Ok (Some json) ->
       (match Fs.image_of_inspect json with
        | Ok image -> Ok image.source
        | Error failure -> Error (Inspect_unparsed failure)))
;;

let observe ~now ~inspect ~read_image ~volume =
  let result =
    match image_source ~inspect ~volume with
    | Error failure -> Error failure
    | Ok source ->
      (match read_image ~path:source with
       | Ok state -> Ok { source; state }
       | Error failure -> Error (Image_unreadable { source; failure }))
  in
  let observation = { volume; observed_at = now; result } in
  record observation, observation
;;

let source (observation : observation) =
  match observation.result with
  | Ok { source; _ } | Error (Image_unreadable { source; _ }) -> Some source
  | Error (Volume_absent | Inspect_refused _ | Inspect_unparsed _) -> None
;;

let failure_to_string = function
  | Volume_absent -> "the host has no volume of this name"
  | Inspect_refused detail -> "volume inspect refused: " ^ detail
  | Inspect_unparsed failure -> Fs.inspect_failure_to_string failure
  | Image_unreadable { failure; _ } -> Fs.read_failure_to_string failure
;;

let observation_fields observation =
  let filesystem, observation_failed =
    match observation.result with
    | Ok { state; _ } -> Fs.state_to_yojson state, `Null
    | Error Volume_absent -> `Assoc [ "state", `String "absent" ], `Null
    | Error ((Inspect_refused _ | Inspect_unparsed _ | Image_unreadable _) as failure) ->
      `Null, `String (failure_to_string failure)
  in
  [ "volume", `String observation.volume
  ; "observed_at", `Float observation.observed_at
  ; "image", Json_encode.string_opt (source observation)
  ; "filesystem", filesystem
  ; "observation_failed", observation_failed
  ]
;;

