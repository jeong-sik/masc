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

let confirms watch journal =
  let verdict = Laws.decide same (sees journal) watch.before (watch.sample ()) in
  not verdict.incomplete
;;

let capture ~(config : Workspace.config) ~keepers_dir ~keeper_id =
  let watch = watch ~base_path:config.base_path ~keeper_id in
  let result =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Current.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id)
  in
  let snapshot =
    (* Retain the bytes, not a callback that would reopen the file. *)
    Result.map
      (Option.map (fun (value, compute) ->
         let digest = lazy (compute ()) in
         value, (fun () -> Lazy.force digest)))
      result
  in
  { watch; snapshot = Result.value snapshot ~default:None }, snapshot
;;

let read ~config ~keepers_dir ~keeper_id =
  let captured, result = capture ~config ~keepers_dir ~keeper_id in
  Result.map (fun _ -> captured) result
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

let confirms_snapshot watch file =
  let verdict = Laws.decide same (matches (fun () -> file)) watch.before (watch.sample ()) in
  not verdict.incomplete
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

type sample =
  { verdict : assessment
  ; file : (int * Digest.digest) option
  ; read_ok : bool
  }

let sample ~config ~keepers_dir ~keeper_id =
  let t, result = capture ~config ~keepers_dir ~keeper_id in
  let verdict = finish t in
  Result.map (Option.map fst) result,
  { verdict; file = identity t; read_ok = Result.is_ok result }
;;

let admit t ~ordinary = Laws.admission t.verdict t.read_ok ordinary

let reconcile first last =
  Laws.reconcile first.verdict last.verdict (first.file = last.file)
;;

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
