type t = string

let max_chars = 200

let mask_for_review =
  Secret_key_name.mask_read_text ~redact:Prose_text_mask.redact

let readable text =
  String.is_valid_utf_8 text && not (String.contains text '\000')

let of_string text =
  if not (readable text) || String.trim text = ""
     || String_util.utf8_length text > max_chars
  then Error "the submitted note must have 1 to 200 readable characters"
  else Ok text

(* A serialized review input also contains the evidence snapshot. Only
   the notes in submitted references are candidates for human review. *)
let of_references references =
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
      if not (readable text) then Error "unreadable submission note"
      else
        (* A value spanning the cut must be masked in its entirety. *)
        mask_for_review text
        |> String_util.utf8_char_prefix ~max_chars
        |> of_string
        |> Result.map Option.some
