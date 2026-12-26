module Types = Keeper_memory_os_types
module Log = Librarian_log
module Log_store = Librarian_log_store
module Codec = Librarian_log_codec
module By_id = Map.Make (String)
module By_seq = Map.Make (Int)
module Seqs = Set.Make (Int)
module Change = Librarian_memory_change
module Laws = Librarian_observation_laws

type left =
  { fact : Types.fact
  ; removal : Librarian_effects.removal
  ; at : float
  ; line_at : int
  }

type t =
  { left : left list
  ; unreadable : int
  }

let max_detailed_rows = 2000

type folded =
  { through_seq : int; min_revision : int; max_revision : int; min_at : float; max_at : float }

type damage_origin = Live_log | Cold_archive | Cold_fragment

let damage_origin_to_string = function
  | Live_log -> "live"
  | Cold_archive -> "archive"
  | Cold_fragment -> "archive_fragment"

let damage_origin_of_string = function
  | "live" -> Some Live_log
  | "archive" -> Some Cold_archive
  | "archive_fragment" -> Some Cold_fragment
  | _ -> None

type damage =
  { origin : damage_origin
  ; after_seq : int
  ; encoded : string
  ; payload_digest : Agent_core_sha256.t
  }

module Opaque_rows = Set.Make (struct
  type t = damage
  let compare a b = String.compare a.encoded b.encoded
end)

type live_damage = { rows : int; max_after_seq : int }

type cut = { since : int; witness_count : int; digest : string }

type coverage =
  { detail_rows : int
  ; unsequenced_rows : int
  ; unsequenced_time : (float * float) option
  ; unreadable_rows : int
  ; live_damage : live_damage option
  ; conflicting_sequences : int
  ; last_seq : int
  ; folded_detail : folded option
  ; cut : cut option
  }

let combine_folded a b =
  { through_seq = max a.through_seq b.through_seq;
    min_revision = min a.min_revision b.min_revision; max_revision = max a.max_revision b.max_revision;
    min_at = min a.min_at b.min_at; max_at = max a.max_at b.max_at }

let add_folded prior value = Some (Option.fold ~none:value ~some:(combine_folded value) prior)

let folded_json f =
  `List [`String "librarian.folded.v1"; `Int f.through_seq; `Int f.min_revision;
         `Int f.max_revision; `Float f.min_at; `Float f.max_at]

let folded_of_json = function
  | `List [`String "librarian.folded.v1"; `Int through_seq; `Int min_revision;
           `Int max_revision; `Float min_at; `Float max_at]
    when through_seq > 0 && min_revision >= 0 && min_revision <= max_revision
         && Float.is_finite min_at && Float.is_finite max_at && min_at <= max_at ->
    Some { through_seq; min_revision; max_revision; min_at; max_at }
  | _ -> None

let time_range_of_json = function
  | `List [`Float lo; `Float hi] when Float.is_finite lo && Float.is_finite hi && lo <= hi ->
    Some (lo, hi)
  | _ -> None

let live_damage_of_json = function
  | `List [`Int rows; `Int max_after_seq] when rows > 0 && max_after_seq >= 0 ->
    Some { rows; max_after_seq }
  | _ -> None

let decode_optional decode = function
  | `Null -> Some None
  | json -> Option.map (fun value -> Some value) (decode json)

let coverage_json c =
  let unsequenced_time = Option.fold ~none:`Null
      ~some:(fun (lo, hi) -> `List [`Float lo; `Float hi]) c.unsequenced_time in
  let live_damage = Option.fold ~none:`Null
      ~some:(fun s -> `List [`Int s.rows; `Int s.max_after_seq]) c.live_damage in
  let base = `List [`String "librarian.coverage.v1"; `Int c.detail_rows; `Int c.unsequenced_rows;
         unsequenced_time; `Int c.unreadable_rows; live_damage; `Int c.conflicting_sequences; `Int c.last_seq;
         Option.fold ~none:`Null ~some:folded_json c.folded_detail] in
  match c.cut with
  | None -> base
  | Some { since; witness_count = rows; digest } ->
    `List [`String "librarian.coverage.v2"; `Int since; `Int rows; `String digest; base]

type retained =
  { opaque : Opaque_rows.t
  ; conflicts : Change.t list
  ; counts_match : bool
  ; invalid_metadata : bool
  ; since : int option
  ; detached : bool
  ; live_only : Change.t list
  ; live_unreadable : int
  ; live_tip : int option
  ; witnessed : left list
  }

type history =
  { unsequenced : left list
  ; changes : Change.t list
  ; unreadable : int
  ; live_lines : int
  ; folded : folded option
  ; id_counts : Memory_id_clset.t option
  ; retained : retained
  }

type seen =
  { gone : (int * left) By_id.t
  ; removals : int
  }

let left_to_json (entry : left) =
  `Assoc
    [ "fact", Types.fact_to_json entry.fact
    ; "removal", Codec.removal_to_json entry.removal
    ; "at", `Float entry.at
    ; "line_at", `Int entry.line_at
    ]
;;

let left_of_json = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* () = Types.exact_field_names_result [ "fact"; "removal"; "at"; "line_at" ] fields in
    let* fact_json = Types.wire_json_field "fact" fields in
    let* fact = Types.wire_at (Types.Wire_field "fact") (Types.fact_of_json fact_json) in
    let* removal_json = Types.wire_json_field "removal" fields in
    let* removal =
      Types.wire_at (Types.Wire_field "removal") (Codec.removal_of_json removal_json)
    in
    let* at = Types.wire_number_field "at" fields in
    let* line_at = Types.wire_int_field "line_at" fields in
    if Float.is_finite at then Ok { fact; removal; at; line_at }
    else Types.wire_fail [ Types.Wire_field "at" ] Types.Not_finite
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Types.wire_here Types.Expected_object
;;

type cold_row =
  | Left of left
  | Detail of Change.t
  | Folded of folded
  | Coverage of coverage
  | Id_counts of Memory_id_clset.row
  | Opaque of damage
  | Invalid

let decode_coverage cut = function
  | `List [`String "librarian.coverage.v1"; `Int detail_rows; `Int unsequenced_rows;
           time; `Int unreadable_rows; damage; `Int conflicting_sequences; `Int last_seq; folded]
    when detail_rows >= 0 && detail_rows <= max_detailed_rows && unsequenced_rows >= 0
         && unreadable_rows >= 0 && conflicting_sequences >= 0 && conflicting_sequences <= last_seq
         && detail_rows <= last_seq - conflicting_sequences ->
    (match decode_optional time_range_of_json time,
           decode_optional live_damage_of_json damage, decode_optional folded_of_json folded with
     | Some unsequenced_time, Some live_damage, Some folded_detail
       when Bool.equal (unsequenced_rows = 0) (Option.is_none unsequenced_time)
            && Option.fold ~none:true ~some:(fun s -> s.rows <= unreadable_rows) live_damage
            && Option.fold ~none:true ~some:(fun f -> f.through_seq <= last_seq
                 && detail_rows <= last_seq - f.through_seq) folded_detail ->
       Coverage { cut; detail_rows; unsequenced_rows; unsequenced_time; unreadable_rows; live_damage;
                  conflicting_sequences; last_seq; folded_detail }
     | _ -> Invalid)
  | _ -> Invalid

let non_counter = function
  | `List [`String "librarian.coverage.v2"; `Int since; `Int rows; `String digest; base]
    when since >= 0 && rows >= 0 -> decode_coverage (Some { since; witness_count = rows; digest }) base
  | `List (`String "librarian.coverage.v1" :: _) as base -> decode_coverage None base
  | `List (`String "librarian.folded.v1" :: _) as json ->
    (match folded_of_json json with Some f -> Folded f | None -> Invalid)
  | `List [`String "librarian.unreadable.v1"; `String origin; `Int offset;
           `Int after_seq; `String bytes] as marker
    when offset >= 0 && after_seq >= 0 ->
    (match damage_origin_of_string origin, Base64.decode bytes with
     | Some origin, Ok raw ->
       Opaque { origin; after_seq; encoded = Yojson.Safe.to_string marker;
                payload_digest = Agent_core_sha256.digest_string raw }
     | None, _ | Some _, Error _ -> Invalid)
  | `Assoc fields as json when List.mem_assoc "seq" fields ->
    (match Change.of_json json with Ok c -> Detail c | Error _ -> Invalid)
  | json -> (match left_of_json json with Ok left -> Left left | Error _ -> Invalid)

(* An invalid counter must not become an ordinary opaque row: the
   surviving rows could then be sealed as a consistent set. *)
let decode_cold raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error _ -> Ok Invalid
  | `List (`String tag :: _) as json
    when String.starts_with ~prefix:"librarian.id_counts." tag
         || String.starts_with ~prefix:"librarian.id_count." tag ->
    (match Memory_id_clset.row_of_json json with
     | Some counts -> Ok (Id_counts counts)
     | None -> Error `Malformed_counter)
  | json -> Ok (non_counter json)

let cold_row raw = Result.value (decode_cold raw) ~default:Invalid

let record_left seen (entry : left) =
  { gone = By_id.add (Types.memory_id entry.fact) (seen.removals, entry) seen.gone
  ; removals = seen.removals + 1
  }
;;

let after_change seen (c : Change.t) =
  let seen = List.fold_left
      (fun seen (fact, removal) -> record_left seen { fact; removal; at = c.at; line_at = c.line_at })
      seen c.removed in
  { seen with gone = List.fold_left (fun gone fact -> By_id.remove (Types.memory_id fact) gone)
                       seen.gone c.added }
;;

let left_of_history (history : history) ~current =
  let initial = { gone = By_id.empty; removals = 0 } in
  let seen = List.fold_left record_left initial history.unsequenced in
  let seen = List.fold_left after_change seen history.changes in
  let gone = List.fold_left (fun gone fact -> By_id.remove (Types.memory_id fact) gone) seen.gone current in
  let ordered = By_id.bindings gone |> List.map snd |> List.sort (fun (a, _) (b, _) -> Int.compare a b) in
  { left = List.map snd ordered; unreadable = history.unreadable }
;;

let clset_removal_kind (removal : Librarian_effects.removal) : Memory_id_clset.removal_kind =
  match removal with
  | Retracted _ -> Retraction
  | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Support_lost _ | Molted _ ->
    Other_removal
;;

let count_change counts (c : Change.t) =
  Memory_id_clset.record_commit counts ~seq:c.seq ~at:c.at
    ~added:(List.map Types.memory_id c.added)
    ~removed:(List.map (fun (fact, removal) -> Types.memory_id fact, clset_removal_kind removal) c.removed)
;;

(* Folding keeps one [Left] row per fact still gone, so a fact added,
   retracted and added again leaves no row and its counts would vanish.
   The per-id counters are carried beside the rows. History folded before
   they existed seeds them from its rows and marks them a lower bound. *)
let seed_counts rows =
  Memory_id_clset.seed_from_removals Memory_id_clset.empty
    (List.map (fun (e : left) -> Types.memory_id e.fact, clset_removal_kind e.removal, e.at) rows)
;;

let id_counts_through (history : history) old =
  let base =
    match history.id_counts with
    | Some counts ->
      (* An older writer may have folded beyond the saved counters. Advancing
         their sequence cannot restore the coverage missing from that fold. *)
      let through_seq = Option.fold ~none:0 ~some:(fun (f : folded) -> f.through_seq) history.folded in
      if Memory_id_clset.has_exact_coverage counts ~through_seq
      then counts
      else Memory_id_clset.mark_lower_bound counts
    | None ->
      (match history.folded, history.unsequenced with
       | None, [] -> Memory_id_clset.empty
       | Some (_ : folded), ([] | _ :: _) | None, _ :: _ ->
         seed_counts history.unsequenced)
  in
  List.fold_left count_change base old
;;

let through_seq = Option.fold ~none:0 ~some:(fun f -> f.through_seq)
let sequence (c : Change.t) = c.seq

type lineage =
  { active : history
  ; counts : Memory_id_clset.t
  ; coverage : Laws.Counts.plan
  }

let missing_folded_counters (active : history) =
  match active.folded, active.unsequenced, active.id_counts with
  | None, [], _ -> false
  | _, _, None -> true
  | boundary, _, Some prefix ->
    not (Memory_id_clset.has_exact_coverage prefix ~through_seq:(through_seq boundary))
;;

let live_projection (history : history) =
  let retained = history.retained in
  (* A projection has discarded evidence. It can never be a source
     for rewriting the archive, even when the raw input can be. *)
  { history with
    changes = retained.live_only
  ; unreadable = retained.live_unreadable
  ; unsequenced = []
  ; folded = None
  ; id_counts = None
  ; retained = { retained with detached = true }
  }
;;

let lineage (history : history) =
  let retained = history.retained in
  let through = through_seq history.folded in
  let tip = match retained.live_tip with
    | Some n -> n
    | None -> List.fold_left (fun n c -> max n (sequence c)) through history.changes
  in
  let intact = history.unreadable = 0 && retained.counts_match && Option.is_none retained.since in
  let coverage =
    let no_anchor = history.live_lines > 0 && Option.is_none retained.live_tip in
    Laws.Counts.select sequence (retained.detached || no_anchor) intact through tip history.changes
  in
  match coverage with
  | Live_only ->
    let active = live_projection history in
    let counts = List.fold_left count_change Memory_id_clset.empty active.changes in
    { active; counts = Memory_id_clset.mark_lower_bound counts; coverage }
  | Lower_bound | Complete ->
    let counts = id_counts_through history history.changes in
    if coverage = Complete && not counts.lower_bound
    then { active = history; counts; coverage }
    else { active = history; counts = Memory_id_clset.mark_lower_bound counts; coverage = Lower_bound }
;;

let memory_id_counts history = (lineage history).counts

(* [left_of_history] emits surviving older removals first, then
   the last new removal of each still absent fact. Binding the count
   to these rows also catches a moved boundary or a reordered sidecar. *)
let witness_digest since rows =
  let hash json = Agent_core_sha256.hex (Yojson.Safe.to_string json) in
  List.fold_left (fun prior row -> hash (`List [`String prior; left_to_json row]))
    (hash (`Int since)) rows
;;

let frontier history folded = Laws.covered_after (through_seq folded) history.retained.since

let compact_details (history : history) =
  let excess = max 0 (List.length history.changes - max_detailed_rows) in
  let old = List.take excess history.changes in
  let folded = List.fold_left (fun prior (c : Change.t) -> add_folded prior
    { through_seq = c.seq; min_revision = c.revision; max_revision = c.revision;
      min_at = c.at; max_at = c.at }) history.folded old in
  (* With an older sidecar, the first checkpoint may start beyond
     sequence one. Keep the gap in the durable lower-bound bit when
     its first surviving row leaves the detail window. *)
  let id_counts =
    match old with
    | [] -> history.id_counts
    | first :: _ ->
      let counts = id_counts_through history old in
      if Option.is_none history.folded && first.seq > 1
      then Some (Memory_id_clset.mark_lower_bound counts)
      else Some counts
  in
  let retained = history.retained in
  let damage =
    not (Opaque_rows.is_empty retained.opaque && List.is_empty retained.conflicts)
  in
  if retained.invalid_metadata then Error "checkpoint would erase inconsistent Memory counters or coverage"
  else if retained.detached then Error "checkpoint would overwrite a different Memory journal"
  else if not (Laws.may_fold sequence (frontier history history.folded)
            (frontier history folded) old retained.counts_match damage)
  then Error "checkpoint would hide a gap in Memory history"
  else if excess = 0 then Ok history
  else
    let changes = List.drop excess history.changes in
    let unsequenced = (left_of_history { history with changes = old } ~current:[]).left in
    let witnessed =
      match retained.since with
      | None -> []
      | Some _ ->
        (left_of_history { history with unsequenced = retained.witnessed; changes = old }
           ~current:[]).left
    in
    Ok { history with unsequenced; changes; folded; id_counts;
                      retained = { retained with witnessed } }
;;

let removal_times rows =
  List.fold_left (fun range (e : left) ->
      Some (match range with None -> e.at, e.at | Some (lo, hi) -> min lo e.at, max hi e.at))
      None rows
;;

let coverage_of_history (history : history) =
  let unsequenced_time = removal_times history.unsequenced in
  let conflict_seqs = List.fold_left (fun seqs (c : Change.t) -> Seqs.add c.seq seqs)
      Seqs.empty history.retained.conflicts in
  let last_seq = Option.fold ~none:0 ~some:(fun f -> f.through_seq) history.folded in
  let last_seq = max last_seq (Option.value ~default:0 (Seqs.max_elt_opt conflict_seqs)) in
  let last_seq = List.fold_left (fun n (c : Change.t) -> max n c.seq) last_seq history.changes in
  let live_damage = Opaque_rows.fold (fun damage prior ->
      match damage.origin with
      | Cold_archive | Cold_fragment -> prior
      | Live_log -> Some (match prior with
        | None -> { rows = 1; max_after_seq = damage.after_seq }
        | Some prior -> { rows = prior.rows + 1; max_after_seq = max prior.max_after_seq damage.after_seq }))
      history.retained.opaque None in
  let cut = Option.map (fun since ->
    let rows = history.retained.witnessed in
    { since; witness_count = List.length rows; digest = witness_digest since rows })
    history.retained.since in
  { cut; detail_rows = List.length history.changes; unsequenced_rows = List.length history.unsequenced;
    unsequenced_time; unreadable_rows = Opaque_rows.cardinal history.retained.opaque; live_damage;
    conflicting_sequences = Seqs.cardinal conflict_seqs; last_seq; folded_detail = history.folded }

let write_history ~archive_path (history : history) =
  let open Result.Syntax in
  let* history = compact_details history in
  let dir = Filename.dirname archive_path in
  match Fs_compat.mkdir_p dir with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Printexc.to_string exn)
  | () ->
    let buf = Buffer.create 4096 in
    let write json = Buffer.add_string buf (Yojson.Safe.to_string json); Buffer.add_char buf '\n' in
    List.iter (fun c -> write (Change.to_json c)) history.retained.conflicts;
    Opaque_rows.iter (fun damage -> Buffer.add_string buf damage.encoded; Buffer.add_char buf '\n') history.retained.opaque;
    List.iter (fun old -> write (left_to_json old)) history.unsequenced;
    Option.iter (fun counts ->
        write (Memory_id_clset.header_json counts);
        List.iter write (Memory_id_clset.rows_json counts))
      history.id_counts;
    List.iter (fun c -> write (Change.to_json c)) history.changes;
    write (coverage_json (coverage_of_history history));
    Fs_compat.save_file_atomic_strict archive_path (Buffer.contents buf)
;;

type lock_entry =
  { mu : Cross_context_mutex.t
  ; mutable users : int
  }

let lock_registry_mu = Mutex.create ()
let path_locks : (string, lock_entry) Hashtbl.t = Hashtbl.create 16

let canonical_lock_key log_path =
  let dir = Filename.dirname log_path in
  let base = Filename.basename log_path in
  let real_dir =
    try Unix.realpath dir with
    | Unix.Unix_error _ -> dir
  in
  Filename.concat real_dir base
;;

let with_path_lock ~log_path f =
  let key = canonical_lock_key log_path in
  let entry =
    Mutex.lock lock_registry_mu;
    Fun.protect
      ~finally:(fun () -> Mutex.unlock lock_registry_mu)
      (fun () ->
         match Hashtbl.find_opt path_locks key with
         | Some e ->
           e.users <- e.users + 1;
           e
         | None ->
           let e = { mu = Cross_context_mutex.create (); users = 1 } in
           Hashtbl.replace path_locks key e;
           e)
  in
  let release () =
    Mutex.lock lock_registry_mu;
    Fun.protect
      ~finally:(fun () -> Mutex.unlock lock_registry_mu)
      (fun () ->
         entry.users <- entry.users - 1;
         if entry.users <= 0 then Hashtbl.remove path_locks key)
  in
  Fun.protect ~finally:release (fun () -> Cross_context_mutex.with_lock entry.mu f)
;;

let damaged_row ~origin ~at ~after_seq raw =
  let encoded = Yojson.Safe.to_string (`List [`String "librarian.unreadable.v1";
    `String (damage_origin_to_string origin); `Int at; `Int after_seq; `String (Base64.encode_string raw)]) in
  { origin; after_seq; encoded; payload_digest = Agent_core_sha256.digest_string raw }
let remember_raw ~origin ~at ~after_seq raw opaque =
  Opaque_rows.add (damaged_row ~origin ~at ~after_seq raw) opaque

type journal =
  { live : (int * Log.line) option
  ; suffix_covered : bool
  ; continuous : bool
  }

let add_change events (c : Change.t) =
  By_seq.update c.seq (function
    | None -> Some [c]
    | Some copies when List.exists (Change.same_event c) copies -> Some copies
    | Some copies -> Some (c :: copies)) events
;;

(* Replay only through the counter frontier. Imported removals can
   predate this file, but the seed never contributes an insertion. *)
let replay_counts ~fresh ~cut prefix = function
  | None -> Ok None
  | Some (counts : Memory_id_clset.t) ->
    let module C = Memory_id_clset in
    if counts.through_seq = 0 then
      (* A legacy seed can already include the final exit of the fold.
         Union with the live prefix instead of adding that exit twice. *)
      Ok (Some (C.join counts (List.fold_left count_change C.empty prefix)))
    else
      let before, after =
        List.partition (fun (c : Change.t) -> c.seq <= counts.through_seq) prefix in
      let replay = List.fold_left count_change C.empty before in
      let agrees =
        match Laws.Replay.compare fresh (Option.is_some cut) counts.lower_bound with
        | Exact -> C.equal counts replay
        | At_most ->
          let ceiling = C.mark_lower_bound replay in
          C.equal (C.join counts ceiling) ceiling
        | Inserts_only ->
          By_id.for_all (fun id (c : C.counter) ->
            c.inserted <= (C.find replay id).inserted) counts.by_id
      in
      (* A partial legacy map can omit facts still present in live.
         Preserve the replayed lower bound before replacing that file. *)
      if agrees then
        Ok (Some (List.fold_left count_change (C.join counts replay) after))
      else Error ()
;;

(* The old header never bound its rows cryptographically. Reject
   contradictions that can still be checked against independent evidence.
   A repeated withdrawal can predate an earlier one on a wall clock. *)
let exits_match (boundary : folded) counts exits =
  let in_range at = boundary.min_at <= at && at <= boundary.max_at in
  let rec check seen = function
    | [] -> true
    | (e : left) :: rest ->
      let id = Types.memory_id e.fact in
      let c = Memory_id_clset.find counts id in
      let backed =
        match clset_removal_kind e.removal with
        | Other_removal -> c.removed_otherwise > 0
        | Retraction ->
          (match c.last_retracted_at with
           | Some last ->
             in_range last && (if c.retracted = 1 then Float.equal last e.at
                               else c.retracted > 1 && last >= e.at)
           | None -> false)
      in
      e.line_at >= 0 && in_range e.at && backed && not (By_id.mem id seen)
      && check (By_id.add id () seen) rest
  in
  check By_id.empty exits
;;

let checkpoint_joins versions live =
  (* The archive may already include a later copy of live. Otherwise
     the replacing checkpoint advances seq but preserves revision. *)
  match By_seq.max_binding_opt versions, List.rev live with
  | Some (seq, [last]), (first : Change.t) :: _ ->
    let previous = first.seq - 1 in
    let same_revision =
      match By_seq.find_opt previous versions with
      | Some [before] -> before.Change.revision = first.revision
      | Some _ -> false
      | None -> seq >= first.seq
    in
    same_revision
    && (seq = previous
        || List.exists (fun (c : Change.t) -> c.seq = seq && Change.same_event c last) live)
  | Some _, _ | None, _ -> false
;;

let scan_unlocked path =
  let open Result.Syntax in
  (* A checkpoint publishes the archive first. Capturing live before cold
     therefore sees either copy of every committed sequence, including when
     another process is between the two atomic renames. *)
  let origin_known = ref true in
  let started = ref false in
  let broken_origin = ref false in
  let checkpoint_first = ref false in
  let module Generation = Laws.Generation in
  let initial : Generation.span = { first = 0; tip = 0 } in
  let* live, live_opaque, live_lines, generation, last =
    Log_store.fold_with_raw path ~init:([], Opaque_rows.empty, 0, initial, None)
      ~f:(fun (changes, opaque, count, span, _) row raw ->
        let past = row.Log_store.at + String.length raw + 1 in
        match row.Log_store.line with
        | Ok (Log.Started { at; turn_log; revision; snapshot; _ } as line) ->
          if count = 0 then started := true else broken_origin := true;
          let empty = Librarian_envelope.empty ~at ~turn_log in
          let fresh = revision = empty.revision && snapshot = Librarian_envelope.digest empty in
          origin_known :=
            Librarian_observation_laws.inherit_origin !origin_known (count = 0) fresh;
          changes, opaque, count + 1, Generation.next span (Started past), Some (past, line)
        | Ok (Committed commit as line) ->
          (match commit.cause with
           | Checkpoint _ -> if count = 0 then checkpoint_first := true
           | Adopt _ ->
             (* The snapshot adopted here does not follow from the rows before
                it: a fact it lacks left them no exit. *)
             origin_known := false;
             if count = 0 then broken_origin := true
           | Direct _ | Read _ | Make_room _ | Skip _ | Molt_and_synthesize _ ->
             if count = 0 then (origin_known := false; broken_origin := true));
          Change.of_commit ~line_at:row.at commit :: changes, opaque, count + 1,
          Generation.next span (Commit commit.seq), Some (past, line)
        | Error _ ->
          changes, remember_raw ~origin:Live_log ~at:row.at ~after_seq:span.tip raw opaque,
          count + 1, Generation.next span Damage, None)
  in
  let cold = Log_store.archive_path_of_log_path path in
  let counters = ref (Some Memory_id_clset.start) in
  let footer = ref None and repeated_footer = ref false in
  let* old, versions, opaque, complete_end, after_seq, folded =
    Private_jsonl_scan.fold_decoded cold ~rows_per_read:128
      ~decode:(fun ~at raw -> at, raw, decode_cold raw)
      ~init:([], By_seq.empty, Opaque_rows.empty, 0, 0, None)
      ~f:(fun (old, versions, opaque, _, after_seq, folded) (at, raw, row) ->
        let next = at + String.length raw + 1 in
        let row = match row with
          | Error `Malformed_counter -> counters := None; Invalid
          | Ok value -> value
        in
        match row with
        | Invalid -> old, versions, remember_raw ~origin:Cold_archive ~at ~after_seq raw opaque, next, after_seq, folded
        | Opaque marker -> old, versions, Opaque_rows.add marker opaque, next, after_seq, folded
        | Detail c -> old, add_change versions c, opaque, next, max after_seq c.seq, folded
        | Left left -> left :: old, versions, opaque, next, after_seq, folded
        | Folded boundary -> old, versions, opaque, next, after_seq, add_folded folded boundary
        | Id_counts row ->
          counters := Option.map (fun c -> Memory_id_clset.accept c row) !counters;
          old, versions, opaque, next, after_seq, folded
        | Coverage ({ folded_detail; _ } as summary) ->
          if Option.is_some !footer then repeated_footer := true;
          footer := Some (summary, next);
          let folded = Option.fold ~none:folded ~some:(add_folded folded) folded_detail in
          old, versions, opaque, next, after_seq, folded)
  in
  (* A fragment in the atomically published archive is evidence of damage.
     Keep its exact bytes opaque even when those bytes alone parse as JSON. *)
  let* opaque =
    match Fs_compat.read_private_jsonl_tail_locked_result cold ~max_bytes:1 with
    | Fs_compat.Private_file_failed err
    | Private_file_failed_with_cleanup_failure { error = err; _ } ->
      Error (Private_jsonl_scan.Read_failed { path = cold; detail = Fs_compat.Private_jsonl_tail.error_to_string err })
    | Private_file_succeeded tail | Private_file_succeeded_with_cleanup_failure { value = tail; _ } ->
      (match tail with
       | Fs_compat.Private_jsonl_tail.Tail_present { incomplete_tail = true; end_offset; _ }
         when end_offset > complete_end ->
         let length = end_offset - complete_end in
         (match Fs_compat.load_owned_regular_file_range ~ownership_root:(Filename.dirname cold)
                  ~offset:complete_end ~max_bytes:length cold with
          | Ok (Some row) when row.snapshot.file_size = end_offset && String.length row.content = length
                               && not (String.contains row.content '\n') ->
            Ok (remember_raw ~origin:Cold_fragment ~at:complete_end ~after_seq row.content opaque)
          | Ok _ -> Error Private_jsonl_scan.Moved
          | Error e -> Error (Private_jsonl_scan.Read_failed
              { path = cold; detail = Fs_compat.owned_regular_file_read_error_to_string e }))
       | Tail_missing when complete_end = 0 -> Ok opaque
       | Tail_present { incomplete_tail = false; end_offset; _ } when end_offset = complete_end -> Ok opaque
       | Tail_missing | Tail_present _ -> Error Private_jsonl_scan.Moved)
  in
  (* Folding discards the original sequence numbers of old removals.
     The footer still declares how many such rows should be present. *)
  let counts_match =
    match !footer with
    | None -> true
    | Some (coverage, at_end) ->
      let conflicts =
        By_seq.fold (fun _ copies n ->
          match copies with _ :: _ :: _ -> n + 1 | [] | [_] -> n) versions 0
      in
      let highest =
        match By_seq.max_binding_opt versions with
        | None -> through_seq folded
        | Some (seq, _) -> max seq (through_seq folded)
      in
      at_end = complete_end
      && coverage.last_seq = highest
      && coverage.unsequenced_rows = List.length old
      && coverage.unreadable_rows = Opaque_rows.cardinal opaque
      && coverage.conflicting_sequences = conflicts
      && coverage.detail_rows = By_seq.cardinal versions - conflicts
  in
  let cut = Option.bind !footer (fun (coverage, _) -> coverage.cut) in
  (* After a Started, cold sequences can only be copies published
     before the live rename. Never fill a hole or mask a new commit
     using the sequence numbers of a different incarnation. *)
  let copies =
    if not !started then true
    else
      let unmatched =
        List.fold_left (fun cold (row : Change.t) ->
          match By_seq.find_opt row.seq cold with
          | Some [copy] when Change.same_event row copy -> By_seq.remove row.seq cold
          | Some _ | None -> cold) versions live
      in
      By_seq.is_empty unmatched
      && (Option.is_none folded || not (By_seq.is_empty versions))
  in
  let opaque = Opaque_rows.union live_opaque opaque in
  let cold_versions = versions in
  let versions = List.fold_left add_change versions live in
  let changes, conflicts, unreadable = By_seq.fold (fun _ copies (changes, conflicts, n) ->
    match copies with
    | [one] when Option.fold ~none:false ~some:(fun f -> one.Change.seq <= f.through_seq) folded ->
      changes, conflicts, n
    | [one] -> one :: changes, conflicts, n
    | many -> changes, List.rev_append many conflicts, n + 1)
    versions ([], [], Opaque_rows.cardinal opaque) in
  let changes = List.rev changes in
  (* A pre-change writer could have published the old removal sidecar while
     the corresponding live log was still visible. Only suppress an exact
     removal occurrence. Repeated changes to a fact at other times survive. *)
  let known = Hashtbl.create 16 in
  List.iter (fun (c : Change.t) ->
    List.iter (fun (fact, removal) -> Hashtbl.replace known (fact, removal, c.at) ())
      c.removed) changes;
  let not_copied (e : left) =
    Laws.Replay.keep (Option.is_some folded) (Option.is_some !footer)
      (Hashtbl.mem known (e.fact, e.removal, e.at))
  in
  let unsequenced = List.rev old |> List.filter not_copied in
  let id_counts, legacy, invalid_metadata =
    match !counters with
    | None -> None, None, true
    | Some scan ->
      (match Memory_id_clset.finish scan ~seed:(fun () -> seed_counts unsequenced) with
       | Ok counts -> counts, Memory_id_clset.legacy_frontier scan, !repeated_footer
       | Error () -> None, None, true)
  in
  let exact_prefix =
    not invalid_metadata &&
    match id_counts with
    | Some counts -> Memory_id_clset.has_exact_coverage counts ~through_seq:(through_seq folded)
    | None -> Option.is_none folded && List.is_empty unsequenced
  in
  let since =
    match cut, changes with
    | _, _ when !started ->
      if !origin_known && exact_prefix && Option.is_none cut && copies then None else Some 0
    | Some cut, _ -> Some cut.since
    | None, _ when !checkpoint_first && Option.is_none !footer && Option.is_none folded
                   && (match changes with first :: _ -> first.seq = 1 | [] -> false) ->
      (* The first checkpoint can follow an import directly. A missing
         archive can no longer tell that origin from an empty start. *)
      Some 0
    | None, first :: _ when !checkpoint_first && Option.is_none folded && first.seq > 1 ->
      (* Older checkpoints may have only the unsequenced removal
         sidecar. Its missing prefix must not hide later withdrawals. *)
      Some (first.seq - 1)
    | None, _ -> if !origin_known && exact_prefix then None else Some 0
  in
  let contradictory =
    match cut, legacy, folded, id_counts, !footer with
    | None, Some n, Some boundary, Some counts, Some (coverage, _)
      when !checkpoint_first && n = boundary.through_seq && n > 0 ->
      coverage.folded_detail <> folded
      || coverage.unsequenced_time <> removal_times unsequenced
      || not (exits_match boundary counts unsequenced && checkpoint_joins cold_versions live)
    | _ -> false
  in
  let invalid_metadata = invalid_metadata || contradictory in
  let witnessed, invalid_metadata =
    match cut with
    | None ->
      (* A completed v1 fold no longer has a live prefix to replay. Its
         unsealed ID counts remain partial. Carry its explicit exits into
         the next witness footer without claiming an unbroken history. *)
      let boundary = through_seq folded in
      let completed = !checkpoint_first && !origin_known && not !broken_origin in
      let intact = Option.is_some legacy && not invalid_metadata && counts_match
        && unreadable = 0
        && Option.fold ~none:false ~some:(fun (coverage, _) ->
             Option.is_some folded && coverage.folded_detail = folded) !footer
        && Laws.covers sequence boundary generation.tip changes in
      Laws.LegacyFold.exits completed intact legacy boundary unsequenced, invalid_metadata
    | Some { since; witness_count = rows; digest } ->
      let stated = Laws.witnessed false (Some rows) old in
      let valid = List.length stated = rows && String.equal digest (witness_digest since stated) in
      (if valid then List.filter not_copied stated else []), invalid_metadata || not valid
  in
  (* An undecodable final line invalidates [last] for ledger matching.
     Its presence does not erase the last known sequence of this start. *)
  (* Damage alone supplies no competing generation. Keep it available
     for lossless re-archiving, without treating it as an empty start. *)
  let live_tip =
    if generation.first = 0 && generation.tip = 0 then None else Some generation.tip
  in
  let retained =
    { opaque; conflicts; counts_match = counts_match && not invalid_metadata
    ; invalid_metadata; since; witnessed; detached = false
    ; live_only = []; live_tip; live_unreadable = unreadable }
  in
  let history = { unsequenced; changes; unreadable; live_lines; folded; id_counts; retained } in
  (* A new Started row may name an imported snapshot or the last file
     that survived log loss. A subsequent checkpoint replaces this row.
     Carry the cut independently of the lower-bound counter header. *)
  let history =
    match since with
    | None -> history
    | Some _ -> { history with id_counts = Some (Memory_id_clset.mark_lower_bound
                                                 (id_counts_through history [])) }
  in
  (* A process may have stopped between publishing a fold and
     replacing live. Replay the original rows to verify every folded
     removal, even past the 2,000-row detail limit. Incompatible
     archives remain intact. The live journal still speaks for new
     exits but cannot certify the missing prefix. *)
  let current, detached, witnessed, recovered =
    if not !started || !broken_origin then None, !broken_origin, witnessed, history.id_counts
    else
      let rows = List.rev live in
      let boundary = through_seq folded in
      let prefix = List.take_while (fun (c : Change.t) -> c.seq <= boundary) rows in
      let implied = (left_of_history { history with unsequenced = []; changes = prefix } ~current:[]).left in
      (* Recover a missing legacy cut only from a matching replay.
         Imported withdrawals precede every removal from this file. *)
      let candidate = Laws.Replay.previous !origin_known old implied in
      let witnessed = Laws.Recovery.candidate true (Option.is_some cut) boundary witnessed candidate in
      let prior = if Option.is_some since then witnessed else unsequenced in
      let recovery =
        if copies && Laws.covers sequence 0 boundary prefix && prior = implied
        then replay_counts ~fresh:!origin_known ~cut prefix history.id_counts
        else Error ()
      in
      let detached = Result.is_error recovery in
      let inherited =
        if not detached then []
        else
          (* Search can show historical exits, but they precede
             every change of the new journal, regardless of seq. *)
          let older = By_seq.bindings cold_versions
            |> List.filter_map (function
                 | seq, [c] when seq > boundary -> Some c
                 | _, _ -> None)
          in
          (left_of_history { history with unsequenced = List.rev old; changes = older }
             ~current:[]).left
      in
      Some (rows, Opaque_rows.cardinal live_opaque, inherited), detached,
      (if detached then [] else witnessed), Result.value ~default:history.id_counts recovery
  in
  (* A checkpoint can coexist with a newer archive during the two
     renames. Its future rows and counters must never be attributed to
     this snapshot. Preserve the files for a fresh read or recovery. *)
  let folded_end = through_seq folded in
  let archived_end = match By_seq.max_binding_opt cold_versions with
    | None -> folded_end
    | Some (seq, _) -> max folded_end seq
  in
  let counted = Option.fold ~none:0 ~some:(fun (c : Memory_id_clset.t) -> c.through_seq) id_counts in
  let detached = detached || contradictory || Laws.Counts.foreign live_tip archived_end folded_end counted in
  let live_only, live_unreadable =
    if not detached then [], unreadable
    else
      (* Adoption can start numbering at one again after a broken line.
         Group only rows after that last start and retain the raw prelude. *)
      List.fold_left
        (fun rows (c : Change.t) ->
          if Generation.contains generation c.line_at then add_change rows c else rows)
        By_seq.empty live
      |> By_seq.bindings
      |> List.fold_left
        (fun (rows, damage) -> function
          | _, [c] -> c :: rows, damage
          | _, _ -> rows, damage + 1)
        ([], Opaque_rows.cardinal opaque)
      |> fun (rows, damage) -> List.rev rows, damage
  in
  let current = Option.map (fun (rows, damage, inherited) ->
    (* A clean sequence can be used once in each generation. The raw scan
       retains both versions for recovery. Search counts a conflict only
       when at least one generation disagrees with itself. [live_only]
       contains only unambiguous sequences from the active generation. *)
    let unreadable = List.fold_left (fun n (c : Change.t) ->
      match By_seq.find_opt c.seq cold_versions, By_seq.find_opt c.seq versions with
      | Some [_], Some (_ :: _ :: _) -> n - 1
      | _ -> n) unreadable live_only in
    rows, damage, { left = inherited; unreadable }) current in
  let retained = { retained with detached; live_only; live_unreadable; witnessed } in
  Ok ({ history with retained; id_counts = recovered }, last, current)
;;

let history_unlocked path = Result.map (fun (history, _, _) -> history) (scan_unlocked path)

let history path = with_path_lock ~log_path:path (fun () -> history_unlocked path)

let read_projection ~ledger path ~current =
  let open Result.Syntax in
  let* history, live, current_rows = with_path_lock ~log_path:path (fun () -> scan_unlocked path) in
  let last_seq =
    match live with
    | None | Some (_, Log.Started _) -> 0
    | Some (_, Committed c) -> c.seq
  in
  let suffix_covered =
    history.retained.counts_match
    && Laws.covers sequence (frontier history history.folded) last_seq history.changes
  in
  let continuous = not history.retained.detached
                   && Option.is_none history.retained.since && suffix_covered in
  let projection, suffix_covered =
    match ledger, current_rows with
    | false, Some (_, _, { left; unreadable }) when history.retained.detached ->
      { history with unsequenced = left; changes = history.retained.live_only; unreadable }, false
    | false, None when history.retained.detached ->
      live_projection history, false
    | true, Some (rows, unreadable, _) ->
      { history with unsequenced = []; changes = rows; unreadable },
      Laws.covers sequence 0 last_seq rows
    | true, None when not continuous ->
      { history with unsequenced = history.retained.witnessed },
      suffix_covered && not history.retained.detached
    | true, None | false, _ -> history, suffix_covered
  in
  Ok (left_of_history projection ~current, { live; suffix_covered; continuous })
;;

let read_with_journal = read_projection ~ledger:false
let read_for_ledger = read_projection ~ledger:true

let read path ~current = Result.map fst (read_with_journal path ~current)
