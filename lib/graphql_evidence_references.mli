(** What a reference to evidence points at: an artifact, a note, a Board post, a Task, or nothing that can be found. *)

type evidence_reference_target = {
  evt_reference : string;
  evt_target : string;
}

type evidence_reference_form =
  | Evidence_artifact of evidence_reference_target
  | Evidence_note of evidence_reference_target
  | Evidence_board_post of evidence_reference_target
  | Evidence_task of evidence_reference_target
  | Evidence_unresolvable of evidence_reference_target

val classify_evidence_reference : string -> (evidence_reference_form, string) result

val evidence_reference_typ :
  (Graphql_request_context.ctx, [ `EvidenceReference ]) Gql_field_error.Schema.abstract_typ

val wrap_evidence_reference :
  evidence_reference_form ->
  (Graphql_request_context.ctx, [ `EvidenceReference ]) Gql_field_error.Schema.abstract_value

val evidence_reference_or_unresolvable : string -> evidence_reference_form
