(** A Remote_ssh Keeper's GitHub MCP requests, sent from its endpoint with the
    GitHub login stored there.

    Each request runs one [sh] script on the endpoint. The script reads the
    token with [gh auth token], checks its shape, and pipes the request's curl
    config, with an [Authorization] line appended, into curl. The token never
    reaches this host and never appears in an argv. *)

type dispatch = {
  name : string;  (** The endpoint's name, for messages. *)
  run :
    deadline:Monotonic_deadline.t ->
    timeout_sec:float ->
    on_receipt:(Keeper_sandbox_remote.execution_observation -> unit) ->
    Masc_exec.Sandbox_target.runner;
      (** Runs one argv on the endpoint, as {!Keeper_sandbox_remote.runner}
          does. *)
  overhead_sec : float;
      (** What the endpoint adds to a request's payload time
          ({!Keeper_sandbox_remote.dispatch_overhead_sec}). *)
  redact : string -> string;
      (** Hides the Keeper's secrets in endpoint text before a message
          carries it. *)
}

val dispatch : Keeper_sandbox_remote.t -> redact:(string -> string) -> dispatch
(** The endpoint's own runner, overhead and name. *)

val post : ?login:string -> dispatch -> hostname:string -> deadline_s:float -> Mcp_client.post
(** Sends each request from the endpoint with the login [gh] holds there for
    [hostname]. With [login], gh must select that specific account on every
    request. An unsupported or missing selection never falls back to the
    active account. [deadline_s] bounds one MCP operation, as
    {!Mcp_client.http_post}'s does.

    A send ends [Unsendable] when the request carries its own
    [Authorization] header, when [deadline_s] cannot cover the endpoint's
    overhead, when the endpoint lacks [gh] or [curl], when its login is
    missing, expired or not token-shaped, and when the runner refuses the
    request itself. It ends [Unsent] when the deadline leaves no time to
    start, when the SSH connection never got ready, or when [gh] stops or
    runs out of time before curl starts.
    Everything after curl may have started -- a curl failure, a lost or
    oversized response, a response whose end did not arrive -- and an
    endpoint answer that cannot be read ends [Uncertain]. The response is
    collected up to {!Tool_local_runtime_http.default_json_max_response_bytes}. *)
