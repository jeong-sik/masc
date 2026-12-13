module Log = Librarian_log
module Balance = Memory_balance_laws
module Hour = Balance.Hour
module Projection = Balance.Projection
module Recovery = Librarian_recovery_laws
module Current = Keeper_memory_os_current_types

type t =
  { last : Log.line option
  ; zero : bool
  ; newest : (float * Balance.change) list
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

let delta (c : Log.commit) : Balance.change =
  let effects = Librarian_effects.ordinary_projection c.effects in
  { revision = c.revision
  ; placed = Keeper_memory_time.displayable c.at
  ; added = List.length effects.added
  ; removed = List.length effects.removed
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
    { last = Some line; zero; newest = (c.at, delta c) :: prior }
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

let add_point at (row : Balance.change) count points =
  if row.placed then (at, count) :: points else points
;;

(* Keep the last independently known count when a removal or addition
   cannot be inverted. An undated change still changes the stock. *)
let rec backward count points = function
  | [] -> points
  | (at, row) :: rest ->
    let points = add_point at row count points in
    match Balance.before_count Int.max_int count row with
    | None -> points
    | Some prior -> backward prior points rest
;;

let rec forward count points = function
  | [] -> List.rev points
  | (at, row) :: rest ->
    match Projection.after_count Int.max_int count row with
    | None -> []
    | Some total -> forward total (add_point at row total points) rest
;;

let ordinary_count (image : Current.t) =
  List.fold_left
    (fun n fact -> if Keeper_memory_os_types.is_ordinary fact then n + 1 else n)
    0 image.facts
;;

let points t ~snapshot ~successor =
  match t.last, t.newest with
  | (None | Some (Started _)), _ | Some (Committed _), [] -> []
  | Some (Committed c), (_, row) :: _ ->
    let file = snapshot () in
    let from_tail = function None -> [] | Some n -> backward n [] t.newest in
    match Hour.choose t.zero c.revision (observe c file), file with
    | From_zero, _ -> forward 0 [] (List.rev t.newest)
    | Uncertain, _ | (Snapshot | Apply_tail | Inspect_successor), None -> []
    | Snapshot, Some (snap, _) -> backward (ordinary_count snap) [] t.newest
    | Apply_tail, Some (snap, _) ->
      let rebuilt =
        Librarian_snapshot_replay.verified ~previous:snap c
        |> Option.map (fun (image, _) -> ordinary_count image)
      in
      from_tail (Balance.Pending.confirm Int.max_int (ordinary_count snap) row rebuilt)
    | Inspect_successor, Some (snap, _) ->
      match successor () with
      | Some next when
          Projection.successor (c.seq, c.revision) (observe next file)
            (reset next.cause) (edge t.last next) ->
        from_tail (Balance.before_count Int.max_int (ordinary_count snap) (delta next))
      | Some _ | None -> []
;;
