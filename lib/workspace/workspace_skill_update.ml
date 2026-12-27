(* Evidence and the audit observation are the publish tool's own types: both
   tools write the same audit row through [Server_skill_write_audit]. *)
type evidence = Workspace_skill_publish.evidence

type evidence_error = Workspace_skill_publish.evidence_error =
  | Evidence_empty
  | Evidence_blank_entry of { index : int }

let default_source_id = "project-agents"

let revision_error_to_string : Agent_core_sha256.hex_error -> string = function
  | Hex_length actual ->
    Printf.sprintf "expected a 64-character revision, got %d characters" actual
  | Hex_character { index; found } ->
    Printf.sprintf "revision character %d is %C, not lowercase hex" index found
;;

let evidence_of_list = Workspace_skill_publish.evidence_of_list
let evidence_to_list = Workspace_skill_publish.evidence_to_list
let evidence_error_to_string = Workspace_skill_publish.evidence_error_to_string

type request =
  { actor : string
  ; reference : Skill_reference.t
  ; source_text : string
  ; evidence : evidence
  }

type audit_observation = Workspace_skill_publish.audit_observation =
  | Audit_call_returned
  | Audit_unconfirmed

type skill_kind =
  | Instruction_skill_kind

let skill_kind_to_string = function
  | Instruction_skill_kind -> "instruction"
;;

type update_outcome =
  | Updated_and_published of
      { reference : Skill_reference.t
      ; snapshot_revision : string
      ; kind : skill_kind
      ; diagnostics : string list
      }
  | Unchanged of
      { reference : Skill_reference.t
      ; snapshot_revision : string
      ; kind : skill_kind
      ; diagnostics : string list
      }
  | Updated_but_unpublished of
      { reference : Skill_reference.t
      ; reason : string
      ; kind : skill_kind
      ; diagnostics : string list
      }

type history_root = Workspace_root | Source_root

type previous_body =
  { content_revision : string
  ; root : history_root
  ; path : string
  }

let previous_body root revision =
  let directory =
    match root with
    | Workspace_root -> Filename.concat Common.masc_dirname "skill-history"
    | Source_root -> ".masc-skill-history"
  in
  let content_revision = Skill_reference.content_revision_to_string revision in
  { content_revision; root; path = Filename.concat directory (content_revision ^ ".md") }
;;

let history_root_to_string = function
  | Workspace_root -> "workspace"
  | Source_root -> "source"
;;

let previous_fields previous =
  [ "previous_content_revision", `String previous.content_revision
  ; "previous_body_root", `String (history_root_to_string previous.root)
  ; "previous_body_path", `String previous.path
  ]
;;

type outcome =
  { update : update_outcome
  ; audit : audit_observation
  ; previous : previous_body option
  }

type current_document =
  { content_revision : string
  ; source_text : string
  }

type refusal_cause =
  | Request_refused
  | Reference_stale
  | Source_unavailable
  | Write_outcome_unknown

type error =
  | Not_installed
  | Refused of
      { code : string
      ; message : string
      ; cause : refusal_cause
      ; audit : audit_observation option
      ; current : current_document option
      ; previous : previous_body option
      }

let reference_of_parts ~source_id ~package_id ~name ~content_revision =
  match
    ( Skill_source_config.source_id_of_string source_id
    , Skill_reference.package_id_of_directory package_id
    , Skill_reference.content_revision_of_string content_revision )
  with
  | Error detail, _, _ -> Error ("source_id: " ^ detail)
  | _, Error error, _ ->
    Error ("package_id: " ^ Skill_reference.package_id_error_to_string error)
  | _, _, Error error ->
    Error ("expected_content_revision: " ^ revision_error_to_string error)
  | Ok source_id, Ok package_id, Ok content_revision ->
    let identity = Skill_reference.make_identity ~source_id ~package_id ~name in
    Ok (Skill_reference.make ~identity ~content_revision)
;;

let request_of_parts
      ~actor
      ~source_id
      ~package_id
      ~name
      ~expected_content_revision
      ~source_text
      ~evidence
  =
  match reference_of_parts ~source_id ~package_id ~name ~content_revision:expected_content_revision with
  | Error message -> Error message
  | Ok reference ->
    (match evidence_of_list evidence with
     | Error error -> Error (evidence_error_to_string error)
     | Ok evidence -> Ok { actor; reference; source_text; evidence })
;;
