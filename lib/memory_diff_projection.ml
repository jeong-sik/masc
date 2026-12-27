module Cur = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module Events = Keeper_memory_os_events

type diff_scope =
  | Scope_world
  | Scope_keeper of string

type diff_window =
  | Window_24h
  | Window_7d
  | Window_30d

type diff_range =
  | Range_window of diff_window
  | Range_revs of
      { from_rev : int
      ; to_rev : int option
      }

type retrieval_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never

let retrieval_heat_to_string = function
  | Heat_hot -> "hot"
  | Heat_warm -> "warm"
  | Heat_cold -> "cold"
  | Heat_never -> "never_retrieved"
;;

let window_seconds = function
  | Window_24h -> Masc_time_constants.day
  | Window_7d -> 7.0 *. Masc_time_constants.day
  | Window_30d -> 30.0 *. Masc_time_constants.day
;;

let window_to_string = function
  | Window_24h -> "24h"
  | Window_7d -> "7d"
  | Window_30d -> "30d"
;;

let window_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "24h" -> Some Window_24h
  | "7d" -> Some Window_7d
  | "30d" -> Some Window_30d
  | _ -> None
;;

let classify_retrieval_heat ~now ~retrieved_count ~last_retrieved_at =
  if retrieved_count <= 0
  then Heat_never
  else (
    let age_sec =
      match last_retrieved_at with
      | Some ts -> Float.max 0.0 (now -. ts)
      | None -> Float.infinity
    in
    if Float.compare age_sec Masc_time_constants.day <= 0 || retrieved_count >= 5
    then Heat_hot
    else if Float.compare age_sec (7.0 *. Masc_time_constants.day) <= 0
            || retrieved_count >= 2
    then Heat_warm
    else Heat_cold)
;;

let parse_diff_query ~scope ~keeper ~window ~from_rev ~to_rev =
  let open Result.Syntax in
  let* parsed_scope =
    match String_util.option_trim scope, String_util.option_trim keeper with
    | None, None -> Error ("scope", "scope parameter is required (world or keeper name)")
    | Some "world", None -> Ok Scope_world
    | Some "world", Some _ ->
      Error ("keeper", "keeper parameter is not valid when scope=world")
    | Some "keeper", Some k ->
      if Keeper_config.validate_name k
      then Ok (Scope_keeper k)
      else Error ("keeper", Printf.sprintf "invalid keeper name %S" k)
    | Some "keeper", None ->
      Error ("keeper", "keeper parameter is required when scope=keeper")
    | Some raw, None ->
      if Keeper_config.validate_name raw
      then Ok (Scope_keeper raw)
      else Error ("scope", Printf.sprintf "invalid scope %S" raw)
    | Some _, Some _ ->
      Error ("scope", "use either scope=<keeper> or scope=keeper&keeper=<keeper>")
    | None, Some k ->
      if Keeper_config.validate_name k
      then Ok (Scope_keeper k)
      else Error ("keeper", Printf.sprintf "invalid keeper name %S" k)
  in
  let* parsed_range =
    match String_util.option_trim window, String_util.option_trim from_rev, String_util.option_trim to_rev with
    | None, None, None -> Ok (Range_window Window_24h)
    | Some w, None, None ->
      (match window_of_string w with
       | Some win -> Ok (Range_window win)
       | None ->
         Error
           ("window", Printf.sprintf "invalid window %S; expected 24h, 7d, or 30d" w))
    | Some _, (Some _ | None), Some _ | Some _, Some _, None ->
      Error ("window", "cannot combine window with from_rev/to_rev")
    | None, None, Some _ ->
      Error ("from_rev", "from_rev is required when to_rev is specified")
    | None, Some raw_from, raw_to_opt ->
      (match int_of_string_opt raw_from with
       | None -> Error ("from_rev", "from_rev must be a non-negative integer")
       | Some from_v when from_v < 0 ->
         Error ("from_rev", "from_rev must be a non-negative integer")
       | Some from_v ->
         (match raw_to_opt with
          | None -> Ok (Range_revs { from_rev = from_v; to_rev = None })
          | Some raw_to ->
            (match int_of_string_opt raw_to with
             | None -> Error ("to_rev", "to_rev must be a non-negative integer")
             | Some to_v when to_v < from_v ->
               Error ("to_rev", "to_rev must be greater than or equal to from_rev")
             | Some to_v -> Ok (Range_revs { from_rev = from_v; to_rev = Some to_v }))))
  in
  Ok (parsed_scope, parsed_range)
;;

let rfc3339_of_unix ts =
  match Ptime.of_float_s ts with
  | Some p -> Ptime.to_rfc3339 ~tz_offset_s:0 p
  | None -> ""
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
    | Shared_edge _ | Shared_index | Shared_digest -> Auxiliary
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
              | Shared_edge _ | Shared_index | Shared_digest -> true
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
    let current =
      List.fold_left
        (fun n (fact : T.world_fact) ->
           if T.is_active_lifecycle fact.lifecycle
              && not (T.is_private_scope fact.scope || Ids.mem fact.fact_id hidden)
           then n + 1
           else n)
        0
        snapshot.facts
    in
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

let world_balance_counts = World_balance.counts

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

let keeper_balance = Keeper_balance.keeper

(* ------------------------------------------------------------------------- *)
(* Retrieval heat + shared File_version_cache                                *)
(* ------------------------------------------------------------------------- *)

type retrieval_heat_summary =
  | Heat_complete of
      { hot : int
      ; warm : int
      ; cold : int
      ; never_retrieved : int
      ; total_events : int
      ; unreadable_event_lines : int
      }
  | Heat_incomplete of
      { inventory_unavailable : bool
      ; failed_event_sources : int
      ; failed_snapshots : int
      ; unreadable_event_lines : int
      }

let retrieval_heat_summary_to_json = function
  | Heat_complete { hot; warm; cold; never_retrieved; total_events; unreadable_event_lines } ->
    `Assoc
      [ "status", `String "complete"
      ; "hot", `Int hot
      ; "warm", `Int warm
      ; "cold", `Int cold
      ; "never_retrieved", `Int never_retrieved
      ; "total_events", `Int total_events
      ; "unreadable_event_lines", `Int unreadable_event_lines
      ]
  | Heat_incomplete
      { inventory_unavailable
      ; failed_event_sources
      ; failed_snapshots
      ; unreadable_event_lines
      } ->
    `Assoc
      [ "status", `String "incomplete"
      ; "inventory_unavailable", `Bool inventory_unavailable
      ; "failed_event_sources", `Int failed_event_sources
      ; "failed_snapshots", `Int failed_snapshots
      ; "unreadable_event_lines", `Int unreadable_event_lines
      ]
;;

type heat_stats =
  { retrieved_count : int
  ; last_retrieved_at : float option
  ; heat : retrieval_heat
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

let lookup_event_heat ~now table memory_id =
  let retrieved_count, last_retrieved_at =
    match Hashtbl.find_opt table.by_memory_id memory_id with
    | None -> 0, None
    | Some (count, last) -> count, Some last
  in
  let heat = classify_retrieval_heat ~now ~retrieved_count ~last_retrieved_at in
  { retrieved_count; last_retrieved_at; heat }
;;

type heat_tally =
  { hot : int
  ; warm : int
  ; cold : int
  ; never : int
  }

let empty_heat_tally = { hot = 0; warm = 0; cold = 0; never = 0 }

let count_heat ~now table tally memory_id =
  match (lookup_event_heat ~now table memory_id).heat with
  | Heat_hot -> { tally with hot = tally.hot + 1 }
  | Heat_warm -> { tally with warm = tally.warm + 1 }
  | Heat_cold -> { tally with cold = tally.cold + 1 }
  | Heat_never -> { tally with never = tally.never + 1 }
;;

type event_heat =
  | Complete_events of event_heat_table
  | Unreadable_rows of int
  | Unavailable_event_source

let event_heat_of_read = function
  | Ok ({ unreadable_events = 0; _ } as table) -> Complete_events table
  | Ok { unreadable_events; _ } -> Unreadable_rows unreadable_events
  | Error _ -> Unavailable_event_source
;;

(* Shared across REST and GraphQL so warm fleet heat reads reuse the same
   decoded tables and fact-ID sets per Keeper. *)
let fleet_event_tables : event_heat_table File_version_cache.t = File_version_cache.create ()
let fleet_current_ids : string list File_version_cache.t = File_version_cache.create ()

let load_fleet_projection cache path ~decode =
  match Unix.access path [ Unix.R_OK ] with
  | () -> File_version_cache.load cache path ~decode
  | exception Unix.Unix_error _ -> decode ()
;;

let fleet_event_table ~keepers_dir ~keeper_id =
  let path = Events.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let decode () =
    match read_event_heat_table ~keepers_dir ~keeper_id () with
    | Ok (table, Events.Complete_rows) -> Ok table
    | Ok (table, Events.Unterminated_row) -> Error (`Uncached table)
    | Error error -> Error (`Read_failed error)
  in
  match load_fleet_projection fleet_event_tables path ~decode with
  | Ok table | Error (`Uncached table) -> event_heat_of_read (Ok table)
  | Error (`Read_failed _) -> Unavailable_event_source
;;

let fleet_retrieval_heat ~now ~reads_keeper ~keepers_dir =
  match Cur.list_keeper_ids_with_suffix ~keepers_dir ~suffix:Cur.suffix with
  | Error _ ->
    Heat_incomplete
      { inventory_unavailable = true
      ; failed_event_sources = 0
      ; failed_snapshots = 0
      ; unreadable_event_lines = 0
      }
  | Ok keeper_ids ->
    let tally = ref empty_heat_tally in
    let total_events = ref 0 in
    let unreadable_event_lines = ref 0 in
    let failed_event_sources = ref 0 in
    let failed_snapshots = ref 0 in
    List.iter
      (fun keeper_id ->
         let heat = fleet_event_table ~keepers_dir ~keeper_id in
         let current_path = Cur.path_for_keepers_dir ~keepers_dir ~keeper_id in
         let current_ids =
           load_fleet_projection fleet_current_ids current_path ~decode:(fun () ->
             Cur.read_for_keepers_dir ~keepers_dir ~keeper_id
             |> Result.map (function
                  | None -> []
                  | Some (snap : Cur.t) -> List.map Types.memory_id snap.facts))
         in
         (match current_ids with
          | Ok _ -> ()
          | Error _ -> incr failed_snapshots);
         match heat with
         | Complete_events table ->
           total_events := !total_events + table.total_events;
           (match current_ids with
            | Ok ids -> tally := List.fold_left (count_heat ~now table) !tally ids
            | Error _ -> ())
         | Unreadable_rows count ->
           unreadable_event_lines := !unreadable_event_lines + count
         | Unavailable_event_source -> incr failed_event_sources)
      (List.filter reads_keeper keeper_ids);
    if !failed_event_sources = 0 && !failed_snapshots = 0 && !unreadable_event_lines = 0
    then
      Heat_complete
        { hot = !tally.hot
        ; warm = !tally.warm
        ; cold = !tally.cold
        ; never_retrieved = !tally.never
        ; total_events = !total_events
        ; unreadable_event_lines = 0
        }
    else
      Heat_incomplete
        { inventory_unavailable = false
        ; failed_event_sources = !failed_event_sources
        ; failed_snapshots = !failed_snapshots
        ; unreadable_event_lines = !unreadable_event_lines
        }
;;

(* ------------------------------------------------------------------------- *)
(* Typed diff projection                                                     *)
(* ------------------------------------------------------------------------- *)

type diff_range_view =
  { window : diff_window option
  ; end_total : int option
  ; from_rev : int option
  ; to_rev : int option
  ; from_unix : float option
  ; to_unix : float option
  }

type world_diff_op =
  | World_op_added
  | World_op_updated
  | World_op_retracted
  | World_op_edge_added
  | World_op_index_upserted
  | World_op_digest_committed

type world_replacement_endpoint =
  { fact_id : string
  ; claim : string
  }

type world_replacement =
  { predecessor : world_replacement_endpoint
  ; successor : world_replacement_endpoint
  }

type world_revision =
  { rev : int
  ; batch_id : string
  ; fact_id : string
  ; recorded_at : string
  ; op : world_diff_op
  ; replacement : world_replacement option
  }

type world_change_entry =
  { seq : int
  ; fact_id : string
  ; claim_id : string
  ; summary : string
  ; recorded_at : string
  ; claim_text : string
  ; before_text : string option
  ; author_keeper : string
  ; ts : float option
  ; batch_id : string
  ; payload_json : string
  ; current_revision : int
  ; current_lifecycle : string
  }

type world_updated_entry =
  { seq : int
  ; fact_id : string
  ; claim_id : string
  ; summary : string
  ; recorded_at : string
  ; claim_text : string
  ; before_text : string option
  ; author_keeper : string
  ; ts : float option
  ; after_json : string
  ; current_revision : int
  ; current_lifecycle : string
  }

type world_diff_counts =
  { total_claims_now : int
  ; added : int
  ; updated : int
  ; retracted : int
  ; incomplete_batches : int
  ; aborted_batches : int
  }

type world_diff_history =
  { edge_changes : int
  ; index_updates : int
  ; digest_commits : int
  ; missing_evidence : int
  ; retained_from_seq : int option
  }

type world_diff =
  { source : string
  ; observed_rev : int
  ; range : diff_range_view
  ; counts : world_diff_counts
  ; history : world_diff_history
  ; retrieval_heat : retrieval_heat_summary
  ; revisions : world_revision list
  ; added : world_change_entry list
  ; updated : world_updated_entry list
  ; retracted : world_change_entry list
  ; unparseable_timestamps : int
  }

type keeper_limit_cause =
  | Cause_live_rows
  | Cause_live_bytes
  | Cause_archive_rows
  | Cause_archive_bytes
  | Cause_result_rows
  | Cause_result_bytes

type keeper_folded_history =
  { through_seq : int
  ; min_revision : int
  ; max_revision : int
  ; min_at : float
  ; max_at : float
  }

type keeper_sequence_gap =
  { first : int
  ; last : int
  }

type keeper_coverage_status =
  | Coverage_complete
  | Coverage_partial

type keeper_diff_coverage =
  { status : keeper_coverage_status
  ; folded_detail : keeper_folded_history option
  ; retention_applies : bool
  ; input_limited : bool
  ; output_limited : bool
  ; limit_causes : keeper_limit_cause list
  ; row_limit : int
  ; byte_limit : int
  ; conflicting_sequences : int
  ; unsequenced_in_window : int
  ; unplaced_in_revision_range : int
  ; missing_sequences : keeper_sequence_gap list
  ; snapshot_ahead : bool
  ; snapshot_behind : bool
  ; unreadable_lines : int
  ; unresolved_successors : int
  }

type keeper_diff_counts =
  { total_facts_now : int
  ; added : int
  ; updated : int
  ; retracted : int
  ; invalidated : int
  ; journal_failures_in_window : int
  ; journal_quarantines_in_window : int
  ; undecodable_journal_lines : int
  }

type keeper_diff_fact =
  { memory_id : string
  ; category : string
  ; origin : string
  ; text : string
  ; first_seen_unix : float
  ; last_seen_unix : float
  ; retrieval_count : int option
  ; last_retrieved_at_unix : float option
  ; heat : retrieval_heat option
  }

type keeper_diff_added =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; added_at_rev : int option
  ; fact : keeper_diff_fact
  }

type keeper_diff_updated =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; relation : Librarian_history_diff.relation
  ; at_rev : int option
  ; before : keeper_diff_fact
  ; after : keeper_diff_fact
  ; after_source : Librarian_history_diff.body_source
  }

type keeper_diff_retracted =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; memory_id : string
  ; category : string
  ; text : string
  ; removed_at_rev : int option
  ; removed_by : string option
  ; drop_reason : string option
  }

type keeper_diff_invalidated =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; memory_id : string
  ; text : string
  ; at_rev : int option
  ; missing_premise_ids : string list
  }

type keeper_diff_unresolved =
  { order : int
  ; seq : int option
  ; at_unix : float
  ; before_id : string
  ; after_id : string
  ; relation : Librarian_history_diff.relation
  ; at_rev : int option
  }

type keeper_diff_revision =
  { seq : int
  ; rev : int
  ; at_unix : float
  ; source : string
  ; added : int
  ; removed : int
  ; invalidated : int
  }

type keeper_diff =
  { keeper : string
  ; range : diff_range_view
  ; coverage : keeper_diff_coverage
  ; counts : keeper_diff_counts
  ; retrieval_heat : retrieval_heat_summary
  ; revisions : keeper_diff_revision list
  ; added : keeper_diff_added list
  ; updated : keeper_diff_updated list
  ; retracted : keeper_diff_retracted list
  ; invalidated : keeper_diff_invalidated list
  ; unresolved_links : keeper_diff_unresolved list
  ; writer_status : Keeper_memory_writer_health.keeper_writer
  }

type diff_result =
  | World_diff of world_diff
  | Keeper_diff of keeper_diff

let make_keeper_fact ~heat_lookup (fact : Types.fact) : keeper_diff_fact =
  let id = Types.memory_id fact in
  let retrieval_count, last_retrieved_at_unix, heat =
    match heat_lookup id with
    | Some hs -> Some hs.retrieved_count, hs.last_retrieved_at, Some hs.heat
    | None -> None, None, None
  in
  { memory_id = id
  ; category = Types.category_to_string fact.category
  ; origin = Types.origin_kind_to_string fact.origin.kind
  ; text = fact.claim
  ; first_seen_unix = fact.first_seen
  ; last_seen_unix = fact.last_seen
  ; retrieval_count
  ; last_retrieved_at_unix
  ; heat
  }
;;

let fact_diff_entry_json (f : keeper_diff_fact) =
  [ "memory_id", `String f.memory_id
  ; "category", `String f.category
  ; "origin", `String f.origin
  ; "text", `String f.text
  ; "first_seen_unix", `Float f.first_seen_unix
  ; "last_seen_unix", `Float f.last_seen_unix
  ; "retrieval_count", Json_encode.int_opt f.retrieval_count
  ; "last_retrieved_at_unix", Json_encode.float_opt f.last_retrieved_at_unix
  ; ( "heat"
    , match f.heat with
      | Some h -> `String (retrieval_heat_to_string h)
      | None -> `Null )
  ]
;;

let relation_to_string = function
  | Librarian_history_diff.Revision -> "revision"
  | Librarian_history_diff.Program_revision -> "program_revision"
  | Librarian_history_diff.Program_absorption -> "program_absorption"
;;

let body_source_to_string = function
  | Librarian_history_diff.Same_commit -> "same_commit"
  | Librarian_history_diff.Held_before -> "held_before"
  | Librarian_history_diff.Current_snapshot -> "current_snapshot"
  | Librarian_history_diff.Archived_fact -> "archived_fact"
;;

type keeper_row_action =
  | Push_added of keeper_diff_added * Yojson.Safe.t
  | Push_updated of keeper_diff_updated * Yojson.Safe.t
  | Push_retracted of keeper_diff_retracted * Yojson.Safe.t
  | Push_invalidated of keeper_diff_invalidated * Yojson.Safe.t
  | Push_unresolved of keeper_diff_unresolved * Yojson.Safe.t

let read_keeper_diff ~now ~config ~keeper_id ~range =
  let module Diff = Librarian_history_diff in
  let binding = Keeper_memory_writers.binding ~base_path:config.Workspace.base_path in
  let keepers_dir = binding.keepers_dir in
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  match Cur.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id with
  | Error detail -> Error ("snapshot read failed: " ^ detail)
  | Ok captured ->
    let snapshot = Option.map fst captured in
    let current = Option.fold ~none:[] ~some:(fun (s : Cur.t) -> s.facts) snapshot in
    let revision = Option.fold ~none:0 ~some:(fun (s : Cur.t) -> s.revision) snapshot in
    let filter, window, lo_time, hi_time, from_rev =
      match range with
      | Range_window w ->
        let lo = now -. window_seconds w in
        Diff.Time (lo, now), Some w, Some lo, Some now, None
      | Range_revs { from_rev; to_rev } ->
        ( Diff.Revisions (from_rev, Option.value ~default:max_int to_rev)
        , None
        , None
        , None
        , Some from_rev )
    in
    let max_bytes =
      Keeper_memory_os_render.hard_backstop_bytes
        ~maximum_bytes:(Env_config.KeeperMemoryOs.facts_max_bytes ())
    in
    let history_res =
      let open Result.Syntax in
      let* history, formation =
        Librarian_history_window.read_with_formation
          ~current:snapshot ~range:filter ~max_bytes log_path
      in
      let diff = Diff.project_window ~range:filter ~current ~revision history in
      let captured_with_digest =
        Option.map
          (fun (s, digest) ->
             s, (digest () : Agent_core.Checkpoint_objects.digest :> string))
          captured
      in
      let end_total =
        keeper_balance ~snapshot:captured_with_digest ~range:filter ~history ~diff ~formation
      in
      Ok (history, diff, end_total)
    in
    (match history_res with
     | Error error ->
       Error ("memory history read failed: " ^ Private_jsonl_scan.error_to_string error)
     | Ok (history, diff, end_total) ->
       let to_rev =
         match range with
         | Range_window _ -> None
         | Range_revs { to_rev = Some rev; _ } -> Some rev
         | Range_revs { to_rev = None; _ } ->
           Some
             (List.fold_left
                (fun hi (c : Librarian_memory_change.t) -> max hi c.revision)
                revision
                history.changes)
       in
       let visible = Hashtbl.create 64 in
       let remember fact = Hashtbl.replace visible (Types.memory_id fact) () in
       List.iter remember current;
       List.iter
         (function
           | _, Diff.Added f -> remember f
           | _, Diff.Updated { before; after; _ } ->
             remember before;
             remember after
           | _, (Diff.Removed _ | Diff.Successor_unavailable _) -> ())
         diff.events;
       let heat =
         read_event_heat_table ~wanted:(Hashtbl.mem visible) ~keepers_dir ~keeper_id ()
         |> Result.map fst
         |> event_heat_of_read
       in
       let heat_lookup id =
         match heat with
         | Complete_events table -> Some (lookup_event_heat ~now table id)
         | Unreadable_rows _ | Unavailable_event_source -> None
       in
       let int_opt = Json_encode.int_opt in
       let added = ref []
       and updated = ref []
       and retracted = ref []
       and invalidated = ref []
       and unresolved = ref [] in
       let rows_left = ref Librarian_archive.max_detailed_rows
       and bytes_left = ref max_bytes in
       let output_rows = ref diff.events_limited
       and output_bytes = ref false in
       let admit_jsons jsons =
         let count = List.length jsons in
         if count > !rows_left
         then (
           output_rows := true;
           false)
         else (
           let bytes =
             List.fold_left
               (fun n row -> n + String.length (Yojson.Safe.to_string row) + 1)
               0
               jsons
           in
           if bytes > !bytes_left
           then (
             output_bytes := true;
             false)
           else (
             bytes_left := !bytes_left - bytes;
             rows_left := !rows_left - count;
             true))
       in
       let ordered = List.mapi (fun order event -> order, event) diff.events in
       List.iter
         (fun (order, ((p : Diff.position), event)) ->
            let base_json fields =
              `Assoc
                (("order", `Int order)
                 :: ("seq", int_opt p.seq)
                 :: ("at_unix", `Float p.at)
                 :: fields)
            in
            let actions =
              match event with
              | Diff.Added f ->
                let fact = make_keeper_fact ~heat_lookup f in
                let entry : keeper_diff_added =
                  { order; seq = p.seq; at_unix = p.at; added_at_rev = p.revision; fact }
                in
                let row =
                  base_json
                    (("added_at_rev", int_opt p.revision) :: fact_diff_entry_json fact)
                in
                [ Push_added (entry, row) ]
              | Diff.Updated { before; after; relation = r; body_source } ->
                let bf = make_keeper_fact ~heat_lookup before in
                let af = make_keeper_fact ~heat_lookup after in
                let entry : keeper_diff_updated =
                  { order
                  ; seq = p.seq
                  ; at_unix = p.at
                  ; relation = r
                  ; at_rev = p.revision
                  ; before = bf
                  ; after = af
                  ; after_source = body_source
                  }
                in
                let row =
                  base_json
                    [ "relation", `String (relation_to_string r)
                    ; "at_rev", int_opt p.revision
                    ; "before", `Assoc (fact_diff_entry_json bf)
                    ; "after", `Assoc (fact_diff_entry_json af)
                    ; "after_source", `String (body_source_to_string body_source)
                    ]
                in
                [ Push_updated (entry, row) ]
              | Diff.Successor_unavailable { before; successor_id; relation = r } ->
                let entry : keeper_diff_unresolved =
                  { order
                  ; seq = p.seq
                  ; at_unix = p.at
                  ; before_id = Types.memory_id before
                  ; after_id = successor_id
                  ; relation = r
                  ; at_rev = p.revision
                  }
                in
                let row =
                  base_json
                    [ "before_id", `String entry.before_id
                    ; "after_id", `String entry.after_id
                    ; "relation", `String (relation_to_string r)
                    ; "at_rev", int_opt p.revision
                    ]
                in
                [ Push_unresolved (entry, row) ]
              | Diff.Removed { fact; reason; missing } ->
                let removed_by =
                  Option.map
                    (fun (s : Cur.source) -> Cur.source_kind_to_string s.kind)
                    p.source
                in
                let ret_entry : keeper_diff_retracted =
                  { order
                  ; seq = p.seq
                  ; at_unix = p.at
                  ; memory_id = Types.memory_id fact
                  ; category = Types.category_to_string fact.category
                  ; text = fact.claim
                  ; removed_at_rev = p.revision
                  ; removed_by
                  ; drop_reason = reason
                  }
                in
                let ret_row =
                  base_json
                    [ "memory_id", `String ret_entry.memory_id
                    ; "category", `String ret_entry.category
                    ; "text", `String ret_entry.text
                    ; "removed_at_rev", int_opt p.revision
                    ; "removed_by", Json_encode.string_opt removed_by
                    ; "drop_reason", Json_encode.string_opt reason
                    ]
                in
                let inv_actions =
                  match missing with
                  | None -> []
                  | Some ids ->
                    let inv_entry : keeper_diff_invalidated =
                      { order
                      ; seq = p.seq
                      ; at_unix = p.at
                      ; memory_id = Types.memory_id fact
                      ; text = fact.claim
                      ; at_rev = p.revision
                      ; missing_premise_ids = ids
                      }
                    in
                    let inv_row =
                      base_json
                        [ "memory_id", `String inv_entry.memory_id
                        ; "text", `String inv_entry.text
                        ; "at_rev", int_opt p.revision
                        ; "missing_premise_ids", `List (List.map (fun s -> `String s) ids)
                        ]
                    in
                    [ Push_invalidated (inv_entry, inv_row) ]
                in
                Push_retracted (ret_entry, ret_row) :: inv_actions
            in
            let jsons =
              List.map
                (function
                  | Push_added (_, j)
                  | Push_updated (_, j)
                  | Push_retracted (_, j)
                  | Push_invalidated (_, j)
                  | Push_unresolved (_, j) -> j)
                actions
            in
            if admit_jsons jsons
            then
              List.iter
                (function
                  | Push_added (e, _) -> added := e :: !added
                  | Push_updated (e, _) -> updated := e :: !updated
                  | Push_retracted (e, _) -> retracted := e :: !retracted
                  | Push_invalidated (e, _) -> invalidated := e :: !invalidated
                  | Push_unresolved (e, _) -> unresolved := e :: !unresolved)
                actions)
         (List.rev ordered);
       let ticks =
         List.fold_left
           (fun ticks (c : Librarian_memory_change.t) ->
              let inv_count =
                List.fold_left
                  (fun n (_, what) ->
                     match what with
                     | Librarian_effects.Support_lost _ -> n + 1
                     | Dropped _ | Molted _ | Merged_into _ | Revised_into _
                     | Superseded_by _ | Retracted _ -> n)
                  0
                  c.removed
              in
              let source_str = Cur.source_kind_to_string c.source.kind in
              let added_len = List.length c.added in
              let removed_len = List.length c.removed in
              let row =
                `Assoc
                  [ "seq", `Int c.seq
                  ; "rev", `Int c.revision
                  ; "at_unix", `Float c.at
                  ; "source", `String source_str
                  ; "added", `Int added_len
                  ; "removed", `Int removed_len
                  ; "invalidated", `Int inv_count
                  ]
              in
              if admit_jsons [ row ]
              then
                { seq = c.seq
                ; rev = c.revision
                ; at_unix = c.at
                ; source = source_str
                ; added = added_len
                ; removed = removed_len
                ; invalidated = inv_count
                }
                :: ticks
              else ticks)
           []
           (List.rev diff.ticks)
       in
       let retrieval_heat =
         match heat with
         | Complete_events table ->
           let tally =
             List.fold_left
               (fun acc fact -> count_heat ~now table acc (Types.memory_id fact))
               empty_heat_tally
               current
           in
           Heat_complete
             { hot = tally.hot
             ; warm = tally.warm
             ; cold = tally.cold
             ; never_retrieved = tally.never
             ; total_events = table.total_events
             ; unreadable_event_lines = 0
             }
         | Unreadable_rows unreadable_event_lines ->
           Heat_incomplete
             { inventory_unavailable = false
             ; failed_event_sources = 0
             ; failed_snapshots = 0
             ; unreadable_event_lines
             }
         | Unavailable_event_source ->
           Heat_incomplete
             { inventory_unavailable = false
             ; failed_event_sources = 1
             ; failed_snapshots = 0
             ; unreadable_event_lines = 0
             }
       in
       let first_rev = function
         | [] -> None
         | (c : Librarian_memory_change.t) :: _ -> Some c.revision
       in
       let unplaced =
         match filter, history.changes with
         | Diff.Time _, _ -> 0
         | Revisions (lo, _), _
           when Option.fold
                  ~none:false
                  ~some:(fun (f : Librarian_archive.folded) -> lo > f.max_revision)
                  history.folded -> 0
         | Revisions (lo, _), (first : Librarian_memory_change.t) :: _
           when lo > first.revision -> 0
         | Revisions _, _ -> history.unsequenced_count
       in
       let beyond_snapshot =
         match range with
         | Range_revs { to_rev = Some upper; _ } -> upper > revision
         | Range_revs { to_rev = None; _ } | Range_window _ -> false
       in
       let retention_applies =
         Option.fold
           ~none:false
           ~some:(Librarian_history_window.intersects filter)
           history.folded
       in
       let folded_detail =
         Option.map
           (fun (f : Librarian_archive.folded) ->
              { through_seq = f.through_seq
              ; min_revision = f.min_revision
              ; max_revision = f.max_revision
              ; min_at = f.min_at
              ; max_at = f.max_at
              })
           history.folded
       in
       let partial =
         history.input_limited
         || !output_rows
         || !output_bytes
         || retention_applies
         || history.conflicting > 0
         || history.unreadable > 0
         || diff.gaps <> []
         || diff.snapshot_ahead
         || diff.snapshot_behind
         || unplaced > 0
         || diff.unsequenced_in_range > 0
         || !unresolved <> []
       in
       let limit_causes =
         List.filter_map
           (fun (hit, cause) -> if hit then Some cause else None)
           [ history.live_cut.by_rows, Cause_live_rows
           ; history.live_cut.by_bytes, Cause_live_bytes
           ; history.archive_cut.by_rows, Cause_archive_rows
           ; history.archive_cut.by_bytes, Cause_archive_bytes
           ; !output_rows, Cause_result_rows
           ; !output_bytes, Cause_result_bytes
           ]
       in
       let writer_status =
         Keeper_memory_writer_health.keeper_writer ~config binding keeper_id
       in
       Ok
         (Keeper_diff
            { keeper = keeper_id
            ; range =
                { window
                ; end_total = if partial || beyond_snapshot then None else end_total
                ; from_rev =
                    (match from_rev with
                     | Some _ -> from_rev
                     | None -> first_rev diff.ticks)
                ; to_rev =
                    (match to_rev with
                     | Some _ -> to_rev
                     | None -> first_rev (List.rev diff.ticks))
                ; from_unix = lo_time
                ; to_unix = hi_time
                }
            ; coverage =
                { status = if partial then Coverage_partial else Coverage_complete
                ; folded_detail
                ; retention_applies
                ; input_limited = history.input_limited
                ; output_limited = !output_rows || !output_bytes
                ; limit_causes
                ; row_limit = Librarian_archive.max_detailed_rows
                ; byte_limit = max_bytes
                ; conflicting_sequences = history.conflicting
                ; unsequenced_in_window = diff.unsequenced_in_range
                ; unplaced_in_revision_range = unplaced
                ; missing_sequences =
                    List.map
                      (fun (g : Diff.gap) -> { first = g.first_seq; last = g.last_seq })
                      diff.gaps
                ; snapshot_ahead = diff.snapshot_ahead
                ; snapshot_behind = diff.snapshot_behind
                ; unreadable_lines = history.unreadable
                ; unresolved_successors = List.length !unresolved
                }
            ; counts =
                { total_facts_now = List.length current
                ; added = List.length !added
                ; updated = List.length !updated
                ; retracted = List.length !retracted
                ; invalidated = List.length !invalidated
                ; journal_failures_in_window = 0
                ; journal_quarantines_in_window = 0
                ; undecodable_journal_lines =
                    Librarian_history_window.undecodable_rows history
                }
            ; retrieval_heat
            ; revisions = ticks
            ; added = !added
            ; updated = !updated
            ; retracted = !retracted
            ; invalidated = !invalidated
            ; unresolved_links = !unresolved
            ; writer_status
            }))
;;

let read_world_diff_from_mvcc_db ~now ~reads_keeper ~base_path ~keepers_dir ~range =
  let module Changes = World_memory_changes in
  let reads_fact = World_memory_types.fact_readable ~reads_keeper in
  match Changes.read_balance_snapshot ~reads_keeper ~base_path with
  | Error err -> Error ("world memory history unavailable: " ^ World_memory_db.error_to_string err)
  | Ok ({ changes; retained_from_seq; observed_rev; _ } as history) ->
    let from_unix_opt, to_unix_opt, from_rev_opt, to_rev_opt, window_opt, filter =
      match range with
      | Range_window window ->
        let from_unix = now -. window_seconds window in
        ( Some from_unix
        , Some now
        , None
        , None
        , Some window
        , Librarian_history_window.Time (from_unix, now) )
      | Range_revs { from_rev; to_rev } ->
        let upper = Option.value to_rev ~default:observed_rev in
        ( None
        , None
        , Some from_rev
        , Some upper
        , None
        , Librarian_history_window.Revisions (from_rev, upper) )
    in
    let in_range (event : World_memory_types.change_event) =
      Librarian_history_window.includes filter ~at:event.recorded_at ~revision:(Some event.seq)
    in
    let active_public_count, end_total =
      world_balance_counts ~reads_fact ~range:filter history
    in
    let undated = ref 0 in
    let added : world_change_entry list ref = ref [] in
    let updated : world_updated_entry list ref = ref [] in
    let retracted : world_change_entry list ref = ref [] in
    let revisions : world_revision list ref = ref [] in
    let edges = ref 0 in
    let index_updates = ref 0 in
    let digest_commits = ref 0 in
    let missing_evidence = ref 0 in
    let emit_revision ?replacement (event : World_memory_types.change_event) ~op =
      if Option.is_none (Ptime.of_float_s event.recorded_at) then incr undated;
      let rep =
        Option.map
          (fun ({ predecessor_fact_id
                ; predecessor_claim
                ; successor_fact_id
                ; successor_claim
                } : Changes.public_replacement) ->
             { predecessor =
                 { fact_id = predecessor_fact_id; claim = predecessor_claim }
             ; successor =
                 { fact_id = successor_fact_id; claim = successor_claim }
             })
          replacement
      in
      revisions :=
        { rev = event.seq
        ; batch_id = World_memory_types.change_event_kind_to_string event.kind
        ; fact_id = event.target_id
        ; recorded_at = rfc3339_of_unix event.recorded_at
        ; op
        ; replacement = rep
        }
        :: !revisions
    in
    let emit_change_entry destination (event : World_memory_types.change_event)
          ~(current : World_memory_types.fact_version) ~previous ~op =
      let payload_json =
        Yojson.Safe.to_string (World_memory_types.change_event_to_json event)
      in
      let entry : world_change_entry =
        { seq = event.seq
        ; fact_id = event.target_id
        ; claim_id = event.target_id
        ; summary = event.summary
        ; recorded_at = rfc3339_of_unix event.recorded_at
        ; claim_text = current.version_text
        ; before_text = Option.map (fun (v : World_memory_types.fact_version) -> v.version_text) previous
        ; author_keeper = event.actor
        ; ts = if Float.is_finite event.recorded_at then Some event.recorded_at else None
        ; batch_id = World_memory_types.change_event_kind_to_string event.kind
        ; payload_json
        ; current_revision = current.version_revision
        ; current_lifecycle =
            World_memory_types.lifecycle_to_string current.version_lifecycle
        }
      in
      destination := entry :: !destination;
      emit_revision event ~op
    in
    let emit_updated_entry (event : World_memory_types.change_event)
          ~(current : World_memory_types.fact_version) ~previous =
      let after_json =
        Yojson.Safe.to_string (World_memory_types.change_event_to_json event)
      in
      let entry : world_updated_entry =
        { seq = event.seq
        ; fact_id = event.target_id
        ; claim_id = event.target_id
        ; summary = event.summary
        ; recorded_at = rfc3339_of_unix event.recorded_at
        ; claim_text = current.version_text
        ; before_text = Option.map (fun (v : World_memory_types.fact_version) -> v.version_text) previous
        ; author_keeper = event.actor
        ; ts = if Float.is_finite event.recorded_at then Some event.recorded_at else None
        ; after_json
        ; current_revision = current.version_revision
        ; current_lifecycle =
            World_memory_types.lifecycle_to_string current.version_lifecycle
        }
      in
      updated := entry :: !updated;
      emit_revision event ~op:World_op_updated
    in
    List.iter
      (fun (event, kind) ->
         if in_range event
         then
           match kind with
           | Changes.Claim_added current ->
             emit_change_entry added event ~current ~previous:None ~op:World_op_added
           | Changes.Claim_updated { previous; current } ->
             emit_updated_entry event ~current ~previous
           | Changes.Claim_retracted { previous; current } ->
             emit_change_entry retracted event ~current ~previous ~op:World_op_retracted
           | Changes.Shared_edge replacement ->
             incr edges;
             emit_revision ?replacement event ~op:World_op_edge_added
           | Changes.Shared_index ->
             incr index_updates;
             emit_revision event ~op:World_op_index_upserted
           | Changes.Shared_digest ->
             incr digest_commits;
             emit_revision event ~op:World_op_digest_committed
           | Changes.Private_change -> ()
           | Changes.Missing_change_evidence -> incr missing_evidence)
      changes;
    let added_list = List.rev !added in
    let updated_list = List.rev !updated in
    let retracted_list = List.rev !retracted in
    Ok
      (World_diff
         { source = "world_memory_db"
         ; observed_rev
         ; range =
             { window = window_opt
             ; end_total
             ; from_rev = from_rev_opt
             ; to_rev = Some (Option.value to_rev_opt ~default:observed_rev)
             ; from_unix = from_unix_opt
             ; to_unix = to_unix_opt
             }
         ; counts =
             { total_claims_now = active_public_count
             ; added = List.length added_list
             ; updated = List.length updated_list
             ; retracted = List.length retracted_list
             ; incomplete_batches = 0
             ; aborted_batches = 0
             }
         ; history =
             { edge_changes = !edges
             ; index_updates = !index_updates
             ; digest_commits = !digest_commits
             ; missing_evidence = !missing_evidence
             ; retained_from_seq
             }
         ; retrieval_heat = fleet_retrieval_heat ~now ~reads_keeper ~keepers_dir
         ; revisions = List.rev !revisions
         ; added = added_list
         ; updated = updated_list
         ; retracted = retracted_list
         ; unparseable_timestamps = !undated
         })
;;

let read_world_diff ~now ~reads_keeper ~config ~range =
  let base_path = config.Workspace.base_path in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path).keepers_dir in
  match World_memory_db.presence ~base_path with
  | Present | Absent ->
    read_world_diff_from_mvcc_db ~now ~reads_keeper ~base_path ~keepers_dir ~range
  | Unreadable detail ->
    Error
      ("world memory db unavailable: "
       ^ World_memory_db.error_to_string (Db_unavailable detail))
;;

let read_diff ?(now = Time_compat.now ()) ~reads_keeper ~config ~scope ~range () =
  match scope with
  | Scope_world -> read_world_diff ~now ~reads_keeper ~config ~range
  | Scope_keeper keeper_id -> read_keeper_diff ~now ~config ~keeper_id ~range
;;
