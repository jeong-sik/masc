module Log = Librarian_log
module Balance = Memory_balance_laws
module Hour = Balance.Hour
module Projection = Balance.Projection
module Recovery = Librarian_recovery_laws
module Current = Keeper_memory_os_current_types
module Stock = Balance.Stock
module Series = Balance.Series
module Inventory = Librarian_history_inventory
module Evidence = Librarian_history_effects

(* Do not retain historical payloads or personal IDs in the scan. *)
type row =
  { at : float
  ; rewritten : bool
  ; evidence : Evidence.t
  ; movement : string Stock.movement
  }

type t =
  { last : Log.line option
  ; zero : bool
  ; newest : row list
  }

let empty = { last = None; zero = false; newest = [] }

let same (a : Agent_core.Checkpoint_objects.digest) (b : Agent_core.Checkpoint_objects.digest) =
  String.equal (a :> string) (b :> string)
;;

let reset : Log.cause -> bool = function
  | Checkpoint _ | Adopt _ -> true
  | Direct _ | Skip _ | Read _ | Make_room _ | Molt_and_synthesize _ -> false
;;

let position : Log.line -> int * int = function
  | Started s -> 0, s.revision
  | Committed c -> c.seq, c.revision
;;

let edge prior (c : Log.commit) : Hour.edge =
  { serial = c.seq
  ; version = c.revision
  ; base_matches = Option.exists (fun line -> same (Log.snapshot_after line) c.basis) prior
  ; unchanged = same c.basis c.after
  }
;;

let row (c : Log.commit) =
  let evidence = Evidence.inspect c in
  { at = c.at
  ; rewritten = not (same c.basis c.after || reset c.cause)
  ; evidence
  ; movement = Evidence.movement evidence
  }
;;

let append t (line : Log.line) =
  match line with
  | Started s ->
    let zero =
      s.revision = 1 &&
      let initial = Librarian_envelope.empty ~at:s.at ~turn_log:s.turn_log in
      same (Librarian_envelope.digest initial) s.snapshot
    in
    { last = Some line; zero; newest = [] }
  | Committed c ->
    let zero, prior =
      match Hour.attach (Option.map position t.last) (reset c.cause) (edge t.last c) with
      | Extend -> t.zero, t.newest
      | Genesis -> true, []
      | Cut -> false, []
    in
    { last = Some line; zero; newest = row c :: prior }
;;

(* The digest is over the complete bytes. The visible stock counts only
   ordinary facts, even when a personal write advanced the revision. *)
let observe (c : Log.commit) = function
  | None -> Hour.Missing
  | Some ((snap : Current.t), digest) ->
    let basis = if reset c.cause then None else Some c.basis in
    match Recovery.recover same basis (c.revision, c.after) (snap.revision, digest) with
    | Reuse -> Hour.Exact
    | Replay -> Hour.Preceding
    | Conflict -> Hour.Different snap.revision
    | Invalid_revision -> Hour.Invalid
;;

let inventory (image : Current.t) = Inventory.snapshot image.facts

(* An unchanged line leaves the latest rewrite's image available.
   During replay we have both the resulting image and its predecessor. *)
let undo images stock entry =
  let previous ?observed_at rest =
    Option.map (fun s -> rest, s) (Evidence.undo ?observed_at stock entry.evidence)
  in
  match images, entry.rewritten with
  | [], _ | _ :: _, false -> previous images
  | snap :: rest, true ->
    if Librarian_snapshot_change.agrees snap entry.movement
    then previous ~observed_at:snap.updated_at rest
    else None
;;

let link images entry =
  match images, entry.rewritten with
  | _, false -> Series.Stable
  | (image : Current.t) :: _, true -> Series.Image (Float.equal entry.at image.updated_at)
  | [], true -> Series.Indirect
;;

let add_point entry count points =
  if entry.movement.dated then (entry.at, count) :: points else points
;;

(* A contradiction invalidates earlier candidate counts all the way
   back to the last independently witnessed stock. *)
let backward t images closing =
  let rec walk images stock series = function
    | [] -> Series.finish (not t.zero || Inventory.count stock = 0) series
    | entry :: rest ->
      let point = if entry.movement.dated then Some (entry.at, Inventory.count stock) else None in
      let series = Series.push series (link images entry) point in
      match undo images stock entry with
      | None -> Series.finish false series
      | Some (remaining, previous) -> walk remaining previous series rest
  in
  walk images closing Series.start t.newest
;;

let rec forward stock points = function
  | [] -> List.rev points
  | entry :: rest ->
    match Evidence.advance stock entry.evidence with
    | None -> []
    | Some next -> forward next (add_point entry (Inventory.count next) points) rest
;;

let replay t snap commit entry =
  let before = inventory snap in
  match Librarian_snapshot_replay.verified ~previous:snap commit, Evidence.advance before entry.evidence with
  | Some (image, _), Some changed ->
    let stock = inventory image in
    let counts = Stock.counts entry.movement in
    (match Balance.Pending.confirm Int.max_int (Inventory.count before) counts (Some (Inventory.count stock)) with
     | Some _ when Inventory.same_ids changed stock -> backward t [image; snap] stock
     | Some _ | None -> [])
  | None, _ | Some _, None -> []
;;

let points t ~snapshot ~successor =
  match t.last, t.newest with
  | (None | Some (Started _)), _ | Some (Committed _), [] -> []
  | Some (Committed c), last :: _ ->
    let file = snapshot () in
    match Hour.choose t.zero c.revision (observe c file), file with
    | From_zero, _ -> forward Inventory.empty [] (List.rev t.newest)
    | Uncertain, _ | (Snapshot | Apply_tail | Inspect_successor), None -> []
    | Snapshot, Some (snap, _) -> backward t [snap] (inventory snap)
    | Apply_tail, Some (snap, _) -> replay t snap c last
    | Inspect_successor, Some (snap, _) ->
      match successor () with
      | Some next when
          Projection.successor (c.seq, c.revision) (observe next file)
            (reset next.cause) (edge t.last next) ->
        (match undo [snap] (inventory snap) (row next) with
         | Some (_, previous) -> backward t [] previous
         | None -> [])
      | Some _ | None -> []
;;
