(** Dashboard_harness_health — operator label intake for [POST /api/v1/dashboard/harness-label]. *)

type label_request =
  { label_notes_hash : Eval_calibration.notes_hash
  ; label_verdict : Eval_calibration.label_verdict
  ; label_reason : string
  ; selected_note : Harness_note.t option
  }

type write_error = Note_changed | Source_unavailable | Write_unconfirmed

type follow_up = Completed | Unconfirmed

type label_receipt = {
  recorded_hash : Eval_calibration.notes_hash;
  recorded_verdict : Eval_calibration.label_verdict;
  shares_submitted_note : bool;
  follow_up : follow_up;
}

let label_receipt_to_yojson receipt =
  `Assoc [
    "ok", `Bool true;
    "state", `String "recorded";
    "notes_hash", `String (receipt.recorded_hash :> string);
    "verdict", `String (Eval_calibration.label_verdict_to_string receipt.recorded_verdict);
    "shares_submitted_note", `Bool receipt.shares_submitted_note;
    "follow_up", `String (match receipt.follow_up with Completed -> "completed" | Unconfirmed -> "unconfirmed");
  ]
;;

(* The label is the verdict the human holds, in the calibration vocabulary —
   not agreement with the machine. Divergence mining compares this against
   the evaluator's verdict under the same notes hash, so an operator who
   agrees with a rejection records a reject label. *)
let parse_label_body body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error "body is not JSON"
  | `Assoc fields ->
    let string_of name =
      match List.assoc_opt name fields with
      | Some (`String value) -> Ok value
      | Some _ -> Error (Printf.sprintf "field %S must be a string" name)
      | None -> Error (Printf.sprintf "missing field %S" name)
    in
    let open Result.Syntax in
    let* () =
      Json_decode_fields.object_members ~context:"harness label"
        ~required:[ "notes_hash"; "verdict"; "reason" ] ~optional:[ "shared_note" ] fields
    in
    let* notes_hash = string_of "notes_hash" in
    let* label_notes_hash = Eval_calibration.notes_hash_of_string notes_hash in
    let* label_verdict =
      match string_of "verdict" with
      | Ok "approve" -> Ok Eval_calibration.Approve_label
      | Ok "reject" -> Ok Eval_calibration.Reject_label
      | Ok other ->
        Error
          (Printf.sprintf "verdict must be \"approve\" or \"reject\", got %S"
             other)
      | Error _ as e -> e
    in
    let* label_reason = Result.map String.trim (string_of "reason") in
    let* selected_note =
      match List.assoc_opt "shared_note" fields with
      | None -> Ok None
      | Some (`String text) -> Result.map Option.some (Harness_note.of_string text)
      | Some _ -> Error "shared_note must be a string from the preview"
    in
    Ok { label_notes_hash; label_verdict; label_reason; selected_note }
  | _ -> Error "body must be a JSON object"
;;

(* A correction can be recorded independently of the original. A quotation
   is an explicit choice and must still be exactly what the operator saw. *)
let checked_note ~(config : Workspace.config) ~notes_hash = function
  | None -> Ok None
  | Some selected ->
      let module Cal = Eval_calibration in
      match Cal.read_evaluator_window ~base_path:config.base_path () with
      | Error _ -> Error Source_unavailable
      | Ok window ->
          let matches ((row : Cal.verdict_record), _) = row.notes_hash = notes_hash in
          match List.find_opt matches (Cal.latest_judgments window) with
          | None -> Error Note_changed
          | Some (verdict, _) ->
              match Harness_submission.read ~config verdict with
              | Ok (Some original) when original = selected -> Ok (Some original)
              | Ok (Some _ | None)
              | Error (Harness_submission.Original_missing | Harness_submission.Original_mismatch) ->
                  Error Note_changed
              | Error (Harness_submission.Original_unreadable | Harness_submission.Note_unreadable) ->
                  Error Source_unavailable
;;

let record_operator_label ~config ~labeler
    { label_notes_hash; label_verdict; label_reason; selected_note } =
  let open Result.Syntax in
  let* shared_note = checked_note ~config ~notes_hash:label_notes_hash selected_note in
  let committed = ref None in
  let on_committed (row : Eval_calibration.label_record) =
    committed := Some row
  in
  let follow_up =
    match Eval_calibration.record_human_label_with_commit ~on_committed
            ~base_path:config.base_path ~shared_note ~notes_hash:label_notes_hash
            ~human_verdict:label_verdict ~labeler ~reason:label_reason with
    | () -> Completed
    | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn) ->
        raise exn
    | exception exn ->
        Log.Dashboard.warn "harness label append or follow-up failed (committed=%b, exception=%s)"
          (Option.is_some !committed) (Printexc.exn_slot_name exn);
        Unconfirmed
  in
  match !committed with
  | None -> Error Write_unconfirmed
  | Some row ->
      Ok { recorded_hash = row.notes_hash; recorded_verdict = row.human_verdict;
           shares_submitted_note = Option.is_some row.shared_note; follow_up }
;;
