module Registry = Runtime_exact_output_registry

type unavailable =
  | Order_missing of string
  | No_default_order
  | Registry_unavailable of Registry.publication_error

let unavailable_to_string = function
  | Order_missing name -> Printf.sprintf "runtime.toml has no order named %S" name
  | No_default_order -> "no order was named and there is no default one"
  | Registry_unavailable error -> Registry.publication_error_to_string error
;;

let order_named name =
  List.find_opt (fun order -> String.equal (Runtime_lane.id order) name) (Runtime.lanes ())
  |> Option.to_result ~none:(Order_missing name)
;;

let chosen = function
  | Some name -> order_named name
  | None ->
    (match Runtime.get_default_route_and_runtimes () with
     | Some name, _, _ -> order_named name
     | None, _, _ -> Error No_default_order)
;;

(* An account whose own settings are at fault keeps its runtimes in the table,
   and [turned_off] names them. *)
let slot registry ~turned_off runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | None -> None
  | Some runtime
    when List.exists (String.equal runtime_id) turned_off
         || not (Runtime_schema.takes_jobs runtime.provider) -> None
  | Some runtime ->
    (match Runtime_config_load.exact_slot_kind_of_runtime runtime with
     | Runtime_schema.Exact_cli -> Some (Registry.Cli { runtime_id })
     | Runtime_schema.Exact_http ->
       (match Registry.admit_slot registry runtime_id with
        | Ok slot -> Some (Registry.Http slot)
        | Error
            ( Agent_core.Exact_output.Target_not_in_catalog _
            | Agent_core.Exact_output.Target_ref_rejected _ ) -> None))
;;

(* The registry first: it waits out a save, and the order is then read from what
   that save left. *)
let resolve ~order =
  let open Result.Syntax in
  let* registry =
    Registry.await_current () |> Result.map_error (fun error -> Registry_unavailable error)
  in
  let+ order = chosen order in
  let turned_off = Runtime.turned_off_ids () in
  { Registry.slots =
      List.filter_map (slot registry ~turned_off) (Runtime_lane.ordered_candidates order)
  }
;;
