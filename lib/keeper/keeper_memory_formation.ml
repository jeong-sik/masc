module Digest = Agent_core.Checkpoint_objects
module Log = Librarian_log
module Memory = Keeper_memory_os_types
module Turn_log = Keeper_turn_log
module Turn_store = Keeper_turn_log_store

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

type event_kind = Materialized | Revised | Merged | Reobserved

type event =
  { kind : event_kind
  ; at : float
  ; cause : cause
  ; slot : string option
  ; units : unit_source list
  }

type t = { coverage : coverage; events : event list }

type attributed_unit =
  | Source_offset of { turn_log : Turn_log.Log_id.t; offset : int }
  | Invalid_offset

type pending = { event : event; attributed_units : attributed_unit list }

type tracked =
  | Unknown
  | Absent
  | Inconsistent
  | Held of Memory.fact * pending list

type chain =
  { seq : int option
  ; after : Digest.digest
  ; revision : int
  ; boundary : coverage
  ; tracked : tracked
  }

type anchor =
  | Unseen
  | Found of coverage * tracked
  | Repeated

type scan = { chain : chain option; gap : bool; anchor : anchor }

let equal_digest (left : Digest.digest) (right : Digest.digest) =
  String.equal (left :> string) (right :> string)
;;

let predecessor_relationship ~memory_id (effects : Librarian_effects.t) =
  List.fold_left
    (fun kind (fact, (removal : Librarian_effects.removal)) ->
       if Memory.is_ordinary fact
       then (
         match removal with
         | (Revised_into into | Superseded_by into) when String.equal into memory_id -> Some Revised
         | Merged_into into when String.equal into memory_id && kind <> Some Revised -> Some Merged
         | Revised_into _ | Superseded_by _ | Merged_into _ | Dropped _ | Retracted _
         | Support_lost _ | Molted _ -> kind)
       else kind)
    None effects.removed
;;

let pending_event ~memory_id ~kind cause slot (commit : Log.commit) =
  let attributed_units =
    match commit.cause, commit.covers_through with
    | Read { shown; _ }, Through { line; _ } ->
      let offsets =
        List.concat_map
          (fun (id, offsets) -> if String.equal id memory_id then offsets else [])
          commit.effects.sources
        |> List.sort_uniq Int.compare
      in
      List.map
        (fun offset ->
           let in_range =
             offset >= 0
             && (match shown with With_memory -> offset <= line | Item_alone _ -> Int.equal offset line)
           in
           if in_range then Source_offset { turn_log = commit.turn_log; offset }
           else Invalid_offset)
        offsets
    | Read _, Before_first
    | (Direct _ | Make_room _ | Molt_and_synthesize _ | Adopt _ | Skip _ | Checkpoint _), _ -> []
  in
  { event = { kind; at = commit.at; cause; slot; units = [] }; attributed_units }
;;

let follow_fact ~memory_id ~cause ~slot (commit : Log.commit) tracked =
  let has_id fact = Memory.is_ordinary fact && String.equal (Memory.memory_id fact) memory_id in
  let effects : Librarian_effects.t =
    { Librarian_effects.empty with
      added = List.filter has_id commit.effects.added
    ; removed = List.filter (fun (fact, _) -> has_id fact) commit.effects.removed
    ; touched = List.filter (String.equal memory_id) commit.effects.touched
    }
  in
  let current =
    match tracked with Held (fact, _) -> [ fact ] | Unknown | Absent | Inconsistent -> []
  in
  let event kind = pending_event ~memory_id ~kind cause slot commit in
  let relationship = predecessor_relationship ~memory_id commit.effects in
  match Librarian_effects.apply ~at:commit.at current effects with
  | [] when effects.removed <> [] -> Absent
  | [] -> tracked
  | [ fact ] when effects.added <> [] ->
    Held (fact, [ event (Option.value relationship ~default:Materialized) ])
  | [ fact ] ->
    (match tracked, relationship with
     | Held (_, events), Some kind -> Held (fact, event kind :: events)
     | Held (before, events), None when not (Float.equal before.last_seen fact.last_seen) ->
       Held (fact, event Reobserved :: events)
     | (Held _ | Unknown | Absent | Inconsistent), _ -> tracked)
  | _ :: _ :: _ -> Inconsistent
;;

let continues previous (commit : Log.commit) ~same_bytes =
  let revision_continues =
    match commit.cause with
    | Adopt _ -> true
    | Direct _ | Read _ | Make_room _ | Molt_and_synthesize _ | Skip _ | Checkpoint _ ->
      Int.equal commit.revision (if same_bytes then previous.revision else previous.revision + 1)
  in
  Option.fold
    ~none:(Int.equal commit.seq 1)
    ~some:(fun seq -> Int.equal commit.seq (seq + 1))
    previous.seq
  && equal_digest previous.after commit.basis
  && revision_continues
;;

let advance ~memory_id scan (commit : Log.commit) =
  let same_bytes = equal_digest commit.basis commit.after in
  let continuous =
    match scan.chain with
    | Some previous when continues previous commit ~same_bytes -> Some previous
    | Some _ | None -> None
  in
  let gap = Option.is_some scan.chain && Option.is_none continuous in
  let boundary, tracked =
    match continuous with
    | Some previous -> previous.boundary, previous.tracked
    | None -> After_journal_gap, Unknown
  in
  let boundary, tracked =
    match commit.cause, same_bytes with
    | Checkpoint _, _ -> Before_retained_history, Unknown
    | Adopt _, false -> After_adoption, Unknown
    | Skip _, false -> After_journal_gap, Inconsistent
    | (Adopt _ | Skip _ | Direct _ | Read _ | Make_room _ | Molt_and_synthesize _), true ->
      boundary, tracked
    | Direct _, false -> boundary, follow_fact ~memory_id ~cause:Direct ~slot:None commit tracked
    | Read { slot; _ }, false ->
      boundary, follow_fact ~memory_id ~cause:Librarian_read ~slot:(Some slot) commit tracked
    | Make_room { slot; _ }, false ->
      boundary, follow_fact ~memory_id ~cause:Librarian_make_room ~slot:(Some slot) commit tracked
    | Molt_and_synthesize { slot; _ }, false ->
      boundary, follow_fact ~memory_id ~cause:Librarian_synthesis ~slot:(Some slot) commit tracked
  in
  ( { seq = Some commit.seq; after = commit.after; revision = commit.revision; boundary; tracked }
  , Option.is_some continuous && same_bytes
  , gap )
;;

let decode codec raw =
  match Yojson.Safe.from_string raw with
  | json -> Result.to_option (codec json)
  | exception Yojson.Json_error _ -> None
;;

let scan_row ~memory_id ~snapshot_sha256 ~snapshot_revision scan raw =
  let observe ~same_snapshot ~gap chain =
    let anchor =
      if Int.equal chain.revision snapshot_revision && equal_digest chain.after snapshot_sha256
      then (
        match scan.anchor with
        | Unseen -> Found (chain.boundary, chain.tracked)
        | Found _ | Repeated -> if same_snapshot then scan.anchor else Repeated)
      else scan.anchor
    in
    { chain = Some chain; gap; anchor }
  in
  if scan.gap
  then scan
  else
    match decode Librarian_log_codec.of_json raw with
    | Some (Log.Started { snapshot; revision; _ }) ->
      observe ~same_snapshot:false ~gap:(Option.is_some scan.chain)
        { seq = None; after = snapshot; revision; boundary = Before_retained_history; tracked = Unknown }
    | Some (Committed commit) ->
      let chain, same_snapshot, gap = advance ~memory_id scan commit in
      observe ~same_snapshot ~gap chain
    | None -> { scan with chain = None; gap = true }
;;

let read_log_line path offset =
  match
    Private_jsonl_scan.fold_from path ~from:offset ~rows_per_read:1 ~init:()
      ~f:(fun () ~at:_ raw -> Private_jsonl_scan.Stop (decode Keeper_turn_log_codec.of_json raw))
  with
  | Ok (Stopped line) -> line
  | Ok (Reached_end ()) | Error _ -> None
;;

let read_attribution path (start : Turn_store.start) = function
  | Source_offset { turn_log; offset } when Turn_log.Log_id.equal start.id turn_log ->
    (match read_log_line path offset with
     | Some (Turn_log.Closed { turn; _ }) when turn < offset ->
       (match read_log_line path turn with
        | Some (Turn_log.Opened { turn_ref; _ }) -> Turn turn_ref
        | Some (Log_started _ | Closed _ | Reset _) | None -> Unit_unavailable)
     | Some (Reset { at; _ }) -> Reset { at }
     | Some (Log_started _ | Opened _ | Closed _) | None -> Unit_unavailable)
  | Source_offset _ | Invalid_offset -> Unit_unavailable
;;

let resolve_units path pending =
  let to_events read =
    List.rev_map
      (fun pending -> { pending.event with units = List.map read pending.attributed_units })
      pending
  in
  if List.exists (fun pending -> pending.attributed_units <> []) pending
  then (
    match Turn_store.read_start path with
    | Ok (Some start) ->
      let events = to_events (read_attribution path start) in
      (match Turn_store.read_start path with
       | Ok (Some after) when Turn_log.Log_id.equal start.id after.id -> events
       | Ok (Some _ | None) | Error _ -> to_events (fun _ -> Unit_unavailable))
    | Ok None | Error _ -> to_events (fun _ -> Unit_unavailable))
  else to_events (fun _ -> Unit_unavailable)
;;

let resolve ~keepers_dir ~turns_dir ~keeper_id ~memory_id ~fact_version ~snapshot_sha256
      ~snapshot_revision =
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let init = { chain = None; gap = false; anchor = Unseen } in
  let f = scan_row ~memory_id ~snapshot_sha256 ~snapshot_revision in
  let resolve_scan = function
    (* Even a later complete row can have adopted the same observed bytes.
       Without decoding it, the scan cannot establish a unique generation. *)
    | { gap = true; _ } -> Error Journal_unreadable
    | { anchor = Unseen; _ } -> Error Snapshot_not_retained
    | { anchor = Repeated; _ } -> Error Snapshot_ambiguous
    | { anchor = Found (_, (Absent | Inconsistent)); _ } -> Error Fact_version_unproved
    | { anchor = Found (coverage, Unknown); _ } -> Ok { coverage; events = [] }
    | { anchor = Found (_, Held (fact, pending)); _ } ->
      (match Keeper_tool_memory_runtime.ordinary_fact_version fact with
       | Some actual when String.equal actual fact_version ->
         let turn_path = Turn_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id in
         Ok { coverage = Retained; events = resolve_units turn_path pending }
       | Some _ | None -> Error Fact_version_unproved)
  in
  (* Copy only complete rows under the file lock. JSON decoding and replay run
     on the verified copy after releasing the lock used by the writer. *)
  match Fs_compat.fold_private_jsonl_locked_result path ~init:[] ~f:(fun rows row -> row :: rows) with
  | Fs_compat.Private_file_succeeded Missing
  | Private_file_succeeded_with_cleanup_failure { value = Missing; _ } -> Error Snapshot_not_retained
  | Private_file_succeeded (Present { value; _ })
  | Private_file_succeeded_with_cleanup_failure { value = Present { value; _ }; _ } ->
    List.fold_left f init (List.rev value) |> resolve_scan
  | Private_file_failed _ | Private_file_failed_with_cleanup_failure _ -> Error Journal_unreadable
;;
