module History = Librarian_history_window
module Change = Librarian_memory_change
module Row = Librarian_formation_row
module Types = Keeper_memory_os_types
module Ids = Set.Make (String)
module Window = Memory_balance_laws.Window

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
  c.seq > 0 && seq = c.seq - 1 && same_digest digest c.basis
  && (if unchanged then c.revision = revision
      else c.revision > 0 && c.revision - 1 = revision)
  && (not unchanged || (List.is_empty c.added && List.is_empty c.removed))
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

(* Undo the exact ordinary IDs as well as checking the counts. A duplicate
   withdrawal or an addition absent from stock cannot support a balance. *)
let undo ids (c : Row.commit) =
  let remove ids fact =
    let* ids = ids in
    let key = Types.memory_id fact in
    let* () = require (Types.is_ordinary fact && Ids.mem key ids) in
    Some (Ids.remove key ids)
  in
  let add ids (key, _) =
    let* ids = ids in
    let* () = require (Types.is_ordinary_memory_id key && not (Ids.mem key ids)) in
    Some (Ids.add key ids)
  in
  List.fold_left add (List.fold_left remove ids c.added) c.removed
;;

let fact_ids facts =
  List.fold_left (fun ids f -> Ids.add (Types.memory_id f) ids) Ids.empty facts
;;

(* The snapshot's change is relative to the last rewrite, even when
   later commits only move the reader. Reobserving a fact may change its
   payload: its ID is then in both snapshot lists with no stock change. *)
let changed (c : Row.commit) = not (same_digest c.basis c.after)

let agrees_with_change (snapshot : Keeper_memory_os_current.t) newest =
  match List.find_opt changed newest with
  | None -> true
  | Some c ->
    let added = fact_ids c.added and removed = Ids.of_list (List.map fst c.removed) in
    let gained = fact_ids snapshot.change.added and lost = fact_ids snapshot.change.removed in
    Ids.equal (Ids.diff added removed) (Ids.diff gained lost)
    && Ids.equal (Ids.diff removed added) (Ids.diff lost gained)
;;

(* A current snapshot independently names the immediately preceding stock
   through its change. Crossing more rewrites needs the hash at the cut.
   An imported start is never presumed empty. A retained initial fact
   offers a candidate only, which the historical hash must confirm. *)
let check_boundary ~current ~starts_empty ~prefix ~opening ~newest ~coordinates ~ticks ~last_seq ~result =
  let subsequent = List.filter (fun (c : Row.commit) -> c.seq > last_seq && changed c) newest in
  let* initial_ids = match starts_empty, prefix with
    | true, Some earlier ->
      let* start = List.fold_left undo (Some opening) earlier in
      let* () = require (Ids.is_empty start) in
      Some start
    | false, Some earlier -> List.fold_left undo (Some opening) earlier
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
      let delta : Memory_balance_laws.change =
        { revision = c.revision; placed = c.at > 0. && Keeper_memory_time.valid c.at
        ; added = List.length c.added; removed = List.length c.removed }
      in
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
    let* () = require (agrees_with_change current newest) in
    let ids = fact_ids current.facts in
    let* () = require (Ids.cardinal ids = state.count) in
    let* opening = List.fold_left undo (Some ids) newest in
    let* (last_entry : Window.entry), _ = uncons selected in
    let* () = check_boundary ~current:current.facts ~starts_empty ~prefix ~opening ~newest
        ~coordinates:history.changes ~ticks:diff.ticks ~last_seq:last_entry.number ~result in
    Some result
;;
