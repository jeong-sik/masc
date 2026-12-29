module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Published artifact checks: who confirmed which report revision            *)
(* ------------------------------------------------------------------------- *)

let artifact_check_state_name = function
  | Published_artifact_check.Checked -> "CHECKED"
  | Published_artifact_check.Unchecked -> "UNCHECKED"

let artifact_check_state_typ =
  Schema.enum "ArtifactCheckState"
    ~doc:
      "Unchecking persists a new record with a new change id, so a check is \
       never deleted."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (artifact_check_state_name v) ~value:v)
         [ Published_artifact_check.Checked; Published_artifact_check.Unchecked ])

let artifact_check_typ =
  Schema.obj "ArtifactCheck"
    ~doc:
      "One workspace-wide human confirmation of one immutable report \
       revision."
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.target.Published_artifact_check.id)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.target.Published_artifact_check.revision)
      ; Schema.field "bodySha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            Agent_core_sha256.to_hex
              c.Published_artifact_check.target
                .Published_artifact_check.body_sha256)
      ; Schema.field "state"
          ~typ:(Schema.non_null artifact_check_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.state)
      ; Schema.field "changeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.change_id)
      ; Schema.field "changedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.changed_by)
      ; Schema.field "changedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Published_artifact_check.t) ->
            c.Published_artifact_check.changed_at)
      ]

let artifact_check_diagnostic_typ =
  Schema.obj "ArtifactCheckDiagnostic"
    ~doc:"A check record file the listing could not read, and why."
    ~fields:
      [ Schema.field "file"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((file, _error) : string * string) -> file)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_file, error) : string * string) -> error)
      ]

let artifact_checks_result_typ :
    (Graphql_request_context.ctx, [ `ArtifactChecksResult ]) Schema.abstract_typ =
  Schema.union "ArtifactChecksResult"

let artifact_checks_as_listing =
  Schema.add_type artifact_checks_result_typ
    (Schema.obj "ArtifactChecksListing"
       ~doc:
         "Every check record. A listing with no diagnostics is authoritative \
          for a missing record; with diagnostics it is partial."
       ~fields:
         [ Schema.field "checks"
             ~typ:
               (Schema.non_null
                  (Schema.list (Schema.non_null artifact_check_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (l : Published_artifact_check_store.listing) ->
               l.Published_artifact_check_store.checks)
         ; Schema.field "diagnostics"
             ~typ:
               (Schema.non_null
                  (Schema.list (Schema.non_null artifact_check_diagnostic_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (l : Published_artifact_check_store.listing) ->
               l.Published_artifact_check_store.diagnostics)
         ])

let artifact_checks_as_unavailable =
  Schema.add_type artifact_checks_result_typ
    (Schema.obj "ArtifactChecksUnavailable"
       ~doc:"The check store could not be listed."
       ~fields:
         [ Schema.field "detail"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (detail : string) -> detail)
         ])

(* The request store, counted. [generatedAt] is read when the answer is built. *)
type verification_summary_snapshot = {
  vs_generated_at : string;
  vs_summary : Verification_summary.t;
  vs_fd_observation : Keeper_fd_pressure.observation;
}

let verification_unreadable_request_typ =
  Schema.obj "VerificationUnreadableRequest"
    ~fields:
      [ Schema.field "path"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Verification.unreadable_request) ->
            u.Verification.unreadable_path)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Verification.unreadable_request) ->
            u.Verification.unreadable_detail)
      ]

let fd_observation_typ =
  Schema.obj "FdObservation"
    ~doc:
      "What this process has observed about file-descriptor pressure. It is a \
       record of facts and changes nothing a Keeper does."
    ~fields:
      [ Schema.field "processExhaustionTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.process_fd_exhaustion_observations_total)
      ; Schema.field "systemExhaustionTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.system_fd_exhaustion_observations_total)
      ; Schema.field "lastExhaustionAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.last_fd_exhaustion_ts)
      ; Schema.field "externalWarnTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.external_warn_total)
      ; Schema.field "externalCritTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.external_crit_total)
      ; Schema.field "lastExternalSignalAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.last_external_signal_ts)
      ; Schema.field "lastExternalSignalReason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (o : Keeper_fd_pressure.observation) ->
            o.Keeper_fd_pressure.last_external_signal_reason)
      ]

let verification_summary_snapshot_typ =
  Schema.obj "VerificationSummary"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_generated_at)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~doc:"Requests the current schema could read."
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_summary.Verification_summary.total)
      ; Schema.field "unreadable"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_unreadable_request_typ)))
          ~doc:
            "Stored files the current schema could not read. They are listed \
             beside total, so one bad file does not hide the others."
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_summary.Verification_summary.unreadable)
      ; Schema.field "fdObservation"
          ~typ:(Schema.non_null fd_observation_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : verification_summary_snapshot) ->
            s.vs_fd_observation)
      ]

let verification_summary_unavailable_typ =
  Schema.obj "VerificationSummaryUnavailable"
    ~doc:
      "The request directory itself could not be listed, so neither the total \
       nor the unreadable files are known."
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let verification_summary_result_typ :
    (Graphql_request_context.ctx, [ `VerificationSummaryResult ]) Schema.abstract_typ =
  Schema.union "VerificationSummaryResult"

let verification_summary_as_snapshot =
  Schema.add_type verification_summary_result_typ
    verification_summary_snapshot_typ

let verification_summary_as_unavailable =
  Schema.add_type verification_summary_result_typ
    verification_summary_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Verification evidence                                                     *)
(* ------------------------------------------------------------------------- *)

(* Why a submitted artifact could not be shown, closed over the store's
   reasons. The enum carries no payload (see the note on [Schema.enum] above),
   so the numbers and the text that go with a reason are fields of the item. *)
type verification_evidence_unreadable_code =
  | Evu_missing
  | Evu_not_regular_file
  | Evu_outside_worker_playground
  | Evu_invalid_utf8
  | Evu_symbolic_link
  | Evu_changed_during_read
  | Evu_read_error
  | Evu_too_large
  | Evu_storage_failed
[@@deriving enumerate]

let verification_evidence_unreadable_code_name = function
  | Evu_missing -> "MISSING"
  | Evu_not_regular_file -> "NOT_REGULAR_FILE"
  | Evu_outside_worker_playground -> "OUTSIDE_WORKER_PLAYGROUND"
  | Evu_invalid_utf8 -> "INVALID_UTF8"
  | Evu_symbolic_link -> "SYMBOLIC_LINK"
  | Evu_changed_during_read -> "CHANGED_DURING_READ"
  | Evu_read_error -> "READ_ERROR"
  | Evu_too_large -> "TOO_LARGE"
  | Evu_storage_failed -> "STORAGE_FAILED"

type verification_evidence_unreadable =
  { veu_reference : string
  ; veu_code : verification_evidence_unreadable_code
  ; veu_detail : string option  (** [READ_ERROR] and [STORAGE_FAILED]. *)
  ; veu_cap : int option  (** [TOO_LARGE]: the ceiling a text is read under. *)
  ; veu_at_least : int option  (** [TOO_LARGE]: the size the reader could name. *)
  }

let verification_evidence_unreadable_of ~reference
    (reason : Workspace_verification_store.evidence_read_failure) =
  let plain code =
    { veu_reference = reference
    ; veu_code = code
    ; veu_detail = None
    ; veu_cap = None
    ; veu_at_least = None
    }
  in
  match reason with
  | Workspace_verification_store.Evidence_missing -> plain Evu_missing
  | Evidence_not_regular_file -> plain Evu_not_regular_file
  | Evidence_outside_worker_playground -> plain Evu_outside_worker_playground
  | Evidence_invalid_utf8 -> plain Evu_invalid_utf8
  | Evidence_symbolic_link -> plain Evu_symbolic_link
  | Evidence_changed_during_read -> plain Evu_changed_during_read
  | Evidence_read_error detail ->
      { (plain Evu_read_error) with veu_detail = Some detail }
  | Too_large { cap; at_least } ->
      { (plain Evu_too_large) with
        veu_cap = Some cap
      ; veu_at_least = Some at_least
      }
  | Storage_failed detail ->
      { (plain Evu_storage_failed) with veu_detail = Some detail }

let verification_evidence_unreadable_code_typ =
  Schema.enum "VerificationEvidenceUnreadableCode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_evidence_unreadable_code_name v)
             ~value:v)
         all_of_verification_evidence_unreadable_code)

let verification_evidence_note_typ =
  Schema.obj "VerificationEvidenceNote"
    ~fields:
      [ Schema.field "content"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (content : string) -> content)
      ]

let verification_evidence_artifact_typ =
  Schema.obj "VerificationEvidenceArtifact"
    ~doc:"A text file, whole, up to the inline cap."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _content, _bytes) -> reference)
      ; Schema.field "content"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, content, _bytes) -> content)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _content, bytes) -> bytes)
      ; Schema.field "sha256"
          ~doc:"SHA-256 of the submitted text for comparison. Use content to read the text."
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, content, _bytes) -> Agent_core_sha256.hex content)
      ]

let verification_evidence_stored_body_typ =
  Schema.obj "VerificationEvidenceStoredBody"
    ~doc:
      "A text over the inline cap, stored whole in the blob store. The item \
       carries its size and content address, not the text."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _bytes, _sha256) -> reference)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, bytes, _sha256) -> bytes)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, sha256) -> sha256)
      ]

let verification_evidence_binary_typ =
  Schema.obj "VerificationEvidenceBinary"
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _bytes, _sha256, _format, _body) ->
            reference)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, bytes, _sha256, _format, _body) -> bytes)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, sha256, _format, _body) -> sha256)
      ; Schema.field "format"
          ~doc:"The file kind as submitted. A word the store does not name is kept."
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, _sha256, format, _body) -> format)
      ; Schema.field "body"
          ~doc:"The path of the filed body, when one was filed."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _bytes, _sha256, _format, body) -> body)
      ]

(* How a submission's files stand against the ones a check run saw. The enum
   carries no payload, so the files a state is about are fields beside it. *)
type verification_submitted_files_state =
  | Vsf_same_as_checked
  | Vsf_partly_checked
  | Vsf_differs_from_checked
  | Vsf_not_compared
[@@deriving enumerate]

let verification_submitted_files_state_name = function
  | Vsf_same_as_checked -> "SAME_AS_CHECKED"
  | Vsf_partly_checked -> "PARTLY_CHECKED"
  | Vsf_differs_from_checked -> "DIFFERS_FROM_CHECKED"
  | Vsf_not_compared -> "NOT_COMPARED"

let verification_submitted_files_state_of :
    Workspace_verification_store.checked_files ->
    verification_submitted_files_state = function
  | Workspace_verification_store.Same_as_checked -> Vsf_same_as_checked
  | Partly_checked _ -> Vsf_partly_checked
  | Differs_from_checked -> Vsf_differs_from_checked
  | Not_compared _ -> Vsf_not_compared

let verification_submitted_files_state_typ =
  Schema.enum "VerificationSubmittedFilesState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_submitted_files_state_name v) ~value:v)
         all_of_verification_submitted_files_state)

let verification_uncompared_file_typ =
  Schema.obj "VerificationUncomparedFile"
    ~doc:"A file that the submission names and holds no bytes for."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _reason) -> reference)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, reason) -> reason)
      ]

let verification_evidence_check_typ =
  Schema.obj "VerificationEvidenceCheck"
    ~doc:"A group check's run, copied when the work was submitted."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _run, _files) -> reference)
      ; Schema.field "run"
          ~doc:"The run's record at submission, as a JSON object."
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, run, _files) ->
            Yojson.Safe.to_string (`Assoc run))
      ; Schema.field "submittedFiles"
          ~doc:"Whether the files the run saw are submitted as it saw them."
          ~typ:(Schema.non_null verification_submitted_files_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _run, files) ->
            verification_submitted_files_state_of files)
      ; Schema.field "uncheckedFiles"
          ~doc:"[PARTLY_CHECKED]: the submitted files the run did not see."
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _run, files) ->
            match (files : Workspace_verification_store.checked_files) with
            | Workspace_verification_store.Partly_checked { unchecked } ->
              Workspace_verification_store.unchecked_files unchecked
            | Same_as_checked | Differs_from_checked | Not_compared _ -> [])
      ; Schema.field "uncomparedFile"
          ~doc:"[NOT_COMPARED]: the file that left the question open."
          ~typ:verification_uncompared_file_typ
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _run, files) ->
            match (files : Workspace_verification_store.checked_files) with
            | Workspace_verification_store.Not_compared { reference; reason } ->
                Some (reference, reason)
            | Same_as_checked | Partly_checked _ | Differs_from_checked -> None)
      ]

let verification_evidence_collaboration_typ =
  Schema.obj "VerificationEvidenceCollaboration"
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reference, _content, _sha256) -> reference)
      ; Schema.field "content"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, content, _sha256) -> content)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_reference, _content, sha256) -> sha256)
      ]

let verification_evidence_unreadable_typ =
  Schema.obj "VerificationEvidenceUnreadable"
    ~doc:"An artifact the submission named and the store could not read."
    ~fields:
      [ Schema.field "reference"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) ->
            u.veu_reference)
      ; Schema.field "code"
          ~typ:(Schema.non_null verification_evidence_unreadable_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) -> u.veu_code)
      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) ->
            u.veu_detail)
      ; Schema.field "cap"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) -> u.veu_cap)
      ; Schema.field "atLeast"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (u : verification_evidence_unreadable) ->
            u.veu_at_least)
      ]

(* An item whose reference did not parse has no reference to name; the object
   has one field because a GraphQL object cannot have none. *)
let verification_evidence_invalid_reference_typ =
  Schema.obj "VerificationEvidenceInvalidReference"
    ~fields:
      [ Schema.field "invalidReference"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let verification_evidence_item_typ :
    (Graphql_request_context.ctx, [ `VerificationEvidenceItem ]) Schema.abstract_typ =
  Schema.union "VerificationEvidenceItem"

let verification_evidence_as_note =
  Schema.add_type verification_evidence_item_typ verification_evidence_note_typ

let verification_evidence_as_artifact =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_artifact_typ

let verification_evidence_as_stored_body =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_stored_body_typ

let verification_evidence_as_binary =
  Schema.add_type verification_evidence_item_typ verification_evidence_binary_typ

let verification_evidence_as_check =
  Schema.add_type verification_evidence_item_typ verification_evidence_check_typ

let verification_evidence_as_collaboration =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_collaboration_typ

let verification_evidence_as_unreadable =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_unreadable_typ

let verification_evidence_as_invalid_reference =
  Schema.add_type verification_evidence_item_typ
    verification_evidence_invalid_reference_typ

(* Every constructor of the store's item is named, so a new kind of evidence
   has to be given a GraphQL shape here. *)
let wrap_verification_evidence_item
    (item : Workspace_verification_store.submitted_evidence_item) =
  match item with
  | Workspace_verification_store.Evidence_note content ->
      verification_evidence_as_note content
  | Evidence_artifact { reference; content; bytes } ->
      verification_evidence_as_artifact (reference, content, bytes)
  | Evidence_artifact_body { reference; blob } ->
      verification_evidence_as_stored_body
        ( reference
        , blob.Tool_output.bytes
        , Agent_core_sha256.to_hex blob.Tool_output.sha256 )
  | Evidence_artifact_binary { reference; bytes; sha256; format; body } ->
      verification_evidence_as_binary
        ( reference
        , bytes
        , Agent_core_sha256.to_hex sha256
        , Workspace_verification_store.binary_format_to_string format
        , body )
  | Evidence_collaboration { reference; content; sha256 } ->
      verification_evidence_as_collaboration
        (reference, content, Agent_core_sha256.to_hex sha256)
  | Evidence_check { reference; run; files } ->
      verification_evidence_as_check (reference, run, files)
  | Evidence_artifact_unreadable { reference; reason } ->
      verification_evidence_as_unreadable
        (verification_evidence_unreadable_of ~reference reason)
  | Evidence_invalid_reference -> verification_evidence_as_invalid_reference ()

let verification_evidence_available_typ =
  Schema.obj "VerificationEvidenceAvailable"
    ~fields:
      [ Schema.field "items"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_evidence_item_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ items -> List.map wrap_verification_evidence_item items)
      ]

let verification_evidence_unavailable_typ =
  Schema.obj "VerificationEvidenceUnavailable"
    ~doc:
      "The retained submission could not be read for this operator: it is not \
       there, belongs to another task, or its snapshot is invalid."
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let verification_evidence_access_typ :
    (Graphql_request_context.ctx, [ `VerificationEvidenceAccess ]) Schema.abstract_typ =
  Schema.union "VerificationEvidenceAccess"

let verification_evidence_as_available =
  Schema.add_type verification_evidence_access_typ
    verification_evidence_available_typ

let verification_evidence_as_unavailable =
  Schema.add_type verification_evidence_access_typ
    verification_evidence_unavailable_typ

let verification_evidence_typ =
  Schema.obj "VerificationEvidence"
    ~doc:
      "One verification request's submitted evidence, read as the operator \
       the caller is."
    ~fields:
      [ Schema.field "taskId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.task_id)
      ; Schema.field "verificationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.verification_id)
      ; Schema.field "producer"
          ~doc:"The worker that submitted the request. Null when no request was read."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.producer)
      ; Schema.io_field "authorityKind"
          ~typ:(Schema.non_null Graphql_goal_fields.completion_authority_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            Graphql_goal_fields.authority_kind_of_stored_string i.authority_kind)
      ; Schema.field "authorityActor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            i.authority_actor)
      ; Schema.field "access"
          ~typ:(Schema.non_null verification_evidence_access_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Workspace_verification_operator_evidence.inspection) ->
            match i.access with
            | Workspace_verification_store.Evidence_available { items; _ } ->
                verification_evidence_as_available items
            | Evidence_unavailable { request_id; reason } ->
                verification_evidence_as_unavailable
                  (Workspace_verification_store.evidence_access_failure_to_string
                     ~request_id reason))
      ]
