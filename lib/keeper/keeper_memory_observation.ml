module Current = Keeper_memory_os_current
module Digest = Agent_core.Checkpoint_objects
module Laws = Librarian_observation_laws
module Writer = Librarian_writer

type snapshot = Current.t * (unit -> Digest.digest)
type assessment = Librarian_store.stop Laws.assessment

type watch =
  { before : Writer.observation
  ; sample : unit -> Writer.observation
  }

type t = { watch : watch; snapshot : snapshot option }

let watch ~base_path ~keeper_id =
  let sample () : Writer.observation =
    match Keeper_memory_writers.find ~base_path with
    | None -> Unchecked Offline
    | Some table -> Librarian_writers.observe table keeper_id
  in
  { before = sample (); sample }
;;

let same (left, _) (right, _) = Writer.same_interval left right

let sees (journal : Librarian_archive.journal) (interval, line) =
  Laws.exact_tail Librarian_store.same_line (Writer.journal_end interval) line journal.live
;;

let assess_journal watch journal =
  Laws.decide same (sees journal) watch.before (watch.sample ())
;;

type read_error = Keeper_memory_snapshot_read.error = Unreadable of string | Undecodable of string

let read ~(config : Workspace.config) ~keepers_dir ~keeper_id =
  let watch = watch ~base_path:config.base_path ~keeper_id in
  let result =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_memory_snapshot_read.ordinary_with_digest ~keepers_dir ~keeper_id)
  in
  let snapshot =
    (* Retain the bytes, not a callback that would reopen the file. *)
    Result.map
      (Option.map (fun (value, compute) ->
         let digest = lazy (compute ()) in
         value, (fun () -> Lazy.force digest)))
      result
  in
  Result.map (fun snapshot -> { watch; snapshot }) snapshot
;;

let snapshot t = t.snapshot

let identity t =
  Option.map (fun ((memory : Current.t), digest) ->
    memory.revision, Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ digest) t.snapshot
;;

let matches snapshot (_, (line : Librarian_log.line)) =
  let revision =
    match line with Started { revision; _ } -> revision | Committed c -> c.revision
  in
  Laws.checked (fun (a : Digest.digest) b -> String.equal (a :> string) (b :> string))
    revision (Librarian_log.snapshot_after line) (snapshot ())
;;

let assess_snapshot watch file =
  Laws.decide same (matches (fun () -> file)) watch.before (watch.sample ())
;;

let local_history t = function
  | Some row -> matches (fun () -> identity t) row
  | None ->
    let revision, prior =
      match t.snapshot with
      | None -> None, false
      | Some (memory, _) ->
        let { Current.removed; retained; invalidated; _ } = memory.change in
        Some memory.revision, (retained <> 0 || removed <> [] || invalidated <> [])
    in
    Laws.standalone revision prior
;;

let finish ?journal t =
  let verdict = Laws.decide same (matches (fun () -> identity t)) t.watch.before (t.watch.sample ()) in
  match journal with
  | None -> verdict
  | Some (scan : Librarian_archive.journal) ->
    let valid =
      scan.continuous &&
      match t.watch.before with
      | Unchecked _ ->
        (* After a restart the log may already record a removal that the
           older snapshot still hides. Compare the bytes we actually read. *)
        local_history t scan.live
      | Published held -> sees scan held
    in
    Laws.with_history verdict valid
;;

type replacement = { into : string; revision : int }

(* Only after the writer has refused a correction. Use the table that
   answered, even if the workspace acquired a different one meanwhile.
   Inspect just the published tail before doing any I/O. *)
let latest_replacement_with ~after_read ~(binding : Keeper_memory_writers.binding)
    ~keeper_id ~memory_id =
  let module Store = Librarian_log_store in
  let module Types = Keeper_memory_os_types in
  let keepers_dir = binding.keepers_dir in
  let unavailable reason =
    (* Never put snapshot decoder details or the refused claim into logs. *)
    Log.Keeper.warn ~keeper_name:keeper_id "could not recheck a refused correction (%s)" reason;
    None
  in
  let read_last () =
    let path = Store.path_for_keepers_dir ~keepers_dir ~keeper_id in
    match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> Store.read_tail path) with
    | Error (Read_failed _) -> unavailable "journal read failed"
    | Error (Tail_undecodable _) -> unavailable "unreadable journal tail"
    | Error Moved_while_reading -> unavailable "journal moved"
    | Ok Nothing_written -> unavailable "journal missing"
    | Ok (Written { rows_end; last; _ }) ->
      (match Current.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id with
       | Ok (Some snapshot) -> Some (rows_end, last, snapshot)
       | Error _ -> unavailable "snapshot unreadable"
       | Ok None -> unavailable "snapshot missing")
  in
  let recheck table =
    let sample () = Librarian_writers.observe table keeper_id in
    let before = sample () in
    match before with
    | Unchecked _ | Published (_, Started _) -> None
    | Published (interval, (Committed line as published)) ->
      let ( let* ) = Option.bind in
      let* into =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_memory_left.single_replacement line.effects ~memory_id)
      in
      let* rows_end, last, ((memory : Current.t), digest) = read_last () in
      let check () =
        let names id fact = Types.is_ordinary fact && String.equal (Types.memory_id fact) id in
        let holds id = List.exists (names id) memory.facts in
        if Laws.exact_tail Librarian_store.same_line (Writer.journal_end interval)
             published (Some (rows_end, last))
           && List.exists (names memory_id) memory.change.removed
           && List.exists (names into) memory.change.added
           && not (holds memory_id) && holds into
        then Some (memory.revision, digest ())
        else None
      in
      let* image = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ check in
      after_read ();
      let verdict = Laws.decide same (matches (fun () -> Some image)) before (sample ()) in
      (match verdict.warning with
       | None -> Some { into; revision = memory.revision }
       | Some _ -> None)
  in
  match Option.bind binding.table recheck with
  | observed -> observed
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    unavailable (Printexc.exn_slot_name exn)
;;

let latest_replacement = latest_replacement_with ~after_read:(Fun.const ())

module For_testing = struct
  let latest_replacement = latest_replacement_with
end

let fields ({ warning; _ } : assessment) =
  let report state guidance details =
    [ "memory_writer", `Assoc ([ "state", `String state; "guidance", `String guidance ] @ details) ]
  in
  let unchecked state =
    report state "The writer has not verified this snapshot against its journal. It can be one write behind." []
  in
  match warning with
  | None -> []
  | Some Offline -> unchecked "none_in_process"
  | Some Not_started -> unchecked "not_started"
  | Some Booting -> unchecked "booting"
  | Some Retired -> unchecked "retired"
  | Some Busy | Some Changed ->
    report "writer_changed" "Memory or its writer changed during this read. Read again before relying on the result." []
  | Some Journal_mismatch ->
    report "journal_mismatch"
      "The scanned journal is incomplete or differs from the writer. Check history before relying on this result." []
  | Some Mismatch ->
    report "snapshot_mismatch" "The snapshot is missing or differs from the journal. Check the store before relying on it." []
  | Some (Stopped stop) ->
    let module Answer = Keeper_memory_writer_answer in
    report "stopped" "The writer stopped. Recover the store before relying on this snapshot."
      [ "stop", `String (Answer.unwritable_to_string (Answer.Store_stopped stop)) ]
;;
