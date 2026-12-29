module Objects = Agent_core.Checkpoint_objects
open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_decode
open Keeper_checkpoint_store_summary
open Keeper_checkpoint_store_session
open Keeper_checkpoint_store_canonical
open Keeper_checkpoint_store_ref_errors

type exact_checkpoint_snapshot =
  { checkpoint : Agent_core.Checkpoint.t
  ; reference : Keeper_checkpoint_ref.t
  ; proof : Objects.proof option
  }

let exact_snapshot_checkpoint snapshot = snapshot.checkpoint
let exact_snapshot_reference snapshot = snapshot.reference
let exact_snapshot_messages snapshot = snapshot.checkpoint.messages

(* A reference names the checkpoint's content digest, which a
   value and every head written for it share. *)
let checkpoint_ref_of_content content (checkpoint : Agent_core.Checkpoint.t) =
  match Keeper_id.Trace_id.of_string checkpoint.Agent_core.Checkpoint.session_id with
  | Error reason -> Error (Session_id_invalid reason)
  | Ok trace_id ->
    Keeper_checkpoint_ref.of_persisted
      ~trace_id
      ~turn_count:checkpoint.turn_count
      ~sha256:content
    |> Result.map_error (fun error -> Ref_create_failed error)

let exact_snapshot_of_checkpoint ~expected_session_id ~content ~proof checkpoint =
  match checkpoint_ref_of_content content checkpoint with
  | Error error -> Error (Ref_identity_invalid error)
  | Ok reference
    when not
           (Keeper_id.Trace_id.equal
              expected_session_id reference.trace_id) ->
    Error
      (Ref_session_mismatch
         { expected = expected_session_id; actual = reference.trace_id })
  | Ok reference -> Ok { checkpoint; reference; proof }
;;

(* A value's content digest, always the one a fresh encoding gives it, and
   the proof it was digested from. A turn's checkpoint begins with the
   messages its load for a save or its last save proved, so it is digested
   from that proof's chain and only the turn's new messages are encoded. A
   load's proof is over the bytes the head names until this build confirms it
   encodes them to the same bytes: the first value it covers is digested in
   full once, and the kept proof is confirmed for the saves and loads after
   it. A value none of [proofs] covers is digested in full. One whose stored
   bytes are another encoding is too, and comes back without a proof: a plan
   from that proof would name the stored bytes and not this digest. *)
let content_of_value ~proofs checkpoint =
  let rec onto = function
    | [] ->
      Objects.content_digest (Objects.create_memo ()) checkpoint
      |> Result.map (fun content -> content, None)
    | proof :: proofs ->
      (match Objects.content_digest_onto proof checkpoint with
       | Ok content -> Ok (content, Some proof)
       | Error Objects.Digest_prefix_not_proven -> onto proofs
       | Error Objects.Digest_proof_not_confirmed ->
         (match Objects.confirm_proof proof checkpoint with
          | Error error -> Error error
          | Ok (content, confirmed) ->
            Option.iter
              (fun confirmed ->
                 Keeper_checkpoint_store_proofs.confirm_kept_proof ~was:proof confirmed)
              confirmed;
            Ok (content, confirmed))
       | Error (Objects.Digest_unencodable error) -> Error error)
  in
  onto proofs
;;

let exact_snapshot_of_value ?source ~expected_session_id checkpoint =
  let read = Option.bind source (fun (source : exact_checkpoint_snapshot) -> source.proof) in
  offload_checkpoint_cpu (fun () ->
    let proofs = Option.to_list read @ Keeper_checkpoint_store_proofs.kept_proofs () in
    match content_of_value ~proofs checkpoint with
    | Error error -> Error (Ref_read_failed (classify_core_error error))
    | Ok (content, proof) ->
      exact_snapshot_of_checkpoint ~expected_session_id ~content ~proof checkpoint)
;;

(* A turn's tail and the reference of the whole stored history it
   continues: the stored head's messages before the tail's base, then the
   tail's checkpoint's. *)
type exact_tail_snapshot =
  { tail : Keeper_checkpoint_store_load.tail
  ; tail_reference : Keeper_checkpoint_ref.t
  ; tail_proof : Objects.proof option
  }

let exact_tail_snapshot_tail snapshot = snapshot.tail
let exact_tail_snapshot_reference snapshot = snapshot.tail_reference

type tail_reference_error =
  | Tail_not_proven
  | Tail_reference_failed of checkpoint_ref_load_error

let tail_reference_error_to_string = function
  | Tail_not_proven ->
    "checkpoint does not begin with the messages its tail read proved"
  | Tail_reference_failed error -> checkpoint_ref_load_error_to_string error

(* A tail's reference comes from its own read's proof, never from the proofs
   the store keeps: by now a kept proof can be gone or be another read's, and
   a tail digested in full names a history of the tail alone. The proof's
   chain covers the messages before the base and the tail's messages as
   read, so only the turn's new messages are encoded. A checkpoint that does
   not begin with the messages the read proved is not a tail of that
   history and gets no reference. *)
let exact_snapshot_of_tail ~expected_session_id (tail : Keeper_checkpoint_store_load.tail) =
  offload_checkpoint_cpu (fun () ->
    let failed error = Error (Tail_reference_failed (Ref_read_failed (classify_core_error error))) in
    let content =
      match Objects.content_digest_onto tail.proof tail.checkpoint with
      | Ok content -> Ok (content, Some tail.proof)
      | Error Objects.Digest_prefix_not_proven -> Error Tail_not_proven
      | Error Objects.Digest_proof_not_confirmed ->
        (* The checkpoint begins with the proof's messages; the proof's chain
           is over the stored bytes. Encoding the tail gives the digest. *)
        (match Objects.confirm_proof tail.proof tail.checkpoint with
         | Ok (content, confirmed) -> Ok (content, confirmed)
         | Error error -> failed error)
      | Error (Objects.Digest_unencodable error) -> failed error
    in
    Result.bind content (fun (content, tail_proof) ->
      exact_snapshot_of_checkpoint ~expected_session_id ~content ~proof:tail_proof tail.checkpoint
      |> Result.map (fun (snapshot : exact_checkpoint_snapshot) ->
           { tail; tail_reference = snapshot.reference; tail_proof })
      |> Result.map_error (fun error -> Tail_reference_failed error)))
;;

let exact_snapshot_of_head_bytes ~session_dir ~expected_session_id head_bytes =
  match decode_head_read_only_off_scheduler ~session_dir head_bytes with
  | Error error -> Error (Ref_read_failed (classify_objects_error error))
  | Ok (head, checkpoint) ->
    exact_snapshot_of_checkpoint
      ~expected_session_id ~content:(Objects.head_content_digest head) ~proof:None checkpoint
;;

(* The head's content digest covers the chain over every message it names, so
   the reference is the whole history's though the messages before the tail
   are not read. *)
let tail_of_head_bytes ~session_dir ~expected_session_id ~from head_bytes =
  match decode_head_tail_off_scheduler ~session_dir ~from head_bytes with
  | Error error -> Error (Ref_read_failed (classify_objects_error error))
  | Ok (head, checkpoint, proof) ->
    exact_snapshot_of_checkpoint
      ~expected_session_id ~content:(Objects.head_content_digest head) ~proof:(Some proof) checkpoint
    |> Result.map (fun snapshot ->
      Keeper_checkpoint_store_load.tail_of_read checkpoint proof, snapshot.reference)
;;

let load_ref_and_head_locked ~session_dir ~expected_session_id =
  let canonical_path =
    agent_core_checkpoint_path
      ~session_dir
      ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
  in
  match load_canonical_bytes_strict canonical_path with
  | Error error -> Error (Ref_read_failed error)
  | Ok None -> Error Ref_not_found
  | Ok (Some (identity_before, head_bytes)) ->
    (match decode_head_proven_off_scheduler ~session_dir head_bytes with
     | Error error -> Error (Ref_read_failed (classify_objects_error error))
     | Ok (head, checkpoint, proof) ->
       publish_summary_after_parse
         ~canonical_path
         ~identity_before:(Some identity_before)
         ~objects:Objects_seen
         head;
       exact_snapshot_of_checkpoint
         ~expected_session_id ~content:(Objects.head_content_digest head)
         ~proof:(Some (Keeper_checkpoint_store_proofs.with_kept_encoding ~canonical_path proof))
         checkpoint
       |> Result.map (fun snapshot -> snapshot, head))

let load_ref_locked ~session_dir ~expected_session_id =
  load_ref_and_head_locked ~session_dir ~expected_session_id |> Result.map fst

let with_agent_core_exact_snapshot ~session_dir ~session_id f =
  match Keeper_id.Trace_id.of_string session_id with
  | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
  | Ok expected_session_id ->
    (match
       with_session_lock ~session_dir (fun session_dir ->
         match load_ref_locked ~session_dir ~expected_session_id with
         | Error _ as error -> error
         | Ok snapshot -> Ok (f snapshot))
     with
     | Ok result -> result
     | Error detail -> Error (Ref_lock_failed detail))

let load_agent_core_exact_snapshot ~session_dir ~session_id =
  with_agent_core_exact_snapshot ~session_dir ~session_id Fun.id

(* No summary of the canonical is published: the bundles before the base are
   not read, so this reading has not seen every object the head names. *)
let load_agent_core_exact_tail_snapshot ~session_dir ~session_id ~from =
  match Keeper_id.Trace_id.of_string session_id with
  | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
  | Ok expected_session_id ->
    let read session_dir =
      let canonical_path =
        agent_core_checkpoint_path
          ~session_dir
          ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
      in
      match load_canonical_bytes_strict canonical_path with
      | Error error -> Error (Ref_read_failed error)
      | Ok None -> Error Ref_not_found
      | Ok (Some ((_ : File_version_cache.version), head_bytes)) ->
        tail_of_head_bytes ~session_dir ~expected_session_id ~from head_bytes
        |> Result.map (fun ((tail : Keeper_checkpoint_store_load.tail), tail_reference) ->
          let proof =
            Keeper_checkpoint_store_proofs.with_kept_encoding ~canonical_path tail.proof
          in
          { tail = Keeper_checkpoint_store_load.tail_of_read tail.checkpoint proof
          ; tail_reference
          ; tail_proof = Some proof
          })
    in
    (match with_session_lock ~session_dir read with
     | Ok result -> result
     | Error detail -> Error (Ref_lock_failed detail))

let whole_of_exact_tail_snapshot { tail; tail_reference; tail_proof } =
  if tail.base.base_messages = 0
  then
    Some
      ({ checkpoint = tail.checkpoint; reference = tail_reference; proof = tail_proof }
       : exact_checkpoint_snapshot)
  else None

(* A closed turn's stored chain can survive a change to its bundle reference
   or message count. Trust the chain only for the exact bytes we wrote.
   A legitimate repacking can still have the same verified content. *)
let load_agent_core_content_digest ~session_dir ~session_id ~(saved_head_digest : Objects.digest) =
  match Keeper_id.Trace_id.of_string session_id with
  | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
  | Ok expected_session_id ->
    let read_head session_dir =
      let canonical_path =
        agent_core_checkpoint_path
          ~session_dir
          ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
      in
      match load_canonical_bytes_strict canonical_path with
      | Error error -> Error (Ref_read_failed error)
      | Ok None -> Error Ref_not_found
      | Ok (Some ((_ : File_version_cache.version), head_bytes)) ->
        let checked_head =
          if String.equal (Objects.digest_of_bytes head_bytes :> string) (saved_head_digest :> string)
          then head_of_bytes_off_scheduler head_bytes
          else Result.map fst (decode_head_read_only_off_scheduler ~session_dir head_bytes)
        in
        (match checked_head with
         | Error error -> Error (Ref_read_failed (classify_objects_error error))
         | Ok (head : Objects.head) ->
           (match Keeper_id.Trace_id.of_string head.header.session_id with
            | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
            | Ok actual when not (Keeper_id.Trace_id.equal actual expected_session_id) ->
              Error (Ref_session_mismatch { expected = expected_session_id; actual })
            | Ok (_ : Keeper_id.Trace_id.t) -> Ok (Objects.head_content_digest head)))
    in
    (match with_session_lock ~session_dir read_head with
     | Ok result -> result
     | Error detail -> Error (Ref_lock_failed detail))

type canonical_history_boundary =
  { closed_messages : int
  ; open_messages : int
  }

let load_agent_core_exact_snapshot_with_boundary ~session_dir ~session_id =
  match Keeper_id.Trace_id.of_string session_id with
  | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
  | Ok expected_session_id ->
    (match
       with_session_lock ~session_dir (fun session_dir ->
         match load_ref_and_head_locked ~session_dir ~expected_session_id with
         | Error _ as error -> error
         | Ok (snapshot, (head : Objects.head)) ->
           Ok
             ( snapshot
             , { closed_messages = Objects.closed_message_count head.history
               ; open_messages = List.length head.history.open_messages
               } ))
     with
     | Ok result -> result
     | Error detail -> Error (Ref_lock_failed detail))

(* The head names its session without an object read, so a canonical of
   another session is refused here as a load refuses it. What is read after
   that is what [Objects.find_last] reads: the messages from the last one
   back to the one that answers [find]. No summary of the canonical is
   published: this reading has not seen every object the head names, and
   [known_canonical] parses a head nobody published. *)
let find_last_agent_core_message ~session_dir ~session_id find =
  match Keeper_id.Trace_id.of_string session_id with
  | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
  | Ok expected_session_id ->
    let find_in_canonical session_dir =
      let canonical_path =
        agent_core_checkpoint_path
          ~session_dir
          ~session_id:(Keeper_id.Trace_id.to_string expected_session_id)
      in
      match load_canonical_bytes_strict canonical_path with
      | Error error -> Error (Ref_read_failed error)
      | Ok None -> Error Ref_not_found
      | Ok (Some ((_ : File_version_cache.version), head_bytes)) ->
        offload_checkpoint_cpu (fun () ->
          match Objects.head_of_string head_bytes with
          | Error error -> Error (Ref_read_failed (classify_objects_error error))
          | Ok (head : Objects.head) ->
            (match Keeper_id.Trace_id.of_string head.header.session_id with
             | Error reason -> Error (Ref_identity_invalid (Session_id_invalid reason))
             | Ok actual when not (Keeper_id.Trace_id.equal actual expected_session_id) ->
               Error (Ref_session_mismatch { expected = expected_session_id; actual })
             | Ok (_ : Keeper_id.Trace_id.t) ->
               Objects.find_last
                 ~read_object:(Keeper_checkpoint_object_store.read ~session_dir)
                 head
                 find
               |> Result.map_error (fun error ->
                 Ref_read_failed (classify_objects_error error))))
    in
    (match with_session_lock ~session_dir find_in_canonical with
     | Ok result -> result
     | Error detail -> Error (Ref_lock_failed detail))
;;
