module Current = Keeper_memory_os_current_types
module Digest = Agent_core.Checkpoint_objects
module Snapshot_codec = Keeper_memory_os_snapshot_codec
module Envelope = Librarian_envelope
module Recovery = Librarian_recovery_laws
module Opening = Recovery.Opening
module Commit_time = Librarian_commit_time
module Log = Librarian_log
module Log_store = Librarian_log_store
module Turn_store = Keeper_turn_log_store

type stop =
  | Log_diverged of
      { expected : Digest.digest
      ; observed : Digest.digest
      }
  | Memory_unreadable
  | Log_unreadable
  | Store_unwritable
  | Raised of raised

and raised = { detail : string }

type location =
  { memory_dir : string
  ; turns_dir : string
  ; keeper_id : string
  }

type t =
  { location : location
  ; log_path : string
  ; snapshot_path : string
  ; log_end : int
  ; row_sha : Digest.digest
  ; tail : Log.line
  ; memory : Current.t
  ; digest : Digest.digest
  ; last_promotions : (int * Librarian_lifecycle.world_promotion list) option
  ; last_rewrite : Keeper_memory_commit_notifications.rewrite option
  }

let memory t = t.memory
let tail t = t.tail
let log_end t = t.log_end
let last_promotions t = t.last_promotions
let last_rewrite t = t.last_rewrite
let same (a : Digest.digest) (b : Digest.digest) = String.equal (a :> string) (b :> string)

type tip = int * Digest.digest

let tip t = t.log_end, t.row_sha
let equal_tip (a : tip) (b : tip) = Recovery.matches same a b

(* The snapshot a line says is on disk after it. *)
let named : Log.line -> Digest.digest = function
  | Started { snapshot; _ } -> snapshot
  | Committed { after; _ } -> after
;;

let encoded line = Yojson.Safe.to_string (Librarian_log_codec.to_json line)

let same_line left right = String.equal (encoded left) (encoded right)

module Snapshot_fault = Librarian_snapshot_fault

(* What the snapshot path holds. A read that failed says nothing about the
   file: it is not "no snapshot". *)
let read_snapshot_bytes path : (string, Snapshot_fault.t) result =
  match Fs_compat.load_regular_file_opt path with
  | Ok data ->
    let absent =
      Option.is_none data &&
      match Keeper_memory_snapshot_file.confirm_absence path with
      | Ok Absent -> true
      | Ok Appeared_regular | Error _ -> false
    in
    (match Recovery.Snapshot.read absent data with
     | Missing -> Error Snapshot_fault.Absent
     | Present bytes -> Ok bytes
     | Uncertain -> Error Snapshot_fault.Not_read)
  | Error (Fs_compat.Not_a_regular_file (_ : Unix.file_kind)) ->
    Error Snapshot_fault.Not_a_snapshot_file
  | Error (Fs_compat.Regular_file_unix_error _ | Fs_compat.Regular_file_unreadable _) ->
    Error Snapshot_fault.Not_read
;;

(* Reusing an existing file never changes its encoding. The Keeper
   writer owns this store while the bytes and binding are checked. *)
let confirm_snapshot path digest =
  let synced = Result.is_ok (Fs_compat.sync_file_and_parent_strict path) in
  let after =
    if synced then Option.map Digest.digest_of_bytes (Result.to_option (read_snapshot_bytes path))
    else None
  in
  Recovery.Snapshot.confirm same digest synced after
;;

let decode_snapshot bytes =
  match Yojson.Safe.from_string bytes with
  | exception Yojson.Json_error (_ : string) -> None
  | json ->
    (match Snapshot_codec.of_json json with
     | Error (_ : Snapshot_codec.snapshot_rejection) -> None
     | Ok memory -> Some memory)
;;

(* The digest is of the bytes the file holds, not of the bytes the codec
   would write for what they decode to. *)
let read_snapshot path =
  match read_snapshot_bytes path with
  | Error fault -> Error fault
  | Ok bytes ->
    (match decode_snapshot bytes with
     | None -> Error Snapshot_fault.Not_a_snapshot_file
     | Some memory -> Ok (memory, Digest.digest_of_bytes bytes))
;;

let stop_of_snapshot_fault : Snapshot_fault.t -> stop = function
  | Absent | Not_a_snapshot_file -> Memory_unreadable
  | Not_read -> Store_unwritable
;;

let write_snapshot path bytes =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception (_ : exn) -> Error ()
  | () ->
    (match Fs_compat.save_file_atomic_strict path bytes with
     | Ok () -> Ok ()
     | Error (_ : string) -> Error ())
;;

(* [Started] names the turn log, and the writer does not make that file. *)
let turn_log_start turn_log_path =
  match Turn_store.read_start turn_log_path with
  | Ok (Some start) -> Ok start
  | Ok None
  | Error
      (Turn_store.Read_failed _ | Row_undecodable _ | Log_start_missing | Moved_while_reading)
    -> Error Store_unwritable
;;

(* The line that starts reading the turn log from its first line. *)
let started ~at ~(start : Turn_store.start) ~(memory : Current.t) ~digest =
  Log.Started
    { at
    ; turn_log = start.id
    ; snapshot = digest
    ; revision = memory.revision
    ; turn_log_offset = 0
    ; covered = start.mark
    }
;;

module Journal = Librarian_delivery_laws

(* Rollback can fail after a complete but unsynced row was written.
   Only a confirmed tail can acknowledge this position. A first boot
   or an adoption past a corrupt line has no decodable predecessor. *)
let reconcile ~path ~at_end ~previous ~row_sha ~observed candidate =
  let predecessor = Option.map (fun sha -> at_end, sha) row_sha in
  let (evidence, recorded) : Log.line Journal.observation * Digest.digest option =
    match Log_store.confirmed_tail ?predecessor path with
    | Error (Log_store.Tail_undecodable _) -> Unreadable, None
    | Error (Read_failed _ | Moved_while_reading) -> Unconfirmed, None
    | Ok Nothing_written -> Empty, None
    | Ok (Written { rows_end; last; last_at; row_sha }) ->
      Synced_row (last_at, rows_end, last), Some row_sha
  in
  match Journal.reconcile same_line at_end previous candidate evidence with
  | Committed past ->
    (match recorded with
     | Some row_sha -> Ok (past, row_sha)
     | None -> Error Store_unwritable)
  | Need_boot -> Error Store_unwritable
  | Broken -> Error Log_unreadable
  | Conflict last ->
    let expected = Option.fold ~none:observed ~some:named last in
    Error (Log_diverged { expected; observed })
;;

type append_failure = Refused_line | Unconfirmed of stop

let append_at ?prior_facts ~path ~at_end ~previous ~row_sha ~observed line =
  match Log_store.append ~path ~at_end ?previous:row_sha ?prior_facts line with
  | Ok { new_end; row_sha; at = (_ : int) } -> Ok (new_end, row_sha)
  | Error (Log_store.Invalid_line _) -> Error Refused_line
  | Error (End_moved _ | Directory_unavailable _ | Write_failed _) ->
    reconcile ~path ~at_end ~previous ~row_sha ~observed line
    |> Result.map_error (fun stop -> Unconfirmed stop)
;;

let first_boot ~location ~log_path ~snapshot_path ~turn_log_path ~at =
  let open Result.Syntax in
  let* start = turn_log_start turn_log_path in
  let* memory, digest =
    match read_snapshot snapshot_path with
    | Ok ((_, digest) as found) ->
      if confirm_snapshot snapshot_path digest then Ok found else Error Store_unwritable
    | Error Snapshot_fault.Absent ->
      let memory = Envelope.empty ~at ~turn_log:start.id in
      let* bytes = Envelope.checked_bytes memory |> Result.map_error (fun _ -> Store_unwritable) in
      (match write_snapshot snapshot_path bytes with
       | Ok () -> Ok (memory, Digest.digest_of_bytes bytes)
       | Error () -> Error Store_unwritable)
    | Error ((Not_a_snapshot_file | Not_read) as fault) -> Error (stop_of_snapshot_fault fault)
  in
  let line = started ~at ~start ~memory ~digest in
  match append_at ~path:log_path ~at_end:0 ~previous:None ~row_sha:None ~observed:digest line with
  | Ok (new_end, row_sha) ->
    Ok
      { location
      ; log_path
      ; snapshot_path
      ; log_end = new_end
      ; row_sha
      ; tail = line
      ; memory
      ; digest
      ; last_promotions = None
      ; last_rewrite = None
      }
  | Error _ -> Error Store_unwritable
;;

let promotions_of_tail = function
  | Log.Committed { seq; effects = { promotions = _ :: _ as promos; _ }; _ } -> Some (seq, promos)
  | Log.Started _ | Log.Committed { effects = { promotions = []; _ }; _ } -> None
;;

let recover ~location ~log_path ~snapshot_path ~log_end ~row_sha ~(tail : Log.line) =
  match read_snapshot snapshot_path with
  | Error fault -> Error (stop_of_snapshot_fault fault)
  | Ok (memory, observed) ->
    let expected = named tail in
    let diverged = Error (Log_diverged { expected; observed }) in
    let opened memory digest =
      Ok { location; log_path; snapshot_path; log_end; row_sha; tail; memory; digest;
           last_promotions = promotions_of_tail tail; last_rewrite = None }
    in
    let revision, basis =
      match tail with
      | Started { revision; _ } -> revision, None
      | Committed c -> c.revision, Some c.basis
    in
    let target = revision, expected in
    match Recovery.recover same basis target (memory.revision, observed) with
    | Reuse ->
      if confirm_snapshot snapshot_path observed then opened memory observed
      else Error Store_unwritable
    | Conflict -> diverged
    | Invalid_revision -> Error Log_unreadable
    | Replay ->
      match tail with
      | Started _ -> diverged
      | Committed commit ->
        (match Librarian_snapshot_replay.verified ~previous:memory commit with
         | None -> diverged
         | Some (next, bytes) ->
           match write_snapshot snapshot_path bytes with
           | Ok () -> opened next expected
           | Error () -> Error Store_unwritable)
;;

let evidence (tail : (Log_store.tail, Log_store.read_error) result) =
  match tail with
  | Error (Tail_undecodable { rows_end; row_sha; _ }) -> Opening.Damaged (rows_end, row_sha)
  | Error (Read_failed _ | Moved_while_reading) -> Unconfirmed
  | Ok Nothing_written -> Absent
  | Ok (Written { rows_end; row_sha; last; _ }) -> Readable (rows_end, row_sha, last)
;;

let journal path = evidence (Log_store.confirmed_tail path)

let boot ~memory_dir ~turns_dir ~keeper_id ~at =
  let location = { memory_dir; turns_dir; keeper_id } in
  let log_path = Log_store.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id in
  let snapshot_path =
    Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id
  in
  match Recovery.Clock.boot Commit_time.valid at (journal log_path) with
  | Unreadable -> Error Log_unreadable
  | Retry -> Error Store_unwritable
  | Start ->
    let turn_log_path = Turn_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id in
    first_boot ~location ~log_path ~snapshot_path ~turn_log_path ~at
  | Restore (rows_end, row_sha, last) ->
    recover ~location ~log_path ~snapshot_path ~log_end:rows_end ~row_sha ~tail:last
;;

type recovery = (stop, Log.commit) Librarian_registry_laws.recovery

type committed =
  | Committed of
      { store : t
      ; line : Log.commit
      }
  | Recovery_required of recovery
  | Stopped of stop
  | Not_a_snapshot of Envelope.refusal

(* Where a commit leaves reading. *)
type reading =
  | Stays (* A direct write and an adoption move neither it nor the working state. *)
  | Moves of
      { reach : Librarian_read_result.reach
      ; working_state : Librarian_plan.working_state
      }
  | Stays_with of Librarian_plan.working_state
  (* An answer that makes room does not move it, and may replace the working
     state. *)
  | Starts_over of Turn_store.start
  (* An operator's restart reads the turn log that starts this way from its
     first line (§12.4), as a first boot does. *)

let replacement : Librarian_plan.working_state -> string option = function
  | Kept | Alone (_ : Log.alone_working_state) -> None
  | Replaced text -> Some text
;;

type cursor =
  (Keeper_turn_log.Log_id.t, Keeper_turn_log.mark, Log.within, string) Journal.position

let position (tail : Log.line) : cursor =
  match tail with
  | Started { turn_log; turn_log_offset; covered; _ } ->
    { identity = turn_log; offset = turn_log_offset; through = None; covered; working = None }
  | Committed { turn_log; turn_log_offset; covered; covers_through; working_state; _ } ->
    let through =
      match covers_through with
      | Before_first -> None
      | Through { line; within } -> Some (line, within)
    in
    { identity = turn_log; offset = turn_log_offset; through; covered; working = working_state }
;;

let boundary (c : cursor) (reach : Librarian_read_result.reach) : Journal.boundary =
  match reach.within with
  | Whole -> Complete
  | Item item | Bound_item (item, _) ->
    let fresh =
      match c.through with
      | None | Some (_, Whole) -> true
      | Some (line, (Item previous | Bound_item (previous, _))) ->
        Journal.item_advanced (Int.equal line reach.line)
          (Librarian_unit.equal_store previous.store item.store) previous.at item.at
    in
    Partial fresh
;;

let movement c = function
  | Stays -> Journal.Keep None
  | Stays_with work -> Keep (replacement work)
  | Starts_over start -> Restart (start.id, start.mark)
  | Moves { reach; working_state } ->
    Move (reach.line, reach.within, reach.turn_log_offset, reach.covered,
          boundary c reach, reach.conversation, replacement working_state)
;;

(* Prepare the sequence and reading state before any durable effects,
   including archiving a checkpoint. Only a restart can rewind. *)
let prepare (tail : Log.line) reading =
  let previous = match tail with Started _ -> 0 | Committed c -> c.seq in
  let cursor = position tail in
  match Journal.number_after Int.max_int previous, Journal.move cursor (movement cursor reading) with
  | None, _ | Some _, None -> Error Store_unwritable
  | Some seq, Some next ->
    let covers_through : Log.position =
      match next.through with
      | None -> Before_first
      | Some (line, within) -> Through { line; within }
    in
    let make ~at ~basis ~after ~revision ~cause ~effects : Log.commit =
      { seq; at; basis; after; revision; cause; effects
      ; turn_log = next.identity
      ; turn_log_offset = next.offset
      ; covers_through
      ; covered = next.covered
      ; working_state = next.working
      }
    in
    Ok make
;;

let append t (line : Log.commit) =
  append_at ~prior_facts:t.memory.facts ~path:t.log_path ~at_end:t.log_end ~previous:(Some t.tail)
    ~row_sha:(Some t.row_sha) ~observed:t.digest
    (Log.Committed line)
;;

(* Step 2 of §8.2: the file holds the snapshot the last line names. *)
let snapshot_held t =
  match read_snapshot_bytes t.snapshot_path with
  | Error fault -> Error (stop_of_snapshot_fault fault)
  | Ok bytes ->
    let observed = Digest.digest_of_bytes bytes in
    if same observed t.digest
    then Ok ()
    else Error (Log_diverged { expected = t.digest; observed })
;;

type promotion_question =
  { question_id : Librarian_question_id.t
  ; snapshot_sha256 : Digest.digest
  ; shown : Librarian_read_result.shown_memory
  }

let promotion_question ~id ~basis =
  Option.map (fun shown -> { question_id = id; snapshot_sha256 = basis; shown })
;;

let promotion_formations location ~snapshot_sha256 ~snapshot_revision facts =
  (* Molt can replace the active journal immediately after this commit. Save
     the verified projection with the same promotion as its snapshot identity. *)
  let proofs = Hashtbl.create (List.length facts) in
  let proven =
    Keeper_memory_formation.resolve_many
      ~keepers_dir:location.memory_dir ~turns_dir:location.turns_dir
      ~keeper_id:location.keeper_id ~facts ~snapshot_sha256 ~snapshot_revision
  in
  let add fact = function
    | Some claim, Ok formation ->
      let proof : Keeper_memory_formation_proof.t =
        { claim
        ; coverage = Keeper_memory_formation.proof_coverage formation
        ; events = List.map Keeper_memory_formation.proof_event formation.events
        }
      in
      Hashtbl.add proofs fact proof
    | None, _ | Some _, Error _ -> ()
  in
  List.iter2 add facts proven;
  proofs
;;

let stamp_promotions location question (line : Log.commit) =
  match line.effects.promotions with
  | [] -> line
  | promotions ->
    let promotions =
      match question with
      | None ->
        List.map (fun (promotion : Librarian_lifecycle.world_promotion) ->
          { promotion with receipt = None }) promotions
      | Some { question_id; snapshot_sha256; shown } ->
        let by_id = Hashtbl.create (List.length shown.facts) in
        List.iter (fun fact ->
          let id = Keeper_memory_os_types.memory_id fact in
          let fact = if Hashtbl.mem by_id id then None else Some fact in
          Hashtbl.replace by_id id fact) shown.facts;
        let find id = Option.join (Hashtbl.find_opt by_id id) in
        let find_sources ids =
          let open Option.Syntax in
          List.fold_right (fun memory_id rest ->
            let* sources = rest in
            let* fact = find memory_id in
            let+ fact_version = Keeper_memory_os_fact_version.of_fact fact in
            (memory_id, fact_version) :: sources)
            ids (Some [])
        in
        let selected = List.map (fun (promotion : Librarian_lifecycle.world_promotion) ->
          promotion, find_sources promotion.source_fact_ids) promotions in
        let facts = List.concat_map (fun (_, sources) -> Option.value ~default:[] sources) selected
          |> List.sort_uniq Stdlib.compare in
        let formations =
          promotion_formations location ~snapshot_sha256 ~snapshot_revision:shown.snapshot_revision facts
        in
        List.mapi (fun effect_index ((promotion : Librarian_lifecycle.world_promotion), proven) ->
          let receipt =
            match proven with
            | Some (_ :: _ as proven) ->
              let sources = List.map (fun ((memory_id, fact_version) as fact) ->
                let formation = Hashtbl.find_opt formations fact in
                let turn_refs =
                  Option.fold ~none:[] ~some:(fun (proof : Keeper_memory_formation_proof.t) ->
                    List.concat_map (fun (event : Keeper_memory_formation_proof.event) -> event.turn_refs)
                      proof.events
                    |> List.sort_uniq (fun a b ->
                      String.compare (Ids.Turn_ref.to_string a) (Ids.Turn_ref.to_string b))) formation
                in
                ({ memory_id; fact_version; turn_refs; formation }
                  : Librarian_lifecycle.world_promotion_source)) proven in
              Some
                ({ question_id
                 ; snapshot_sha256
                 ; snapshot_revision = shown.snapshot_revision
                 ; journal_seq = line.seq
                 ; journal_basis = line.basis
                 ; journal_after = line.after
                 ; effect_index
                 ; sources
                 ; board_threads = World_memory_origins.trace ~find promotion.source_fact_ids
                 } : Librarian_lifecycle.world_promotion_receipt)
            | Some [] | None -> None
          in
          { promotion with receipt }) selected
    in
    { line with effects = { line.effects with promotions } }
;;

(* Steps 2 to 5 of §8.2: the file holds the snapshot the last line names,
   the line follows that one, it is appended and synced, and the snapshot is
   written when the line changes it. *)
let commit ?promotion t ~at ~cause ~(effects : Librarian_effects.t) ~reading =
  let ( let* ) result next = match result with Ok x -> next x | Error outcome -> outcome in
  let* make = prepare t.tail reading |> Result.map_error (fun stop -> Stopped stop) in
  match snapshot_held t with
  | Error stop -> Stopped stop
  | Ok () ->
    let* () = Commit_time.check ~prior:t.memory.facts ~at ~cause ~effects
      |> Result.map_error (fun detail -> Not_a_snapshot (Not_encodable detail)) in
    (match Envelope.next ~previous:t.memory ~at cause effects with
     | Error refusal -> Not_a_snapshot refusal
     | Ok next ->
       let after, revision =
         match next with
         | Unchanged -> t.digest, t.memory.revision
         | Rewritten { snapshot; bytes } -> Digest.digest_of_bytes bytes, snapshot.revision
       in
       let line =
         make ~at ~basis:t.digest ~after ~revision ~cause ~effects
         |> stamp_promotions t.location promotion
       in
       (match append t line with
        | Error Refused_line -> Stopped Store_unwritable
        | Error (Unconfirmed stop) -> Recovery_required (Append_unconfirmed stop)
        | Ok (log_end, row_sha) ->
          let last_promotions =
            match line.effects.promotions with
            | _ :: _ as promos -> Some (line.seq, promos)
            | [] -> t.last_promotions
          in
          let store = { t with log_end; row_sha; tail = Committed line; last_promotions } in
          (match next with
           | Unchanged -> Committed { store; line }
           | Rewritten { snapshot; bytes } ->
             (match write_snapshot t.snapshot_path bytes with
              | Ok () ->
                (* A following checkpoint replaces the tail before the
                   writer announces this event. Keep just the confirmed
                   snapshot transition, never the old journal row. *)
                let last_rewrite = Keeper_memory_commit_notifications.rewrite
                    ~before:(t.memory.revision, t.digest)
                    ~after:(snapshot.revision, after) ~effects:line.effects in
                Committed { store = { store with memory = snapshot; digest = after; last_rewrite }; line }
              | Error () -> Recovery_required (Snapshot_pending line)))))
;;

let commit_direct t ~at ~by ~trace write effects =
  commit t ~at ~cause:(Log.Direct { by; trace; write }) ~effects ~reading:Stays
;;

let commit_read t ~at ~(question : Librarian_read_result.question) ~slot (plan : Librarian_plan.t)
  =
  (* The plan read what the question showed, and keeps a working state the
     question did not show. *)
  let ( let* ) result next =
    match result with Ok shown -> next shown | Error reason -> Not_a_snapshot reason
  in
  let* shown =
    match question.shown, plan.working_state with
    | Range _, (Kept | Replaced _) -> Ok Log.With_memory
    | Item_alone _, Alone state -> Ok (Log.Item_alone state)
    | Range _, Alone _ | Item_alone _, (Kept | Replaced _) ->
      Error (Envelope.Facts_inconsistent "the plan and question disagree on memory visibility")
  in
  let cause =
    Log.Read
      { question = question.id
      ; shown
      ; slot
      ; trace = question.trace
      ; missing = question.missing
      }
  in
  let promotion =
    match question.shown with
    | Range _ -> promotion_question ~id:question.id ~basis:question.basis question.shown_memory
    | Item_alone _ -> None
  in
  commit ?promotion t ~at ~cause ~effects:plan.effects
    ~reading:(Moves { reach = question.reach; working_state = plan.working_state })
;;

(* §7.4 「자리 내기」 and §8.4: the line does not move reading. *)
let commit_room t ~at ~(question : Librarian_room_result.question) ~slot (plan : Librarian_plan.t) =
  let promotion = promotion_question ~id:question.id ~basis:question.basis question.shown_memory in
  commit ?promotion t ~at
    ~cause:(Log.Make_room { question = question.id; slot; trace = question.trace })
    ~effects:plan.effects ~reading:(Stays_with plan.working_state)
;;

let commit_molt
      t
      ~at
      ~(question : Librarian_room_result.question)
      ~slot
      ~trigger
      (plan : Librarian_plan.t)
  =
  let promotion = promotion_question ~id:question.id ~basis:question.basis question.shown_memory in
  commit ?promotion t ~at
    ~cause:(Log.Molt_and_synthesize { question = question.id; slot; trace = question.trace; trigger })
    ~effects:plan.effects ~reading:(Stays_with plan.working_state)
;;

let confirm_journal t =
  match Log_store.confirmed_tail t.log_path with
  | Ok (Written { rows_end; row_sha; _ })
    when Recovery.matches same (t.log_end, t.row_sha) (rows_end, row_sha) -> Ok ()
  | Ok (Nothing_written | Written _) | Error _ -> Error Store_unwritable
;;

let confirm t =
  Result.bind (snapshot_held t) (fun () -> confirm_journal t)
;;

let compact_log t ~at =
  match snapshot_held t with
  | Error stop -> Error stop
  | Ok () ->
    (* A rejected checkpoint must not publish an archive or a formation segment. *)
    let open Result.Syntax in
    let* () = Commit_time.clock at |> Result.map_error (fun _ -> Store_unwritable) in
    Librarian_archive.with_path_lock ~log_path:t.log_path (fun () ->
      let* make = prepare t.tail Stays in
      (* Reject stale handles before publishing even the cold copy.
         The final replacement checks again under its write lock. *)
      let* () = confirm_journal t in
      let* history = Librarian_archive.history_unlocked t.log_path
        |> Result.map_error (fun _ -> Store_unwritable) in
      let compacted_lines = history.live_lines in
      let archived = Librarian_archive.left_of_history history ~current:t.memory.facts in
      let archive_path = Log_store.archive_path_of_log_path t.log_path in
      let* () = Librarian_archive.write_history ~archive_path history
        |> Result.map_error (fun _ -> Store_unwritable) in
      let* formation_segment = Librarian_formation_archive.capture
          ~current:t.memory ~log_path:t.log_path
          ~expected_rows_end:t.log_end ~expected_tail:t.tail
        |> Result.map_error (fun _ -> Store_unwritable) in
      (* Keep the original promotion receipts for recovery if the writer
         exits between the checkpoint and announcing the promotions. *)
      let carried_promotions =
        match promotions_of_tail t.tail with
        | Some (_, promos) -> promos
        | None -> []
      in
      let baseline =
        make ~at ~basis:t.digest ~after:t.digest ~revision:t.memory.revision
          ~cause:(Log.Checkpoint { compacted_lines; archived_entries = List.length archived.left; formation_segment })
          ~effects:{ Librarian_effects.empty with promotions = carried_promotions }
      in
      let tail = Log.Committed baseline in
      let* { new_end; row_sha; at = _ } =
        match Log_store.rewrite_compacted ~previous:t.row_sha ~path:t.log_path ~at_end:t.log_end tail with
        | Ok written -> Ok written
        | Error (Invalid_line _) -> Error Store_unwritable
        | Error (Directory_unavailable _ | End_moved _ | Write_failed _) ->
          (match Log_store.confirm_checkpoint ~path:t.log_path tail with
           | Some installed -> Ok installed
           | None -> Error Store_unwritable)
      in
      Ok ({ t with log_end = new_end; row_sha; tail }, compacted_lines))
;;

(* The working state of the tail. A reading question shows it, unless its
   range starts over after a history clear. *)
let tail_working_state t =
  match t.tail with
  | Started _ -> None
  | Committed commit -> commit.working_state
;;

let changes t (plan : Librarian_plan.t) =
  Envelope.changes_facts plan.effects
  || not (List.is_empty plan.effects.promotions)
  ||
  let stated = Log.stated_working_state in
  let before = tail_working_state t in
  not
    (Option.equal String.equal (stated before)
       (stated (Journal.update before (replacement plan.working_state))))
;;

type skipped =
  { store : t
  ; line : Log.commit
  }

(* A Skip line has no effects, so it leaves Memory and the snapshot
   ([Envelope.next] gives [Unchanged] for every Skip): steps 2 to 4 of §8.2,
   and the line on disk is the whole commit. *)
let skip t ~at ~hole ~reading =
  let open Result.Syntax in
  let* make = prepare t.tail reading in
  match snapshot_held t with
  | Error stop -> Error stop
  | Ok () ->
    let line =
      make ~at ~basis:t.digest ~after:t.digest ~revision:t.memory.revision
        ~cause:(Log.Skip { hole }) ~effects:Librarian_effects.empty
    in
    (match append t line with
     | Error Refused_line -> Error Store_unwritable
     | Error (Unconfirmed stop) -> Error stop
     | Ok (log_end, row_sha) -> Ok { store = { t with log_end; row_sha; tail = Committed line }; line })
;;

let commit_skip t ~at ~hole (reach : Librarian_read_result.reach) =
  let ending = boundary (position t.tail) reach in
  if Journal.allows_pass ( = ) (Log_store.hole_reason hole) reach.line reach.covered ending
  then skip t ~at ~hole ~reading:(Moves { reach; working_state = Kept })
  else Error Store_unwritable
;;

let commit_restart t ~at ~hole ~(start : Turn_store.start) =
  let c = position t.tail in
  if Journal.allows_restart Keeper_turn_log.Log_id.equal (Log_store.hole_reason hole) c.identity c.offset start.id
  then skip t ~at ~hole ~reading:(Starts_over start)
  else Error Store_unwritable
;;

type adoption_refusal =
  | Snapshot_mismatch
  | Snapshot_unreadable
  | Not_adopted of stop

(* The line that makes [memory] the snapshot the journal goes on from. Where it
   goes is read from [found], the log as it is now. A last line that decodes
   still says where reading was. Without one that place is not known, and
   reading starts over. *)
let name_snapshot ~location ~log_path ~snapshot_path ~found ~at ~by ~(memory : Current.t) ~observed =
  let open Result.Syntax in
  let start_over ~at_end ~row_sha =
    let turn_log_path =
      Turn_store.path_for_keepers_dir ~keepers_dir:location.turns_dir ~keeper_id:location.keeper_id
    in
    let* start = turn_log_start turn_log_path in
    Ok (at_end, None, row_sha, started ~at ~start ~memory ~digest:observed)
  in
  let* log_end, previous, row_sha, line =
    match Opening.adopt found with
    | No_write -> Error Store_unwritable
    | From_start (Some (rows_end, row_sha)) ->
      start_over ~at_end:rows_end ~row_sha:(Some row_sha)
    | From_start None -> start_over ~at_end:0 ~row_sha:None
    | Continue (rows_end, row_sha, last) ->
      let* make = prepare last Stays in
      Ok
        ( rows_end
        , Some last
        , Some row_sha
        , Log.Committed
            (make ~at ~basis:(named last) ~after:observed ~revision:memory.revision
               ~cause:(Adopt { by; observed })
               ~effects:Librarian_effects.empty) )
  in
  let predecessor =
    match previous, row_sha with
    | Some _, Some sha -> Some (log_end, sha)
    | None, _ | Some _, None -> None
  in
  match append_at ~path:log_path ~at_end:log_end ~previous ~row_sha ~observed line with
  | Ok (new_end, row_sha) ->
    Ok
      ( { location
        ; log_path
        ; snapshot_path
        ; log_end = new_end
        ; row_sha
        ; tail = line
        ; memory
        ; digest = observed
        ; last_promotions = None
        ; last_rewrite = None
        }
      , predecessor )
  | Error _ -> Error Store_unwritable
;;

let adopt ~memory_dir ~turns_dir ~keeper_id ~at ~by ~observed =
  let open Result.Syntax in
  let log_path = Log_store.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id in
  let snapshot_path =
    Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id
  in
  let* memory =
    match read_snapshot_bytes snapshot_path with
    | Error Snapshot_fault.Not_read -> Error (Not_adopted Store_unwritable)
    | Error (Absent | Not_a_snapshot_file) -> Error Snapshot_mismatch
    | Ok bytes ->
      (match Opening.inspect same observed (Digest.digest_of_bytes bytes)
               (fun () -> decode_snapshot bytes) with
       | Mismatch -> Error Snapshot_mismatch
       | Rejected -> Error Snapshot_unreadable
       | Checked memory -> Ok memory)
  in
  let* () =
    if confirm_snapshot snapshot_path observed then Ok ()
    else Error (Not_adopted Store_unwritable)
  in
  name_snapshot
    ~location:{ memory_dir; turns_dir; keeper_id }
    ~log_path ~snapshot_path ~found:(journal log_path) ~at ~by ~memory ~observed
  |> Result.map_error (fun stop -> Not_adopted stop)
;;

type after_quarantine =
  | Reads_on
  | Reads_again
  | Stays_stopped

let reading_after : (_, _) Opening.evidence -> after_quarantine = function
  | Readable _ -> Reads_on
  | Absent | Damaged _ -> Reads_again
  | Unconfirmed -> Stays_stopped
;;

(* Reading starts over only from a turn log that says where it starts. *)
let after_quarantine ~memory_dir ~turns_dir ~keeper_id =
  let found =
    Log_store.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id
    |> Log_store.read_tail
    |> evidence
  in
  let turn_log_path = Turn_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id in
  match found with
  | Opening.Damaged _ when Result.is_error (turn_log_start turn_log_path) -> Stays_stopped
  | Damaged _ | Absent | Readable _ | Unconfirmed -> reading_after found
;;

(* The journal names the empty snapshot before the file holds it. Cut short
   before the last step, the file is still the one boot refuses, so the
   operator is asked again and the next quarantine goes on from the line this
   one left. *)
let quarantine ~memory_dir ~turns_dir ~keeper_id ~at ~by ~rejected_path =
  let open Result.Syntax in
  let log_path = Log_store.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id in
  let snapshot_path =
    Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id
  in
  let found = journal log_path in
  let after =
    match found with
    | Opening.Readable (_, _, (Log.Started { revision; _ } | Log.Committed { revision; _ })) ->
      Some revision
    | Absent | Damaged _ | Unconfirmed -> None
  in
  let memory = Envelope.given_up ~after ~at ~by in
  let* bytes =
    Envelope.checked_bytes memory
    |> Result.map_error (fun (_ : Envelope.refusal) -> "an empty snapshot could not be encoded")
  in
  let* () =
    match Unix.link ~follow:false snapshot_path rejected_path with
    | () -> Ok ()
    | exception (Unix.Unix_error _ as exn) -> Error (Printexc.to_string exn)
  in
  let line =
    match found with
    | Opening.Absent -> Ok () (* The first boot names the snapshot it finds. *)
    | Damaged _ | Readable _ | Unconfirmed ->
      name_snapshot
        ~location:{ memory_dir; turns_dir; keeper_id }
        ~log_path ~snapshot_path ~found ~at ~by ~memory
        ~observed:(Digest.digest_of_bytes bytes)
      |> Result.map (fun ((_ : t), (_ : tip option)) -> ())
  in
  let+ () = Fs_compat.save_file_atomic_strict snapshot_path bytes in
  match line with
  | Ok () -> reading_after found
  | Error (_ : stop) -> Stays_stopped
;;
