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

(* {1 The live log} *)

module Generation = Laws.Generation

(* What the first row of the live log says of the changes before it. *)
type opening =
  | Unread  (** There is no row, or the first one does not decode. *)
  | Started_here
  | Checkpointed  (** They are in the archive. *)
  | Headless  (** They are gone: a journal begins with a start or a checkpoint. *)

type live_log =
  { opening : opening
  ; restarted : bool  (** A start stands below the first row too. *)
  ; origin_known : bool
        (** Memory began empty, and each fact that left it since left a row. *)
  ; commits : Change.t list  (** The newest first. *)
  ; damaged : Opaque_rows.t
  ; lines : int
  ; span : Generation.span  (** The rows after the last start. *)
  ; last : (int * Log.line) option
        (** Where the last row ends. An undecodable row leaves [None], but
            [span] still has the last known sequence of this start. *)
  }

let no_live_rows =
  { opening = Unread; restarted = false; origin_known = true; commits = []
  ; damaged = Opaque_rows.empty; lines = 0; span = { first = 0; tip = 0 }; last = None }
;;

let after_cause live (cause : Log.cause) =
  let first = live.lines = 0 in
  match cause with
  | Checkpoint _ -> if first then { live with opening = Checkpointed } else live
  | Adopt _ ->
    (* The snapshot adopted here does not follow from the rows before
       it: a fact it lacks left them no exit. *)
    { live with origin_known = false; opening = (if first then Headless else live.opening) }
  | Direct _ | Read _ | Make_room _ | Skip _ | Molt_and_synthesize _ ->
    if first then { live with origin_known = false; opening = Headless } else live
;;

let read_live_row live (row : Log_store.scanned) raw =
  let past = row.at + String.length raw + 1 in
  let count entry live =
    { live with lines = live.lines + 1; span = Generation.next live.span entry }
  in
  match row.line with
  | Error _ ->
    let damaged =
      remember_raw ~origin:Live_log ~at:row.at ~after_seq:live.span.tip raw live.damaged
    in
    count Generation.Damage { live with damaged; last = None }
  | Ok (Log.Started { at; turn_log; revision; snapshot; _ } as line) ->
    let first = live.lines = 0 in
    let empty = Librarian_envelope.empty ~at ~turn_log in
    let fresh = revision = empty.revision && snapshot = Librarian_envelope.digest empty in
    count (Generation.Started past)
      { live with
        opening = (if first then Started_here else live.opening)
      ; restarted = live.restarted || not first
      ; origin_known = Laws.inherit_origin live.origin_known first fresh
      ; last = Some (past, line)
      }
  | Ok (Committed commit as line) ->
    let live = after_cause live commit.cause in
    count (Generation.Commit commit.seq)
      { live with
        commits = Change.of_commit ~line_at:row.at commit :: live.commits
      ; last = Some (past, line)
      }
;;

(* {1 The archive} *)

type cold_archive =
  { removals : left list  (** The last one written first. *)
  ; versions : Change.t list By_seq.t
  ; damaged : Opaque_rows.t
  ; complete_end : int  (** Where its complete rows end. *)
  ; after_seq : int
  ; folded : folded option
  ; counters : Memory_id_clset.scan option
        (** [None] after a counter that does not decode. *)
  ; footer : (coverage * int) option  (** The last one, and where it ends. *)
  ; repeated_footer : bool
  }

let no_cold_rows =
  { removals = []; versions = By_seq.empty; damaged = Opaque_rows.empty; complete_end = 0
  ; after_seq = 0; folded = None; counters = Some Memory_id_clset.start; footer = None
  ; repeated_footer = false }
;;

let read_cold_row (cold : cold_archive) (at, raw, row) =
  let cold = { cold with complete_end = at + String.length raw + 1 } in
  let keep_raw () =
    remember_raw ~origin:Cold_archive ~at ~after_seq:cold.after_seq raw cold.damaged
  in
  match row with
  | Error `Malformed_counter -> { cold with counters = None; damaged = keep_raw () }
  | Ok Invalid -> { cold with damaged = keep_raw () }
  | Ok (Opaque marker) -> { cold with damaged = Opaque_rows.add marker cold.damaged }
  | Ok (Detail change) ->
    { cold with
      versions = add_change cold.versions change
    ; after_seq = max cold.after_seq change.seq
    }
  | Ok (Left removal) -> { cold with removals = removal :: cold.removals }
  | Ok (Folded boundary) -> { cold with folded = add_folded cold.folded boundary }
  | Ok (Id_counts row) ->
    { cold with
      counters = Option.map (fun scan -> Memory_id_clset.accept scan row) cold.counters
    }
  | Ok (Coverage summary) ->
    { cold with
      repeated_footer = cold.repeated_footer || Option.is_some cold.footer
    ; footer = Some (summary, cold.complete_end)
    ; folded =
        Option.fold ~none:cold.folded ~some:(add_folded cold.folded) summary.folded_detail
    }
;;

(* A fragment in the atomically published archive is evidence of damage.
   Keep its exact bytes opaque even when those bytes alone parse as JSON. *)
let read_fragment path (cold : cold_archive) ~end_offset =
  let at = cold.complete_end in
  let length = end_offset - at in
  match
    Fs_compat.load_owned_regular_file_range ~ownership_root:(Filename.dirname path) ~offset:at
      ~max_bytes:length path
  with
  | Ok (Some row)
    when row.snapshot.file_size = end_offset
         && String.length row.content = length
         && not (String.contains row.content '\n') ->
    let damaged =
      remember_raw ~origin:Cold_fragment ~at ~after_seq:cold.after_seq row.content cold.damaged
    in
    Ok { cold with damaged }
  | Ok _ -> Error Private_jsonl_scan.Moved
  | Error error ->
    let detail = Fs_compat.owned_regular_file_read_error_to_string error in
    Error (Private_jsonl_scan.Read_failed { path; detail })
;;

let read_cold path =
  let open Result.Syntax in
  let* cold =
    Private_jsonl_scan.fold_decoded path ~rows_per_read:128
      ~decode:(fun ~at raw -> at, raw, decode_cold raw)
      ~init:no_cold_rows ~f:read_cold_row
  in
  match Fs_compat.read_private_jsonl_tail_locked_result path ~max_bytes:1 with
  | Fs_compat.Private_file_failed error
  | Private_file_failed_with_cleanup_failure { error; _ } ->
    let detail = Fs_compat.Private_jsonl_tail.error_to_string error in
    Error (Private_jsonl_scan.Read_failed { path; detail })
  | Private_file_succeeded tail
  | Private_file_succeeded_with_cleanup_failure { value = tail; _ } ->
    (match tail with
     | Fs_compat.Private_jsonl_tail.Tail_present { incomplete_tail = true; end_offset; _ }
       when end_offset > cold.complete_end -> read_fragment path cold ~end_offset
     | Tail_present { incomplete_tail = false; end_offset; _ }
       when end_offset = cold.complete_end -> Ok cold
     | Tail_missing when cold.complete_end = 0 -> Ok cold
     | Tail_missing | Tail_present _ -> Error Private_jsonl_scan.Moved)
;;

let last_archived (cold : cold_archive) =
  let folded_end = through_seq cold.folded in
  match By_seq.max_binding_opt cold.versions with
  | None -> folded_end
  | Some (seq, _) -> max seq folded_end
;;

(* Folding discards the original sequence numbers of old removals.
   The footer still declares how many such rows should be present. *)
let footer_matches (cold : cold_archive) =
  match cold.footer with
  | None -> true
  | Some (coverage, footer_end) ->
    let conflicts =
      By_seq.fold
        (fun _ copies n -> match copies with _ :: _ :: _ -> n + 1 | [] | [ _ ] -> n)
        cold.versions 0
    in
    footer_end = cold.complete_end
    && coverage.last_seq = last_archived cold
    && coverage.unsequenced_rows = List.length cold.removals
    && coverage.unreadable_rows = Opaque_rows.cardinal cold.damaged
    && coverage.conflicting_sequences = conflicts
    && coverage.detail_rows = By_seq.cardinal cold.versions - conflicts
;;

let cut_of (cold : cold_archive) = Option.bind cold.footer (fun (coverage, _) -> coverage.cut)

(* {1 Both files as one journal} *)

(* After a start, cold sequences can only be copies published before the live
   rename. Never fill a hole or mask a new commit using the sequence numbers of
   a different incarnation. *)
let archive_only_copies (live : live_log) (cold : cold_archive) =
  match live.opening with
  | Unread | Checkpointed | Headless -> true
  | Started_here ->
    let unmatched =
      List.fold_left
        (fun left_over (row : Change.t) ->
           match By_seq.find_opt row.seq left_over with
           | Some [ copy ] when Change.same_event row copy -> By_seq.remove row.seq left_over
           | Some _ | None -> left_over)
        cold.versions live.commits
    in
    By_seq.is_empty unmatched
    && (Option.is_none cold.folded || not (By_seq.is_empty cold.versions))
;;

type joined =
  { live : live_log
  ; cold : cold_archive
  ; only_copies : bool  (** See [archive_only_copies]. *)
  ; versions : Change.t list By_seq.t
  ; opaque : Opaque_rows.t
  ; changes : Change.t list  (** After the fold, one for each sequence, in order. *)
  ; conflicts : Change.t list
  ; unreadable : int
  }

let join (live : live_log) (cold : cold_archive) =
  let opaque = Opaque_rows.union live.damaged cold.damaged in
  let versions = List.fold_left add_change cold.versions live.commits in
  let is_folded (c : Change.t) =
    Option.fold ~none:false ~some:(fun f -> c.seq <= f.through_seq) cold.folded
  in
  let changes, conflicts, unreadable =
    By_seq.fold
      (fun _ copies (changes, conflicts, n) ->
         match copies with
         | [ one ] when is_folded one -> changes, conflicts, n
         | [ one ] -> one :: changes, conflicts, n
         | many -> changes, List.rev_append many conflicts, n + 1)
      versions
      ([], [], Opaque_rows.cardinal opaque)
  in
  { live; cold; only_copies = archive_only_copies live cold; versions; opaque
  ; changes = List.rev changes; conflicts; unreadable }
;;

(* A start below the first row, or a first row that is neither a start nor a
   checkpoint. *)
let origin_is_broken (live : live_log) =
  live.restarted
  ||
  match live.opening with
  | Headless -> true
  | Unread | Started_here | Checkpointed -> false
;;

(* A pre-change writer could have published the old removal sidecar while
   the corresponding live log was still visible. Only suppress an exact
   removal occurrence. Repeated changes to a fact at other times survive. *)
let not_copied journal =
  let known = Hashtbl.create 16 in
  List.iter
    (fun (c : Change.t) ->
       List.iter
         (fun (fact, removal) -> Hashtbl.replace known (fact, removal, c.at) ())
         c.removed)
    journal.changes;
  let folded = Option.is_some journal.cold.folded in
  let sealed = Option.is_some journal.cold.footer in
  fun (e : left) -> Laws.Replay.keep folded sealed (Hashtbl.mem known (e.fact, e.removal, e.at))
;;

(* {1 What the archive vouches for} *)

type counted =
  { counts : Memory_id_clset.t option
  ; legacy : int option  (** The prefix that a header of the first version declares. *)
  ; invalid : bool
  }

let read_counters (cold : cold_archive) ~unsequenced =
  let unusable = { counts = None; legacy = None; invalid = true } in
  match cold.counters with
  | None -> unusable
  | Some scan ->
    (match Memory_id_clset.finish scan ~seed:(fun () -> seed_counts unsequenced) with
     | Error () -> unusable
     | Ok counts ->
       { counts; legacy = Memory_id_clset.legacy_frontier scan; invalid = cold.repeated_footer })
;;

(* The last sequence before which exits can be missing. *)
let unknown_through journal counted ~unsequenced =
  let { live; cold; changes; _ } = journal in
  let exact_prefix =
    (not counted.invalid)
    &&
    match counted.counts with
    | Some counts ->
      Memory_id_clset.has_exact_coverage counts ~through_seq:(through_seq cold.folded)
    | None -> Option.is_none cold.folded && List.is_empty unsequenced
  in
  let complete = live.origin_known && exact_prefix in
  match live.opening, cut_of cold, changes with
  | Started_here, cut, _ ->
    if complete && Option.is_none cut && journal.only_copies then None else Some 0
  | (Unread | Checkpointed | Headless), Some cut, _ -> Some cut.since
  | Checkpointed, None, first :: _
    when first.seq = 1 && Option.is_none cold.footer && Option.is_none cold.folded ->
    (* The first checkpoint can follow an import directly. A missing
       archive can no longer tell that origin from an empty start. *)
    Some 0
  | Checkpointed, None, first :: _ when first.seq > 1 && Option.is_none cold.folded ->
    (* Older checkpoints may have only the unsequenced removal
       sidecar. Its missing prefix must not hide later withdrawals. *)
    Some (first.seq - 1)
  | (Unread | Checkpointed | Headless), None, _ -> if complete then None else Some 0
;;

(* A header of the first version declares a complete prefix. The footer, the
   removals or the checkpoint after it can show that it is not of this fold. *)
let legacy_contradicted journal counted ~unsequenced =
  let { live; cold; _ } = journal in
  match live.opening, cut_of cold, counted, cold.folded, cold.footer with
  | ( Checkpointed
    , None
    , { legacy = Some declared; counts = Some counts; _ }
    , Some boundary
    , Some (coverage, _) )
    when declared = boundary.through_seq && declared > 0 ->
    coverage.folded_detail <> cold.folded
    || coverage.unsequenced_time <> removal_times unsequenced
    || not
         (exits_match boundary counts unsequenced && checkpoint_joins cold.versions live.commits)
  | (Unread | Started_here | Checkpointed | Headless), _, _, _, _ -> false
;;

(* The folded removals that are known to come after the cut. [Error] when the
   footer binds other rows than the archive holds. *)
let witnessed_removals journal counted ~unsequenced ~not_copied =
  let { live; cold; _ } = journal in
  match cut_of cold with
  | Some { since; witness_count; digest } ->
    let stated = Laws.witnessed false (Some witness_count) cold.removals in
    if List.length stated = witness_count && String.equal digest (witness_digest since stated)
    then Ok (List.filter not_copied stated)
    else Error ()
  | None ->
    (* A completed v1 fold no longer has a live prefix to replay. Its
       unsealed ID counts remain partial. Carry its explicit exits into
       the next witness footer without claiming an unbroken history. *)
    let boundary = through_seq cold.folded in
    let completed =
      match live.opening with
      | Checkpointed -> live.origin_known && not (origin_is_broken live)
      | Unread | Started_here | Headless -> false
    in
    let footer_folds_the_same =
      match cold.footer with
      | Some (coverage, _) -> Option.is_some cold.folded && coverage.folded_detail = cold.folded
      | None -> false
    in
    let intact =
      Option.is_some counted.legacy
      && (not counted.invalid)
      && footer_matches cold
      && journal.unreadable = 0
      && footer_folds_the_same
      && Laws.covers sequence boundary live.span.tip journal.changes
    in
    Ok (Laws.LegacyFold.exits completed intact counted.legacy boundary unsequenced)
;;

let history_of journal counted ~contradicted ~unsequenced ~not_copied =
  let { live; cold; _ } = journal in
  let since = unknown_through journal counted ~unsequenced in
  let counted = { counted with invalid = counted.invalid || contradicted } in
  let witnessed, invalid_metadata =
    match witnessed_removals journal counted ~unsequenced ~not_copied with
    | Ok witnessed -> witnessed, counted.invalid
    | Error () -> [], true
  in
  (* Damage alone supplies no competing generation. Keep it available
     for lossless re-archiving, without treating it as an empty start. *)
  let live_tip =
    if live.span.first = 0 && live.span.tip = 0 then None else Some live.span.tip
  in
  let retained : retained =
    { opaque = journal.opaque; conflicts = journal.conflicts
    ; counts_match = footer_matches cold && not invalid_metadata
    ; invalid_metadata; since; witnessed; detached = false
    ; live_only = []; live_tip; live_unreadable = journal.unreadable }
  in
  let history : history =
    { unsequenced; changes = journal.changes; unreadable = journal.unreadable
    ; live_lines = live.lines; folded = cold.folded; id_counts = counted.counts; retained }
  in
  (* A new Started row may name an imported snapshot or the last file
     that survived log loss. A subsequent checkpoint replaces this row.
     Carry the cut independently of the lower-bound counter header. *)
  match since with
  | None -> history
  | Some _ ->
    let counts = Memory_id_clset.mark_lower_bound (id_counts_through history []) in
    { history with id_counts = Some counts }
;;

(* {1 A live log that holds its own start} *)

(* A process may have stopped between publishing a fold and replacing live.
   Replay the original rows to verify every folded removal, even past the
   2,000-row detail limit. [Error] is an archive that does not come from these
   rows. It remains intact, and the live journal still speaks for new exits but
   cannot certify the missing prefix. *)
let replay_live journal (history : history) =
  let { live; cold; _ } = journal in
  let boundary = through_seq cold.folded in
  let prefix =
    List.take_while (fun (c : Change.t) -> c.seq <= boundary) (List.rev live.commits)
  in
  let implied =
    (left_of_history { history with unsequenced = []; changes = prefix } ~current:[]).left
  in
  let cut = cut_of cold in
  (* Recover a missing legacy cut only from a matching replay.
     Imported withdrawals precede every removal from this file. *)
  let candidate = Laws.Replay.previous live.origin_known cold.removals implied in
  let retained = history.retained in
  let witnessed =
    Laws.Recovery.candidate true (Option.is_some cut) boundary retained.witnessed candidate
  in
  let prior = if Option.is_some retained.since then witnessed else history.unsequenced in
  if journal.only_copies && Laws.covers sequence 0 boundary prefix && prior = implied
  then
    replay_counts ~fresh:live.origin_known ~cut prefix history.id_counts
    |> Result.map (fun id_counts ->
      { history with id_counts; retained = { retained with witnessed } })
  else Error ()
;;

(* Search can show historical exits, but they precede every change of the
   new journal, regardless of seq. *)
let exits_before_start journal (history : history) =
  let cold = journal.cold in
  let boundary = through_seq cold.folded in
  let older =
    By_seq.bindings cold.versions
    |> List.filter_map (function
      | seq, [ change ] when seq > boundary -> Some change
      | _, _ -> None)
  in
  (left_of_history
     { history with unsequenced = List.rev cold.removals; changes = older }
     ~current:[])
    .left
;;

(* Adoption can start numbering at one again after a broken line.
   Group only rows after that last start and retain the raw prelude. *)
let last_generation journal =
  let { live; opaque; _ } = journal in
  let changes, conflicts =
    List.filter (fun (c : Change.t) -> Generation.contains live.span c.line_at) live.commits
    |> List.fold_left add_change By_seq.empty
    |> By_seq.bindings
    |> List.partition_map (function
      | _, [ change ] -> Either.Left change
      | _, _ -> Either.Right ())
  in
  changes, Opaque_rows.cardinal opaque + List.length conflicts
;;

(* A clean sequence can be used once in each generation. The raw scan
   retains both versions for recovery. Search counts a conflict only
   when at least one generation disagrees with itself. [live_only]
   contains only unambiguous sequences from the active generation. *)
let unreadable_in_search journal ~live_only =
  List.fold_left
    (fun n (c : Change.t) ->
       match By_seq.find_opt c.seq journal.cold.versions, By_seq.find_opt c.seq journal.versions with
       | Some [ _ ], Some (_ :: _ :: _) -> n - 1
       | _, _ -> n)
    journal.unreadable live_only
;;

(* {1 The scan} *)

(* The live log alone, when it holds a journal from its start. *)
type own_journal =
  { rows : Change.t list
  ; undecodable : int
  ; inherited : t  (** What search shows of the journal before it. *)
  }

type scan =
  { history : history
  ; last : (int * Log.line) option
  ; own : own_journal option
  }

let scan_unlocked path =
  let open Result.Syntax in
  (* A checkpoint publishes the archive first. Capturing live before cold
     therefore sees either copy of every committed sequence, including when
     another process is between the two atomic renames. *)
  let* live = Log_store.fold_with_raw path ~init:no_live_rows ~f:read_live_row in
  let+ cold = read_cold (Log_store.archive_path_of_log_path path) in
  let journal = join live cold in
  let not_copied = not_copied journal in
  let unsequenced = List.rev cold.removals |> List.filter not_copied in
  let counted = read_counters cold ~unsequenced in
  let contradicted = legacy_contradicted journal counted ~unsequenced in
  let history = history_of journal counted ~contradicted ~unsequenced ~not_copied in
  let history, detached, own_exits =
    match live.opening with
    | Started_here when not live.restarted ->
      (match replay_live journal history with
       | Ok history -> history, false, Some []
       | Error () ->
         ( { history with retained = { history.retained with witnessed = [] } }
         , true
         , Some (exits_before_start journal history) ))
    | Unread | Started_here | Checkpointed | Headless -> history, origin_is_broken live, None
  in
  (* A checkpoint can coexist with a newer archive during the two
     renames. Its future rows and counters must never be attributed to
     this snapshot. Preserve the files for a fresh read or recovery. *)
  let detached =
    detached || contradicted
    || Laws.Counts.foreign history.retained.live_tip (last_archived cold)
         (through_seq cold.folded)
         (Option.fold ~none:0
            ~some:(fun (c : Memory_id_clset.t) -> c.through_seq)
            counted.counts)
  in
  let live_only, live_unreadable =
    if detached then last_generation journal else [], journal.unreadable
  in
  let own =
    Option.map
      (fun left ->
         { rows = List.rev live.commits
         ; undecodable = Opaque_rows.cardinal live.damaged
         ; inherited = { left; unreadable = unreadable_in_search journal ~live_only }
         })
      own_exits
  in
  let retained = { history.retained with detached; live_only; live_unreadable } in
  { history = { history with retained }; last = live.last; own }
;;

let history_unlocked path = Result.map (fun scan -> scan.history) (scan_unlocked path)

let history path = with_path_lock ~log_path:path (fun () -> history_unlocked path)

let read_projection ~ledger path ~current =
  let open Result.Syntax in
  let+ { history; last; own } =
    with_path_lock ~log_path:path (fun () -> scan_unlocked path)
  in
  let retained = history.retained in
  let last_seq =
    match last with
    | None | Some (_, Log.Started _) -> 0
    | Some (_, Committed c) -> c.seq
  in
  let suffix_covered =
    retained.counts_match
    && Laws.covers sequence (frontier history history.folded) last_seq history.changes
  in
  let continuous =
    (not retained.detached) && Option.is_none retained.since && suffix_covered
  in
  let projection, suffix_covered =
    match ledger, own with
    | false, Some { inherited = { left; unreadable }; _ } when retained.detached ->
      { history with unsequenced = left; changes = retained.live_only; unreadable }, false
    | false, None when retained.detached -> live_projection history, false
    | true, Some { rows; undecodable; _ } ->
      ( { history with unsequenced = []; changes = rows; unreadable = undecodable }
      , Laws.covers sequence 0 last_seq rows )
    | true, None when not continuous ->
      ( { history with unsequenced = retained.witnessed }
      , suffix_covered && not retained.detached )
    | true, None | false, (Some _ | None) -> history, suffix_covered
  in
  left_of_history projection ~current, { live = last; suffix_covered; continuous }
;;

let read_with_journal = read_projection ~ledger:false
let read_for_ledger = read_projection ~ledger:true

let read path ~current = Result.map fst (read_with_journal path ~current)
