module Path_map = Map.Make (String)

type entry =
  { cost_usd : float option
  ; read_at : float
  }

let entries : entry Path_map.t Atomic.t = Atomic.make Path_map.empty

let is_fresh ~now entry =
  now -. entry.read_at <= Model_inference_metrics_kept.max_cached_staleness_s

let peek ~base_path ~now =
  match Path_map.find_opt base_path (Atomic.get entries) with
  | Some entry when is_fresh ~now entry -> entry.cost_usd
  | Some _ | None -> None

(* Dropping the stale entries here keeps the map to the workspaces a scan
   still reads. *)
let store ~base_path ~now cost_usd =
  let read = { cost_usd; read_at = now } in
  Lockfree_atomic.update entries (fun entries ->
    Path_map.filter (fun _ entry -> is_fresh ~now entry) entries
    |> Path_map.update base_path (function
         | Some kept when kept.read_at > now -> Some kept
         | Some _ | None -> Some read))
