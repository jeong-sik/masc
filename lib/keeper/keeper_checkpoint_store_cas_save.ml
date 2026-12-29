module Objects = Agent_core.Checkpoint_objects
open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_decode
open Keeper_checkpoint_store_summary
open Keeper_checkpoint_store_proofs
open Keeper_checkpoint_store_session
open Keeper_checkpoint_store_canonical
open Keeper_checkpoint_store_ref_errors
open Keeper_checkpoint_store_installation
open Keeper_checkpoint_store_exact_snapshot

(* What the canonical file holds, against the reference a candidate claims to
   advance. *)
type canonical_source =
  | Source_absent
  | Source_is_expected
  | Source_is_other of Keeper_checkpoint_ref.t

(* The source check: the reference is the content digest, which the
   head gives without a message object read, and its session
   and turn are the head's. The head is read and parsed under the lock every
   time, so a file rewritten in place under the summary's identity (#43575)
   cannot pass for the expected source. A head that does not parse refuses
   the write. *)
let canonical_source_locked
      ~session_dir
      ~(expected_source_ref : Keeper_checkpoint_ref.t)
  =
  let expected_session_id = expected_source_ref.trace_id in
  let canonical_path =
    agent_core_checkpoint_path
      ~session_dir
      ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
  in
  match parsed_canonical ~canonical_path with
  | Error error -> Error (Ref_read_failed error)
  | Ok None -> Ok Source_absent
  | Ok (Some ((_ : File_version_cache.version), head)) ->
    (match Keeper_id.Trace_id.of_string head.header.session_id with
     | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
     | Ok trace_id when not (Keeper_id.Trace_id.equal trace_id expected_session_id) ->
       Error (Ref_session_mismatch { expected = expected_session_id; actual = trace_id })
     | Ok trace_id ->
       (match
          Keeper_checkpoint_ref.of_persisted
            ~trace_id
            ~turn_count:head.header.turn_count
            ~sha256:(Objects.head_content_digest head)
        with
        | Error error -> Error (Ref_identity_invalid (Ref_create_failed error))
        | Ok reference ->
          Ok
            (if Keeper_checkpoint_ref.equal reference expected_source_ref
             then Source_is_expected
             else Source_is_other reference)))
;;

let lock_failure_not_installed error =
  not_installed
    (Source_unavailable
       (Ref_lock_failed (File_lock_eio.durable_lock_error_to_string error)))
;;

let installation_of_lock_observation = function
  | File_lock_eio.Lock_not_acquired error -> lock_failure_not_installed error
  | File_lock_eio.Body_completed { value; release_error = None } -> value
  | File_lock_eio.Body_completed { value; release_error = Some error } ->
    append_installation_auxiliary value (Release_process_lock_failed error)
;;

let with_checkpoint_cas_lock ~session_dir f =
  match canonical_session_location session_dir with
  | Error error ->
    not_installed
      (Source_unavailable
         (Ref_lock_failed (save_agent_core_error_to_string error)))
  | Ok session_dir ->
    let lock_path = session_dir ^ ".checkpoint.lock" in
    File_lock_eio.with_durable_lock_observed
      ~lock_path
      (fun () -> f session_dir)
    |> installation_of_lock_observation

(* A plan's layout follows the canonical as it is when the plan is made,
   and writes again what that head names but the session
   does not hold. Objects are not removed while a head names them, so the
   plan stays valid when the canonical moves before a lock is taken; the
   source check under the lock decides whether it is installed. A canonical
   that cannot be read gives no layout to follow, and the source check then
   refuses the install. *)
let canonical_to_follow ~session_dir (checkpoint : Agent_core.Checkpoint.t) =
  let known =
    if not (leaf_is_real_segment checkpoint.session_id)
    then None
    else (
      match
        known_canonical
          ~canonical_path:
            (agent_core_checkpoint_path ~session_dir ~session_id:checkpoint.session_id)
      with
      | Ok known -> known
      | Error (_ : checkpoint_load_error) -> None)
  in
  ( Option.map (fun known -> known.known_head) known
  , Option.fold ~none:[] ~some:(absent_objects ~session_dir) known )

let plan_for_session ~session_dir ~boundary checkpoint =
  let previous, absent = canonical_to_follow ~session_dir checkpoint in
  offload_checkpoint_cpu (fun () ->
    Objects.plan_save (Objects.create_memo ()) ?previous ~absent boundary checkpoint)

(* The messages a checkpoint still holds from the ones [proof] holds are the
   messages of the head it names, so only the messages after them are encoded.
   [otherwise] plans what cannot be planned onto that head: a canonical that
   moved since, closed turns rewritten, objects missing. *)
let plan_onto_or ~session_dir ~onto ~absent ~proof ~boundary checkpoint otherwise =
  match proof with
  | None -> otherwise No_proof
  | Some proof ->
    (match
       Objects.plan_onto
         ~read_object:(Keeper_checkpoint_object_store.read ~session_dir)
         ~onto ~absent proof boundary checkpoint
     with
     | Ok plan -> Planned_onto_head, Ok plan
     | Error (Objects.Onto_refused refusal) -> otherwise (Onto_refused refusal)
     | Error (Objects.Onto_unencodable (_ : Agent_core.Error.t)) -> otherwise Onto_unencodable
     | Error (Objects.Onto_unreadable (_ : Objects.load_error)) -> otherwise Onto_unreadable)

let plan_from_proof ~session_dir ~boundary ~proof checkpoint =
  let previous, absent = canonical_to_follow ~session_dir checkpoint in
  offload_checkpoint_cpu (fun () ->
    let in_full reason =
      ( Planned_in_full reason
      , Objects.plan_save (Objects.create_memo ()) ?previous ~absent boundary checkpoint )
    in
    match previous with
    | None -> in_full No_stored_head
    | Some onto -> plan_onto_or ~session_dir ~onto ~absent ~proof ~boundary checkpoint in_full)

let plan_snapshot_for_session ~session_dir ~boundary (snapshot : exact_checkpoint_snapshot) =
  plan_from_proof ~session_dir ~boundary ~proof:snapshot.proof snapshot.checkpoint

type tail_plan_error =
  | Tail_canonical_unavailable of checkpoint_ref_load_error
  | Tail_not_after_base of Objects.after_base_error

(* A tail's head, planned from its proof onto the canonical as the session
   holds it now, or else after its base in it: the canonical keeps the
   messages before the base, and the tail's checkpoint follows them. Without a
   canonical there is nothing to keep them from, so a tail is never planned
   from its own messages. *)
let plan_tail_for_session ~session_dir ~boundary ~proof (tail : Keeper_checkpoint_store_load.tail) =
  let session_id = tail.checkpoint.Agent_core.Checkpoint.session_id in
  let unavailable error =
    Planned_after_base No_stored_head, Error (Tail_canonical_unavailable error)
  in
  if not (leaf_is_real_segment session_id)
  then unavailable (Ref_read_failed (Store_error "session_id is not a real path segment"))
  else
    match known_canonical ~canonical_path:(agent_core_checkpoint_path ~session_dir ~session_id) with
    | Error error -> unavailable (Ref_read_failed error)
    | Ok None -> unavailable Ref_not_found
    | Ok (Some known) ->
      let onto = known.known_head in
      let absent = absent_objects ~session_dir known in
      offload_checkpoint_cpu (fun () ->
        plan_onto_or ~session_dir ~onto ~absent ~proof ~boundary tail.checkpoint (fun reason ->
          ( Planned_after_base reason
          , Objects.plan_after_base
              ~read_object:(Keeper_checkpoint_object_store.read ~session_dir)
              ~onto ~absent ~base:tail.base boundary tail.checkpoint
            |> Result.map_error (fun error -> Tail_not_after_base error) )))

let plan_tail_snapshot_for_session ~session_dir ~boundary (snapshot : exact_tail_snapshot) =
  plan_tail_for_session ~session_dir ~boundary ~proof:snapshot.tail_proof snapshot.tail

let cas_error_of_tail_plan_error = function
  | Tail_canonical_unavailable error -> Source_unavailable error
  | Tail_not_after_base (Objects.After_base_refused refusal) -> Candidate_not_after_base refusal
  | Tail_not_after_base (Objects.After_base_unreadable error) ->
    Source_unavailable (Ref_read_failed (classify_objects_error error))
  | Tail_not_after_base (Objects.After_base_unencodable error) -> Candidate_unencodable error

let install_plan_if_source
    ~require_absent
    ~with_checkpoint_cas_lock
    ~write_checkpoint_bytes
    ~(on_checkpoint_commit_observer : Keeper_checkpoint_ref.t -> unit)
    ~session_dir
    ~(expected_source_ref : Keeper_checkpoint_ref.t)
    ~(candidate_ref : Keeper_checkpoint_ref.t)
    ~(summary_objects : head_objects)
    ~(objects : (Objects.digest * string) list)
    ~(head_bytes : string)
    (head : Objects.head) =
    let expected_session_id = expected_source_ref.trace_id in
    let observed_ref = ref None in
    let committed_installation = ref None in
    (* Every path through here has installed [head], so the file is the
       candidate: its summary is [head], without reading the file back. What
       the summary knows of the head's objects is [summary_objects]. *)
    let publish ~canonical_path auxiliary =
      ignore
        (publish_summary_after_write ~canonical_path ~objects:summary_objects head
         : File_version_cache.version option);
      let installed = { installed_ref = candidate_ref; auxiliary } in
      committed_installation := Some installed;
      Installed installed
    in
    let observe_commit () =
      observed_ref := Some candidate_ref;
      on_checkpoint_commit_observer candidate_ref
    in
    let canonical_path_for_pin =
      agent_core_checkpoint_path
        ~session_dir
        ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
    in
    let outcome =
      try
        `Returned
          (Keeper_checkpoint_save_in_flight.with_save
             ~canonical_path:canonical_path_for_pin
             (fun () ->
                with_checkpoint_cas_lock ~session_dir (fun session_dir ->
         let source =
           match canonical_source_locked ~session_dir ~expected_source_ref with
           | Error error -> Error (Source_unavailable error)
           | Ok Source_absent ->
             if require_absent then Ok () else Error (Source_unavailable Ref_not_found)
           | Ok Source_is_expected ->
             if require_absent
             then Error (Source_changed expected_source_ref)
             else Ok ()
           | Ok (Source_is_other reference) -> Error (Source_changed reference)
         in
         match source with
         | Error error -> not_installed error
         | Ok () ->
           let canonical_path =
             agent_core_checkpoint_path
               ~session_dir
               ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
           in
           let ownership_root = Filename.dirname session_dir in
           (match Keeper_checkpoint_object_store.write ~session_dir objects with
            | Error error -> not_installed (Objects_not_installed error)
            | Ok (_ : int) ->
              (match
                 write_checkpoint_bytes
                   ~on_durable_commit:observe_commit
                   ~ownership_root
                   ~path:canonical_path
                   ~bytes:head_bytes
               with
               | Error error when error.Keeper_fs.renamed ->
                 publish ~canonical_path [ Commit_durability_unknown error ]
               | Error error -> not_installed (Commit_not_installed error)
               | Ok Keeper_fs.Committed ->
                 (* The durable writer installs [head_bytes] verbatim, and
                    [candidate_ref] is that head's content digest, so the
                    published file and the returned ref agree by
                    construction. The hint is auxiliary and cannot downgrade
                    that fact. *)
                 publish ~canonical_path []
               | Ok (Keeper_fs.Committed_but_observer_failed failure) ->
                 publish ~canonical_path [ Commit_observer_failed failure ])))))
      with
      | Eio.Cancel.Cancelled _ as cancelled ->
        Printexc.raise_with_backtrace cancelled (Printexc.get_raw_backtrace ())
      | exn -> `Raised (exn, Printexc.get_raw_backtrace ())
    in
    let observed_installation installed_ref =
      match !committed_installation with
      | Some installed -> installed
      | None -> { installed_ref; auxiliary = [] }
    in
    let known_installed_ref () =
      match !committed_installation with
      | Some installed -> Some installed.installed_ref
      | None -> !observed_ref
    in
    (match outcome with
     | `Returned installation -> installation
     | `Raised (exn, backtrace) ->
       (match known_installed_ref () with
        | Some installed_ref ->
          append_installation_auxiliary
            (Installed (observed_installation installed_ref))
            (Post_commit_unwind_interrupted (exn, backtrace))
        | None -> Printexc.raise_with_backtrace exn backtrace))

(* The turn that goes on from an installed candidate holds its messages, so
   the plan proves them for that turn as a save of its own would. A proof is
   a claim about one head, so it is kept after the lock is released: a head
   written since makes it stale, which the turn's next save sees. *)
let keep_proof_for_turn ~keeper_name ~session_dir ~(plan : Objects.plan) installation =
  (match keeper_name, installation with
   | Some keeper_name, Installed (_ : installed_checkpoint) ->
     let session_id = plan.head.header.session_id in
     keep_turn_proof
       ~canonical_path:(agent_core_checkpoint_path ~session_dir ~session_id)
       ~keeper_name plan.written
   | Some _, Not_installed _ | None, (Installed _ | Not_installed _) -> ());
  installation

let install_planned_if_source
    ?keeper_name
    ~with_checkpoint_cas_lock
    ~write_checkpoint_bytes
    ~(on_checkpoint_commit_observer : Keeper_checkpoint_ref.t -> unit)
    ~session_dir
    ~(expected_source_ref : Keeper_checkpoint_ref.t)
    ~(planned : (Objects.plan, checkpoint_cas_error) result)
    (candidate : Agent_core.Checkpoint.t) =
  match planned with
  | Error cause -> not_installed cause
  | Ok plan ->
    (match checkpoint_ref_of_content plan.content candidate with
     | Error error -> not_installed (Candidate_identity_invalid error)
     | Ok candidate_ref
       when not
              (Keeper_id.Trace_id.equal
                 expected_source_ref.trace_id candidate_ref.trace_id) ->
       not_installed
         (Candidate_session_mismatch
            { expected = expected_source_ref.trace_id
            ; candidate = candidate_ref.trace_id
            })
     | Ok candidate_ref
       when candidate_ref.turn_count < expected_source_ref.turn_count ->
       not_installed
         (Candidate_turn_regressed
            { source_turn = expected_source_ref.turn_count
            ; candidate_turn = candidate_ref.turn_count
            })
     | Ok candidate_ref ->
       install_plan_if_source
         ~require_absent:false ~with_checkpoint_cas_lock ~write_checkpoint_bytes
         ~on_checkpoint_commit_observer ~session_dir ~expected_source_ref ~candidate_ref
         ~summary_objects:Objects_seen ~objects:plan.objects ~head_bytes:plan.head_bytes
         plan.head
       |> keep_proof_for_turn ~keeper_name ~session_dir ~plan)

let save_agent_core_if_source_with
    ?keeper_name
    ~with_checkpoint_cas_lock
    ~write_checkpoint_bytes
    ~on_checkpoint_commit_observer
    ~session_dir
    ~expected_source_ref
    ~boundary
    candidate =
  install_planned_if_source
    ?keeper_name
    ~with_checkpoint_cas_lock
    ~write_checkpoint_bytes
    ~on_checkpoint_commit_observer
    ~session_dir
    ~expected_source_ref
    ~planned:
      (plan_for_session ~session_dir ~boundary candidate
       |> Result.map_error (fun error -> Candidate_unencodable error))
    candidate
;;

let write_checkpoint_bytes
    ~on_durable_commit
    ~ownership_root
    ~path
    ~bytes =
  Keeper_fs.save_bytes_durable_atomic_observed
    ~on_durable_commit
    ~ownership_root
    path
    bytes
;;

let save_agent_core_if_source ?keeper_name ~session_dir ~expected_source_ref ~boundary candidate =
  save_agent_core_if_source_with
    ?keeper_name
    ~with_checkpoint_cas_lock
    ~write_checkpoint_bytes
    ~on_checkpoint_commit_observer:(fun _ -> ())
    ~session_dir
    ~expected_source_ref
    ~boundary
    candidate
;;

(* Install what was planned from a snapshot's proof, and log how. *)
let install_from_snapshot ?keeper_name ~session_dir ~expected_source_ref (route, planned)
      (candidate : Agent_core.Checkpoint.t) =
  let installation =
    install_planned_if_source
      ?keeper_name
      ~with_checkpoint_cas_lock
      ~write_checkpoint_bytes
      ~on_checkpoint_commit_observer:(fun _ -> ())
      ~session_dir
      ~expected_source_ref
      ~planned
      candidate
  in
  Log.Keeper.info ?keeper_name
    "checkpoint_save_over_read trace_id=%s turn_count=%d plan=%s outcome=%s"
    candidate.session_id candidate.turn_count (plan_route_label route)
    (match installation with
     | Installed _ -> "installed"
     | Not_installed _ -> "not_installed");
  installation
;;

let save_agent_core_over_snapshot ?keeper_name ~session_dir
      ~(source : exact_checkpoint_snapshot) ~boundary candidate =
  let route, planned = plan_from_proof ~session_dir ~boundary ~proof:source.proof candidate in
  install_from_snapshot ?keeper_name ~session_dir ~expected_source_ref:source.reference
    (route, Result.map_error (fun error -> Candidate_unencodable error) planned)
    candidate
;;

let save_agent_core_tail_over_snapshot ?keeper_name ~session_dir
      ~(source : exact_tail_snapshot) ~boundary candidate =
  let route, planned =
    plan_tail_for_session ~session_dir ~boundary ~proof:source.tail_proof
      (Keeper_checkpoint_store_load.tail_with_checkpoint source.tail candidate)
  in
  install_from_snapshot ?keeper_name ~session_dir ~expected_source_ref:source.tail_reference
    (route, Result.map_error cas_error_of_tail_plan_error planned)
    candidate
;;

let save_exact_snapshot_if_source ?keeper_name ~session_dir ~expected_source_ref ~boundary
      (snapshot : exact_checkpoint_snapshot) =
  let reference = snapshot.reference in
  let route, planned = plan_snapshot_for_session ~session_dir ~boundary snapshot in
  let planned =
    match planned with
    | Error error -> Error (Candidate_unencodable error)
    | Ok (plan : Objects.plan)
      when not (Agent_core_sha256.equal plan.content reference.sha256) ->
      Error (Candidate_content_mismatch { reference; content = plan.content })
    | Ok plan -> Ok plan
  in
  install_from_snapshot ?keeper_name ~session_dir ~expected_source_ref (route, planned)
    snapshot.checkpoint
;;

let save_agent_core_if_absent ?keeper_name ~session_dir ~boundary candidate =
  match plan_for_session ~session_dir ~boundary candidate with
  | Error error -> not_installed (Candidate_unencodable error)
  | Ok plan ->
    (match checkpoint_ref_of_content plan.content candidate with
     | Error error -> not_installed (Candidate_identity_invalid error)
     | Ok candidate_ref ->
       install_plan_if_source
         ~require_absent:true ~with_checkpoint_cas_lock ~write_checkpoint_bytes
         ~on_checkpoint_commit_observer:(fun _ -> ())
         ~session_dir ~expected_source_ref:candidate_ref ~candidate_ref
         ~summary_objects:Objects_seen ~objects:plan.objects ~head_bytes:plan.head_bytes
         plan.head
       |> keep_proof_for_turn ~keeper_name ~session_dir ~plan)
;;

let trace_of_head (head : Objects.head) =
  Keeper_id.Trace_id.of_string head.header.session_id
  |> Result.map_error (fun reason -> Session_id_invalid reason)
;;

let ref_of_head trace_id (head : Objects.head) =
  Keeper_checkpoint_ref.of_persisted
    ~trace_id
    ~turn_count:head.header.turn_count
    ~sha256:(Objects.head_content_digest head)
  |> Result.map_error (fun error -> Ref_create_failed error)
;;

(* [closing] installed over the canonical of [session_id] while that file
   still holds [known]'s head content. Both heads must name [session_id]:
   the canonical path is built from it, and a head copied under another
   session's name is refused as the source check refuses it. Closing keeps
   the turn count and the content digest, so the candidate ref, read from
   the closing head, is the source ref. Only the open messages were read, so
   the summary keeps what [known] knew of the other objects: a head only
   parsed stays unchecked, and the next save looks for absent objects as it
   would have. *)
let close_open_turn_if_source
    ~session_dir
    ~session_id
    (known : known_canonical)
    (closing : Objects.closing)
  =
  let open Result.Syntax in
  let refs =
    let* expected =
      Keeper_id.Trace_id.of_string session_id
      |> Result.map_error (fun reason ->
        Source_unavailable (Ref_identity_invalid (Session_id_invalid reason)))
    in
    let* source_trace =
      trace_of_head known.known_head
      |> Result.map_error (fun error -> Source_unavailable (Ref_identity_invalid error))
    in
    let* () =
      if Keeper_id.Trace_id.equal source_trace expected
      then Ok ()
      else Error (Source_unavailable (Ref_session_mismatch { expected; actual = source_trace }))
    in
    let* candidate_trace =
      trace_of_head closing.closing_head
      |> Result.map_error (fun error -> Candidate_identity_invalid error)
    in
    let* () =
      if Keeper_id.Trace_id.equal candidate_trace expected
      then Ok ()
      else Error (Candidate_session_mismatch { expected; candidate = candidate_trace })
    in
    let* source_ref =
      ref_of_head expected known.known_head
      |> Result.map_error (fun error -> Source_unavailable (Ref_identity_invalid error))
    in
    let* candidate_ref =
      ref_of_head expected closing.closing_head
      |> Result.map_error (fun error -> Candidate_identity_invalid error)
    in
    Ok (source_ref, candidate_ref)
  in
  match refs with
  | Error cause -> not_installed cause
  | Ok (source_ref, candidate_ref) ->
    install_plan_if_source
      ~require_absent:false ~with_checkpoint_cas_lock ~write_checkpoint_bytes
      ~on_checkpoint_commit_observer:(fun (_ : Keeper_checkpoint_ref.t) -> ())
      ~session_dir ~expected_source_ref:source_ref ~candidate_ref
      ~summary_objects:known.known_objects ~objects:closing.closing_objects
      ~head_bytes:closing.closing_head_bytes closing.closing_head
;;
