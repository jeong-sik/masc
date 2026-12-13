module Archive = Librarian_archive
module Change = Librarian_memory_change
module Types = Keeper_memory_os_types
module Ids = Set.Make (String)
module Seq_set = Set.Make (Int)
module Sequences = Map.Make (Int)

type range = Time of float * float | Revisions of int * int

let includes range ~at ~revision = match range with
  | Time (lo, hi) -> lo <= at && at <= hi
  | Revisions (lo, hi) -> Option.fold ~none:false ~some:(fun r -> lo <= r && r <= hi) revision

let intersects range (f : Archive.folded) = match range with
  | Time (lo, hi) -> lo <= f.max_at && f.min_at <= hi
  | Revisions (lo, hi) -> lo <= f.max_revision && f.min_revision <= hi

type cut = { by_rows : bool; by_bytes : bool }
let no_cut = { by_rows = false; by_bytes = false }
let is_cut c = c.by_rows || c.by_bytes

type sequence_suffix = From_sequence of int | Unknown_suffix

let source_suffix ~limited first_sequence =
  if not limited then From_sequence 1 else
    match first_sequence with Some seq -> From_sequence seq | None -> Unknown_suffix

let common_suffix a b = match a, b with
  | From_sequence live, From_sequence cold -> From_sequence (max live cold)
  | Unknown_suffix, _ | _, Unknown_suffix -> Unknown_suffix

type t =
  { unsequenced : Archive.left list
  ; changes : Change.t list
  ; folded : Archive.folded option
  ; unreadable : int
  ; conflicting : int
  ; unsequenced_count : int
  ; live_cut : cut
  ; archive_cut : cut
  ; details_limited : bool
  ; sequence_suffix : sequence_suffix
  ; input_limited : bool
  }

let add_counts a b = if a > max_int - b then max_int else a + b
let undecodable_rows t = add_counts t.unreadable t.conflicting

type observed_damage = { damage : Archive.damage; exact_identity : bool }

let unreadable_rows (published : Archive.coverage option) archived observed =
  match published with
  | None -> Hashtbl.length observed, false
  | Some coverage ->
    let visible_by_payload = Hashtbl.create 4 and unanchored_by_payload = Hashtbl.create 4 in
    let adjust table payload delta =
      let count = Option.value ~default:0 (Hashtbl.find_opt table payload) in
      Hashtbl.replace table payload (count + delta) in
    let visible_live = Hashtbl.fold (fun _ (d : Archive.damage) n ->
        match d.origin with
        | Live_log -> adjust visible_by_payload d.payload_digest 1; n + 1
        | Cold_archive | Cold_fragment -> n)
        archived 0 in
    let published_live = Option.fold ~none:0 ~some:(fun (s : Archive.live_damage) -> s.rows)
        coverage.live_damage in
    let hidden_live = max 0 (published_live - visible_live) in
    let distinct, addressable, unanchored = Hashtbl.fold
        (fun key { damage; exact_identity } (distinct, addressable, unanchored) ->
           if exact_identity && Hashtbl.mem archived key then (
             (match damage.origin with
              | Live_log -> adjust visible_by_payload damage.payload_digest (-1)
              | Cold_archive | Cold_fragment -> ());
             distinct, addressable, unanchored)
           else
             match damage.origin, coverage.live_damage with
             | Live_log, Some archived_live when damage.after_seq <= archived_live.max_after_seq ->
               if exact_identity then distinct, addressable + 1, unanchored
               else (
                 adjust unanchored_by_payload damage.payload_digest 1;
                 distinct, addressable, unanchored + 1)
             | (Live_log | Cold_archive | Cold_fragment), _ ->
               distinct + 1, addressable, unanchored)
        observed (0, 0, 0) in
    (* Reserve exact matches first. Addressable observations can only overlap
       unseen markers. Unanchored rows can use remaining visible markers with
       the same payload, or any remaining unseen marker. *)
    let hidden_overlap = min hidden_live addressable in
    let visible_overlap = Hashtbl.fold (fun payload count total ->
        let available = Option.value ~default:0 (Hashtbl.find_opt visible_by_payload payload) in
        total + min available count) unanchored_by_payload 0 in
    let unanchored_overlap = visible_overlap + min (unanchored - visible_overlap) (hidden_live - hidden_overlap) in
    let extras = distinct + addressable - hidden_overlap + unanchored - unanchored_overlap in
    add_counts (max coverage.unreadable_rows (Hashtbl.length archived)) extras,
    hidden_overlap > 0 || unanchored_overlap > 0

type tail = { rows : string; start : int; offset : int; end_offset : int; cut : cut; fragment : bool }

(* Keep whole lines from the newest end. The private reader also bounds bytes
   before looking for a newline, including a file made of one oversized row. *)
let read_tail path ~max_bytes ~max_rows =
  match Fs_compat.read_private_jsonl_tail_locked_result path ~max_bytes with
  | Fs_compat.Private_file_failed e | Private_file_failed_with_cleanup_failure { error = e; _ } ->
    Error (Private_jsonl_scan.Read_failed { path; detail = Fs_compat.Private_jsonl_tail.error_to_string e })
  | Private_file_succeeded tail | Private_file_succeeded_with_cleanup_failure { value = tail; _ } ->
    (match tail with
     | Fs_compat.Private_jsonl_tail.Tail_missing ->
       Ok { rows = ""; start = 0; offset = 0; end_offset = 0; cut = no_cut; fragment = false }
     | Tail_present { rows; prefix_omitted; incomplete_tail; end_offset } ->
       let rec take n stop =
         if stop <= 0 then 0 else if n = 0 then stop else
           match String.rindex_from_opt rows (stop - 2) '\n' with
           | None -> 0 | Some newline -> take (n - 1) (newline + 1) in
       let start = take max_rows (String.length rows) in
       (* Diff positions use sequence/revision/time. A fragment has no byte
          position the bounded tail can certify. Use a local offset only for dedup. *)
       let offset = if incomplete_tail then 0 else end_offset - String.length rows in
       Ok { rows; start; offset; end_offset;
            cut = { by_rows = start > 0; by_bytes = prefix_omitted }; fragment = incomplete_tail })

let iter tail f =
  let rec loop index start =
    match String.index_from_opt tail.rows start '\n' with
    | None -> ()
    | Some stop ->
      f index (tail.offset + start) (String.sub tail.rows start (stop - start));
      loop (index + 1) (stop + 1) in
  loop 0 tail.start

let live_row ~observe at raw = match Librarian_log_store.decode raw with
  | Ok line ->
    observe line;
    (match line with
     | Started _ -> None
     | Committed c -> Some (Archive.Detail (Change.of_commit ~line_at:at c)))
  | Error _ -> Some Archive.Invalid

let cold_row ~end_offset raw =
  match Archive.cold_row raw with
  | Coverage c as row ->
    (* Each archived row occupies at least one byte; a conflict needs two
       versions. Impossible footer counts are themselves unreadable evidence. *)
    let bytes = end_offset - String.length raw - 1 in
    if c.unreadable_rows <= bytes
       && c.unsequenced_rows <= bytes - c.unreadable_rows
       && c.detail_rows <= bytes - c.unreadable_rows - c.unsequenced_rows
       && c.conflicting_sequences <= (bytes - c.unreadable_rows - c.unsequenced_rows - c.detail_rows) / 2
    then row else Archive.Invalid
  | (Left _ | Detail _ | Folded _ | Id_counts _ | Opaque _ | Invalid) as row -> row

type observed_change =
  { fingerprint : string; change : Change.t; in_live : bool; in_archive : bool }

let read_tails ~observe ~range ~max_bytes path =
  let open Result.Syntax in
  Archive.with_path_lock ~log_path:path @@ fun () ->
  let* live = read_tail path ~max_bytes ~max_rows:Archive.max_detailed_rows in
  (* One extra line allows for the archive's retention footer. *)
  let* cold = read_tail (Librarian_log_store.archive_path_of_log_path path)
      ~max_bytes ~max_rows:(Archive.max_detailed_rows + 1) in
  let each observe f =
    iter cold (fun index at raw -> f `Cold index at raw (cold_row ~end_offset:cold.end_offset raw));
    iter live (fun index at raw -> Option.iter (f `Live index at raw) (live_row ~observe at raw)) in
  (* Materialize out-of-range bodies only for direct successors named in this
     request. Both passes operate on the same two bounded byte snapshots. *)
  let needed = ref Ids.empty and coverage = ref None and folded = ref None in
  let last_cold_index = ref (-1) and repeated_footer = ref false in
  let need = function
    | Librarian_effects.Revised_into target | Superseded_by target | Merged_into target ->
      needed := Ids.add target !needed
    | Dropped _ | Retracted _ | Support_lost _ | Molted _ -> () in
  each ignore (fun origin index _ _ row ->
    (match origin with `Cold -> last_cold_index := index | `Live -> ());
    match row with
    | Archive.Left e when includes range ~at:e.at ~revision:None -> need e.removal
    | Detail c when includes range ~at:c.at ~revision:(Some c.revision) ->
      List.iter (fun (_, removal) -> need removal) c.removed
    | Folded boundary -> folded := Some boundary
    | Coverage c ->
      if Option.is_some !coverage then repeated_footer := true;
      coverage := Some (index, c);
      folded := c.folded_detail
    | Left _ | Detail _ | Id_counts _ | Invalid | Opaque _ -> ());
  let wanted f = Ids.mem (Types.memory_id f) !needed in
  let versions = ref Sequences.empty and old = ref [] in
  let archive_details = ref Seq_set.empty and archive_conflicts = ref Seq_set.empty in
  let first_cold_detail = ref None and last_published_detail = ref 0 and detail_rows = ref 0 in
  let archived_damage = Hashtbl.create 4 and observed_damage = Hashtbl.create 4 in
  let cold_events = Hashtbl.create 16 in
  let old_count = ref 0 and cold_head = ref 0 and live_head = ref 0 in
  let observe_damage ~exact_identity (damage : Archive.damage) =
    match Hashtbl.find_opt observed_damage damage.encoded with
    | Some { exact_identity = true; _ } when not exact_identity -> ()
    | Some _ | None -> Hashtbl.replace observed_damage damage.encoded { damage; exact_identity } in
  let after_fold seq = Option.fold ~none:true
      ~some:(fun (f : Archive.folded) -> seq > f.through_seq) !folded in
  each observe (fun origin index at raw row ->
    let head = match origin with `Live -> live_head | `Cold -> cold_head in
    match row with
    | Archive.Folded _ | Coverage _ | Id_counts _ -> ()
    | Opaque damage -> (match origin, !coverage with
        | `Cold, Some (footer, _) when index < footer ->
          Hashtbl.replace archived_damage damage.encoded damage
        | (`Cold | `Live), _ -> observe_damage ~exact_identity:true damage)
    | Invalid ->
      let damage_origin, exact_identity = match origin with
        | `Cold -> Archive.Cold_archive, not cold.fragment && (not (is_cut cold.cut) || !head > 0)
        | `Live -> Archive.Live_log, not live.fragment && (not (is_cut live.cut) || !head > 0) in
      observe_damage ~exact_identity (Archive.damaged_row ~origin:damage_origin ~at ~after_seq:!head raw)
    | Left e -> incr old_count;
      if includes range ~at:e.at ~revision:None || wanted e.fact then old := e :: !old
    | Detail c ->
      head := (match origin with `Live -> c.seq | `Cold -> max !head c.seq);
      let earlier_conflict = match origin, !coverage with
        | `Cold, Some (footer, coverage) when index < footer ->
          if index < footer - coverage.detail_rows then (
            archive_conflicts := Seq_set.add c.seq !archive_conflicts;
            true)
          else (
            if c.seq > !last_published_detail && c.seq <= coverage.last_seq && after_fold c.seq then
              incr detail_rows;
            last_published_detail := c.seq;
            archive_details := Seq_set.add c.seq !archive_details;
            false)
        | (`Cold | `Live), _ -> false in
      if earlier_conflict then versions := Sequences.add c.seq None !versions
      else (
        (match origin, !first_cold_detail with
         | `Cold, None when after_fold c.seq -> first_cold_detail := Some c
         | (`Cold | `Live), _ -> ());
        let selected = includes range ~at:c.at ~revision:(Some c.revision) in
        let change = if selected then c else
          { c with added = List.filter wanted c.added; removed = List.filter (fun (f, _) -> wanted f) c.removed } in
        let fingerprint = Change.fingerprint c in
        let in_live, in_archive = match origin with `Live -> true, false | `Cold -> false, true in
        versions := Sequences.update c.seq (function
          | None -> Some (Some { fingerprint; change; in_live; in_archive })
          | Some (Some prior) when String.equal prior.fingerprint fingerprint ->
            Some (Some { prior with in_live = prior.in_live || in_live; in_archive = prior.in_archive || in_archive })
          | Some _ -> Some None) !versions));
  let published = Option.map snd !coverage in
  let may_hide_conflict seq = match published with
    | Some c -> c.conflicting_sequences > Seq_set.cardinal !archive_conflicts
                && seq <= c.last_seq && not (Seq_set.mem seq !archive_details)
    | None -> false in
  let first_live_seq = ref None and first_archive_seq = ref None in
  let changes, conflicting, new_conflicting = Sequences.fold
    (fun seq version (changes, conflicting, new_conflicting) ->
    match version with
    | None ->
      let new_conflicting = if Seq_set.mem seq !archive_conflicts || may_hide_conflict seq
        then new_conflicting else new_conflicting + 1 in
      changes, conflicting + 1, new_conflicting
    | Some _ when not (after_fold seq) || may_hide_conflict seq ->
      changes, conflicting, new_conflicting
    | Some observed ->
      if observed.in_live && Option.is_none !first_live_seq then first_live_seq := Some seq;
      if observed.in_archive && Option.is_none !first_archive_seq then first_archive_seq := Some seq;
      let c = observed.change in
      List.iter (fun (fact, removal) -> Hashtbl.replace cold_events (fact, removal, c.Change.at) ()) c.removed;
      c :: changes, conflicting, new_conflicting) !versions ([], 0, 0) in
  let unsequenced = List.rev !old |> List.filter (fun (e : Archive.left) ->
    Librarian_observation_laws.Replay.keep (Option.is_some !folded) (Option.is_some !coverage)
      (Hashtbl.mem cold_events (e.fact, e.removal, e.at))) in
  let cold_limited = is_cut cold.cut in
  (* Only the cold source attests its footer. The live log may already
     have advanced or still contain copies awaiting checkpoint rename. *)
  let inconsistent_head = match !coverage with
    | None -> false
    | Some (_, c) ->
      let highest = Option.fold ~none:!cold_head
          ~some:(fun (f : Archive.folded) -> max !cold_head f.through_seq) !folded in
      !repeated_footer || highest > c.last_seq ||
      (not cold_limited || (c.conflicting_sequences = 0 && !detail_rows = c.detail_rows))
      && highest <> c.last_seq
  in
  let cold_detail_limited, relevant_legacy_cut = match !coverage with
    | Some (footer, c) ->
      let legacy_in_range = match range with
        | Time (lo, hi) -> Option.fold ~none:false
            ~some:(fun (first, last) -> lo <= last && first <= hi) c.unsequenced_time
        | Revisions (lo, _) -> (match c.folded_detail, !first_cold_detail with
          | Some f, _ -> lo <= f.max_revision
          | None, Some first -> lo <= first.revision
          | None, None -> true) in
      inconsistent_head || footer <> !last_cold_index || !detail_rows <> c.detail_rows,
      cold_limited && !old_count < c.unsequenced_rows && legacy_in_range
    | None ->
      (* A pre-summary archive cannot certify its omitted legacy or damage
         rows. Its sequenced tail can still begin exactly at the fold boundary. *)
      let detail_known = match !folded, !first_cold_detail with
        | Some boundary, Some first -> first.seq - 1 = boundary.through_seq
        | _ -> false in
      cold_limited && not detail_known, cold_limited in
  (* Live commits and the archive's confirmed detail section are ordered by
     sequence. A partial source may still contain any sequence below its first
     agreeing detail, even if the other source already reported older rows. *)
  let cold_suffix = match !coverage with
    | Some (footer, c) when inconsistent_head || footer <> !last_cold_index || !detail_rows <> min footer c.detail_rows ->
      Unknown_suffix
    | Some _ | None -> source_suffix ~limited:cold_detail_limited !first_archive_seq in
  let sequence_suffix = common_suffix (source_suffix ~limited:(is_cut live.cut) !first_live_seq) cold_suffix in
  let unreadable, overlap_uncertain = unreadable_rows published archived_damage observed_damage in
  let archive_cut = if cold_detail_limited || relevant_legacy_cut || overlap_uncertain then cold.cut else no_cut in
  let details_limited = is_cut live.cut || cold_detail_limited in
  let conflicting = max conflicting (Option.fold ~none:0
      ~some:(fun (c : Archive.coverage) -> add_counts c.conflicting_sequences new_conflicting) published) in
  let unsequenced_count = max !old_count (Option.fold ~none:0
      ~some:(fun (c : Archive.coverage) -> c.unsequenced_rows) published) in
  Ok { changes = List.rev changes; unsequenced; folded = !folded; conflicting;
       unreadable = add_counts unreadable (if cold.fragment then 1 else 0);
       unsequenced_count; live_cut = live.cut; archive_cut; details_limited; sequence_suffix;
       input_limited = details_limited || relevant_legacy_cut || overlap_uncertain }

let read ~range ~max_bytes path = read_tails ~observe:ignore ~range ~max_bytes path

type formation = { rows : Librarian_formation_row.t list; starts_empty : bool }

(* A direct write names the ID it adds or observes and any primary
   removal. Check that independent evidence before reducing the log to
   ordinary IDs. Other withdrawals can only be consequences of lost support. *)
let direct_effects (c : Librarian_log.commit) =
  let module E = Librarian_effects in
  let statement claim category basis =
    let origin : Types.origin = { kind = Authored; trace_id = "" } in
    let fact = Types.observed ~claim ~category ~origin ~now:c.at in
    let id = Types.memory_id {fact with basis} in
    match c.effects.added, c.effects.touched with
    | [added], [] -> String.equal (Types.memory_id added) id
    | [], [touched] -> String.equal touched id
    | _ -> false
  in
  let removes id =
    match c.effects.removed with
    | (fact, _) :: rest ->
      String.equal (Types.memory_id fact) id &&
      List.for_all (function
        | _, E.Support_lost _ -> true
        | _, (Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _
             | Retracted _ | Molted _) -> false) rest
    | [] -> false
  in
  match c.cause with
  | Direct {write = Remember {claim; category; basis}; _} ->
    statement claim category basis && List.is_empty c.effects.removed
  | Direct {write = Supersede {old; claim; category; basis}; _} ->
    removes old && statement claim category basis
  | Direct {write = Retract {id; _}; _} ->
    removes id && List.is_empty c.effects.added && List.is_empty c.effects.touched
  | Adopt _ | Skip _ | Read _ | Make_room _ | Molt_and_synthesize _ | Checkpoint _ -> true
;;

let read_with_formation ~range ~max_bytes path =
  let module Formation = Librarian_formation_archive in
  let module Row = Librarian_formation_row in
  let live = ref [] and prior = ref None in
  let starts_empty = ref false and consistent = ref true in
  let observe line =
    if List.is_empty !live then prior := Formation.previous_segment line;
    (match line with
     | Librarian_log.Started {at; turn_log; snapshot; revision; _} ->
       let empty = Librarian_envelope.empty ~at ~turn_log in
       starts_empty := List.is_empty !live && revision = empty.revision
                       && snapshot = Librarian_envelope.digest empty
     | Committed c -> if not (direct_effects c) then consistent := false);
    live := Row.of_log line :: !live
  in
  let open Result.Syntax in
  let* history = read_tails ~observe ~range ~max_bytes path in
  let first (c : Change.t) = includes range ~at:c.at ~revision:(Some c.revision) in
  let suffix () =
    (* Earlier dates influence the cut too. Cross-check every retained
       coordinate with the checkpoint-selected formation chain. *)
    let predecessor = Option.fold ~none:0
        ~some:(fun (f : Archive.folded) -> f.through_seq) history.folded in
    let rec from = function
      | [] -> None
      | (Row.Started _ :: _) as rows when predecessor = 0 -> Some rows
      | (Row.Committed p :: _) as rows when p.seq = predecessor -> Some rows
      | (Row.Started _ | Row.Committed _) :: _ when predecessor = 0 -> None
      | (Row.Started _ | Row.Committed _) :: rest -> from rest
    in
    let live = List.rev !live in
    match from live with
    | Some _ as found -> found
    | None ->
      (* The content-addressed chain is selected by the captured checkpoint.
         Read it after releasing the path lock, without re-opening the log. *)
      Option.bind !prior (fun sha ->
        Formation.read_suffix ~log_path:path ~max_bytes ~max_rows:(Archive.max_detailed_rows + 1)
          ~predecessor sha
        |> Result.to_option
        |> Option.fold ~none:None ~some:(fun previous -> from (previous @ live)))
  in
  let formation =
    if not !consistent || history.input_limited || history.unreadable <> 0 || history.conflicting <> 0
       || history.unsequenced_count <> 0 || not (List.exists first history.changes)
    then None
    else Option.map (fun rows -> { rows; starts_empty = !starts_empty }) (suffix ())
  in
  Ok (history, formation)
;;
