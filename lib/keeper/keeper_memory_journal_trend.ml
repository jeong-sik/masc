module Log = Librarian_log
module Balance = Memory_balance_laws
module Hour = Balance.Hour
module Projection = Balance.Projection
module Recovery = Librarian_recovery_laws
module Current = Keeper_memory_os_current_types
module Types = Keeper_memory_os_types
module Stock = Balance.Stock
module Ids = Set.Make (String)

(* Do not retain historical payloads or personal IDs in the scan. *)
type row =
  { at : float
  ; rewritten : bool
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
  let effects = Librarian_effects.ordinary_projection c.effects in
  let movement : string Stock.movement =
    { at_revision = c.revision
    ; dated = Keeper_memory_time.displayable c.at
    ; gains = List.map Types.memory_id effects.added
    ; losses = List.map (fun (fact, _) -> Types.memory_id fact) effects.removed
    ; touches = effects.touched
    }
  in
  { at = c.at; rewritten = not (same c.basis c.after || reset c.cause); movement }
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

let update = Stock.update Ids.mem Ids.remove Ids.add Int.max_int

let ordinary_ids facts =
  List.filter_map
    (fun f -> if Types.is_ordinary f then Some (Types.memory_id f) else None)
    facts
;;

let inventory (image : Current.t) =
  let ids = ordinary_ids image.facts in
  Ids.of_list ids, List.length ids
;;

let agrees (a, n) (b, m) = n = m && Ids.equal a b

(* The snapshot records the last rewrite. A payload-only update can put
   an ID in both change lists while the journal only records a touch.
   Undo both descriptions and compare their resulting inventories. *)
let undo image stock entry =
  let prior = update stock (Stock.reverse entry.movement) in
  match image, entry.rewritten with
  | None, _ | Some _, false -> Option.map (fun s -> image, s) prior
  | Some (snap : Current.t), true ->
    let change : string Stock.movement =
      { at_revision = snap.revision; dated = entry.movement.dated
      ; gains = ordinary_ids snap.change.added; losses = ordinary_ids snap.change.removed
      ; touches = [] }
    in
    match prior, update stock (Stock.reverse change) with
    | Some s, Some expected when agrees s expected -> Some (None, s)
    | Some _, (None | Some _) | None, _ -> None
;;

let add_point entry count points =
  if entry.movement.dated then (entry.at, count) :: points else points
;;

(* The snapshot or linked successor certifies the last point. Retain
   it even when a contradictory opening count invalidates the prefix. *)
let backward t image closing =
  let rec walk image ((ids, n) as stock) points = function
    | [] ->
      if t.zero && not (Ids.is_empty ids) then
        match t.newest with [] -> [] | last :: _ -> add_point last (snd closing) []
      else points
    | entry :: rest ->
      let points = add_point entry n points in
      match undo image stock entry with
      | None -> points
      | Some (remaining, previous) -> walk remaining previous points rest
  in
  walk image closing [] t.newest
;;

let rec forward stock points = function
  | [] -> List.rev points
  | entry :: rest ->
    match update stock entry.movement with
    | None -> []
    | Some ((_, n) as next) -> forward next (add_point entry n points) rest
;;

let replay t snap commit entry =
  let before = inventory snap in
  match Librarian_snapshot_replay.verified ~previous:snap commit, update before entry.movement with
  | Some (image, _), Some changed ->
    let stock = inventory image in
    let counts = Stock.counts entry.movement in
    (match Balance.Pending.confirm Int.max_int (snd before) counts (Some (snd stock)) with
     | Some _ when agrees changed stock -> backward t (Some image) stock
     | Some _ | None -> [])
  | None, _ | Some _, None -> []
;;

let points t ~snapshot ~successor =
  match t.last, t.newest with
  | (None | Some (Started _)), _ | Some (Committed _), [] -> []
  | Some (Committed c), last :: _ ->
    let file = snapshot () in
    match Hour.choose t.zero c.revision (observe c file), file with
    | From_zero, _ -> forward (Ids.empty, 0) [] (List.rev t.newest)
    | Uncertain, _ | (Snapshot | Apply_tail | Inspect_successor), None -> []
    | Snapshot, Some (snap, _) -> backward t (Some snap) (inventory snap)
    | Apply_tail, Some (snap, _) -> replay t snap c last
    | Inspect_successor, Some (snap, _) ->
      match successor () with
      | Some next when
          Projection.successor (c.seq, c.revision) (observe next file)
            (reset next.cause) (edge t.last next) ->
        (match undo (Some snap) (inventory snap) (row next) with
         | Some (_, previous) -> backward t None previous
         | None -> [])
      | Some _ | None -> []
;;
