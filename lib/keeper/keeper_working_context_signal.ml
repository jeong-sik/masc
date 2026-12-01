module Registry_base_path = Keeper_registry_types.Registry_base_path

type workspace =
  { base_path : Registry_base_path.t
  ; input_base_path : string
  }

let workspace_of_input input_base_path =
  { base_path = Registry_base_path.of_input_exn input_base_path; input_base_path }
;;

let observer = Atomic.make (fun ~workspace:_ ~keeper_name:_ -> ())

let install_scoped f = Atomic.set observer f

let install f =
  install_scoped (fun ~workspace ~keeper_name ->
    f ~base_path:workspace.input_base_path ~keeper_name)
;;

let notify ~keeper_name workspace =
  try (Atomic.get observer) ~workspace:(workspace ()) ~keeper_name with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Keeper.warn ~keeper_name
      "working-context notification failed; ordinary wake remains available: %s"
      (Printexc.to_string exn)
;;

let changed ~base_path ~keeper_name =
  notify ~keeper_name (fun () -> workspace_of_input base_path)
;;

let changed_for_entry (entry : Keeper_registry_types.registry_entry) =
  notify ~keeper_name:entry.name (fun () ->
    { base_path = Registry_base_path.of_entry entry; input_base_path = entry.input_base_path })
;;
