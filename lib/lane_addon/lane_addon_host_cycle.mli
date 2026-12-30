(** Answers the requests a worker lists for its host: records, web search, exact calls, and questions to the operator. *)

val register_exact_runner : Lane_addon_exact.runner -> unit
(** Server-owned runner for packages' exact-output requests, registered before
    configuration maintenance. Without it a declared installation's exact
    request ends its host request cycle with [no_exact_runner]. Retirement
    cancels its current exact call independently of worker cleanup; a pending
    provider outcome is not replayed and no later request is dispatched. *)

val register_web_search_runner :
  (access:Lane_addon_sources.access -> query:string -> limit:int option ->
   (Lane_addon_search_result.result, string) result) -> unit
(** Server-owned secret-free web-search runner for packages' [web_search]
    requests, registered before configuration maintenance. The runner wraps
    the host tool's provider chain — credentials, cache identity and rate
    limit stay host-side; the envelope the port carries has no secret.
    [access] is the installation's source, which decides whether the keys
    of the host are sent.
    Without it a declared installation's web-search request ends its cycle
    with [no_web_search_runner]. *)

val register_github_reader : Lane_addon_records.github -> unit
(** Server-owned GitHub access for [github_pulls] record grants, registered
    before configuration maintenance. Until then such a read waits as
    [source_unavailable]. *)

val answer_installation_question :
  config:Workspace.config -> declaration_id:string -> ask_id:string ->
  submissions:(string * Keeper_ask.response) list -> responder:Keeper_ask.responder ->
  (Lane_addon_asks.ask * Keeper_ask.answer list, Lane_addon_asks.answer_failure) result
(** Records the operator's answer to an installation's question (RFC
    operator-quiz §4.6) and, when it is recorded, starts a host request cycle
    of the installation's live instance. A worker that is down receives the
    answer when it lists the question again.

    Returns the question with its answer. When the question was asked for a
    Keeper ({!Lane_addon_asks.asked_for}), telling that Keeper is the caller's
    next step and not a part of the record: this function does not do it, and
    a second answer never gets here. *)

type study_address = string * Lane_addon_presentation.study
type question_target =
  | Study of study_address
  | Study_waiting
  | Study_disabled
  | Package of { addon_id : string; answer_instance_id : string option }
type question_group = {
  declaration_id : string;
  rows : Lane_addon_asks.row list;
  target : question_target option;
}
(** A declared study can still take answers while its worker is down.
    Only an operator can see the study screen, and only one ready worker
    can supply an address for its results. For other packages the
    operator sees the instance id after the worker first publishes. *)

val installation_questions :
  config:Workspace.config -> reader:Lane_addon_visibility.reader -> (question_group list, string) result
(** The operator can inspect every log and resolve study addresses. Other
    readers must be able to read both the current declaration and the
    question's original audience. *)

type study_status =
  | Installation of study_address option
  | Missing_question
  | Open_question
  | Withdrawn_question
  | Answered_question of study_address option

val installation_study :
  config:Workspace.config -> access:Lane_addon_sources.access -> declaration_id:string ->
  ask_id:string option -> (study_status, string) result
(** Without a question, consult only the current configured workers.
    With one, read just that installation's log. Only an answered question
    can lead to a study address. Non-operators get [Missing_question]. *)

val host_issue_to_json : Lane_addon_instance.host_issue -> Yojson.Safe.t
(** The [issue] of an instance's [host_requests] in the inspect payload. *)

val web_search_runner :
  (access:Lane_addon_sources.access -> query:string -> limit:int option -> (Lane_addon_search_result.result, string) result) option ref

val host_status_json : Lane_addon_instance.entry -> Yojson.Safe.t
(** An installation with host requests has no complete list until its first
    successful walk. A wait's optional [model] describes just the resolution
    and HTTP observation of that attempt. Inspect never reruns it. *)

val run_host_cycle :
  Lane_addon_instance.manager -> Lane_addon_instance.entry -> Lane_addon_instance.host_port ->
  unit
