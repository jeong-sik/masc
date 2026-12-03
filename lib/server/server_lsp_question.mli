(** [GET /api/v1/lsp/question]: the operator asks a Keeper's language server
    about a name. The question and its answer are [keeper_code_query]'s
    ({!Keeper_tool_code_query.handle_with_endpoint}): the server runs in that
    Keeper's sandbox for this one question, and nothing runs on the host
    (RFC keeper-lsp-runs-inside-the-sandbox D6).

    Query: [keeper] (required), [question], [path], [line], [symbol],
    [occurrence]. A [repo_id], or no [keeper], is refused with 400: those
    trees are the host's. A microVM guest that is not running is not started
    and the question is refused with 503. *)

val args_of : Uri.t -> (Yojson.Safe.t, string) result
(** The question in [uri]'s query as [keeper_code_query]'s arguments. [Error]
    is a [line] or [occurrence] that is not a whole number. The route reads
    the query before the Keeper and its guest, so such a request is refused
    with 400 whatever state the guest is in. *)

val answer :
  endpoint:Keeper_sandbox_remote.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  servers:Lsp_process_manager.servers ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** The question [args] ({!args_of}) asked on [endpoint], without the Gate:
    the route's [CanAdmin] has judged the operator. *)

val status_of_failure : Tool_result.tool_failure_class -> Httpun.Status.t
(** The status a failed question answers with: 503 for the sandbox or the
    server missing, 502 for a server answer that could not be read, 400 for
    the request. *)

val handle :
  Server_route.state -> string -> Httpun.Request.t -> Http_reqd.t -> unit
(** The route handler. *)
