(** Server_routes_http_routes_verification — HTTP routes for Task verification.

    - [GET /api/v1/verification/evidence] — token-bound CanAdmin evidence for
      an exact Task and verification submission, including historical requests.
    - [POST /api/v1/verification/verdict] — token-bound CanAdmin verdict.

    Keeper task actions do not expose the evidence or verdict routes. *)

type operator_verdict_request =
  { task_id : string
  ; verification_id : string
      (** The submission whose evidence the operator read. A verdict naming
          a submission that is no longer awaiting one is refused with 409. *)
  ; verdict : Masc_domain.completion_verdict
  ; notes : string
  }

(** [POST /api/v1/tasks/:id/link-goal] failures. Validation and workspace
    precondition errors map to 400/409; assignment failures preserve the typed
    {!Task.Goal_assignment.set_task_goal_error} classification (404 for unknown
    task/goal, 409 for closed goal / finished task / already assigned, 503 for
    unavailable stores). *)
type link_task_goal_error =
  | Link_invalid_request of string
  | Link_workspace_conflict of string
  | Link_assignment_error of Task.Goal_assignment.set_task_goal_error

val parse_link_task_goal_path : string -> string option
(** Extract the URL-decoded task id from ["/api/v1/tasks/<task_id>/link-goal"].
    Returns [None] for non-matching paths, blank ids, or nested slashes. *)

val commit_link_task_goal_json :
  config:Workspace.config ->
  operator_id:string ->
  task_id:string ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, link_task_goal_error) result
(** Validate and commit a task-to-goal link. Requires both [goal_id] and an
    [expected_workspace] precondition object matching [config] (consistent with
    sibling operator mutation endpoints). *)

val commit_link_task_goal_body :
  config:Workspace.config ->
  operator_id:string ->
  task_id:string ->
  string ->
  (Yojson.Safe.t, link_task_goal_error) result

val link_task_goal_response :
  (Yojson.Safe.t, link_task_goal_error) result -> Httpun.Status.t * Yojson.Safe.t

val add_routes :
  Http_server_eio.Router.t -> Http_server_eio.Router.t

module For_testing : sig
  (** The route authenticates CanAdmin before calling this shared parser/commit.
      Body actor overrides and missing workspace preconditions are refused.
      A successful commit returns the same receipt the HTTP handler sends. *)
  val commit_operator_cancel_json :
    config:Workspace.config -> operator_id:string -> Yojson.Safe.t ->
    (Yojson.Safe.t, Masc_domain.masc_error) result

  (** Applies the optional workspace precondition before committing. The
      receipt identifies the matched workspace when the client specified it. *)
  val commit_operator_verdict_json :
    config:Workspace.config -> operator_id:string -> Yojson.Safe.t ->
    Httpun.Status.t * Yojson.Safe.t

  val parse_operator_verdict_json :
    Yojson.Safe.t -> (operator_verdict_request, string) result

  val operator_evidence_json :
    config:Workspace.config ->
    operator_id:string ->
    task_id:string ->
    verification_id:string ->
    (Yojson.Safe.t, string) result

  val commit_operator_verdict :
    config:Workspace.config ->
    operator_id:string ->
    operator_verdict_request ->
    (Yojson.Safe.t, Masc_domain.masc_error) result
end
