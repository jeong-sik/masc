module F = Keeper_fork
module S = Keeper_fork_store
module L = Keeper_fork_laws

type enrollment = Unconfigured | Configured of int | Unbound of int | Unreadable

let option f = function Some value -> f value | None -> `Null
let text str = `String str
let serial n = text (Int64.to_string n)
let timestamp = option (fun t -> `Float t)
let tokens = option (fun n -> `Int n)

let seconds start stop =
  match start,stop with
  | Some a,Some b when b >= a && Float.is_finite (b -. a) -> `Float (b -. a)
  | (Some _ | None),(Some _ | None) -> `Null
;;

let count f rows = `Int (List.fold_left (fun n r -> if f r then n+1 else n) 0 rows)

let outstanding (rows : S.row list) =
  `Assoc [
    "total", `Int (List.length rows);
    "awaiting_snapshot", count (fun (r:S.row) -> r.phase = Awaiting_snapshot) rows;
    "waiting", count (fun (r:S.row) -> r.phase = Waiting) rows;
    "occupied", count (fun (r:S.row) -> L.occupied r.phase) rows;
    "awaiting_handoff", count (fun (r:S.row) -> r.settled <> None && r.joined = None) rows;
    "held_destinations", count S.held rows
  ]
;;

(* Report only the station's exact confirmed disposition. Never forward
   opaque receipt bytes, worker prose or a proposal as a recording. *)
let station_state invitation receipt =
  match Keeper_fork_radio.disposition invitation receipt with
  | Some In_review -> text "in_review"
  | Some Recorded -> text "recorded"
  | Some Declined -> text "declined"
  | None -> `Null
;;

let row (r : S.row) =
  let outcome = L.settled r.phase in
  let kind,installation,ask,station =
    match r.input.source with
    | Thought _ -> "thought",`Null,`Null,`Null
    | Panel_delivery p -> "panel",text p.installation,`Null,`Null
    | Panel p ->
      let state = match outcome with
        | Some (Applied (_,receipt)) -> station_state p receipt
        | None | Some (Proposed _ | Failed _ | Cancelled | Uncertain _) -> `Null in
      "panel",text p.installation,text p.ask,state in
  let status,draft = match outcome with
    | None -> `Null,None
    | Some (Proposed d) -> text "proposed",Some d
    | Some (Applied (d,_)) -> text "applied",Some d
    | Some (Failed _) -> text "failed",None
    | Some Cancelled -> text "cancelled",None
    | Some (Uncertain (d,_)) -> text "uncertain",Some d in
  let usage (d:F.draft) =
    `Assoc ["input_tokens",tokens d.input_tokens;"output_tokens",tokens d.output_tokens] in
  let first,last,count = match r.claims with
    | None -> None,None,0
    | Some c -> Some c.first,Some c.last,c.count in
  let settled = Option.map snd r.settled in
  `Assoc [
    "ticket",serial r.ticket; "fork_id",text r.id;
    "kind",text kind; "task_id",option text r.input.task;
    "installation",installation; "ask_id",ask;
    "phase",text (F.phase_name r.phase); "result",status; "station_state",station;
    "held",`Bool (S.held r); "sequence",option serial (Option.map fst r.settled);
    "created_at",`Float r.created; "claim_count",`Int count;
    "first_claim_at",timestamp first; "last_claim_at",timestamp last;
    "settled_at",timestamp settled; "joined_at",timestamp r.joined;
    "last_handoff_error_at",timestamp (Option.map fst r.last_delivery_failure);
    "created_to_first_claim_s",seconds (Some r.created) first;
    "last_claim_to_settlement_s",seconds last settled;
    "handoff_s",seconds settled r.joined;
    "retained_draft_usage",option usage draft
  ]
;;

let inspect ~directory ~keeper ~enrollment ~before ~limit =
  let configured,slots = match enrollment with
    | Unconfigured -> "absent",`Int 0
    | Configured n -> (if n = 0 then "paused" else "enabled"),`Int n
    | Unbound n -> "unbound",`Int n
    | Unreadable -> "unreadable",`Null in
  S.inspect ~directory ~keeper ~before ~limit
  |> Result.map (fun snapshot ->
    let journal,pending,recent,next = match snapshot with
      | None -> "absent",[],[],None
      | Some page -> "present",page.S.outstanding,page.recent,page.next_before in
    `Assoc [
      "schema",text "masc.keeper-forks.v1"; "keeper",text keeper;
      "enrollment",text configured; "configured_slots",slots;
      "journal",text journal; "outstanding",outstanding pending;
      "rows",`List (List.map row recent); "next_before",option serial next
    ])
;;
