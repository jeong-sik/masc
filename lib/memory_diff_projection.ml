module Cur = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module Events = Keeper_memory_os_events

type diff_window =
  | Window_24h
  | Window_7d
  | Window_30d
[@@deriving enumerate]

type diff_range =
  | Range_window of diff_window
  | Range_revs of
      { from_rev : int
      ; to_rev : int option
      }

let window_seconds = function
  | Window_24h -> Masc_time_constants.day
  | Window_7d -> 7.0 *. Masc_time_constants.day
  | Window_30d -> 30.0 *. Masc_time_constants.day
;;

(* ------------------------------------------------------------------------- *)
(* World balance computation                                                 *)
(* ------------------------------------------------------------------------- *)

module World_balance = struct
  module T = World_memory_types
  module Changes = World_memory_changes
  module Range = Librarian_history_window
  module Public = Memory_balance_laws.World
  module Window = Memory_balance_laws.Window
  module Facts = Map.Make (String)
  module Ids = Set.Make (String)

  open Option.Syntax
  let require valid = if valid then Some () else None

  (* A fact this reader may not read is [Private] in every version, as a fact in
     a private scope is for everybody. *)
  let visibility ~hidden id (version : T.fact_version) : Public.visibility =
    if Ids.mem id hidden || T.is_private_scope version.version_scope then Private
    else if T.is_active_lifecycle version.version_lifecycle then Active
    else Retired
  ;;

  let operation : Changes.shared_change -> Public.operation = function
    | Claim_added _ -> Insert
    | Claim_retracted _ -> Retract
    | Claim_updated _ -> Update
    | Private_change -> Hidden
    | Shared_edge _ | Shared_index -> Auxiliary
    | Missing_change_evidence -> Unresolved
  ;;

  (* The reader's own first and last revisions bound what it may ask about. A
     range past them has no answer, or the answers would tell how far the log
     goes with the changes this reader does not get. *)
  let cut (range : Range.range) (history : Changes.balance_snapshot) =
    let* () =
      require
        (match range with
         | Revisions (lo, hi) ->
           let from_the_start = lo <= 1 in
           lo >= 0 && lo <= hi && hi <= history.observed_rev
           && (from_the_start
               || Option.exists (fun first -> lo >= first) history.retained_from_seq)
         | Time (lo, hi) -> Float.is_finite lo && Float.is_finite hi && lo <= hi)
    in
    let rec partition previous lower last_at selected future visible = function
      | [] ->
        let* first = lower in
        let* () = require (visible && previous = history.head) in
        Some (first, future, selected)
      | ((event, kind) as pair) :: rest ->
        let e : T.change_event = event in
        let before, after =
          match range with
          | Time (lo, hi) -> e.recorded_at < lo, e.recorded_at > hi
          | Revisions (lo, hi) -> e.seq < lo, e.seq > hi
        in
        let* () = require (e.seq > 0 && e.seq > previous) in
        let* () =
          require
            (match range with
             | Time _ ->
               e.seq - 1 = previous
               && e.recorded_at > 0.
               && Keeper_memory_time.valid e.recorded_at
             | Revisions _ -> true)
        in
        if before
        then
          let* () = require (Option.is_none lower) in
          partition e.seq None last_at selected future visible rest
        else
          let* () = require (e.recorded_at >= last_at) in
          let* () =
            require
              (match lower, range with
               | None, Revisions (lo, _) -> e.seq = max 1 lo
               | None, Time _ | Some _, _ -> true)
          in
          let lower = Some (Option.value ~default:e.seq lower) in
          if after
          then partition e.seq lower e.recorded_at selected (pair :: future) visible rest
          else
            let* () = require (List.is_empty future) in
            let visible =
              visible
              ||
              match (kind : Changes.shared_change) with
              | Private_change | Missing_change_evidence -> false
              | Claim_added _ | Claim_updated _ | Claim_retracted _
              | Shared_edge _ | Shared_index -> true
            in
            partition e.seq lower e.recorded_at (pair :: selected) [] visible rest
    in
    partition 0 None 0. [] [] false history.changes
  ;;

  type expected =
    { created : int
    ; latest : int option
    ; version : T.fact_version
    }

  let previous_version ~hidden facts (event : T.change_event) previous current =
    let id = event.target_id in
    let* expected = Facts.find_opt id facts in
    let* () =
      require
        (expected.version = current
         && Option.fold ~none:true ~some:(Int.equal event.seq) expected.latest)
    in
    match previous with
    | None ->
      let* () =
        require
          (event.kind = Fact_upserted
           && event.seq = expected.created
           && current.version_revision = 1)
      in
      Some (Facts.remove id facts, Public.Absent)
    | Some (version : T.fact_version) ->
      let* () =
        require
          (expected.created < event.seq
           && version.version_revision > 0
           && version.version_revision = current.version_revision - 1)
      in
      Some
        ( Facts.add id { expected with latest = None; version } facts
        , visibility ~hidden id version )
  ;;

  let step ~hidden facts ((event : T.change_event), kind) =
    let op = operation kind in
    let* facts, amount =
      match event.kind, event.evidence with
      | (Fact_upserted | Fact_lifecycle_changed), Some (Fact_written { previous; current }) ->
        let* facts, old = previous_version ~hidden facts event previous current in
        Some (facts, Public.contribution op old (visibility ~hidden event.target_id current))
      | (Edge_added | Index_upserted | Digest_committed), _ ->
        let op = if op = Hidden then Public.Auxiliary else op in
        Some (facts, Public.contribution op Absent Absent)
      | (Fact_upserted | Fact_lifecycle_changed), (None | Some (Edge_written _)) -> None
    in
    let* added, removed = amount in
    let placed = event.recorded_at > 0. && Keeper_memory_time.valid event.recorded_at in
    let row : Window.entry =
      { number = event.seq
      ; linked = true
      ; delta = { revision = event.seq; placed; added; removed }
      }
    in
    Some (facts, row)
  ;;

  let transitions ~hidden facts rows =
    let rec loop facts acc = function
      | [] -> Some (facts, List.rev acc)
      | pair :: rest ->
        let* facts, delta = step ~hidden facts pair in
        loop facts (delta :: acc) rest
    in
    loop facts [] rows
  ;;

  let counts ~reads_fact ~range (history : Changes.balance_snapshot) =
    let ({ inventory = snapshot; head; verified; _ } : Changes.balance_snapshot) = history in
    let hidden =
      List.fold_left
        (fun ids (fact : T.world_fact) ->
           if reads_fact fact then ids else Ids.add fact.fact_id ids)
        Ids.empty
        snapshot.facts
    in
    let current = List.length history.active_facts in
    let checked =
      let* () = require verified in
      let* first, future, selected = cut range history in
      let capture facts (fact : T.world_fact) =
        let* facts = facts in
        let* () =
          require
            (fact.created_seq > 0
             && fact.created_seq <= fact.updated_seq
             && fact.updated_seq <= head)
        in
        if fact.updated_seq < first
        then Some facts
        else (
          let entry =
            { created = fact.created_seq
            ; latest = Some fact.updated_seq
            ; version = T.fact_version fact
            }
          in
          Some (Facts.add fact.fact_id entry facts))
      in
      let* captured = List.fold_left capture (Some Facts.empty) snapshot.facts in
      let* at_end, newer = transitions ~hidden captured future in
      let* opening, inside = transitions ~hidden at_end selected in
      let anchored =
        Facts.for_all (fun _ f -> f.created < first && Option.is_none f.latest) opening
      in
      let state : Window.state = { head; ceiling = head; count = current } in
      Window.end_total Int.max_int anchored verified state newer inside
    in
    current, checked
  ;;
end

(* ------------------------------------------------------------------------- *)
(* Keeper balance computation                                                *)
(* ------------------------------------------------------------------------- *)

module Keeper_balance = struct
  module History = Librarian_history_window
  module Change = Librarian_memory_change
  module Row = Librarian_formation_row
  module Ids = Set.Make (String)
  module Window = Memory_balance_laws.Window
  module Hour = Memory_balance_laws.Hour
  module Stock = Memory_balance_laws.Stock

  open Option.Syntax
  let require condition = if condition then Some () else None

  let at_cut range (history : History.t) (first : Change.t) boundary entries =
    let before at revision =
      match range with
      | History.Time (lo, _) -> Keeper_memory_time.valid at && at < lo
      | Revisions (lo, _) -> revision >= 0 && revision < lo
    in
    let* seq =
      match history.folded, boundary with
      | None, Row.Started _ -> Some 0
      | Some f, Row.Committed p
        when f.through_seq = p.seq
             && p.at <= f.max_at
             && p.revision <= f.max_revision
             && before f.max_at f.max_revision -> Some p.seq
      | (None | Some _), (Row.Started _ | Row.Committed _) -> None
    in
    let rec align seq changes rows =
      match changes, rows with
      | [], [] -> true
      | (c : Change.t) :: cs, Row.Committed x :: xs ->
        c.seq > 0
        && c.seq - 1 = seq
        && c.seq = x.seq
        && c.revision = x.revision
        && Float.equal c.at x.at
        && (c.seq >= first.seq || before c.at c.revision)
        && align c.seq cs xs
      | ([] | _ :: _), ([] | (Row.Started _ | Row.Committed _) :: _) -> false
    in
    let* () = require (align seq history.changes entries) in
    let rec drop previous prefix = function
      | (Row.Committed x :: _) as suffix when x.seq = first.seq ->
        Some (previous, prefix, suffix)
      | (Row.Committed x as row) :: tail ->
        let prefix =
          match x.action with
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
    let seq, revision, digest =
      match previous with
      | Started s -> 0, s.revision, s.snapshot
      | Committed p -> p.seq, p.revision, p.after
    in
    let unchanged = same_digest c.basis c.after in
    let edge : Hour.edge =
      { serial = c.seq
      ; version = c.revision
      ; base_matches = same_digest digest c.basis
      ; unchanged
      }
    in
    Hour.follows seq revision edge
    && ((not unchanged)
        || (List.is_empty c.added && List.is_empty c.removed && List.is_empty c.touched))
    &&
    match c.action with
    | Adopt -> false
    | Skip | Checkpoint -> unchanged
    | Direct | Read _ | Make_room _ | Synthesize _ -> true
  ;;

  let same_tick (tick : Change.t) (c : Row.commit) =
    tick.seq = c.seq
    && tick.revision = c.revision
    && Float.equal tick.at c.at
    && List.equal
         (fun a b -> String.equal (Types.memory_id a) (Types.memory_id b))
         tick.added
         c.added
    && List.equal
         String.equal
         (List.map (fun (a, _) -> Types.memory_id a) tick.removed)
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
      let* () =
        require
          (List.for_all Types.is_ordinary c.added
           && List.for_all Types.is_ordinary_memory_id c.touched
           && List.for_all (fun (id, _) -> Types.is_ordinary_memory_id id) c.removed)
      in
      Stock.update Ids.mem Ids.remove Ids.add Int.max_int current (Stock.reverse (movement c))
    in
    List.fold_left undo (Some (ids, Ids.cardinal ids)) rows |> Option.map fst
  ;;

  let fact_ids facts =
    List.fold_left (fun ids f -> Ids.add (Types.memory_id f) ids) Ids.empty facts
  ;;

  let changed (c : Row.commit) = not (same_digest c.basis c.after)

  let agrees_with_change (snapshot : Keeper_memory_os_current.t) sha rows =
    let points_here revision digest =
      revision = snapshot.revision && String.equal (digest : Row.Digest.digest :> string) sha
    in
    let rec last = function
      | [] -> true
      | Row.Started start :: _ -> points_here start.revision start.snapshot
      | Row.Committed c :: rest ->
        points_here c.revision c.after
        &&
        if not (changed c)
        then
          List.is_empty c.added
          && List.is_empty c.removed
          && List.is_empty c.touched
          && last rest
        else (
          match c.action with
          | Adopt -> true
          | Skip | Checkpoint -> false
          | Direct | Read _ | Make_room _ | Synthesize _ ->
            Float.equal snapshot.updated_at c.at
            && Librarian_snapshot_change.agrees snapshot (movement c))
    in
    last (List.rev rows)
  ;;

  let check_boundary ~current ~starts_empty ~prefix ~opening ~newest ~coordinates ~ticks
      ~last_seq ~result =
    let subsequent =
      List.filter (fun (c : Row.commit) -> c.seq > last_seq && changed c) newest
    in
    let* initial_ids =
      match starts_empty, prefix with
      | true, Some earlier ->
        let* start = rewind opening earlier in
        let* () = require (Ids.is_empty start) in
        Some start
      | false, Some earlier -> rewind opening earlier
      | _, None -> Some opening
    in
    let prior = Option.value ~default:[] prefix in
    let initial_cache : Types.fact list option option ref = ref None in
    let compute_initial () =
      match !initial_cache with
      | Some cached -> cached
      | None ->
        let res =
          let facts = List.filter (fun f -> Ids.mem (Types.memory_id f) initial_ids) current in
          let* () = require (List.length facts = Ids.cardinal initial_ids) in
          Some facts
        in
        initial_cache := Some res;
        res
    in
    let* () =
      match List.filter changed newest with
      | _ :: _ :: _ when not (Ids.is_empty initial_ids) ->
        let* initial = compute_initial () in
        let* rewrite = List.find_opt changed (List.rev_append prior (List.rev newest)) in
        let* detail = List.find_opt (fun (t : Change.t) -> t.seq = rewrite.seq) coordinates in
        let expected =
          List.length initial - List.length rewrite.removed + List.length rewrite.added
        in
        require
          (Librarian_history_snapshot.matches ~initial ~earlier:[] ~rewrite ~detail ~expected)
      | _ -> Some ()
    in
    match subsequent with
    | [] | [ _ ] -> Some ()
    | _ :: _ :: _ ->
      let* initial = compute_initial () in
      let rec verify = function
        | [] -> None
        | (c : Row.commit) :: rest when c.seq > last_seq || not (changed c) -> verify rest
        | rewrite :: earlier ->
          let* detail = List.find_opt (fun (t : Change.t) -> t.seq = rewrite.seq) ticks in
          let earlier = List.rev_append prior (List.rev earlier) in
          require
            (Librarian_history_snapshot.matches ~initial ~earlier ~rewrite ~detail
               ~expected:result)
      in
      verify newest
  ;;

  let uncons = function
    | [] -> None
    | x :: xs -> Some (x, xs)
  ;;

  let keeper ~snapshot ~range ~history ~(diff : Librarian_history_diff.t) ~formation =
    let* snapshot, sha = snapshot in
    let* first, _ = uncons diff.ticks in
    let* { History.rows; starts_empty } = formation in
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
        let entry : Window.entry =
          { number = c.seq; linked = follows previous c; delta }
        in
        if History.includes range ~at:c.at ~revision:(Some c.revision)
        then
          match ticks with
          | tick :: tail when List.is_empty future && same_tick tick c ->
            scan row c.at tail (entry :: selected) future (c :: newest) rest
          | [] | _ :: _ -> None
        else
          let* () =
            require
              (match range with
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
      let anchored =
        String.equal (tail.after :> string) sha && tail.revision = current.revision
      in
      let complete =
        (not history.input_limited)
        && history.unreadable = 0
        && history.conflicting = 0
        && history.unsequenced_count = 0
        && List.is_empty diff.gaps
        && not (diff.snapshot_ahead || diff.snapshot_behind || diff.events_limited)
        && diff.unsequenced_in_range = 0
      in
      let state : Window.state =
        { head = tail.seq; ceiling = current.revision; count = List.length current.facts }
      in
      let* result = Window.end_total Int.max_int anchored complete state future selected in
      let* () = require (agrees_with_change current sha rows) in
      let ids = fact_ids current.facts in
      let* () = require (Ids.cardinal ids = state.count) in
      let* opening = rewind ids newest in
      let* (last_entry : Window.entry), _ = uncons selected in
      let* () =
        check_boundary ~current:current.facts ~starts_empty ~prefix ~opening ~newest
          ~coordinates:history.changes ~ticks:diff.ticks ~last_seq:last_entry.number ~result
      in
      Some result
  ;;
end

(* ------------------------------------------------------------------------- *)
(* Retrieval heat                                                            *)
(* ------------------------------------------------------------------------- *)

type retrieval_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never
[@@deriving enumerate]

type fact_retrieval =
  { count : int
  ; heat : retrieval_heat
  }

type heat_counts =
  { hot : int
  ; warm : int
  ; cold : int
  ; never_retrieved : int
  ; total_events : int
  }

type event_heat_table =
  { by_memory_id : (string, int * float) Hashtbl.t
  ; total_events : int
  ; unreadable_events : int
  }

let read_event_heat_table ?(wanted = fun _ -> true) ~keepers_dir ~keeper_id () =
  let by_memory_id = Hashtbl.create 64 in
  let record (total, unreadable) = function
    | Error _ -> total, unreadable + 1
    | Ok (ev : Events.event) ->
      if wanted ev.memory_id
      then (
        let count, last =
          Option.value
            ~default:(0, ev.recorded_at)
            (Hashtbl.find_opt by_memory_id ev.memory_id)
        in
        Hashtbl.replace by_memory_id ev.memory_id (count + 1, max last ev.recorded_at));
      total + 1, unreadable
  in
  Events.fold_with_tail ~keepers_dir ~keeper_id ~init:(0, 0) ~f:record
  |> Result.map (fun ((total_events, unreadable_events), tail) ->
       { by_memory_id; total_events; unreadable_events }, tail)
;;

(* A log with a row that could not be read cannot say how often a fact was
   retrieved. *)
let whole_table (table : event_heat_table) =
  if table.unreadable_events = 0
  then Ok table
  else
    Error
      (Printf.sprintf "%d rows of the retrieval log did not read" table.unreadable_events)
;;

(* The reader sees that the heat is not known, and the log says why. *)
let or_say_why ~keeper_id = function
  | Ok known -> Some known
  | Error detail ->
    Log.Keeper.warn ~keeper_name:keeper_id "retrieval heat left out: %s" detail;
    None
;;

let fact_retrieval ~now (table : event_heat_table) memory_id =
  match Hashtbl.find_opt table.by_memory_id memory_id with
  | None -> { count = 0; heat = Heat_never }
  | Some (count, last) ->
    let age_sec = Float.max 0.0 (now -. last) in
    let heat =
      if Float.compare age_sec Masc_time_constants.day <= 0 || count >= 5
      then Heat_hot
      else if Float.compare age_sec (7.0 *. Masc_time_constants.day) <= 0 || count >= 2
      then Heat_warm
      else Heat_cold
    in
    { count; heat }
;;

let no_heat = { hot = 0; warm = 0; cold = 0; never_retrieved = 0; total_events = 0 }

(* [counts] and the facts of one more Keeper, whose events [table] holds. *)
let count_heat ~now (table : event_heat_table) (counts : heat_counts) memory_ids =
  List.fold_left
    (fun (counts : heat_counts) memory_id ->
       match (fact_retrieval ~now table memory_id).heat with
       | Heat_hot -> { counts with hot = counts.hot + 1 }
       | Heat_warm -> { counts with warm = counts.warm + 1 }
       | Heat_cold -> { counts with cold = counts.cold + 1 }
       | Heat_never -> { counts with never_retrieved = counts.never_retrieved + 1 })
    { counts with total_events = counts.total_events + table.total_events }
    memory_ids
;;

(* Kept between reads, so that a warm read of the fleet decodes only the files
   that changed. *)
let fleet_event_tables : event_heat_table File_version_cache.t = File_version_cache.create ()
let fleet_current_ids : string list File_version_cache.t = File_version_cache.create ()

let load_fleet_projection cache path ~decode =
  match Unix.access path [ Unix.R_OK ] with
  | () -> File_version_cache.load cache path ~decode
  | exception Unix.Unix_error _ -> decode ()
;;

let fleet_event_table ~keepers_dir ~keeper_id =
  let path = Events.path_for_keepers_dir ~keepers_dir ~keeper_id in
  (* An [Error] is not kept. A log whose last row is still being written is read
     again. *)
  let decode () =
    match read_event_heat_table ~keepers_dir ~keeper_id () with
    | Ok (table, Events.Complete_rows) -> Ok table
    | Ok (table, Events.Unterminated_row) -> Error (Ok table)
    | Error error -> Error (Error (Events.file_read_error_to_string error))
  in
  match load_fleet_projection fleet_event_tables path ~decode with
  | Ok table | Error (Ok table) -> whole_table table
  | Error (Error detail) -> Error detail
;;

let fleet_current_memory_ids ~keepers_dir ~keeper_id =
  load_fleet_projection
    fleet_current_ids
    (Cur.path_for_keepers_dir ~keepers_dir ~keeper_id)
    ~decode:(fun () ->
      Cur.read_for_keepers_dir ~keepers_dir ~keeper_id
      |> Result.map (function
           | None -> []
           | Some (snapshot : Cur.t) -> List.map Types.memory_id snapshot.facts))
;;

let fleet_retrieval_heat ~now ~reads_keeper ~keepers_dir =
  let add counts keeper_id =
    Option.bind counts (fun counts ->
      let open Result.Syntax in
      or_say_why ~keeper_id
        (let* table = fleet_event_table ~keepers_dir ~keeper_id in
         let+ memory_ids = fleet_current_memory_ids ~keepers_dir ~keeper_id in
         count_heat ~now table counts memory_ids))
  in
  match Cur.list_keeper_ids_with_suffix ~keepers_dir ~suffix:Cur.suffix with
  | Ok keeper_ids -> List.fold_left add (Some no_heat) (List.filter reads_keeper keeper_ids)
  | Error detail ->
    Log.Misc.warn "retrieval heat of every Keeper left out: %s" detail;
    None
;;

(* ------------------------------------------------------------------------- *)
(* What both diffs say of the range they cover                               *)
(* ------------------------------------------------------------------------- *)

type diff_range_view =
  { end_total : int option
  ; from_rev : int option
  ; to_rev : int option
  ; from_unix : float option
  ; to_unix : float option
  }

let window_bounds = function
  | Librarian_history_window.Time (from_unix, to_unix) -> Some from_unix, Some to_unix
  | Librarian_history_window.Revisions _ -> None, None
;;

(* ------------------------------------------------------------------------- *)
(* World Memory                                                              *)
(* ------------------------------------------------------------------------- *)

type claim_change_kind =
  | Added
  | Updated
  | Retracted
[@@deriving enumerate]

let claim_change_kind_name = function
  | Added -> "added"
  | Updated -> "updated"
  | Retracted -> "retracted"
;;

type world_current_ref =
  { current_id : string
  ; current_revision : int
  ; current_category : string
  }

type world_claim_change =
  { seq : int
  ; recorded_at : float option
  ; kind : claim_change_kind
  ; fact_id : string
  ; revision : int
  ; actor : string
  ; summary : string
  ; claim : string
  ; previous_claim : string option
  ; current_ref : world_current_ref option
  }

type world_added_edge =
  { seq : int
  ; recorded_at : float option
  ; from_fact_id : string
  ; relation : World_memory_changes.relation option
  ; current_ref : world_current_ref option
  }

type world_updated_index =
  { seq : int
  ; recorded_at : float option
  ; target_id : string
  }

type world_change =
  | World_claim of world_claim_change
  | World_edge of world_added_edge
  | World_index of world_updated_index

type world_diff =
  { store_state : World_memory_changes.store_state
  ; observed_rev : int
  ; range : diff_range_view
  ; total_claims_now : int
  ; retrieval_heat : unit -> heat_counts option
  ; missing_evidence : int
  ; retained_from_seq : int option
  ; changes : world_change list
  }

(* [None] for a change that may not be shown. *)
let project_change ~current_ref (event : World_memory_types.change_event)
      (change : World_memory_changes.shared_change) =
  let seq = event.seq in
  let recorded_at =
    Option.map (fun (_ : Ptime.t) -> event.recorded_at) (Ptime.of_float_s event.recorded_at)
  in
  let claim kind ~previous (current : World_memory_types.fact_version) =
    Some
      (World_claim
         { seq
         ; recorded_at
         ; kind
         ; fact_id = event.target_id
         ; current_ref = current_ref event.target_id
         ; revision = current.version_revision
         ; actor = event.actor
         ; summary = event.summary
         ; claim = current.version_text
         ; previous_claim =
             Option.map
               (fun (version : World_memory_types.fact_version) -> version.version_text)
               previous
         })
  in
  match change with
  | Claim_added current -> claim Added ~previous:None current
  | Claim_updated { previous; current } -> claim Updated ~previous current
  | Claim_retracted { previous; current } -> claim Retracted ~previous current
  | Shared_edge relation ->
    Some
      (World_edge
         { seq; recorded_at; from_fact_id = event.target_id; relation
         ; current_ref = current_ref event.target_id
         })
  | Shared_index -> Some (World_index { seq; recorded_at; target_id = event.target_id })
  | Private_change | Missing_change_evidence -> None
;;

let lacks_evidence : World_memory_changes.shared_change -> bool = function
  | Missing_change_evidence -> true
  | Claim_added _ | Claim_updated _ | Claim_retracted _
  | Shared_edge _ | Shared_index | Private_change -> false
;;

(* History and the active, readable references come from one reader's
   snapshot. The observer asks for the same projection as the chronology. *)
let selected_changes includes (history : World_memory_changes.balance_snapshot) =
  let references = Hashtbl.create (List.length history.active_facts) in
  List.iter (fun (fact : World_memory_types.world_fact) ->
    Hashtbl.replace references fact.fact_id
      { current_id = fact.fact_id
      ; current_revision = fact.revision
      ; current_category = Keeper_memory_os_types.category_to_string fact.category
      }) history.active_facts;
  let project = project_change ~current_ref:(Hashtbl.find_opt references) in
  let in_range = List.filter (fun (event, _) -> includes event) history.changes in
  let missing = List.length (List.filter (fun (_, change) -> lacks_evidence change) in_range) in
  List.filter_map (fun (event, change) -> project event change) in_range, missing
;;

let world_changes_by_seq ~selected history =
  fst (selected_changes (fun event -> selected event.seq) history)
;;

let world_changes filter =
  selected_changes (fun event ->
    Librarian_history_window.includes filter ~at:event.recorded_at ~revision:(Some event.seq))
;;

let world_changes_in_period ~from_unix ~to_unix =
  world_changes (Librarian_history_window.Time (from_unix, to_unix))
;;

let read_world ?(now = Time_compat.now ()) ~reads_keeper ~config ~range () =
  let module Changes = World_memory_changes in
  let open Result.Syntax in
  let base_path = config.Workspace.base_path in
  let* () =
    match World_memory_db.presence ~base_path with
    | Present | Absent -> Ok ()
    | Unreadable detail ->
      Error
        ("world memory db unavailable: " ^ World_memory_db.error_to_string (Db_unavailable detail))
  in
  let permitted = Workspace_memory_visibility.for_projection ~reads_keeper in
  let reads_fact = World_memory_types.fact_readable ~reads_keeper:permitted in
  let* ({ Changes.retained_from_seq; observed_rev; _ } as history) =
    Changes.read_balance_snapshot ~reads_keeper:permitted ~base_path
    |> Result.map_error (fun error ->
         "world memory history unavailable: " ^ World_memory_db.error_to_string error)
  in
  let filter, from_rev, to_rev =
    match range with
    | Range_window window ->
      Librarian_history_window.Time (now -. window_seconds window, now), None, observed_rev
    | Range_revs { from_rev; to_rev } ->
      let to_rev = Option.value to_rev ~default:observed_rev in
      Librarian_history_window.Revisions (from_rev, to_rev), Some from_rev, to_rev
  in
  let from_unix, to_unix = window_bounds filter in
  let changes, missing_evidence = world_changes filter history in
  let total_claims_now, end_total = World_balance.counts ~reads_fact ~range:filter history in
  Ok
    { store_state = history.store_state
    ; observed_rev
    ; range = { end_total; from_rev; to_rev = Some to_rev; from_unix; to_unix }
    ; total_claims_now
    ; retrieval_heat =
        (fun () ->
          fleet_retrieval_heat ~now ~reads_keeper
            ~keepers_dir:(Keeper_memory_writers.binding ~base_path).keepers_dir)
    ; missing_evidence
    ; retained_from_seq
    ; changes
    }
;;

(* ------------------------------------------------------------------------- *)
(* One Keeper's Memory                                                       *)
(* ------------------------------------------------------------------------- *)

type limit_cause =
  | Live_rows
  | Live_bytes
  | Archive_rows
  | Archive_bytes
  | Result_rows
  | Result_bytes
[@@deriving enumerate]

type partial_history =
  { folded_through_seq : int option
  ; limit_causes : limit_cause list
  ; archive_inconsistent : bool
  ; conflicting_sequences : int
  ; missing_sequences : Librarian_history_diff.gap list
  ; unreadable_lines : int
  ; unplaced_changes : int
  ; unresolved_successors : int
  ; snapshot_ahead : bool
  ; snapshot_behind : bool
  }

let nothing_missing =
  { folded_through_seq = None
  ; limit_causes = []
  ; archive_inconsistent = false
  ; conflicting_sequences = 0
  ; missing_sequences = []
  ; unreadable_lines = 0
  ; unplaced_changes = 0
  ; unresolved_successors = 0
  ; snapshot_ahead = false
  ; snapshot_behind = false
  }
;;

type keeper_fact =
  { memory_id : string
  ; category : string
  ; origin : Types.origin_kind
  ; claim : string
  ; first_seen : float
  ; retrieval : fact_retrieval option
  }

type keeper_updated_fact =
  { relation : Librarian_history_diff.relation
  ; at_rev : int option
  ; recorded_at : float
  ; before : keeper_fact
  ; after : keeper_fact
  ; after_source : Librarian_history_diff.body_source
  }

type keeper_retracted_fact =
  { memory_id : string
  ; category : string
  ; claim : string
  ; at_rev : int option
  ; recorded_at : float
  ; removed_by : Cur.source_kind option
  ; reason : string option
  ; missing_premise_ids : string list option
  }

type keeper_change =
  | Fact_added of keeper_fact
  | Fact_updated of keeper_updated_fact
  | Fact_retracted of keeper_retracted_fact

type keeper_revision =
  { rev : int
  ; recorded_at : float
  ; added : int
  ; removed : int
  }

type keeper_diff =
  { keeper : string
  ; range : diff_range_view
  ; total_facts_now : int
  ; retrieval_heat : heat_counts option
  ; partial_history : partial_history option
  ; revisions : keeper_revision list
  ; changes : keeper_change list
  ; writer_status : Keeper_memory_writer_health.keeper_writer
  }

let keeper_fact ~retrieval (fact : Types.fact) : keeper_fact =
  let memory_id = Types.memory_id fact in
  { memory_id
  ; category = Types.category_to_string fact.category
  ; origin = fact.origin.kind
  ; claim = fact.claim
  ; first_seen = fact.first_seen
  ; retrieval = retrieval memory_id
  }
;;

(* [None] for a fact whose successor is not known: only how many there are is
   told. *)
let keeper_change ~retrieval ((at : Librarian_history_diff.position), event) =
  match (event : Librarian_history_diff.event) with
  | Added fact -> Some (Fact_added (keeper_fact ~retrieval fact))
  | Updated { before; after; relation; body_source } ->
    Some
      (Fact_updated
         { relation
         ; at_rev = at.revision
         ; recorded_at = at.at
         ; before = keeper_fact ~retrieval before
         ; after = keeper_fact ~retrieval after
         ; after_source = body_source
         })
  | Removed { fact; reason; missing } ->
    Some
      (Fact_retracted
         { memory_id = Types.memory_id fact
         ; category = Types.category_to_string fact.category
         ; claim = fact.claim
         ; at_rev = at.revision
         ; recorded_at = at.at
         ; removed_by = Option.map (fun (source : Cur.source) -> source.kind) at.source
         ; reason
         ; missing_premise_ids = missing
         })
  | Successor_unavailable -> None
;;

let keeper_revision (commit : Librarian_memory_change.t) : keeper_revision =
  { rev = commit.revision
  ; recorded_at = commit.at
  ; added = List.length commit.added
  ; removed = List.length commit.removed
  }
;;

(* The texts of a change: the only part of it that can grow. *)
let change_bytes change =
  let fact_texts (fact : keeper_fact) = [ fact.memory_id; fact.claim ] in
  let texts =
    match change with
    | Fact_added fact -> fact_texts fact
    | Fact_updated { before; after; _ } -> fact_texts before @ fact_texts after
    | Fact_retracted { memory_id; claim; reason; missing_premise_ids; _ } ->
      memory_id :: claim
      :: (Option.to_list reason @ Option.value ~default:[] missing_premise_ids)
  in
  List.fold_left (fun bytes text -> bytes + String.length text) 0 texts
;;

let read_keeper ?(now = Time_compat.now ()) ~config ~keeper_id ~range () =
  let module Diff = Librarian_history_diff in
  let module History = Librarian_history_window in
  let open Result.Syntax in
  let binding = Keeper_memory_writers.binding ~base_path:config.Workspace.base_path in
  let keepers_dir = binding.keepers_dir in
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let* captured =
    Cur.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id
    |> Result.map_error (fun detail -> "snapshot read failed: " ^ detail)
  in
  let snapshot = Option.map fst captured in
  let current = Option.fold ~none:[] ~some:(fun (s : Cur.t) -> s.facts) snapshot in
  let revision = Option.fold ~none:0 ~some:(fun (s : Cur.t) -> s.revision) snapshot in
  let filter =
    match range with
    | Range_window window -> History.Time (now -. window_seconds window, now)
    | Range_revs { from_rev; to_rev } ->
      History.Revisions (from_rev, Option.value ~default:max_int to_rev)
  in
  let max_bytes =
    Keeper_memory_os_render.hard_backstop_bytes
      ~maximum_bytes:(Env_config.KeeperMemoryOs.facts_max_bytes ())
  in
  let* history, formation =
    History.read_with_formation ~current:snapshot ~range:filter ~max_bytes log_path
    |> Result.map_error (fun error ->
         "memory history read failed: " ^ Private_jsonl_scan.error_to_string error)
  in
  let diff = Diff.project_window ~range:filter ~current ~revision history in
  let end_total =
    let captured_with_digest =
      Option.map
        (fun (s, digest) ->
           s, (digest () : Agent_core.Checkpoint_objects.digest :> string))
        captured
    in
    Keeper_balance.keeper ~snapshot:captured_with_digest ~range:filter ~history ~diff
      ~formation
  in
  let current_ids = List.map Types.memory_id current in
  let visible = Hashtbl.create 64 in
  let remember memory_id = Hashtbl.replace visible memory_id () in
  List.iter remember current_ids;
  List.iter
    (function
      | _, Diff.Added fact -> remember (Types.memory_id fact)
      | _, Diff.Updated { before; after; _ } ->
        remember (Types.memory_id before);
        remember (Types.memory_id after)
      | _, (Diff.Removed _ | Diff.Successor_unavailable) -> ())
    diff.events;
  let events =
    or_say_why ~keeper_id
      (let* table, (Events.Complete_rows | Events.Unterminated_row) =
         read_event_heat_table ~wanted:(Hashtbl.mem visible) ~keepers_dir ~keeper_id ()
         |> Result.map_error Events.file_read_error_to_string
       in
       whole_table table)
  in
  let retrieval memory_id =
    Option.map (fun table -> fact_retrieval ~now table memory_id) events
  in
  let rows_left = ref Librarian_archive.max_detailed_rows
  and bytes_left = ref max_bytes
  and rows_cut = ref diff.events_limited
  and bytes_cut = ref false in
  let admit bytes =
    if !rows_left = 0
    then (
      rows_cut := true;
      false)
    else if bytes > !bytes_left
    then (
      bytes_cut := true;
      false)
    else (
      decr rows_left;
      bytes_left := !bytes_left - bytes;
      true)
  in
  (* Admits the newest first, so an answer that is cut keeps the latest, and
     returns them in the order they came. *)
  let admitted ~bytes rows =
    List.fold_left
      (fun kept row -> if admit (bytes row) then row :: kept else kept)
      []
      (List.rev rows)
  in
  let changes =
    admitted ~bytes:change_bytes (List.filter_map (keeper_change ~retrieval) diff.events)
  in
  let revisions = admitted ~bytes:(Fun.const 0) (List.map keeper_revision diff.ticks) in
  let limit_causes =
    List.filter_map
      (fun (hit, cause) -> if hit then Some cause else None)
      [ history.live_cut.by_rows, Live_rows
      ; history.live_cut.by_bytes, Live_bytes
      ; history.archive_cut.by_rows, Archive_rows
      ; history.archive_cut.by_bytes, Archive_bytes
      ; !rows_cut, Result_rows
      ; !bytes_cut, Result_bytes
      ]
  in
  let unplaced_changes =
    match filter, history.changes with
    | History.Time _, _ -> diff.unsequenced_in_range
    | History.Revisions (lo, _), _
      when Option.fold
             ~none:false
             ~some:(fun (f : Librarian_archive.folded) -> lo > f.max_revision)
             history.folded -> 0
    | History.Revisions (lo, _), (first : Librarian_memory_change.t) :: _
      when lo > first.revision -> 0
    | History.Revisions _, _ -> history.unsequenced_count
  in
  let partial_history =
    let history =
      { folded_through_seq =
          Option.bind history.folded (fun (f : Librarian_archive.folded) ->
            if History.intersects filter f then Some f.through_seq else None)
      ; limit_causes
      ; archive_inconsistent = history.archive_inconsistent
      ; conflicting_sequences = history.conflicting
      ; missing_sequences = diff.gaps
      ; unreadable_lines = history.unreadable
      ; unplaced_changes
      ; unresolved_successors =
          List.length
            (List.filter
               (function
                 | _, Diff.Successor_unavailable -> true
                 | _, (Diff.Added _ | Diff.Updated _ | Diff.Removed _) -> false)
               diff.events)
      ; snapshot_ahead = diff.snapshot_ahead
      ; snapshot_behind = diff.snapshot_behind
      }
    in
    if history = nothing_missing then None else Some history
  in
  let beyond_snapshot =
    match range with
    | Range_revs { to_rev = Some upper; _ } -> upper > revision
    | Range_revs { to_rev = None; _ } | Range_window _ -> false
  in
  let from_rev, to_rev =
    let first_rev = function
      | [] -> None
      | (commit : Librarian_memory_change.t) :: _ -> Some commit.revision
    in
    match range with
    | Range_window _ -> first_rev diff.ticks, first_rev (List.rev diff.ticks)
    | Range_revs { from_rev; to_rev = Some to_rev } -> Some from_rev, Some to_rev
    | Range_revs { from_rev; to_rev = None } ->
      ( Some from_rev
      , Some
          (List.fold_left
             (fun highest (commit : Librarian_memory_change.t) ->
                max highest commit.revision)
             revision
             history.changes) )
  in
  let from_unix, to_unix = window_bounds filter in
  Ok
    { keeper = keeper_id
    ; range =
        { end_total =
            (if Option.is_some partial_history || beyond_snapshot then None else end_total)
        ; from_rev
        ; to_rev
        ; from_unix
        ; to_unix
        }
    ; total_facts_now = List.length current
    ; retrieval_heat =
        Option.map (fun table -> count_heat ~now table no_heat current_ids) events
    ; partial_history
    ; revisions
    ; changes
    ; writer_status = Keeper_memory_writer_health.keeper_writer ~config binding keeper_id
    }
;;
