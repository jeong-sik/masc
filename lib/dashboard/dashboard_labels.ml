(** Agent observations and status labels shared by the dashboard and its
    attention rules. *)

(* ===== RFC 3339 Timestamp Parsing ===== *)

let parse_iso_timestamp value = Time_codec.parse_rfc3339_opt value

let age ~now timestamp =
  Option.map (fun seen -> now -. seen) (parse_iso_timestamp timestamp)

let elapsed_label ~fallback = function
  | None -> fallback
  | Some elapsed when elapsed < 0. -> "clock ahead"
  | Some elapsed when elapsed < 60. -> Printf.sprintf "%.0fs ago" elapsed
  | Some elapsed when elapsed < Masc_time_constants.hour -> Printf.sprintf "%.0fm ago" (elapsed /. 60.)
  | Some elapsed -> Printf.sprintf "%.1fh ago" (elapsed /. Masc_time_constants.hour)

type agent_group = Working | Stuck | Idle | Offline

let stuck_after () = Runtime_params.get Runtime_settings.dashboard_agent_stuck_threshold_sec

let group ~stuck_after status elapsed =
  match status with
  | Masc_domain.Inactive -> Offline
  | Masc_domain.Listening -> Idle
  | Masc_domain.Active | Masc_domain.Busy ->
      (* An unparseable timestamp gives no evidence of a live worker. *)
      match elapsed with
      | Some seconds when seconds <= stuck_after -> Working
      | None | Some _ -> Stuck

type observation = { agent : Masc_domain.agent; elapsed_s : float option }

type roster =
  { working : observation list
  ; stuck : observation list
  ; idle : observation list
  ; offline : observation list
  ; listed : string list
  }

let roster ~now rows =
  let stuck_after = stuck_after () in
  let empty = { working = []; stuck = []; idle = []; offline = []; listed = [] } in
  let add groups ((agent : Masc_domain.agent), _ as row) =
    match Workspace.recorded_agent row with
    | None -> { groups with listed = agent.name :: groups.listed }
    | Some agent ->
        let elapsed_s = age ~now agent.last_seen in
        let entry = { agent; elapsed_s } in
        match group ~stuck_after agent.status elapsed_s with
        | Working -> { groups with working = entry :: groups.working }
        | Stuck -> { groups with stuck = entry :: groups.stuck }
        | Idle -> { groups with idle = entry :: groups.idle }
        | Offline -> { groups with offline = entry :: groups.offline }
  in
  List.fold_left add empty (List.rev rows)
