type reason = Starting | Stopping | Detaching | Failed of Lane_addon_lifecycle.failed

type t = {
  installation : string;
  instance_id : string;
  package_id : string;
  declared_tools : string list;
  tool_callers : Lane_addon_types.tool_callers;
  service : Lane_addon_types.worker_service;
  reason : reason;
}

let message t =
  let state = match t.reason with
    | Starting -> "is starting"
    | Stopping -> "is stopping"
    | Detaching -> "is detaching"
    | Failed _ -> "failed; the operator can read why in Lane Add-ons" in
  Printf.sprintf "Add-on installation %s (package %s) %s" t.installation t.package_id state

let declaring ~name unready = List.filter (fun t -> List.mem name t.declared_tools) unready

let summary = function
  | [] -> None
  | unready -> Some (String.concat "; " (List.map message unready))
