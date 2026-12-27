module StringMap = Set_util.StringMap

type t = float StringMap.t Atomic.t

let create () = Atomic.make StringMap.empty

let touch t ~agent_name =
  let now = Time_compat.now () in
  Atomic_util.update t
    (StringMap.update agent_name (function
       | Some last -> Some (Float.max last now)
       | None -> Some now))

let idle_seconds t =
  let now = Time_compat.now () in
  StringMap.bindings (Atomic.get t)
  |> List.map (fun (name, last) -> name, int_of_float (Float.max 0.0 (now -. last)))

let to_yojson t =
  `List
    (List.map
       (fun (name, idle) -> `Assoc [ "name", `String name; "idle_seconds", `Int idle ])
       (idle_seconds t))

let to_markdown t =
  match idle_seconds t with
  | [] -> "No agent has called a tool since the server started."
  | callers ->
    Printf.sprintf "Agents that called a tool since the server started (%d):"
      (List.length callers)
    :: List.map
         (fun (name, idle) -> Printf.sprintf "- %s: last call %ds ago" name idle)
         callers
    |> String.concat "\n"
