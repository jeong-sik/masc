module Cal = Eval_calibration
module Owner = Verifier_review_owner
module Original = Verifier_review_original

type t = Harness_note.t

type error =
  | Original_missing
  | Original_unreadable
  | Original_mismatch
  | Note_unreadable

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
          then Harness_note.of_references req.evidence_refs
               |> Result.map_error (fun (_ : string) -> Note_unreadable)
          else Error Original_mismatch
