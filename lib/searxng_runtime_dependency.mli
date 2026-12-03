(** The SearXNG [masc prerequisite-actions searxng] starts, looked at where
    the workspace's [web_search.searxng_url] says it answers. Availability says
    that address answers a JSON search; it is distinct from a search finding
    anything. With the key unset there is no address, and nothing is asked. *)

type endpoint =
  | Answers
      (** [GET /search?q=...&format=json] answered 200 with a SearXNG search
          envelope: a JSON object carrying [results], [query] and
          [unresponsive_engines]. The list may be empty, and engines may be
          listed unresponsive: engines that fail make a search find nothing
          without making the endpoint unavailable. A body with none of that
          shape is another program answering on the same address. *)
  | Refuses_json
      (** The endpoint answered and does not serve SearXNG JSON: a 403 (the
          format is not enabled in settings.yml) or a body without the
          search envelope. masc asks for JSON, so this instance is of no
          use to it. *)
  | Unreachable  (** Nothing answered, or the answer was not HTTP 200. *)

type probe = { url : string; endpoint : endpoint }
(** The address [web_search.searxng_url] names, and what answered a JSON
    search there. *)

type check = {
  docker : bool;  (** [docker info] succeeded: the engine is up. *)
  container : Sandbox_prerequisites.searxng_container;
      (** What [docker inspect] says about the named container and its
          binding. [Searxng_absent] when Docker is down: it cannot be asked. *)
  probe : probe option;
      (** [None] when [web_search.searxng_url] is not set: there is no
          address to ask. *)
}

val probe_max_response_bytes : int
(** Response cap for one endpoint look: 256 KiB, against a measured full
    first page of about 18 KiB (2026-10-17, 21 results). A squatter
    answering megabytes on the probed address must not fill memory per
    look. *)

val container :
  ?run:(string list -> (string, unit) result) ->
  unit ->
  Sandbox_prerequisites.searxng_container
(** What Docker says about the named container, [Searxng_absent] when Docker
    does not answer. Cheaper than {!observe}: no HTTP. *)

val check_connection :
  ?get:(string -> (int option * string, string) result) ->
  url:string option ->
  unit ->
  Yojson.Safe.t
(** [{schema = "masc.searxng_connection.v1", url, endpoint}]. Runs the same
    bounded HTTP search as {!observe} without Docker inspection. Uses the
    web search parser to report ["answers"], ["engines_unavailable"],
    ["refuses_json"], or ["unreachable"]. [url] and [endpoint] are both null
    when unset. *)

val observe :
  ?run:(string list -> (string, unit) result) ->
  ?get:(string -> (int option * string, string) result) ->
  url:string option ->
  unit ->
  check
(** One look. [run] captures a command's standard output and is [Error ()] for
    a command that did not exit 0 or did not start; [get] is an HTTP GET with
    the status. Both default to the real ones, so a test answers them. [url]
    is the workspace's [web_search.searxng_url]; with [None], no HTTP request
    is made. The endpoint is probed whether or not Docker answers: an instance
    run some other way counts. Each look costs one real upstream search
    against the endpoint, capped at {!probe_max_response_bytes} bytes; a
    catalog print pays it once and a post-start receipt pays it per look. *)

val available : check -> bool
(** The probe found [Answers]. Without an address, never. *)

val wait_until_available :
  ?attempts:int ->
  ?pause_sec:float ->
  ?sleep:(float -> unit) ->
  ?run:(string list -> (string, unit) result) ->
  ?get:(string -> (int option * string, string) result) ->
  url:string option ->
  unit ->
  check
(** {!observe} until the endpoint answers or [attempts] looks were made,
    sleeping [pause_sec] between them. A container that was just started takes
    a few seconds to listen, and a receipt that looked once would call a
    working start a failure. Returns the last look. Without an address there
    is nothing to wait for, so it looks once. *)

val to_json : check -> Yojson.Safe.t
(** [{schema = "masc.searxng_readiness.v2", status, docker, container,
    docker_status, container_binding_issue, setting, url, endpoint}].
    [status] is ["ready"] or
    ["unavailable"]. [container] is one of ["absent"], ["stopped"],
    ["running"], ["paused"], ["restarting"] and ["unusable"]; [docker_status]
    describes ["unusable"] and is null otherwise. [container_binding_issue]
    describes any conflict between an existing Docker binding and the local
    configured URL, and is null otherwise. [setting] names the key the
    address is read from, [web_search.searxng_url]. [url] and [endpoint] are
    null together, when that key is not set. *)
