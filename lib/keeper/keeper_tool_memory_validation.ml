open Result.Syntax
module StringSet = Set_util.StringSet

(** Which half of a derivation arrived without the other. *)
type derivation_half =
  | Rule_id_without_premise_ids
  | Premise_ids_without_rule_id

(** Why the [rule_id] and [premise_ids] this call carried cannot name a
    derivation. Closed and produced only by {!validate_memory_write_args}, so a
    new refusal has to say what to change before it can be made.
    [Keeper_memory_os_types.is_memory_id] stays the single premise grammar;
    this type only records which element broke it and where. *)
type derivation_rejection =
  | Rule_id_not_a_string
  | Premise_ids_not_an_array
  | Rule_id_blank
  | Premise_ids_empty
  | Premise_not_a_string of { index : int }
  | Premise_repeated of
      { index : int
      ; premise_id : string
      }
  | Premise_not_a_memory_id of
      { index : int
      ; premise_id : string
      }

type memory_write_error_kind =
  | Content_empty
  | Source_path_invalid
  | Source_sha256_invalid
  | Source_sha256_without_path
  | Source_changed_since_read
  | Source_read_failed of Keeper_memory_source_current.source_read_failure
  | Derivation_incomplete of derivation_half
  | Derivation_invalid of derivation_rejection
  | Derived_source_path_unsupported
  | Board_ref_invalid
  | Board_comment_without_post
  | Board_ref_with_derivation_unsupported
  | Board_ref_with_source_path_unsupported
  | Unsupported_derivation
  | Supersedes_invalid
  | Supersedes_with_source_path_unsupported
  | Supersedes_self
  | Supersedes_not_current
  | Supersedes_premise_of_successor
  | Memory_unwritable of Keeper_memory_writer_answer.unwritable
  | Ordinary_persistence_failed
  | Source_persistence_failed of Keeper_memory_budget_laws.Replacement.evidence
  | Commit_receipt_inconsistent

let memory_write_error_kind_to_string = function
  | Content_empty -> "content_empty"
  | Source_path_invalid -> "source_path_invalid"
  | Source_sha256_invalid -> "source_sha256_invalid"
  | Source_sha256_without_path -> "source_sha256_without_path"
  | Source_changed_since_read -> "source_changed_since_read"
  | Source_read_failed _ -> "source_read_failed"
  | Derivation_incomplete _ -> "derivation_incomplete"
  | Derivation_invalid _ -> "derivation_invalid"
  | Derived_source_path_unsupported -> "derived_source_path_unsupported"
  | Board_ref_invalid -> "board_ref_invalid"
  | Board_comment_without_post -> "board_comment_without_post"
  | Board_ref_with_derivation_unsupported -> "board_ref_with_derivation_unsupported"
  | Board_ref_with_source_path_unsupported -> "board_ref_with_source_path_unsupported"
  | Unsupported_derivation -> "unsupported_derivation"
  | Supersedes_invalid -> "supersedes_invalid"
  | Supersedes_with_source_path_unsupported -> "supersedes_with_source_path_unsupported"
  | Supersedes_self -> "supersedes_self"
  | Supersedes_not_current -> "supersedes_not_current"
  | Supersedes_premise_of_successor -> "supersedes_premise_of_successor"
  | Memory_unwritable _ -> "memory_unwritable"
  | Ordinary_persistence_failed
  | Source_persistence_failed _ -> "persistence_failed"
  | Commit_receipt_inconsistent -> "commit_receipt_inconsistent"
;;

(* What the model does next depends on which side failed. Input the caller
   can correct is a policy rejection; a store or source file that could not
   be read or written is a dependency the arguments never reached. *)
let class_of_memory_write_error_kind = function
  | Content_empty
  | Source_path_invalid
  | Source_sha256_invalid
  | Source_sha256_without_path
  | Derivation_incomplete _
  | Derivation_invalid _
  | Derived_source_path_unsupported
  | Board_ref_invalid
  | Board_comment_without_post
  | Board_ref_with_derivation_unsupported
  | Board_ref_with_source_path_unsupported
  | Unsupported_derivation
  | Supersedes_invalid
  | Supersedes_with_source_path_unsupported
  | Supersedes_self
  | Supersedes_premise_of_successor
  | Source_read_failed
      ( Keeper_memory_source_current.Source_path_rejected _
      | Keeper_memory_source_current.Source_missing
      | Keeper_memory_source_current.Source_not_a_regular_file
      | Keeper_memory_source_current.Source_too_large _
      | Keeper_memory_source_current.Source_over_limit _ ) ->
    Tool_result.Policy_rejection
  (* Like a retraction of an absent fact: the store moved on since the id was
     read, which a fresh search answers. *)
  | Supersedes_not_current | Source_changed_since_read -> Tool_result.Workflow_rejection
  | Source_read_failed
      ( Keeper_memory_source_current.Source_io_failed _
      | Keeper_memory_source_current.Source_endpoint_unanswered _ )
  | Ordinary_persistence_failed
  | Source_persistence_failed _ ->
    Tool_result.Dependency_unavailable
  | Memory_unwritable unwritable -> Keeper_memory_writer_answer.class_of_unwritable unwritable
  (* The store committed and then did not show what it committed: a
     producer bug, not a dependency that can answer on a later turn. *)
  | Commit_receipt_inconsistent -> Tool_result.Runtime_failure
;;

let memory_write_failure_effect = function
  | Memory_unwritable reason ->
    Keeper_memory_writer_answer.effect_of_unwritable
      ~nothing_written:"The claim was not committed."
      reason
  | Content_empty
  | Source_path_invalid
  | Source_sha256_invalid
  | Source_sha256_without_path
  | Source_changed_since_read
  | Source_read_failed _
  | Derivation_incomplete _
  | Derivation_invalid _
  | Derived_source_path_unsupported
  | Board_ref_invalid
  | Board_comment_without_post
  | Board_ref_with_derivation_unsupported
  | Board_ref_with_source_path_unsupported
  | Unsupported_derivation
  | Supersedes_invalid
  | Supersedes_with_source_path_unsupported
  | Supersedes_self ->
    Tool_result.Proven_pre_effect, "The claim was not committed."
  | Supersedes_not_current | Supersedes_premise_of_successor ->
    ( Tool_result.Proven_pre_effect
    , "The claim was not committed and no fact was removed." )
  | Commit_receipt_inconsistent ->
    ( Tool_result.Proven_post_effect
    , "A new snapshot revision was committed, but this claim is not in it. Search \
       memory for the claim before writing it again." )
  | Ordinary_persistence_failed ->
    ( Tool_result.Effect_outcome_unknown
    , "The claim may or may not have been committed. Search memory for it before \
       writing it again: the same title and content make the same fact, but each \
       write commits another revision." )
  | Source_persistence_failed Pre ->
    Tool_result.Proven_pre_effect, "The source claim was not committed."
  | Source_persistence_failed (Post _) ->
    ( Tool_result.Proven_post_effect
    , "The source claim was published. Check the current revision before writing again." )
  | Source_persistence_failed Unknown ->
    ( Tool_result.Effect_outcome_unknown
    , "The claim may or may not have been committed. Search memory for it before \
       writing it again: a write for the same source_path replaces that path's \
       claim, and each write commits another revision." )
;;

(* A memory identity is the one argument a model cannot guess, and the
   refusals show it guessing: across 2026-09-01..15 every one of the 20
   derivation_invalid calls broke on a premise that was not a memory identity.
   19 had no "sha256:" prefix at all ("mem_01K4Z5...", "c-c6ba9d...",
   "fact-20260911154720", bare 40-digit hex, "7") and one was a digit too long.
   So the sentence that rejects one also names the shape and the two tools that
   hand a real one out. *)
let premise_id_expectation =
  Printf.sprintf
    "A memory identity is %s. keeper_memory_search returns one as memory_id for \
     current match it finds. A keeper_memory_write receipt returns the identity it \
     committed."
    Keeper_memory_os_types.memory_id_shape
;;

(* What to change to make this exact call pass, at the field that failed.

   A refusal that names only its kind leaves the model to pick a field, and
   the pick it made was to drop the derivation: of the 54 derivation refusals
   in 2026-09-01..15, one was later written again with rule_id and premise_ids
   intact. The same keeper's next successful write carried neither in the other
   53, ten of them with the refused content. Naming the field and what it takes
   is the answer [Keeper_invocation_contract.request_of_json] already gives for
   an unknown field.

   The kinds answering [] already carry their own coordinates: a source read
   failure reports the path and the operation, and the rest name a single field
   in their own tag. *)
let memory_write_rejection_fields error_kind =
  let at field expected = [ "rejected_field", `String field; "expected", `String expected ] in
  let at_premise index expected =
    at (Printf.sprintf "premise_ids[%d]" index) expected
  in
  match error_kind with
  | Source_sha256_invalid ->
    at "source_sha256" "Pass the observed sha256: digest with exactly 64 lowercase hexadecimal digits."
  | Source_sha256_without_path ->
    at "source_path" "Pass the source_path belonging to the observed source_sha256."
  | Source_changed_since_read ->
    at "source_sha256" "Read this file again and base the claim on the newly observed bytes."
  | Derivation_incomplete Rule_id_without_premise_ids ->
    at
      "premise_ids"
      ("rule_id names a rule, so premise_ids has to name what the rule was \
        applied to. " ^ premise_id_expectation)
  | Derivation_incomplete Premise_ids_without_rule_id ->
    at
      "rule_id"
      "premise_ids names premises, so rule_id has to name the rule that drew \
       this claim from them."
  | Derivation_invalid Rule_id_not_a_string -> at "rule_id" "rule_id is a string."
  | Derivation_invalid Premise_ids_not_an_array ->
    at
      "premise_ids"
      ("premise_ids is an array of memory identity strings. " ^ premise_id_expectation)
  | Derivation_invalid Rule_id_blank ->
    at "rule_id" "rule_id names the rule that drew this claim from its premises."
  | Derivation_invalid Premise_ids_empty ->
    at
      "premise_ids"
      ("A derived claim rests on at least one premise, each a memory identity. "
       ^ premise_id_expectation)
  | Derivation_invalid (Premise_not_a_string { index }) ->
    at_premise
      index
      ("Each premise is a memory identity string. " ^ premise_id_expectation)
  | Derivation_invalid (Premise_repeated { index; premise_id }) ->
    at_premise
      index
      (Printf.sprintf
         "%S is already named earlier in premise_ids. Each premise is named once."
         premise_id)
  | Derivation_invalid (Premise_not_a_memory_id { index; premise_id }) ->
    at_premise
      index
      (Printf.sprintf
         "%S is not a memory identity. %s"
         premise_id
         premise_id_expectation)
  (* The store holds no fact under these identities, so this claim cannot rest
     on them. *)
  | Unsupported_derivation ->
    at
      "premise_ids"
      "The ids under missing_premise_ids name no current fact in the store. Search \
       current Memory for supported premise identities. Only submit this claim \
       without derivation when it is itself an observation."
  | Supersedes_invalid ->
    at
      "supersedes"
      ("supersedes is the exact memory_id of the ordinary current fact this claim \
        replaces in this Keeper's Memory. " ^ premise_id_expectation)
  | Supersedes_with_source_path_unsupported ->
    at
      "supersedes"
      "A source-bound claim is replaced by writing the same source_path again. \
       Drop supersedes, or drop source_path to write an ordinary claim."
  | Supersedes_self ->
    at
      "supersedes"
      "This claim has the same bytes as the fact it names, so it is already \
       current. Drop supersedes, or change the claim."
  | Supersedes_not_current ->
    at
      "supersedes"
      "No current fact has this memory_id, and this claim is not current \
       either. Search memory for the fact you mean to replace and pass the \
       memory_id it returns, or drop supersedes to write the claim beside \
       what is current."
  | Supersedes_premise_of_successor ->
    at
      "premise_ids"
      "A premise under missing_premise_ids is the fact supersedes removes, and a \
       claim cannot rest on the fact it replaces. Drop that premise, or drop \
       supersedes to keep both facts."
  | Content_empty
  | Source_path_invalid
  | Source_read_failed _
  | Derived_source_path_unsupported
  | Board_ref_invalid
  | Board_comment_without_post
  | Board_ref_with_derivation_unsupported
  | Board_ref_with_source_path_unsupported
  | Memory_unwritable _
  | Ordinary_persistence_failed
  | Source_persistence_failed _
  | Commit_receipt_inconsistent -> []
;;

type file_binding = { path : string; expected_sha256 : Keeper_memory_file.digest option }

type memory_write =
  | Source_bound of
      { body : string
      ; source : file_binding
      }
  | Ordinary of
      { body : string
      ; basis : Keeper_memory_os_types.basis
      ; supersedes : string option
      }

(* A digest that is null, or given twice, is a caller that did not read the
   file as it says it did. *)
let expected_digest : Yojson.Safe.t list -> _ = function
  | [] -> Ok None
  | [ `String wire ] ->
    (match Keeper_memory_file.digest_of_wire wire with
     | Some digest -> Ok (Some digest)
     | None -> Error Source_sha256_invalid)
  | _ -> Error Source_sha256_invalid
;;

let source_of_args args =
  let values key =
    match args with
    | `Assoc fields ->
      List.filter_map
        (fun (name, value) -> if String.equal name key then Some value else None)
        fields
    | _ -> []
  in
  match values "source_path", values "source_sha256" with
  | ([] | [ `Null ]), [] -> Ok None
  | ([] | [ `Null ]), _ :: _ -> Error Source_sha256_without_path
  | [ `String raw ], digests ->
    let path = String.trim raw in
    if String.equal path "" || String.contains path '\n' || String.contains path '\r'
    then Error Source_path_invalid
    else
      let+ expected_sha256 = expected_digest digests in
      Some { path; expected_sha256 }
  | _ -> Error Source_path_invalid
;;

(* A Board reference is an observation source: the claim was read from a
   post, optionally from one of its comments. The ids are parsed by the
   Board's own grammar; whether the post still exists is not checked at
   write time, and recall does not check it either. *)
let board_ref_of_args args =
  let id key =
    match Safe_ops.safe_member key args with
    | `Null -> Ok None
    | `String raw ->
      (match String.trim raw with
       | "" -> Error Board_ref_invalid
       | id -> Ok (Some id))
    | _ -> Error Board_ref_invalid
  in
  let* post_id = id "board_post_id" in
  let* comment_id = id "board_comment_id" in
  match post_id, comment_id with
  | None, None -> Ok None
  | None, Some _ -> Error Board_comment_without_post
  | Some post_id, comment_id ->
    Keeper_memory_os_types.board_ref_of_ids ~post_id ~comment_id
    |> Result.map Option.some
    |> Result.map_error (fun (_ : Keeper_memory_os_types.wire_error) -> Board_ref_invalid)
;;

(* Each refusal names the element and the constraint it broke, because the
   caller can only correct the premise it actually got wrong. *)
let premise_ids_of_values values =
  let invalid rejection = Error (Derivation_invalid rejection) in
  let rec read index seen = function
    | [] -> Ok []
    | `String premise_id :: rest ->
      if StringSet.mem premise_id seen
      then invalid (Premise_repeated { index; premise_id })
      else if not (Keeper_memory_os_types.is_memory_id premise_id)
      then invalid (Premise_not_a_memory_id { index; premise_id })
      else
        let+ rest = read (index + 1) (StringSet.add premise_id seen) rest in
        premise_id :: rest
    | _ :: _ -> invalid (Premise_not_a_string { index })
  in
  match values with
  | [] -> invalid Premise_ids_empty
  | _ :: _ -> read 0 StringSet.empty values
;;

let derivation_of_args args =
  match Safe_ops.safe_member "rule_id" args, Safe_ops.safe_member "premise_ids" args with
  | `Null, `Null -> Ok None
  | `Null, _ -> Error (Derivation_incomplete Premise_ids_without_rule_id)
  | _, `Null -> Error (Derivation_incomplete Rule_id_without_premise_ids)
  | `String raw_rule_id, `List values ->
    let rule_id = String.trim raw_rule_id in
    (* The rule is checked before the premises so a call wrong in both is not
       refused twice. *)
    if String.equal rule_id ""
    then Error (Derivation_invalid Rule_id_blank)
    else
      let+ premise_ids = premise_ids_of_values values in
      Some ({ rule_id; premise_ids } : Keeper_memory_os_types.derivation)
  | `String _, _ -> Error (Derivation_invalid Premise_ids_not_an_array)
  | _, _ -> Error (Derivation_invalid Rule_id_not_a_string)
;;

(* The id is taken as sent: [is_memory_id] is the one grammar, and a padded
   id is not the id a search returned. *)
let supersedes_of_args args =
  match Safe_ops.safe_member "supersedes" args with
  | `Null -> Ok None
  | `String memory_id when Keeper_memory_os_types.is_memory_id memory_id -> Ok (Some memory_id)
  | _ -> Error Supersedes_invalid
;;

let body_of_args args =
  let text key = String.trim (Safe_ops.json_string ~default:"" key args) in
  match text "title", text "content" with
  | _, "" -> Error Content_empty
  | "", content -> Ok content
  | title, content -> Ok (Printf.sprintf "**%s** %s" title content)
;;

let validate_memory_write_args args =
  let* source = source_of_args args in
  let* derivation = derivation_of_args args in
  let* board = board_ref_of_args args in
  let* supersedes = supersedes_of_args args in
  let ordinary (basis : Keeper_memory_os_types.basis) =
    let+ body = body_of_args args in
    Ordinary { body; basis; supersedes }
  in
  match source, derivation, board, supersedes with
  | Some _, _, _, Some _ -> Error Supersedes_with_source_path_unsupported
  | Some _, Some _, _, None -> Error Derived_source_path_unsupported
  | None, Some _, Some _, _ -> Error Board_ref_with_derivation_unsupported
  | Some _, None, Some _, None -> Error Board_ref_with_source_path_unsupported
  | Some source, None, None, None ->
    let+ body = body_of_args args in
    Source_bound { body; source }
  | None, Some derivation, None, _ -> ordinary (Derived [ derivation ])
  | None, None, Some board, _ -> ordinary (Observed (Board board))
  | None, None, None, _ -> ordinary (Observed Transcript)
;;

(* The observed arms echo the stored wire shape; the derived arm reports a
   count instead of the derivations. *)
let memory_write_basis_receipt = function
  | Keeper_memory_os_types.Observed _ as basis ->
    Keeper_memory_os_types.basis_to_json basis
  | Keeper_memory_os_types.Derived derivations ->
    `Assoc
      [ "kind", `String "derived"
      ; "proof_count", `Int (List.length derivations)
      ]
;;

type memory_retract_error_kind =
  | Memory_id_invalid
  | Reason_empty
  | Fact_not_found
  | Retract_unwritable of Keeper_memory_writer_answer.unwritable
  | Retract_persistence_failed

let memory_retract_error_kind_to_string = function
  | Memory_id_invalid -> "memory_id_invalid"
  | Reason_empty -> "reason_empty"
  | Fact_not_found -> "fact_not_found"
  | Retract_unwritable _ -> "memory_unwritable"
  | Retract_persistence_failed -> "persistence_failed"
;;

let class_of_memory_retract_error_kind = function
  | Memory_id_invalid | Reason_empty -> Tool_result.Policy_rejection
  | Fact_not_found -> Tool_result.Workflow_rejection
  | Retract_unwritable unwritable -> Keeper_memory_writer_answer.class_of_unwritable unwritable
  | Retract_persistence_failed -> Tool_result.Dependency_unavailable
;;

(* An absent fact alone does not decide what happened on a previous
   attempt. The current request's effect follows from its own answer. *)
let memory_retract_failure_effect = function
  | Retract_unwritable reason ->
    Keeper_memory_writer_answer.effect_of_unwritable
      ~nothing_written:"The retraction was not committed."
      reason
  | Memory_id_invalid | Reason_empty ->
    Tool_result.Proven_pre_effect, "The retraction was not committed."
  | Fact_not_found ->
    ( Tool_result.Proven_pre_effect
    , "The retraction was not committed: this memory_id is not in the current \
       snapshot. It may never have been current, an earlier retraction may have \
       removed it (even one whose result said it may or may not have committed), \
       or it may have been in a snapshot the store could not read and set aside." )
  | Retract_persistence_failed ->
    ( Tool_result.Effect_outcome_unknown
    , "The retraction may have committed. Check the journal and current fact \
       before deciding whether to retry. An absent fact alone cannot identify \
       the request that removed it." )
;;

type memory_retraction =
  { memory_id : string
  ; reason : string
  }

let validate_memory_retract_args args =
  let memory_id = Safe_ops.json_string ~default:"" "memory_id" args in
  let reason = Safe_ops.json_string ~default:"" "reason" args |> String.trim in
  if not (Keeper_memory_os_types.is_memory_id memory_id)
  then Error Memory_id_invalid
  else if String.equal reason ""
  then Error Reason_empty
  else Ok { memory_id; reason }
;;
