module StringMap = Map.Make (String)
module Tool_quality = Dashboard_http_tool_quality

(* Aggregating a 24 hour window took 30 seconds on the REST route, so the
   result of a read is kept for as long as that route kept it. The key is the
   sampling alone: the tool-call ledger is one file set, not one per
   workspace. A client chooses the window, so the number of kept samplings is
   bounded and the oldest is dropped first. *)
let ttl_s = 30.0
let max_entries = 16

type entry = {
  cached_at : float;
  summary : Tool_quality.Summary.t;
}

let kept_summaries : entry StringMap.t Atomic.t =
  Atomic.make StringMap.empty

let key_of = function
  | Tool_quality.Window_hours hours -> Printf.sprintf "window_hours:%h" hours
  | Tool_quality.Recent_n count -> Printf.sprintf "recent_n:%d" count

let is_live ~now (entry : entry) =
  now >= entry.cached_at && now -. entry.cached_at <= ttl_s

let rec trim ~keep entries =
  if StringMap.cardinal entries <= max_entries then entries
  else
    let oldest =
      StringMap.fold
        (fun key (entry : entry) best ->
          if String.equal key keep then best
          else
            match best with
            | Some (_, best_at)
              when Float.compare best_at entry.cached_at <= 0 -> best
            | Some _ | None -> Some (key, entry.cached_at))
        entries None
    in
    match oldest with
    | None -> entries
    | Some (key, _) -> trim ~keep (StringMap.remove key entries)

(* [now] is the clock after the read finished, so an entry lives the whole TTL
   even when the read took as long as the TTL. Only expired entries are
   swept: an entry another reader stored after [now] is newer and stays, and a
   slower reader never overwrites a newer entry of its own key. *)
let rec store ~now ~key summary =
  let cur = Atomic.get kept_summaries in
  let live =
    StringMap.filter (fun _ (e : entry) -> now -. e.cached_at <= ttl_s) cur
  in
  let kept =
    match StringMap.find_opt key live with
    | Some (existing : entry)
      when Float.compare existing.cached_at now > 0 ->
        live
    | Some _ | None ->
        StringMap.add key { cached_at = now; summary } live
  in
  let next = trim ~keep:key kept in
  if not (Atomic.compare_and_set kept_summaries cur next) then
    store ~now ~key summary

let read sampling =
  let key = key_of sampling in
  let now = Time_compat.now () in
  match StringMap.find_opt key (Atomic.get kept_summaries) with
  | Some entry when is_live ~now entry ->
      Ok entry.summary
  | Some _ | None -> (
      match
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            Tool_quality.aggregate_summary sampling)
      with
      | Ok summary ->
          store ~now:(Time_compat.now ()) ~key summary;
          Ok summary
      | Error (Keeper_tool_call_log.Index_unavailable detail) ->
          Error
            (Gql_field_error.Failed ("tool call ledger unavailable: " ^ detail)))
