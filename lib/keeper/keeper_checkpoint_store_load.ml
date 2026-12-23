module Objects = Agent_core.Checkpoint_objects
open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_decode
open Keeper_checkpoint_store_summary
open Keeper_checkpoint_store_proofs

(* A checkpoint read from a closed-turn boundary to its end: its messages
   follow the stored head's first [base.base_messages]. Only a read makes
   one, so the base is always where the stored head ended a closed turn. The
   proof is the read's own: it holds the tail's first messages as read. *)
type tail =
  { checkpoint : Agent_core.Checkpoint.t
  ; base : Objects.tail_base
  ; proof : Objects.proof
  }

let tail_with_checkpoint (tail : tail) checkpoint = { tail with checkpoint }

(* A tail save plans after or onto the tail's base, so its written proof has
   that base and holds the stored messages. *)
let tail_as_saved (tail : tail) checkpoint written = { tail with checkpoint; proof = written }

(* What a read is for decides what it returns: a checkpoint, or a tail with
   its proof. *)
type _ read_use =
  | Read_only : Agent_core.Checkpoint.t read_use
  | Read_for_save : string -> Agent_core.Checkpoint.t read_use
      (** the Keeper whose turn saves this file next *)
  | Read_tail_for_save :
      { keeper_name : string  (** the Keeper whose turn saves this tail next *)
      ; from : int
      }
      -> tail read_use
  | Read_proven : (Agent_core.Checkpoint.t * Objects.proof) read_use
      (** the whole checkpoint with the read's proof, which no save is given *)

(* A proof names the head the load parsed. It is kept only when the file had
   the same identity before and after the read, as for the summary. A save
   that renames the file after that check and keeps its proof first can still
   have it replaced by this older one. The next save then reads a head the
   kept proof does not name and plans in full ([not_proven]); the content
   digest check in [plan_onto] keeps the written history right either way.
   The read's proof comes back confirmed as this build's encoding when the
   kept proof already was for the same content. *)
let keep_read_proof ~canonical_path ~identity_before ~keeper_name proof =
  let proof =
    match find_turn_proof ~canonical_path with
    | Some kept -> Objects.with_encoding_of ~confirmed:kept proof
    | None -> proof
  in
  (match identity_before, canonical_identity_opt canonical_path with
   | Some before, Some after when File_version_cache.same_version before after ->
     keep_turn_proof ~canonical_path ~keeper_name proof
   | Some _, (Some _ | None) | None, (Some _ | None) -> ());
  proof

(* What [read_use] reads: the whole checkpoint, or a tail with the base it
   starts at and the read's proof. *)
let load_agent_core_as : type a.
    read_use:a read_use -> session_dir:string -> session_id:string ->
    (a, checkpoint_load_error) result =
  fun ~read_use ~session_dir ~session_id ->
  (* Absence comes from [read_checkpoint_bytes]'s typed owned-file read, not
     [file_exists], whose boolean also covers stat failures. An unreadable
     existing checkpoint must not become a fresh Keeper history.
     One read path for Eio and non-Eio contexts: [read_checkpoint_bytes]
     reads on a system thread when the fs capability is installed, and the
     decode is routed off the calling fiber (#25077). A [session_id] that is
     not one real path segment (empty, a separator, NUL) is a
     [Store_error]. *)
  if not (leaf_is_real_segment session_id) then
    Error (Store_error "session_id is not a real path segment")
  else
  let path = agent_core_checkpoint_path ~session_dir ~session_id in
  let identity_before = canonical_identity_opt path in
  try
    match read_checkpoint_bytes ~session_dir path with
    | Error e -> Error e
    | Ok bytes ->
      let published ~objects head =
        publish_summary_after_parse ~canonical_path:path ~identity_before ~objects head
      in
      let kept ~keeper_name proof =
        keep_read_proof ~canonical_path:path ~identity_before ~keeper_name proof
      in
      (match read_use with
       | Read_only ->
         (match decode_head_read_only_off_scheduler ~session_dir bytes with
          | Error e -> Error (classify_objects_error e)
          | Ok (head, ckpt) ->
            published ~objects:Objects_seen head;
            Ok ckpt)
       | Read_for_save keeper_name ->
         (match decode_head_proven_off_scheduler ~session_dir bytes with
          | Error e -> Error (classify_objects_error e)
          | Ok (head, ckpt, proof) ->
            published ~objects:Objects_seen head;
            let (_ : Objects.proof) = kept ~keeper_name proof in
            Ok ckpt)
       | Read_tail_for_save { keeper_name; from } ->
         (match decode_head_tail_off_scheduler ~session_dir ~from bytes with
          | Error e -> Error (classify_objects_error e)
          | Ok (head, ckpt, proof) ->
            (* A tail read leaves the bundles before its base unread, in the
               head's turns and in its segments alike. The head's objects are
               seen only when this process saw them already, writing or
               loading this same file; objects are never removed while a head
               names them. Otherwise the next save looks for them, as for a
               head this process only parsed. *)
            let objects =
              match cached_summary ~canonical_path:path with
              | Some summary -> summary.summary_objects
              | None -> Objects_unchecked
            in
            published ~objects head;
            let proof = kept ~keeper_name proof in
            Ok { checkpoint = ckpt; base = Objects.proof_base proof; proof })
       | Read_proven ->
         (match decode_head_proven_off_scheduler ~session_dir bytes with
          | Error e -> Error (classify_objects_error e)
          | Ok (head, ckpt, proof) ->
            published ~objects:Objects_seen head;
            Ok (ckpt, proof)))
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | Unix.Unix_error (errno, _, _) as exn ->
    Error (Read_failed { cause = Os_error errno; detail = Printexc.to_string exn })
  | exn -> Error (Read_failed { cause = Read_raised; detail = Printexc.to_string exn })

type 'history turn_history =
  | Saved_history of 'history
  | No_saved_history
  | Saved_history_superseded of { expected : int; got : int }

let turn_history_of_load = function
  | Ok history -> Ok (Saved_history history)
  | Error Not_found -> Ok No_saved_history
  | Error (Superseded_version { expected; got }) ->
    Ok (Saved_history_superseded { expected; got })
  | Error
      ( ( Store_error _
        | Parse_error _
        | Newer_version _
        | Io_error _
        | Read_failed _
        | Agent_core_error _
        | Objects_invalid _ ) as error ) -> Error error
;;

let load_agent_core ~session_dir ~session_id =
  load_agent_core_as ~read_use:Read_only ~session_dir ~session_id

let load_agent_core_for_save ~keeper_name ~session_dir ~session_id =
  load_agent_core_as ~read_use:(Read_for_save keeper_name) ~session_dir ~session_id

let load_agent_core_tail_for_save ~keeper_name ~session_dir ~session_id ~from =
  load_agent_core_as ~read_use:(Read_tail_for_save { keeper_name; from }) ~session_dir ~session_id

let load_agent_core_proven ~session_dir ~session_id =
  load_agent_core_as ~read_use:Read_proven ~session_dir ~session_id

(** Message count of the canonical checkpoint. Answered from the canonical
    summary while the file on disk is the one the summary was taken from;
    otherwise from the head on disk, with no object read.
    [Ok None] when there is no checkpoint. *)
let canonical_message_count ~(session_dir : string) ~(session_id : string)
  : (int option, checkpoint_load_error) result =
  if not (leaf_is_real_segment session_id) then
    Error (Store_error "session_id is not a real path segment")
  else
    let canonical_path = agent_core_checkpoint_path ~session_dir ~session_id in
    match cached_summary ~canonical_path with
    | Some summary -> Ok (Some summary.summary_message_count)
    | None ->
      (match
         protect_summary_read ~on_exception:canonical_read_exception (fun () ->
           let identity_before = canonical_identity_opt canonical_path in
           Result.bind (read_checkpoint_bytes ~session_dir canonical_path) (fun bytes ->
             head_of_bytes_off_scheduler bytes
             |> Result.map_error classify_objects_error
             |> Result.map (fun head ->
                  publish_summary_after_parse ~canonical_path ~identity_before
                    ~objects:Objects_unchecked head;
                  head)))
       with
       | Ok head -> Ok (Some (Objects.message_count head.history))
       | Error Not_found -> Ok None
       | Error
           (( Store_error _
            | Parse_error _
            | Superseded_version _
            | Newer_version _
            | Io_error _
            | Read_failed _
            | Agent_core_error _
            | Objects_invalid _ ) as error) -> Error error)

let canonical_byte_count ~(session_dir : string) ~(session_id : string)
  : (int option, checkpoint_load_error) result =
  if not (leaf_is_real_segment session_id) then
    Error (Store_error "session_id is not a real path segment")
  else
    let canonical_path = agent_core_checkpoint_path ~session_dir ~session_id in
    match cached_summary ~canonical_path with
    | Some summary -> Ok (Some summary.identity.File_version_cache.size)
    | None ->
      (match Unix.stat canonical_path with
       | stats when stats.Unix.st_kind = Unix.S_REG -> Ok (Some stats.Unix.st_size)
       | _ -> Error (Store_error "canonical checkpoint is not a regular file")
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
       | exception Unix.Unix_error (code, _, _) ->
         Error
           (Store_error
              ("canonical checkpoint stat failed: " ^ Unix.error_message code)))
