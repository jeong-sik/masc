module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Goal measurement and the evidence reference it names                      *)
(* ------------------------------------------------------------------------- *)

(* [evt_target] is the reference without its prefix: the artifact path, the
   note text, or the board post or task id. *)
type evidence_reference_target = {
  evt_reference : string;
  evt_target : string;
}

type evidence_reference_form =
  | Evidence_artifact of evidence_reference_target
  | Evidence_note of evidence_reference_target
  | Evidence_board_post of evidence_reference_target
  | Evidence_task of evidence_reference_target
  | Evidence_unresolvable of string

(* The only place an evidence reference becomes a GraphQL union member, so no
   client reads a prefix. The grammar belongs to the verification store. The
   measurement store refuses, on record and on load, a reference the store
   cannot resolve and an artifact path its snapshotter refuses
   ([Goal_measurement.evidence_reference]). A row that still names one is
   read as a measurement that cannot be read, with this reason. *)
let classify_evidence_reference reference =
  let target evt_target = { evt_reference = reference; evt_target } in
  let unresolvable () =
    Error
      (Printf.sprintf "measurement evidence %S is not one of %s" reference
         (String.concat ", "
            Workspace_verification_store.resolvable_reference_forms))
  in
  match Workspace_verification_store.classify_evidence_reference reference with
  | Workspace_verification_store.Artifact_reference path ->
      if Workspace_verification_store.valid_producer_relative_path path then
        Ok (Evidence_artifact (target path))
      else unresolvable ()
  | Workspace_verification_store.Note_reference text ->
      Ok (Evidence_note (target text))
  | Workspace_verification_store.Collaboration_reference
      (Workspace_verification_store.Board_source, post_id) ->
      Ok (Evidence_board_post (target post_id))
  | Workspace_verification_store.Collaboration_reference
      (Workspace_verification_store.Task_source, task_id) ->
      Ok (Evidence_task (target task_id))
  | Workspace_verification_store.Check_reference _
  | Workspace_verification_store.Unresolvable_reference -> unresolvable ()

let evidence_reference_typ : (Graphql_request_context.ctx, [ `EvidenceReference ]) Schema.abstract_typ =
  Schema.union "EvidenceReference"

let evidence_reference_target_typ name ~target_field =
  Schema.obj name
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : evidence_reference_target) -> e.evt_reference)
      ; Schema.field target_field
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : evidence_reference_target) -> e.evt_target)
      ]

let evidence_as_artifact =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceArtifact" ~target_field:"path")

let evidence_as_note =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceNote" ~target_field:"text")

let evidence_as_board_post =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceBoardPost" ~target_field:"postId")

(* The Task is named by id only. A [Task] edge here would fail the whole
   answer when the Task store cannot be read. *)
let evidence_as_task =
  Schema.add_type evidence_reference_typ
    (evidence_reference_target_typ "EvidenceTask" ~target_field:"taskId")

let evidence_as_unresolvable =
  Schema.add_type evidence_reference_typ
    (Schema.obj "EvidenceUnresolvable"
       ~fields:
         [ Schema.field "reference"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (reference : string) -> reference)
         ])

let wrap_evidence_reference = function
  | Evidence_artifact target -> evidence_as_artifact target
  | Evidence_note target -> evidence_as_note target
  | Evidence_board_post target -> evidence_as_board_post target
  | Evidence_task target -> evidence_as_task target
  | Evidence_unresolvable reference -> evidence_as_unresolvable reference

(* A verdict's submitted evidence is free-form: classify it when it resolves,
   and keep the raw string as an unresolvable member when it does not. The
   measurement path keeps the refusing classify above. *)
let evidence_reference_or_unresolvable reference =
  match classify_evidence_reference reference with
  | Ok form -> form
  | Error _ -> Evidence_unresolvable reference
