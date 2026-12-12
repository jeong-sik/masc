module Current = Keeper_memory_os_current
module Digest = Agent_core.Checkpoint_objects
module Laws = Librarian_observation_laws
module Writer = Librarian_writer

type snapshot = Current.t * (unit -> Digest.digest)
type assessment = Librarian_store.stop Laws.assessment

type t =
  { before : Writer.observation
  ; sample : unit -> Writer.observation
  ; snapshot : snapshot option
  }

let read ~(config : Workspace.config) ~keepers_dir ~keeper_id =
  let base_path = config.base_path in
  let sample () : Writer.observation =
    match Keeper_memory_writers.find ~base_path with
    | None -> Unchecked Offline
    | Some table -> Librarian_writers.observe table keeper_id
  in
  let before = sample () in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Current.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id)
  |> Result.map (fun seen ->
    (* Reuse this digest for retrieval events. Never reopen the file
       between reading the projection and computing its identity. *)
    let snapshot =
      Option.map (fun (value, compute) ->
        let digest = lazy (compute ()) in
        value, (fun () -> Lazy.force digest)) seen
    in
    { before; sample; snapshot })
;;

let snapshot t = t.snapshot

let identity t =
  Option.map (fun ((memory : Current.t), digest) ->
    memory.revision, Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ digest) t.snapshot
;;

let finish t =
  let same (left, _) (right, _) = Writer.same_interval left right in
  let matches (_, (line : Librarian_log.line)) =
    let revision =
      match line with Started { revision; _ } -> revision | Committed c -> c.revision
    in
    Laws.checked (fun (a : Digest.digest) b -> String.equal (a :> string) (b :> string))
      revision (Librarian_log.snapshot_after line) (identity t)
  in
  Laws.decide same matches t.before (t.sample ())
;;

type sample = assessment * (int * Digest.digest) option

let sample t = finish t, identity t

let reconcile (a, first) (b, last) = Laws.reconcile a b (first = last)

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
  | Some Mismatch ->
    report "snapshot_mismatch" "The snapshot is missing or differs from the journal. Check the store before relying on it." []
  | Some (Stopped stop) ->
    let module V = Keeper_tool_memory_validation in
    report "stopped" "The writer stopped. Recover the store before relying on this snapshot."
      [ "stop", `String (V.memory_unwritable_to_string (V.Store_stopped stop)) ]
;;
