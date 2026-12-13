module History = Librarian_history_window
module Change = Librarian_memory_change
module Row = Librarian_formation_row
module Types = Keeper_memory_os_types
module Ids = Set.Make (String)
module Window = Memory_balance_laws.Window
module Hour = Memory_balance_laws.Hour
module Stock = Memory_balance_laws.Stock

let ( let* ) = Option.bind
let require condition = if condition then Some () else None

(* Neither an omitted prefix nor an out-of-window change may have
   happened after the selected window started. The detailed coordinates
   are retained even when out-of-window fact bodies have been released. *)
let at_cut range (history : History.t) (first : Change.t) boundary entries =
  let before at revision = match range with
    | History.Time (lo, _) -> Keeper_memory_time.valid at && at < lo
    | Revisions (lo, _) -> revision >= 0 && revision < lo
  in
  let* seq = match history.folded, boundary with
    | None, Row.Started _ -> Some 0
    | Some f, Row.Committed p
      when f.through_seq = p.seq && p.at <= f.max_at && p.revision <= f.max_revision
           && before f.max_at f.max_revision -> Some p.seq
    | (None | Some _), (Row.Started _ | Row.Committed _) -> None
  in
  let rec align seq changes rows =
    match changes, rows with
    | [], [] -> true
    | (c : Change.t) :: cs, Row.Committed x :: xs ->
      c.seq > 0 && c.seq - 1 = seq && c.seq = x.seq
      && c.revision = x.revision && Float.equal c.at x.at
      && (c.seq >= first.seq || before c.at c.revision)
      && align c.seq cs xs
    | ([] | _ :: _), ([] | (Row.Started _ | Row.Committed _) :: _) -> false
  in
  let* () = require (align seq history.changes entries) in
  let rec drop previous prefix = function
    | (Row.Committed x :: _) as suffix when x.seq = first.seq -> Some (previous, prefix, suffix)
    | (Row.Committed x as row) :: tail ->
      let prefix = match x.action with
        | Adopt -> None
        | Direct | Skip | Read _ | Make_room _ | Synthesize _ | Checkpoint ->
          Option.map (fun earlier -> x :: earlier) prefix
      in
      drop row prefix tail
    | [] | Row.Started _ :: _ -> None
  in
  drop boundary (Some []) entries
;;

let same_digest (a : Row.Digest.digest) (b : Row.Digest.digest) =
  String.equal (a :> string) (b :> string)
;;

let follows (previous : Row.t) (c : Row.commit) =
  let seq, revision, digest = match previous with
    | Started s -> 0, s.revision, s.snapshot
    | Committed p -> p.seq, p.revision, p.after
  in
  let unchanged = same_digest c.basis c.after in
  let edge : Hour.edge =
    { serial = c.seq; version = c.revision; base_matches = same_digest digest c.basis; unchanged }
  in
  Hour.follows seq revision edge
  && (not unchanged ||
      (List.is_empty c.added && List.is_empty c.removed && List.is_empty c.touched))
  && match c.action with
     | Adopt -> false
     | Skip | Checkpoint -> unchanged
     | Direct | Read _ | Make_room _ | Synthesize _ -> true
;;

let same_tick (tick : Change.t) (c : Row.commit) =
  tick.seq = c.seq && tick.revision = c.revision && Float.equal tick.at c.at
  && List.equal (fun a b -> String.equal (Types.memory_id a) (Types.memory_id b))
       tick.added c.added
  && List.equal String.equal (List.map (fun (a, _) -> Types.memory_id a) tick.removed)
       (List.map fst c.removed)
;;

let movement (c : Row.commit) : string Stock.movement =
  { at_revision = c.revision
  ; dated = c.at > 0. && Keeper_memory_time.valid c.at
  ; gains = List.map Types.memory_id c.added
  ; touches = c.touched
  ; losses = List.map fst c.removed
  }
;;

let rewind ids rows =
  let undo stock (c : Row.commit) =
    let* current = stock in
    let* () = require (List.for_all Types.is_ordinary c.added
                      && List.for_all Types.is_ordinary_memory_id c.touched
                      && List.for_all (fun (id, _) -> Types.is_ordinary_memory_id id) c.removed) in
    Stock.update Ids.mem Ids.remove Ids.add Int.max_int current (Stock.reverse (movement c))
  in
  List.fold_left undo (Some (ids, Ids.cardinal ids)) rows |> Option.map fst
;;

let fact_ids facts =
  List.fold_left (fun ids f -> Ids.add (Types.memory_id f) ids) Ids.empty facts
;;

(* The snapshot's change is relative to the last rewrite, even when
   later commits only move the reader. Reobserving a fact may change its
   payload: its ID is then in both snapshot lists with no stock change. *)
let changed (c : Row.commit) = not (same_digest c.basis c.after)

(* Selecting a narrow window does not change which rewrite produced the
   current image. Search the retained chain, including the folded boundary.
   A checkpoint or a repeated adoption leaves that evidence intact. A
   different adopted image has its own clock and starts a new history. *)
let agrees_with_change (snapshot : Keeper_memory_os_current.t) sha rows =
  let points_here revision digest =
    revision = snapshot.revision && String.equal (digest : Row.Digest.digest :> string) sha
  in
  let rec last = function
    | [] -> true
    | Row.Started start :: _ -> points_here start.revision start.snapshot
    | Row.Committed c :: rest ->
      points_here c.revision c.after &&
      if not (changed c) then
        List.is_empty c.added && List.is_empty c.removed && List.is_empty c.touched && last rest
      else
        match c.action with
        | Adopt -> true
        | Skip | Checkpoint -> false
        | Direct | Read _ | Make_room _ | Synthesize _ ->
          Float.equal snapshot.updated_at c.at && Librarian_snapshot_change.agrees snapshot (movement c)
  in
  last (List.rev rows)
;;

(* A current snapshot independently names the immediately preceding stock
   through its change. Crossing more rewrites needs the hash at the cut.
   An imported start is never presumed empty. A retained initial fact
   offers a candidate only, which the historical hash must confirm. *)
let check_boundary ~current ~starts_empty ~prefix ~opening ~newest ~coordinates ~ticks ~last_seq ~result =
  let subsequent = List.filter (fun (c : Row.commit) -> c.seq > last_seq && changed c) newest in
  let* initial_ids = match starts_empty, prefix with
    | true, Some earlier ->
      let* start = rewind opening earlier in
      let* () = require (Ids.is_empty start) in
      Some start
    | false, Some earlier -> rewind opening earlier
    | _, None -> Some opening
  in
  let prior = Option.value ~default:[] prefix in
  let initial = lazy (
    let facts = List.filter (fun f -> Ids.mem (Types.memory_id f) initial_ids) current in
    let* () = require (List.length facts = Ids.cardinal initial_ids) in
    Some facts)
  in
  (* Archived starts lack the original clock and turn-log identifier.
     Recovered IDs left over before a series of edits need a second
     source: the digest of the first rewrite must include those facts. *)
  let* () = match List.filter changed newest with
    | _ :: _ :: _ when not (Ids.is_empty initial_ids) ->
      let* initial = Lazy.force initial in
      let* rewrite = List.find_opt changed (List.rev_append prior (List.rev newest)) in
      let* detail = List.find_opt (fun (t : Change.t) -> t.seq = rewrite.seq) coordinates in
      let expected = List.length initial - List.length rewrite.removed + List.length rewrite.added in
      require (Librarian_history_snapshot.matches ~initial ~earlier:[] ~rewrite ~detail ~expected)
    | _ -> Some ()
  in
  match subsequent with
  | [] | [_] -> Some ()
  | _ :: _ :: _ ->
    let* initial = Lazy.force initial in
    let rec verify = function
      | [] -> None
      | (c : Row.commit) :: rest when c.seq > last_seq || not (changed c) -> verify rest
      | rewrite :: earlier ->
        let* detail = List.find_opt (fun (t : Change.t) -> t.seq = rewrite.seq) ticks in
        let earlier = List.rev_append prior (List.rev earlier) in
        require (Librarian_history_snapshot.matches ~initial ~earlier ~rewrite ~detail
                   ~expected:result)
    in
    verify newest
;;

let uncons = function [] -> None | x :: xs -> Some (x, xs)

let keeper ~snapshot ~range ~history ~(diff : Librarian_history_diff.t) ~formation =
  let* (snapshot, sha) = snapshot in
  let* first, _ = uncons diff.ticks in
  let* {History.rows; starts_empty} = formation in
  let* boundary, entries = uncons rows in
  let* previous, prefix, rest = at_cut range history first boundary entries in
  let rec scan previous last_at ticks selected future newest = function
    | [] ->
      let* () = require (List.is_empty ticks) in
      Some (previous, selected, future, newest)
    | Row.Started _ :: _ -> None
    | (Row.Committed c as row) :: rest ->
      let* () = require (c.revision >= 0 && c.at >= last_at) in
      let delta = Stock.counts (movement c) in
      let entry : Window.entry = { number = c.seq; linked = follows previous c; delta } in
      if History.includes range ~at:c.at ~revision:(Some c.revision) then
        match ticks with
        | tick :: tail when List.is_empty future && same_tick tick c ->
          scan row c.at tail (entry :: selected) future (c :: newest) rest
        | [] | _ :: _ -> None
      else
        let* () = require (match range with
          | Time (_, hi) -> c.at > hi
          | Revisions (_, hi) -> c.revision > hi)
        in
        scan row c.at ticks selected (entry :: future) (c :: newest) rest
  in
  let* last, selected, future, newest = scan previous 0. diff.ticks [] [] [] rest in
  match last with
  | Row.Started _ -> None
  | Committed tail ->
    let current : Keeper_memory_os_current.t = snapshot in
    let anchored = String.equal (tail.after :> string) sha && tail.revision = current.revision in
    let complete = not history.input_limited && history.unreadable = 0
      && history.conflicting = 0 && history.unsequenced_count = 0 && List.is_empty diff.gaps
      && not (diff.snapshot_ahead || diff.snapshot_behind || diff.events_limited)
      && diff.unsequenced_in_range = 0 in
    let state : Window.state =
      { head = tail.seq; ceiling = current.revision; count = List.length current.facts } in
    let* result = Window.end_total Int.max_int anchored complete state future selected in
    let* () = require (agrees_with_change current sha rows) in
    let ids = fact_ids current.facts in
    let* () = require (Ids.cardinal ids = state.count) in
    let* opening = rewind ids newest in
    let* (last_entry : Window.entry), _ = uncons selected in
    let* () = check_boundary ~current:current.facts ~starts_empty ~prefix ~opening ~newest
        ~coordinates:history.changes ~ticks:diff.ticks ~last_seq:last_entry.number ~result in
    Some result
;;
