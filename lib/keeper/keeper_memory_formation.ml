module Digest = Agent_core.Checkpoint_objects
module Row = Librarian_formation_row
module Archive = Librarian_formation_archive
module Memory = Keeper_memory_os_types
module Turn_log = Keeper_turn_log
module Turn_store = Keeper_turn_log_store
module By_id = Map.Make (String)
module Id_set = Set_util.StringSet

type unavailable =
  | Snapshot_not_retained
  | Snapshot_ambiguous
  | Journal_unreadable
  | Fact_version_unproved

type coverage =
  | Retained
  | Before_retained_history
  | After_adoption
  | After_journal_gap

type cause =
  | Direct
  | Librarian_read
  | Librarian_make_room
  | Librarian_synthesis

type unit_source =
  | Turn of Ids.Turn_ref.t
  | Reset of { at : float }
  | Unit_unavailable

type event_kind = Keeper_memory_formation_proof.kind =
  | Materialized
  | Revised
  | Merged
  | Reobserved

type event =
  { kind : event_kind
  ; at : float
  ; cause : cause
  ; slot : string option
  ; units : unit_source list
  }

type t = { coverage : coverage; events : event list }

let proof_coverage result : Keeper_memory_formation_proof.coverage =
  match result.coverage with
  | Before_retained_history | After_adoption | After_journal_gap -> Partial
  | Retained ->
    if List.exists
         (fun event ->
           List.exists (function Unit_unavailable -> true | Turn _ | Reset _ -> false) event.units)
         result.events
    then Partial
    else Complete
;;

let proof_event event : Keeper_memory_formation_proof.event =
  let turn_refs =
    List.filter_map (function Turn turn -> Some turn | Reset _ | Unit_unavailable -> None)
      event.units
    |> List.sort_uniq (fun a b -> String.compare (Ids.Turn_ref.to_string a) (Ids.Turn_ref.to_string b))
  in
  { kind = event.kind; at = event.at; turn_refs }
;;

type attributed_unit =
  | Source_offset of { turn_log : Turn_log.Log_id.t; offset : int }
  | Invalid_offset

type pending = { event : event; attributed_units : attributed_unit list }

type tracked =
  | Unknown
  | Absent
  | Inconsistent
  | Held of Memory.fact * pending list

type facts_at_revision =
  { untracked : tracked
  ; by_id : tracked By_id.t
  }

let unknown_facts = { untracked = Unknown; by_id = By_id.empty }

type chain =
  { seq : int option
  ; after : Digest.digest
  ; revision : int
  ; boundary : coverage
  ; facts : facts_at_revision
  }

type anchor =
  | Unseen
  | Found of coverage * facts_at_revision
  | Repeated

type scan = { chain : chain option; gap : bool; anchor : anchor }

let equal_digest (left : Digest.digest) (right : Digest.digest) =
  String.equal (left :> string) (right :> string)
;;

type fact_effects =
  { added : Memory.fact list
  ; removed : bool
  ; touched : bool
  ; offsets : int list
  ; relationship : event_kind option
  }

let requested_effects requested (commit : Row.commit) =
  let update id f by_id =
    if Id_set.mem id requested
    then
      By_id.update id
        (fun prior ->
           let prior = Option.value prior
               ~default:{ added = []; removed = false; touched = false; offsets = []; relationship = None } in
           Some (f prior))
        by_id
    else by_id
  in
  let added =
    List.fold_left
      (fun by_id fact ->
         update (Memory.memory_id fact) (fun entry -> { entry with added = fact :: entry.added }) by_id)
      By_id.empty commit.added
  in
  let removed =
    List.fold_left
      (fun by_id (id, (removal : Row.removal)) ->
         let by_id = update id (fun entry -> { entry with removed = true }) by_id in
         match removal with
         | Revised_into into ->
           update into (fun entry -> { entry with relationship = Some Revised }) by_id
         | Merged_into into ->
           update into
             (fun entry -> if entry.relationship = Some Revised then entry
               else { entry with relationship = Some Merged })
             by_id
         | Removed -> by_id)
      added commit.removed
  in
  let touched =
    List.fold_left
      (fun by_id id ->
         update id (fun entry -> { entry with touched = true }) by_id)
      removed commit.touched
  in
  List.fold_left
    (fun by_id (id, offsets) ->
       By_id.update id
         (Option.map (fun entry -> { entry with offsets = List.rev_append offsets entry.offsets }))
         by_id)
    touched commit.sources
;;

let pending_event ~offsets ~kind cause slot (commit : Row.commit) =
  let attributed_units =
    match commit.action with
    | Read { turn_log; range = Some range; _ } ->
      List.map
        (fun offset ->
           let in_range =
             offset >= 0
             && (match range with Through_line line -> offset <= line | Single_line line -> Int.equal offset line)
           in
           if in_range then Source_offset { turn_log; offset }
           else Invalid_offset)
        (List.sort_uniq Int.compare offsets)
    | Read { range = None; _ } | Direct | Make_room _ | Synthesize _ | Adopt | Skip | Checkpoint -> []
  in
  { event = { kind; at = commit.at; cause; slot; units = [] }; attributed_units }
;;

let follow_fact ~cause ~slot (commit : Row.commit) { added; removed; touched; offsets; relationship } tracked =
  let current =
    match tracked with
    | Held (fact, _) when not removed ->
      [ if touched then { fact with last_seen = Float.max fact.last_seen commit.at } else fact ]
    | Held _ | Unknown | Absent | Inconsistent -> []
  in
  let event kind = pending_event ~offsets ~kind cause slot commit in
  match List.append current (List.rev added) with
  | [] when removed -> Absent
  | [] -> tracked
  | [ fact ] when added <> [] ->
    Held (fact, [ event (Option.value relationship ~default:Materialized) ])
  | [ fact ] ->
    (match tracked, relationship with
     | Held (_, events), Some kind -> Held (fact, event kind :: events)
     | Held (before, events), None when not (Float.equal before.last_seen fact.last_seen) ->
       Held (fact, event Reobserved :: events)
     | (Held _ | Unknown | Absent | Inconsistent), _ -> tracked)
  | _ :: _ :: _ -> Inconsistent
;;

let tracked_fact facts id =
  Option.value (By_id.find_opt id facts.by_id) ~default:facts.untracked
;;

let follow_facts ~requested ~cause ~slot (commit : Row.commit) facts =
  let updates = requested_effects requested commit in
  let by_id =
    By_id.fold
      (fun id changes by_id ->
         let tracked = follow_fact ~cause ~slot commit changes (tracked_fact facts id) in
         By_id.add id tracked by_id)
      updates facts.by_id
  in
  { facts with by_id }
;;

let continues ~seq ~after ~revision (commit : Row.commit) ~same_bytes =
  let revision_continues =
    match commit.action with
    | Adopt -> true
    | Direct | Read _ | Make_room _ | Synthesize _ | Skip | Checkpoint ->
      Int.equal commit.revision (if same_bytes then revision else revision + 1)
  in
  Option.fold
    ~none:(Int.equal commit.seq 1)
    ~some:(fun seq -> Int.equal commit.seq (seq + 1))
    seq
  && equal_digest after commit.basis
  && revision_continues
;;

let advance ~requested scan (commit : Row.commit) =
  let same_bytes = equal_digest commit.basis commit.after in
  let continuous =
    match scan.chain with
    | Some ({ seq; after; revision; _ } as previous)
      when continues ~seq ~after ~revision commit ~same_bytes -> Some previous
    | Some _ | None -> None
  in
  let gap = Option.is_some scan.chain && Option.is_none continuous in
  let boundary, facts =
    match continuous with
    | Some previous -> previous.boundary, previous.facts
    | None -> After_journal_gap, unknown_facts
  in
  (* After anchoring, only chain integrity and uniqueness matter. The
     immutable anchored fact map already contains the requested lifecycles. *)
  let follow ~cause ~slot =
    match scan.anchor with
    | Unseen -> follow_facts ~requested ~cause ~slot commit facts
    | Found _ | Repeated -> facts
  in
  let boundary, facts =
    match commit.action, same_bytes with
    | Checkpoint, true when Option.is_some continuous -> boundary, facts
    | Checkpoint, _ -> Before_retained_history, unknown_facts
    | Adopt, false -> After_adoption, unknown_facts
    | Skip, false -> After_journal_gap, { unknown_facts with untracked = Inconsistent }
    | (Adopt | Skip | Direct | Read _ | Make_room _ | Synthesize _), true ->
      boundary, facts
    | Direct, false -> boundary, follow ~cause:Direct ~slot:None
    | Read { slot; _ }, false ->
      boundary, follow ~cause:Librarian_read ~slot:(Some slot)
    | Make_room slot, false ->
      boundary, follow ~cause:Librarian_make_room ~slot:(Some slot)
    | Synthesize slot, false ->
      boundary, follow ~cause:Librarian_synthesis ~slot:(Some slot)
  in
  ( { seq = Some commit.seq; after = commit.after; revision = commit.revision; boundary; facts }
  , Option.is_some continuous && same_bytes
  , gap )
;;

let decode codec raw =
  match Yojson.Safe.from_string raw with
  | json -> Result.to_option (codec json)
  | exception Yojson.Json_error _ -> None
;;

let scan_row ~requested ~snapshot_sha256 ~snapshot_revision scan row =
  let observe ~same_snapshot ~gap chain =
    let anchor =
      if Int.equal chain.revision snapshot_revision && equal_digest chain.after snapshot_sha256
      then (
        match scan.anchor with
        | Unseen -> Found (chain.boundary, chain.facts)
        | Found _ | Repeated -> if same_snapshot then scan.anchor else Repeated)
      else scan.anchor
    in
    { chain = Some chain; gap; anchor }
  in
  if scan.gap
  then scan
  else
    match row with
    | Row.Started { snapshot; revision } ->
      observe ~same_snapshot:false ~gap:(Option.is_some scan.chain)
        { seq = None; after = snapshot; revision; boundary = Before_retained_history; facts = unknown_facts }
    | Committed commit ->
      let chain, same_snapshot, gap = advance ~requested scan commit in
      observe ~same_snapshot ~gap chain
;;

let read_log_line path offset =
  match
    Private_jsonl_scan.fold_from_decoded path ~from:offset ~rows_per_read:1
      ~decode:(fun ~at:_ raw -> decode Keeper_turn_log_codec.of_json raw)
      ~init:()
      ~f:(fun () line -> Private_jsonl_scan.Stop line)
  with
  | Ok (Stopped line) -> line
  | Ok (Reached_end ()) | Error _ -> None
;;

let read_attribution read_line (start : Turn_store.start) = function
  | Source_offset { turn_log; offset } when Turn_log.Log_id.equal start.id turn_log ->
    (match read_line offset with
     | Some (Turn_log.Closed { turn; _ }) when turn < offset ->
       (match read_line turn with
        | Some (Turn_log.Opened { turn_ref; _ }) -> Turn turn_ref
        | Some (Log_started _ | Closed _ | Reset _) | None -> Unit_unavailable)
     | Some (Reset { at; _ }) -> Reset { at }
     | Some (Log_started _ | Opened _ | Closed _) | None -> Unit_unavailable)
  | Source_offset _ | Invalid_offset -> Unit_unavailable
;;

let resolve_units path formations =
  let assemble read =
    List.map
      (fun (claim, unresolved) ->
         claim,
         Result.map
           (fun (coverage, pending) ->
              let events =
                List.rev_map
                  (fun pending -> { pending.event with units = List.map read pending.attributed_units })
                  pending
              in
              { coverage; events })
           unresolved)
      formations
  in
  let without_links () = assemble (fun _ -> Unit_unavailable) in
  let needs_sources (_, unresolved) =
    match unresolved with
    | Error _ -> false
    | Ok (_, pending) -> List.exists (fun pending -> pending.attributed_units <> []) pending
  in
  if List.exists needs_sources formations
  then (
    match Turn_store.read_start path with
    | Ok (Some start) ->
      let memo = Hashtbl.create 16 in
      let read_line offset =
        match Hashtbl.find_opt memo offset with
        | Some line -> line
        | None ->
          let line = read_log_line path offset in
          Hashtbl.add memo offset line;
          line
      in
      let linked = assemble (read_attribution read_line start) in
      (match Turn_store.read_start path with
       | Ok (Some after) when Turn_log.Log_id.equal start.id after.id -> linked
       | Ok (Some _ | None) | Error _ -> without_links ())
    | Ok None | Error _ -> without_links ())
  else without_links ()
;;

let read_journal ~keepers_dir ~keeper_id =
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  (* Copy only complete rows under the file lock. JSON decoding and replay run
     on the verified copy after releasing the lock used by the writer. *)
  match Fs_compat.fold_private_jsonl_locked_result path ~init:[] ~f:(fun rows row -> row :: rows) with
  | Fs_compat.Private_file_succeeded Missing
  | Private_file_succeeded_with_cleanup_failure { value = Missing; _ } -> Error Snapshot_not_retained
  | Private_file_succeeded (Present { value; _ })
  | Private_file_succeeded_with_cleanup_failure { value = Present { value; _ }; _ } ->
    let rec decode_rows rows = function
      | [] -> Ok (List.rev rows)
      | raw :: rest ->
        (match Archive.decode_log_row raw with
         | None -> Error Journal_unreadable
         | Some line -> decode_rows (line :: rows) rest)
    in
    let open Result.Syntax in
    let* live = decode_rows [] (List.rev value) in
    let* archived =
      match live with
      | [] -> Ok []
      | first :: _ ->
        (match Archive.previous_segment first with
         | None -> Ok []
         | Some digest -> Result.map_error (fun _ -> Journal_unreadable) (Archive.read ~log_path:path digest))
    in
    Ok (archived, live)
  | Private_file_failed _ | Private_file_failed_with_cleanup_failure _ -> Error Journal_unreadable
;;

type beginning = Original_start | Retained_checkpoint of int

let fold_commits ~keepers_dir ~keeper_id ~init ~f ~finish =
  let open Result.Syntax in
  let* archived, live = read_journal ~keepers_dir ~keeper_id in
  let module Reader = Keeper_memory_snapshot_read in
  let project image bytes = Reader.ordinary_projection image, Digest.digest_of_bytes bytes in
  let* current, digest =
    match Reader.read ~keepers_dir ~keeper_id ~project with
    | Ok (Some image) -> Ok image
    | Ok None -> Error Snapshot_not_retained
    | Error _ -> Error Journal_unreadable
  in
  let module Evidence = Librarian_history_effects in
  (* A writer appends the journal before publishing its snapshot. An
     intervening write can also leave our copy behind. Inventory checks
     only make sense for the exact bytes named by this tail. *)
  let* () =
    match List.rev live with
    | last :: _ when equal_digest (Librarian_log.snapshot_after last) digest -> Ok ()
    | [] | _ :: _ -> Error Snapshot_not_retained
  in
  let* projected =
    match Evidence.project ~current (List.rev_map Evidence.entry live) with
    | Some rows -> Ok rows
    | None -> Error Fact_version_unproved
  in
  let step ~live cursor row =
    let* previous, state = cursor in
    match previous, row with
    | None, Row.Started { snapshot; revision } ->
      Ok (Some (Original_start, None, snapshot, revision), state)
    (* A checkpoint with no predecessor can be the oldest retained
       baseline. It cannot supply an edit or repair an internal gap. *)
    | None, Row.Committed c ->
      (match c.action with
       | Checkpoint when c.seq > 0 && equal_digest c.basis c.after
                         && List.is_empty c.added && List.is_empty c.removed
                         && List.is_empty c.touched && List.is_empty c.sources ->
         Ok (Some (Retained_checkpoint c.seq, Some c.seq, c.after, c.revision), state)
       | Direct | Read _ | Make_room _ | Synthesize _ | Adopt | Skip | Checkpoint ->
         Error Journal_unreadable)
    | Some (beginning, seq, after, revision), Row.Committed commit ->
      let same_bytes = equal_digest commit.basis commit.after in
      if continues ~seq ~after ~revision commit ~same_bytes
      then Ok (Some (beginning, Some commit.seq, commit.after, commit.revision), f state commit ~live ~same_bytes)
      else Error Journal_unreadable
    | Some _, Started _ -> Error Journal_unreadable
  in
  let first = List.fold_left (step ~live:None) (Ok (None, init)) archived in
  let rec fold_live cursor logs rows =
    match logs, rows with
    | [], [] -> cursor
    | line :: logs, row :: rows ->
      let live = match line with Librarian_log.Started _ -> None | Committed c -> Some c in
      fold_live (step ~live cursor row) logs rows
    | [], _ :: _ | _ :: _, [] -> Error Journal_unreadable
  in
  let* previous, result = fold_live first live projected in
  match previous with
  | Some (beginning, _, after, revision)
    when Int.equal current.revision revision && equal_digest after digest ->
    let held id = List.exists (fun fact -> String.equal (Memory.memory_id fact) id) current.facts in
    Ok (finish beginning ~held result)
  | None | Some _ -> Error Snapshot_not_retained
;;

let read_anchor ~keepers_dir ~keeper_id ~requested ~snapshot_sha256 ~snapshot_revision =
  let open Result.Syntax in
  let* archived, live = read_journal ~keepers_dir ~keeper_id in
  let init = { chain = None; gap = false; anchor = Unseen } in
  let f = scan_row ~requested ~snapshot_sha256 ~snapshot_revision in
  let scan = List.fold_left f init archived in
  (* Even a later complete row can have adopted the same observed bytes.
     Without decoding it, the scan cannot establish a unique generation. *)
  match List.fold_left (fun scan line -> f scan (Row.of_log line)) scan live with
  | { gap = true; _ } -> Error Journal_unreadable
  | { anchor = Unseen; _ } -> Error Snapshot_not_retained
  | { anchor = Repeated; _ } -> Error Snapshot_ambiguous
  | { anchor = Found (coverage, facts); _ } -> Ok (coverage, facts)
;;

let at_anchor (coverage, facts) (memory_id, fact_version) =
  match tracked_fact facts memory_id with
  | Absent | Inconsistent -> None, Error Fact_version_unproved
  | Unknown -> None, Ok (coverage, [])
  | Held (fact, pending) ->
    (match Keeper_memory_os_fact_version.of_fact fact with
     | Some actual when String.equal actual fact_version -> Some fact.claim, Ok (Retained, pending)
     | Some _ | None -> None, Error Fact_version_unproved)
;;

let resolve_many ~keepers_dir ~turns_dir ~keeper_id ~facts ~snapshot_sha256 ~snapshot_revision =
  match facts with
  | [] -> []
  | _ :: _ ->
    let requested = List.fold_left (fun ids (id, _) -> Id_set.add id ids) Id_set.empty facts in
    (match read_anchor ~keepers_dir ~keeper_id ~requested ~snapshot_sha256 ~snapshot_revision with
     | Error error -> List.map (fun _ -> None, Error error) facts
     | Ok anchor ->
       let turn_path = Turn_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id in
       List.map (at_anchor anchor) facts |> resolve_units turn_path)
;;

let resolve ~keepers_dir ~turns_dir ~keeper_id ~memory_id ~fact_version ~snapshot_sha256
      ~snapshot_revision =
  match resolve_many ~keepers_dir ~turns_dir ~keeper_id ~facts:[ memory_id, fact_version ]
          ~snapshot_sha256 ~snapshot_revision with
  | [ _, formation ] -> formation
  | [] | _ :: _ :: _ -> Error Fact_version_unproved
;;
