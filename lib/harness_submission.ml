module Cal = Eval_calibration
module Owner = Verifier_review_owner
module Original = Verifier_review_original

type t = string

type error =
  | Original_missing
  | Original_unreadable
  | Original_mismatch
  | Note_unreadable

let max_note_chars = 200

(* The serialized review input contains the evidence snapshot. Only the
   notes in the submitted references are candidates for human review. *)
let note_text references =
  let note raw =
    let open Workspace_verification_store in
    match classify_evidence_reference raw with
    | Note_reference text -> Some (String.trim text)
    | Artifact_reference _ | Collaboration_reference _ | Check_reference _
    | Unresolvable_reference -> None
  in
  match List.filter_map note references with
  | [] -> Ok None
  | notes ->
      let text = String.concat "\n" notes in
      if not (String.is_valid_utf_8 text) || String.contains text '\000' then
        Error Note_unreadable
      else
        (* Mask before cutting so that a token spanning the cut is masked. *)
        let masked = Prose_text_mask.redact text in
        Ok (Some (String_util.utf8_char_prefix ~max_chars:max_note_chars masked))

let read ~config (verdict : Cal.verdict_record) =
  match verdict.review_source with
  | None -> Ok None
  | Some { verification_id; attempt } ->
      let store = Lane_addon_store.of_config config in
      match Owner.load ~store ~verification_id ~attempt with
      | Error Owner.Not_found -> Error Original_missing
      | Error (Owner.Corrupt_original _ | Owner.Load_store_unavailable _) ->
          Error Original_unreadable
      | Ok original ->
          let req = Original.review_request original in
          let key = Cal.notes_hash ~task_title:req.task_title ~notes:req.completion_notes in
          if String.equal req.task_id verdict.task_id
             && String.equal req.task_title verdict.task_title
             && String.equal req.agent_name verdict.agent_name
             && key = verdict.notes_hash
          then note_text req.evidence_refs
          else Error Original_mismatch
