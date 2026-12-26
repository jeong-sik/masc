open Keeper_approval_lifecycle
open Keeper_chat_types
open Keeper_chat_store_paths
open Keeper_chat_store_redaction
open Keeper_chat_store_row_codec
open Keeper_chat_store_append_primitives
open Keeper_chat_store_transcript_load

(* Content equality for the [Already_present] branch of the append-once
   paths: does the row that already holds this approval's slot say the same
   thing as the row we were about to write? Only durable facts take part:
   which approval, which phase, what the replay produced ([artifact_ref]),
   and which tool when both sides know it.

   [call_summary] is deliberately not compared. It is a rendering, not a
   fact: the producing tool states it once from its typed input, on the Gate
   request ([Keeper_gate.request.call_summary]); the request row is written
   with that statement, the store redacts it before writing, and every later
   phase row copies the stored line back ([approval_request_lifecycle]).
   The same approval_id therefore never carries two different facts under it,
   and two rows for the same slot differ in it for exactly two reasons that
   are not conflicts: a request row that was never written or carried no
   statement leaves every later copy [None], and the redaction snapshot
   changed between the two writes. Comparing it would turn either into
   "conflicting content" on the append path and into a spurious correction
   row on the replay path. The consequence accepted: a slot first written
   without a summary is not backfilled by a later writer that has one, the
   same way [tool_name] is not. Pinned by
   test/test_keeper_chat_store_approval_summary.ml.

   [held_tool] is copied from the request row the same way and is not compared
   for the same reason.

   [decided_by] is not compared either: a writer that no longer finds the
   decision in the approval store writes the row without it. *)
let approval_lifecycle_equal left right =
  let artifact_equal left right =
    match left, right with
    | None, None -> true
    | Some left, Some right ->
      Agent_core_sha256.equal left.Tool_output.sha256 right.Tool_output.sha256
      && Int.equal left.bytes right.bytes
      && String.equal left.mime right.mime
      && String.equal left.preview right.preview
    | None, Some _ | Some _, None -> false
  in
  let tool_name_equal left right =
    match left, right with
    | Some left, Some right -> String.equal left right
    | None, _ | _, None -> true
  in
  String.equal left.approval_id right.approval_id
  && tool_name_equal left.tool_name right.tool_name
  && left.phase = right.phase
  && artifact_equal left.artifact_ref right.artifact_ref
;;

type approval_lifecycle_append =
  | Approval_lifecycle_exact of append_once_result
  | Approval_lifecycle_conflict of approval_lifecycle

let approval_lifecycle_is_replay = function
  | Approval_requested -> false
  | Approval_replay_applied
  | Approval_replay_applied_with_warning
  | Approval_replay_failed
  | Approval_replay_indeterminate -> true
  | Approval_resolved_approved
  | Approval_resolved_rejected
  | Approval_continuation_recorded
  | Approval_continuation_failed -> false
;;

let approval_row_id ~base_dir ~keeper_name ~approval_id ~transcript_slot =
  let open Result.Syntax in
  let* approval_id = Keeper_chat_delivery_identity.Request_id.of_string approval_id in
  Keeper_chat_store_transcript_index.delivered_row_id ~base_dir ~keeper_name
    { Keeper_chat_delivery_identity.delivery_key = Approval_lifecycle approval_id
    ; transcript_slot
    }
;;

let approval_lifecycle_of_row ~base_dir ~keeper_name ~row_id =
  let open Result.Syntax in
  let* row =
    find_back ~base_dir ~keeper_name (fun row ->
      if String.equal row.id row_id then Some row else None)
  in
  match row with
  | Some { approval_lifecycle = Some lifecycle; _ } -> Ok lifecycle
  | Some { approval_lifecycle = None; _ } ->
    Error "approval lifecycle provenance row has no lifecycle content"
  | None -> Error "approval lifecycle provenance row is unreadable"
;;

let approval_lifecycle_at_slot ~base_dir ~keeper_name ~approval_id ~transcript_slot =
  let open Result.Syntax in
  let* row_id = approval_row_id ~base_dir ~keeper_name ~approval_id ~transcript_slot in
  match row_id with
  | None -> Ok None
  | Some row_id ->
    let+ lifecycle = approval_lifecycle_of_row ~base_dir ~keeper_name ~row_id in
    Some (row_id, lifecycle)
;;

let append_approval_lifecycle_at_slot_once
      ~base_dir
      ~keeper_name
      ~(lifecycle : approval_lifecycle)
      ~transcript_slot
  =
  let open Keeper_chat_delivery_identity in
  match Request_id.of_string lifecycle.approval_id with
  | Error detail -> Error detail
  | Ok approval_id ->
    (try
       ensure_dir_once ~base_dir;
       let redaction = redaction_for ~base_dir ~keeper_name in
       let lifecycle = redact_approval_lifecycle redaction lifecycle in
       let delivery_key = Approval_lifecycle approval_id in
       let provenance = { delivery_key; transcript_slot } in
       let path = chat_path ~base_dir ~keeper_name in
       let ts = Time_compat.now () in
       let row_id = mint_message_id ~ts in
       (* The row's fact is [approval_lifecycle], and [transcript_slot] says
          which step it is -- a correction is [Approval_replay_correction], not
          a sentence saying so. The store used to compose a Korean retelling of
          both into [content], which made a machine-written row read as
          something a Keeper said and put display wording in the persistence
          layer. Every reader now takes the typed fields and words them itself
          (masc #33016). *)
       let line =
         encode_line
           ~role:Role.System
           ~content:""
           ~ts
           ~message_id:row_id
           ~approval_lifecycle:lifecycle
           ~provenance
           ()
       in
       match append_line_once path ~provenance ~row_id line with
       | Error _ as error -> error
       | Ok (Appended _ as result) ->
         announce_appended ~base_dir ~keeper_name ();
         Ok (Approval_lifecycle_exact result)
       | Ok (Already_present { row_id } as result) ->
         approval_lifecycle_of_row ~base_dir ~keeper_name ~row_id
         |> Result.map (fun existing ->
           if approval_lifecycle_equal existing lifecycle
           then Approval_lifecycle_exact result
           else Approval_lifecycle_conflict existing)
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       let detail = Printexc.to_string exn in
       Log.Keeper.warn
         "keeper_chat_store: approval lifecycle append failed for %s: %s"
         (sanitize_name keeper_name)
         detail;
       Error detail)

let append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle =
  let open Keeper_chat_delivery_identity in
  let transcript_slot =
    match lifecycle.phase with
    | Approval_requested -> Approval_request
    | Approval_resolved_approved | Approval_resolved_rejected ->
      Approval_resolution
    | Approval_replay_applied
    | Approval_replay_applied_with_warning
    | Approval_replay_failed
    | Approval_replay_indeterminate -> Approval_replay
    | Approval_continuation_recorded
    | Approval_continuation_failed -> Approval_continuation
  in
  match
    append_approval_lifecycle_at_slot_once
      ~base_dir
      ~keeper_name
      ~lifecycle
      ~transcript_slot
  with
  | Error _ as error -> error
  | Ok (Approval_lifecycle_exact result) -> Ok result
  | Ok (Approval_lifecycle_conflict existing) ->
    (* The slot is settled once; say by what, so a caller that reports this
       as "projection failed" still names the phase already there. *)
    Error
      (Printf.sprintf
         "approval lifecycle provenance exists with conflicting content: \
          approval %s already holds phase %s where phase %s was to be appended"
         lifecycle.approval_id
         (approval_lifecycle_phase_to_label existing.phase)
         (approval_lifecycle_phase_to_label lifecycle.phase))
;;

let reconcile_approval_replay_lifecycle_once ~base_dir ~keeper_name ~lifecycle =
  let open Keeper_chat_delivery_identity in
  if not (approval_lifecycle_is_replay lifecycle.phase)
  then Error "approval replay reconciliation requires a replay lifecycle phase"
  else
    let redaction = redaction_for ~base_dir ~keeper_name in
    let redacted_lifecycle = redact_approval_lifecycle redaction lifecycle in
    match
      approval_lifecycle_at_slot
        ~base_dir
        ~keeper_name
        ~approval_id:lifecycle.approval_id
        ~transcript_slot:Approval_replay_correction
    with
    | Error detail -> Error detail
    | Ok (Some (row_id, existing))
      when approval_lifecycle_equal existing redacted_lifecycle ->
      Ok (Already_present { row_id })
    | Ok (Some _) -> Error "approval replay correction exists with conflicting content"
    | Ok None ->
      (match
         append_approval_lifecycle_at_slot_once
           ~base_dir
           ~keeper_name
           ~lifecycle
           ~transcript_slot:Approval_replay
       with
       | Error _ as error -> error
       | Ok (Approval_lifecycle_exact result) -> Ok result
       | Ok (Approval_lifecycle_conflict previous) ->
         (match
            append_approval_lifecycle_at_slot_once
              ~base_dir
              ~keeper_name
              ~lifecycle
              ~transcript_slot:Approval_replay_correction
          with
          | Error _ as error -> error
          | Ok
              (Approval_lifecycle_exact
                (Appended _ as result)) ->
            Log.Keeper.warn
              ~keeper_name
              "approval replay chat correction appended approval=%s previous_phase=%s canonical_phase=%s"
              lifecycle.approval_id
              (approval_lifecycle_phase_to_label previous.phase)
              (approval_lifecycle_phase_to_label lifecycle.phase);
            Ok result
          | Ok (Approval_lifecycle_exact (Already_present _ as result)) -> Ok result
          | Ok (Approval_lifecycle_conflict _) ->
            Error "approval replay correction exists with conflicting content"))
;;

let reconcile_approval_replay_lifecycle_with_confirmation
    ~transaction ~base_dir ~keeper_name ~lifecycle =
  try (match reconcile_approval_replay_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
  | Error _ as error -> error
  | Ok (Appended _ as result) -> Ok result
  | Ok (Already_present { row_id } as result) ->
    let path = chat_path ~base_dir ~keeper_name in
    let redaction = redaction_for ~base_dir ~keeper_name in
    let expected = redact_approval_lifecycle redaction lifecycle in
    let decide rows =
      if not (String.ends_with ~suffix:"\n" rows) then
        Fs_compat.Refuse_update (Error "approval replay transcript has no complete final row")
      else
      match Keeper_chat_store_transcript_rows.parse_transcript_rows_result
          ~path ~redaction rows with
      | Error error -> Fs_compat.Refuse_update
          (Error (Keeper_chat_store_line_decode.strict_decode_error_to_string error))
      | Ok messages ->
        (match List.filter (fun message -> String.equal message.id row_id) messages with
         | [ { approval_lifecycle = Some actual; _ } ]
           when approval_lifecycle_equal actual expected ->
           Fs_compat.Confirm_existing (Ok result)
         | [] | _ :: _ -> Fs_compat.Refuse_update
             (Error "approval replay root changed before durable confirmation"))
    in
    match transaction path decide with
    | Fs_compat.Private_file_succeeded outcome -> outcome
    | Private_file_succeeded_with_cleanup_failure { value = outcome; cleanup_failure } ->
      Log.Keeper.error ~keeper_name
        "approval replay root confirmed with descriptor settlement failure: %s"
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      outcome
    | Private_file_failed error -> Error (Fs_compat.durable_append_error_to_string error)
    | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      Error (Printf.sprintf "%s; descriptor settlement failed: %s"
        (Fs_compat.durable_append_error_to_string error)
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)))
  with
  | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
  | (Sys_error _ | Unix.Unix_error _) as error -> Error (Printexc.to_string error)
;;

let reconcile_approval_replay_lifecycle_durable ~base_dir ~keeper_name ~lifecycle =
  reconcile_approval_replay_lifecycle_with_confirmation
    ~transaction:(fun path decide -> Fs_compat.reconcile_private_file_durable_locked_result path decide)
    ~base_dir ~keeper_name ~lifecycle
;;

module For_testing = struct
  let reconcile_approval_replay_lifecycle_durable ~append_io ~base_dir ~keeper_name ~lifecycle =
    reconcile_approval_replay_lifecycle_with_confirmation
      ~transaction:(Fs_compat.reconcile_private_file_durable_locked_with_append_io_for_testing ~append_io)
      ~base_dir ~keeper_name ~lifecycle
end

let unread_approval ~keeper_name ~approval_id detail =
  Log.Keeper.warn ~keeper_name "chat rows of approval %s were not read: %s" approval_id detail
;;

(* The continuation settles once per approval, at the continuation slot:
   recorded when the turn that received the replay completed or durably
   checkpointed, failed when that turn failed after the provider answered.
   Either one is the settlement the intake reads before re-delivering the
   approval (#32956). An index that was not read leaves the approval to be
   delivered. *)
let approval_continuation_settled ~base_dir ~keeper_name ~approval_id =
  match
    approval_row_id ~base_dir ~keeper_name ~approval_id ~transcript_slot:Approval_continuation
  with
  | Ok row_id -> Option.is_some row_id
  | Error detail ->
    unread_approval ~keeper_name ~approval_id detail;
    false
;;

(* The request row is written by the queue with the request in hand
   ([Keeper_gate.request]); no later writer has it, so every later phase row
   copies what the request said from here. Read from the stored row, so the
   copy carries the redaction the store applied. *)
let approval_request_lifecycle ~base_dir ~keeper_name ~approval_id =
  match
    approval_lifecycle_at_slot ~base_dir ~keeper_name ~approval_id
      ~transcript_slot:Approval_request
  with
  | Ok request -> Option.map snd request
  | Error detail ->
    unread_approval ~keeper_name ~approval_id detail;
    None
;;
