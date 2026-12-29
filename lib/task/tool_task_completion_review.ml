(** Tool_task_completion_review — verification-evidence projections for task
    tools.

    Pure helpers (no IO, no [context]).

    @since God file decomposition — extracted from tool_task.ml *)

(* The masc_transition handoff boundary rejects a blank evidence ref instead of
   dropping it. The same rule, one step further: an entry the verification store
   cannot read is refused where the caller can still fix it, instead of being
   snapshotted as [Evidence_invalid_reference] and surfacing later as a
   reviewer REJECT the submitter cannot act on. Live case (2026-08-05):
   task-174 resubmitted the same `board:p-…` reference and was rejected 59
   times in two hours before one approval — 49% of every rejection the
   completion authority issued. The shape decision stays the store's; this is
   a call into it, not a second copy of the accepted prefixes. *)
let unresolvable_evidence_ref value =
  match
    Workspace_verification_store.classify_evidence_reference (String.trim value)
  with
  | Workspace_verification_store.Unresolvable_reference -> true
  | Workspace_verification_store.Artifact_reference path ->
    not (Workspace_verification_store.valid_producer_relative_path path)
  | Workspace_verification_store.Note_reference _
  | Workspace_verification_store.Collaboration_reference _
  | Workspace_verification_store.Check_reference _ -> false
;;

let resolvable_evidence_ref_forms =
  String.concat " or " Workspace_verification_store.submission_reference_forms
;;

let note_evidence_ref_form = Workspace_verification_store.note_reference_form

let non_empty_trimmed_strings values =
  values
  |> List.filter_map (fun value ->
         if String_util.is_blank value then None else Some (String.trim value))
  |> List.sort_uniq String.compare

(* Claim and review use the same evidence list. Inspect-only material is not
   required on submission. Keep the criteria in the author's order. *)
let required_artifacts (contract : Masc_domain.task_contract) =
  non_empty_trimmed_strings (contract.verify_gate_evidence @ contract.required_evidence)

let completion_requirements = function
  | None -> None
  | Some (contract : Masc_domain.task_contract) ->
    match contract.completion_contract, required_artifacts contract with
    | [], [] -> None
    | criteria, required ->
      Some
        (`Assoc
           [ "completion_contract", Json_encode.string_list criteria
           ; "required_artifacts", Json_encode.string_list required
           ])

(* task-1664: the flat projection that used to sit here concatenated the
   contract-required artifacts with the agent-submitted references, so a
   verifier reading it could not tell "the contract asked for a PR link" from
   "here is the submitted PR link". This typed split keeps the two roles
   distinct in the verification request.

   The flat one was kept afterwards for byte-compatibility with existing
   consumers. It had none -- no caller inside this module or outside it -- so
   it is gone. *)
type verification_evidence =
  { required_artifacts : string list
  ; submitted_evidence : string list
  }
[@@deriving yojson]

let concrete_verification_evidence ~submitted_evidence_refs
    (task : Masc_domain.task) : verification_evidence =
  { required_artifacts = Option.fold ~none:[] ~some:required_artifacts task.contract
  ; submitted_evidence = non_empty_trimmed_strings submitted_evidence_refs
  }

(* JSON object fields for the typed split, spliced into the verification
   request output / board meta / SSE alongside the unchanged [evidence_refs]
   field. Shares the derived [verification_evidence_to_yojson] so the
   serialization tested by the roundtrip is the one production emits.

   That roundtrip is [test_verification] / "verification_evidence wire", which
   states the wire object as a literal and checks this function against it. It
   is named here because the sentence above claimed a test that did not exist
   until it was written. *)
let verification_evidence_fields (evidence : verification_evidence)
  : (string * Yojson.Safe.t) list =
  match verification_evidence_to_yojson evidence with
  | `Assoc fields -> fields
  | _ -> []
