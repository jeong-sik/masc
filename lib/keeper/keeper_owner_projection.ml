type lookup =
  | Owner_absent
  | Owner_projection of Keeper_owner_reducer.projection

module Owner_map = Set_util.StringMap

let owners : Keeper_owner.t Owner_map.t Atomic.t = Atomic.make Owner_map.empty

let cells_mu = Stdlib.Mutex.create ()

module Registry_base_path = Keeper_registry_types.Registry_base_path

let key_for_base_path ~base_path ~keeper_name =
  Registry_base_path.to_string base_path ^ "\000" ^ keeper_name
;;

let key ~base_path ~keeper_name =
  key_for_base_path ~base_path:(Registry_base_path.of_input_exn base_path) ~keeper_name
;;

let install ~base_path ~keeper_name owner =
  let key = key ~base_path ~keeper_name in
  Stdlib.Mutex.protect cells_mu (fun () ->
    Atomic.set owners (Owner_map.add key owner (Atomic.get owners)))
;;

let remove ~base_path ~keeper_name owner =
  let key = key ~base_path ~keeper_name in
  Stdlib.Mutex.protect cells_mu (fun () ->
    let installed = Atomic.get owners in
    match Owner_map.find_opt key installed with
    | Some current when current == owner ->
        Atomic.set owners (Owner_map.remove key installed)
    | Some _ | None -> ())
;;

let lookup_for_base_path ~base_path ~keeper_name =
  let key = key_for_base_path ~base_path ~keeper_name in
  match Owner_map.find_opt key (Atomic.get owners) with
  | None -> Owner_absent
  | Some owner -> Owner_projection (Keeper_owner.projection owner)
;;

let observe_for_base_path ~base_path ~keeper_name =
  let key = key_for_base_path ~base_path ~keeper_name in
  let get () = Owner_map.find_opt key (Atomic.get owners) in
  Option.map (fun owner () ->
    match get () with
    | Some live when live == owner && Option.is_none (Keeper_owner.shutdown_operation_id live) ->
      Owner_projection (Keeper_owner.projection live)
    | Some _ | None -> Owner_absent) (get ())
;;

let lookup ~base_path ~keeper_name =
  lookup_for_base_path ~base_path:(Registry_base_path.of_input_exn base_path) ~keeper_name
;;

(* The projection is read before the flag. A write that ends unsettled between
   the two reads is then seen, and the reader goes to the file. *)
let meta_the_file_holds ~base_path ~keeper_name =
  let key = key ~base_path ~keeper_name in
  match Owner_map.find_opt key (Atomic.get owners) with
  | None -> None
  | Some owner ->
    let meta = (Keeper_owner.projection owner).Keeper_owner_reducer.meta in
    if Keeper_owner.meta_write_unsettled owner then None else meta
;;
