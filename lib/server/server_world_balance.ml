module T = World_memory_types
module Store = World_memory_store
module Range = Librarian_history_window
module Public = Memory_balance_laws.World
module Window = Memory_balance_laws.Window
module Facts = Map.Make (String)

let ( let* ) = Option.bind
let require valid = if valid then Some () else None

let visibility (version : T.fact_version) : Public.visibility =
  if T.is_private_scope version.version_scope then Private
  else if T.is_active_lifecycle version.version_lifecycle then Active
  else Retired
;;

let operation : Store.shared_change -> Public.operation = function
  | Claim_added _ -> Insert
  | Claim_retracted _ -> Retract
  | Claim_updated _ -> Update
  | Private_change -> Hidden
  | Shared_edge _ | Shared_index | Shared_digest -> Auxiliary
  | Missing_change_evidence -> Unresolved
;;

(* A time range needs all earlier timestamps. A revision range only needs
   the suffix starting at its lower bound. A dropped event inside or
   after the window makes its end count unknown. *)
let cut (range : Range.range) head changes =
  let* () = require (match range with
    | Revisions (lo, hi) -> lo >= 0 && lo <= hi && hi <= head
    | Time (lo, hi) -> Float.is_finite lo && Float.is_finite hi && lo <= hi) in
  let rec partition previous lower last_at selected future visible = function
    | [] ->
      let* first = lower in
      let* () = require (visible && previous = head) in
      Some (first, future, selected)
    | ((event, kind) as pair) :: rest ->
      let e : T.change_event = event in
      let before, after = match range with
        | Time (lo, hi) -> e.recorded_at < lo, e.recorded_at > hi
        | Revisions (lo, hi) -> e.seq < lo, e.seq > hi
      in
      let* () = require (e.seq > 0 && e.seq > previous) in
      let* () = require (match range with
        | Time _ -> e.seq - 1 = previous && e.recorded_at > 0.
                    && Keeper_memory_time.valid e.recorded_at
        | Revisions _ -> true) in
      if before then
        let* () = require (Option.is_none lower) in
        partition e.seq None last_at selected future visible rest
      else
        let* () = require (e.recorded_at >= last_at) in
        let* () = require (match lower, range with
          | None, Revisions (lo, _) -> e.seq = max 1 lo
          | None, Time _ | Some _, _ -> true) in
        let lower = Some (Option.value ~default:e.seq lower) in
        if after then
          partition e.seq lower e.recorded_at selected (pair :: future) visible rest
        else
          let* () = require (List.is_empty future) in
          let visible = visible || (match (kind : Store.shared_change) with
            | Private_change | Missing_change_evidence -> false
            | Claim_added _ | Claim_updated _ | Claim_retracted _
            | Shared_edge _ | Shared_index | Shared_digest -> true) in
          partition e.seq lower e.recorded_at (pair :: selected) [] visible rest
  in
  partition 0 None 0. [] [] false changes
;;

type expected =
  { created : int
  ; latest : int option
  ; version : T.fact_version
  }

(* Check the complete version, including scope and text. A borrowed
   historical label without a predecessor cannot establish a change. *)
let previous_version facts (event : T.change_event) previous current =
  let id = event.target_id in
  let* expected = Facts.find_opt id facts in
  let* () = require (expected.version = current &&
    Option.fold ~none:true ~some:(Int.equal event.seq) expected.latest) in
  match previous with
  | None ->
    let* () = require (event.kind = Fact_upserted && event.seq = expected.created
                       && current.version_revision = 1) in
    Some (Facts.remove id facts, Public.Absent)
  | Some (version : T.fact_version) ->
    let* () = require (expected.created < event.seq && version.version_revision > 0
                       && version.version_revision = current.version_revision - 1) in
    Some (Facts.add id {expected with latest = None; version} facts, visibility version)
;;

let step facts ((event : T.change_event), kind) =
  let op = operation kind in
  let* facts, amount =
    match event.kind, event.evidence with
    | (Fact_upserted | Fact_lifecycle_changed), Some (Fact_written {previous; current}) ->
      let* facts, old = previous_version facts event previous current in
      Some (facts, Public.contribution op old (visibility current))
    | (Edge_added | Index_upserted | Digest_committed), _ ->
      (* A private edge is also neutral. It contributes no public tick. *)
      let op = if op = Hidden then Public.Auxiliary else op in
      Some (facts, Public.contribution op Absent Absent)
    | (Fact_upserted | Fact_lifecycle_changed), (None | Some (Edge_written _)) -> None
  in
  let* added, removed = amount in
  let placed = event.recorded_at > 0. && Keeper_memory_time.valid event.recorded_at in
  let row : Window.entry =
    { number = event.seq; linked = true; delta = { revision = event.seq; placed; added; removed } }
  in
  Some (facts, row)
;;

let transitions facts rows =
  let rec loop facts acc = function
    | [] -> Some (facts, List.rev acc)
    | pair :: rest ->
      let* facts, delta = step facts pair in
      loop facts (delta :: acc) rest
  in
  loop facts [] rows
;;

let counts ~(snapshot : Store.consistent_snapshot) ~verified ~head ~range changes =
  let current = List.fold_left (fun n (fact : T.world_fact) ->
    if T.is_active_lifecycle fact.lifecycle && not (T.is_private_scope fact.scope)
    then n + 1 else n) 0 snapshot.facts in
  let checked =
    let* () = require verified in
    let* first, future, selected = cut range head changes in
    let capture facts (fact : T.world_fact) =
      let* facts = facts in
      let* () = require (fact.created_seq > 0 && fact.created_seq <= fact.updated_seq
                         && fact.updated_seq <= head) in
      if fact.updated_seq < first then Some facts
      else
        let entry = { created = fact.created_seq; latest = Some fact.updated_seq
                    ; version = T.fact_version fact } in
        Some (Facts.add fact.fact_id entry facts)
    in
    let* captured = List.fold_left capture (Some Facts.empty) snapshot.facts in
    let* at_end, newer = transitions captured future in
    let* opening, inside = transitions at_end selected in
    let anchored = Facts.for_all (fun _ f -> f.created < first && Option.is_none f.latest) opening in
    let state : Window.state = {head; ceiling = head; count = current} in
    Window.end_total Int.max_int anchored verified state newer inside
  in
  current, checked
;;
