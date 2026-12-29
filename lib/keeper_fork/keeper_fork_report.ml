module F = Keeper_fork
module S = Keeper_fork_store
module L = Keeper_fork_laws


let text str = `String str
let serial n = text (Int64.to_string n)
let timestamp = Json_encode.option (fun t -> `Float t)
let tokens = Json_encode.option (fun n -> `Int n)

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

let row_fields (r : S.row) =
  let outcome = L.settled r.phase in
  let kind,installation,ask,station =
    match r.input.source with
    | Dialogue d -> Keeper_fork_dialogue.network d.address,`Null,`Null,`Null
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
    | Some (Failed _) ->
      (* A channel fork that sent nothing gives its message to the Keeper's
         own turn (Laws.handed_back): that is not a failure of the room. *)
      (match r.input.source with
       | Dialogue _ -> text "handed_back",None
       | Thought _ | Panel _ | Panel_delivery _ -> text "failed",None)
    | Some Cancelled -> text "cancelled",None
    | Some (Uncertain (d,_)) -> text "uncertain",Some d in
  let usage (d:F.draft) =
    `Assoc ["input_tokens",tokens d.input_tokens;"output_tokens",tokens d.output_tokens] in
  let first,last,count = match r.claims with
    | None -> None,None,0
    | Some c -> Some c.first,Some c.last,c.count in
  let settled = Option.map snd r.settled in
  [
    "ticket",serial r.ticket; "fork_id",text r.id;
    "kind",text kind; "task_id",Json_encode.option text r.input.task;
    "installation",installation; "ask_id",ask;
    "phase",text (F.phase_name r.phase); "result",status; "station_state",station;
    "held",`Bool (S.held r); "sequence",Json_encode.option serial (Option.map fst r.settled);
    "created_at",`Float r.created; "claim_count",`Int count;
    "first_claim_at",timestamp first; "last_claim_at",timestamp last;
    "settled_at",timestamp settled; "joined_at",timestamp r.joined;
    "last_handoff_error_at",timestamp (Option.map fst r.last_delivery_failure);
    "created_to_first_claim_s",seconds (Some r.created) first;
    "last_claim_to_settlement_s",seconds last settled;
    "handoff_s",seconds settled r.joined;
    "retained_draft_usage",Json_encode.option usage draft
  ]
;;

let overview keeper snapshot =
  let journal, pending, recent, next = match snapshot with
    | None -> "absent", [], [], None
    | Some page -> "present", page.S.outstanding, page.recent, page.next_before in
  let fields = [
    "keeper",text keeper; "journal",text journal; "outstanding",outstanding pending ] in
  fields, pending, recent, next
;;

let inspect ~directory ~keeper ~before ~limit =
  S.inspect ~directory ~keeper ~before ~limit
  |> Result.map (fun snapshot ->
    let fields, _, recent, next = overview keeper snapshot in
    `Assoc (("schema",text "masc.keeper-forks.v2") :: fields @ [
      "rows",`List (List.map (fun r -> `Assoc (row_fields r)) recent);
      "next_before",Json_encode.option serial next ]))
;;

type view = Recent | Outstanding

type opening = { fork:string; receipt:string; trace:string; turn:int; at:float }
type evidence =
  | Unavailable
  | Sample of { from_start:bool; partial:bool; openings:opening list }

let pending_page pending before limit =
  (* The store returns the complete active set in ascending ticket order.
     Filter in the same snapshot so rows omitted by the recent page remain
     reachable, even if they settled long ago but still hold a destination. *)
  let rows = List.fold_left (fun acc (r:S.row) ->
    if Option.for_all (fun ticket -> r.ticket < ticket) before then r :: acc else acc) [] pending in
  match List.drop limit rows with
  | [] -> rows, None
  | _ :: _ ->
    let page = List.take limit rows in
    page, Some (List.nth page (limit - 1)).S.ticket
;;

(* Only the parent queue can open a parent turn. The immutable
   transcript slot is the final handoff for channel replies. *)
let opens_parent (r:S.row) =
  match r.input.source with
  | Dialogue _ -> false
  | Thought _ | Panel _ | Panel_delivery _ -> true
;;

let turn_index rows read =
  let index = Hashtbl.create (List.length rows) in
  let scope =
    if not (List.exists (fun r -> opens_parent r && Option.is_some r.settled) rows)
    then "not_needed"
    else match read () with
    | Unavailable -> "unavailable"
    | Sample {from_start; partial; openings} ->
      List.iter (fun o ->
        let key = o.fork,o.trace,o.receipt in
        let turns = Option.value ~default:[] (Hashtbl.find_opt index key) in
        Hashtbl.replace index key ((o.turn,o.at) :: turns)) openings;
      if partial then "partial" else if from_start then "complete" else "tail"
  in
  let matches (r:S.row) =
    if not (opens_parent r) then [] else match S.receipt r with
    | None -> []
    | Some proof ->
      Hashtbl.find_opt index (r.id,r.input.trace,proof) |> Option.value ~default:[]
      |> List.sort_uniq (fun (a,_) (b,_) -> Int.compare b a) in
  scope, matches
;;

let dashboard ~directory ~keeper ~before ~limit ~view ~trace ~evidence ~now =
  (match view with
   | Recent -> S.inspect ~directory ~keeper ~before ~limit
   | Outstanding when limit <= 0 || Option.exists (fun n -> n <= 0L) before ->
     Error (S.Invalid "invalid fork page")
   | Outstanding -> S.inspect_active ~directory ~keeper)
  |> Result.map (fun snapshot ->
    let fields, pending, recent, next = overview keeper snapshot in
    let view_name, (rows, next) = match view with
      | Recent -> "recent", (recent, next)
      | Outstanding -> "outstanding", pending_page pending before limit in
    let coverage, matches = turn_index rows evidence in
    let describe (r:S.row) =
      let turns = matches r in
      let latest = match turns with
        | [] -> `Null
        | (turn,at) :: _ -> `Assoc ["turn",text (string_of_int turn); "at",`Float at] in
      let current = Json_encode.option (fun t -> `Bool (String.equal r.input.trace t)) trace in
      let returned = Option.bind r.claims (fun c -> c.returned) in
      `Assoc (("last_returned_at",timestamp returned) ::
        ("current_trace",current) :: ("latest_opening",latest) ::
        ("observed_turns",`Int (List.length turns)) :: row_fields r) in
    let first_waiting = List.fold_left (fun earliest (r:S.row) ->
      match r.phase with
      | Awaiting_snapshot | Waiting ->
        let since = Option.value ~default:r.created (Option.bind r.claims (fun c -> c.returned)) in
        Some (Option.fold ~none:since ~some:(Float.min since) earliest)
      | Running | Stopping | Dispatching _ | Ready _ | Joined _ -> earliest) None pending in
    `Assoc (("schema",text "masc.keeper-forks.dashboard.v2") :: fields @ [
      "view",text view_name; "sampled_at",`Float (now ()); "turn_log",text coverage;
      "first_waiting_at",timestamp first_waiting;
      "rows",`List (List.map describe rows); "next_before",Json_encode.option serial next ]))
;;

(* The page names the requested parent. A later turn is linked only by
   the fork, the original lifetime and the exact result receipt. *)
let for_parent ~directory ~keeper ~trace ~parent ~before ~limit ~evidence =
  S.inspect_parent ~directory ~keeper ~trace ~parent ~before ~limit
  |> Result.map (fun snapshot ->
      let journal,rows,next = match snapshot with
        | None -> "absent",[],None
        | Some (rows,next) -> "present",rows,next in
      let coverage, matches = turn_index rows evidence in
      let describe (row:S.row) =
        let openings = matches row in
        let first = match List.rev openings with
          | [] -> `Null
          | (turn,at) :: _ -> `Assoc ["turn",text (string_of_int turn); "at",`Float at] in
        let fields = List.filter (fun (name,_) ->
            List.mem name ["ticket"; "phase"; "result"; "created_at"; "claim_count";
                           "last_claim_at"; "settled_at"; "joined_at"])
            (row_fields row)
        in
        `Assoc (("observed_turns", `Int (List.length openings)) :: ("first_opening", first) :: fields)
      in
      `Assoc [
        "schema",text "masc.keeper-turn-forks.v1"; "keeper",text keeper; "turn_ref",text parent;
        "journal",text journal; "turn_log",text coverage;
        "rows",`List (List.map describe rows); "next_before",Json_encode.option serial next
      ])
;;
