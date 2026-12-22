(** The Hive registry's [schemaPublish] mutation, as data (RFC
    the-registry-knows-who-reads-each-field §3.2). No I/O here.

    Read on 2026-12-21 and 2026-12-22 in [@graphql-hive/cli] 0.70.2 on npm:
    - [dist/helpers/config.js:28]: the registry endpoint
      [https://app.graphql-hive.com/graphql], the example value of
      [graphql_hive.registry_url]. The public API of the Hive docs,
      [https://api.graphql-hive.com/graphql], manages projects, tokens and
      members; it has no [schemaPublish].
    - [dist/base-command.js:125] and [dist/helpers/graphql-request.js:10]:
      [POST] with a JSON body and [Authorization: Bearer <access token>].
      The CLI accepts [application/json]; this client accepts
      [application/graphql-response+json], with which an invalid document
      gets an HTTP 400. Sent with these headers and no token on 2026-12-22,
      every type, field and input of the document below was known.
    - [dist/commands/schema/publish.js] and [dist/gql/graphql.d.ts]: the
      mutation, [SchemaPublishInput]
      ([target: {byId}], [author], [commit], [schema: {sdl}],
      [supportsRetry]) and the seven members of the result union read
      below. [dist/helpers/graphql-request.js]: the registry also reports
      a bad token as a GraphQL [errors] entry, not only as an HTTP status.
      The CLI waits 55 s for an answer under a 60 s gateway timeout; the
      example [graphql_hive.publish_timeout_seconds] follows it.

    The URL and the request timeout come from [[graphql_hive]]. *)

val max_answer_bytes : int
(** 256 KiB, the receive limit for {!Masc_http_client.request}. The answer
    names a type, two flags, a link and error messages; a longer one stops
    the publish ({!Answer_too_large}). *)

type input =
  { target : Graphql_hive_settings.Target.t
  ; sdl : string
  ; commit : string
  ; author : string
  }

val request_body : input -> string
(** The JSON body: the mutation and its [input]. Breaking changes are
    accepted: the server already runs this schema.
    [experimental_acceptBreakingChanges] is [@deprecated] in CLI 0.70.2
    ([gql/graphql.d.ts:149-152]): "Enabled by default for newly created
    projects", so a project made in stage 0 accepts them without it. The
    field is still sent for a project made before that default; the CLI
    sends it too. *)

val request_headers : token:string -> (string * string) list

(** The members of the [schemaPublish] result union. *)
type result =
  | Success of
      { initial : bool
      ; valid : bool
      ; link : string option
      }
  | Error_result of
      { valid : bool
      ; messages : string list
      ; link : string option
      }
  | Missing_service_error of string
  | Missing_url_error of string
  | Retry of string  (** the registry's publish lock is busy; [reason] *)
  | Git_hub_success of string
  | Git_hub_error of string

(** A 200 body. *)
type body =
  | Result of result
  | Graphql_errors of string list
      (** A non-empty [errors]; each entry's [message], or the entry as JSON
          when it has none. *)
  | Unknown_result of string  (** a [__typename] outside the union *)
  | Unreadable
      (** Not JSON, or [data.schemaPublish] or a member's field missing or
          of another type. *)

val read_body : string -> body

type retry_reason =
  | No_response of Masc_http_client.failure
      (** no pool on this domain, a connect failure, a timeout or a broken
          exchange *)
  | Server_error of int  (** 5xx *)
  | Rate_limited  (** 429 *)
  | Publish_busy of string  (** {!Retry} *)

(** ['rejected] is what the mutation itself answers instead of a success:
    {!result} here, a {!Graphql_hive_app_deployment.rejection} there. *)
type 'rejected stop_reason =
  | Refused_status of
      { status : int
      ; messages : string list
            (** the GraphQL [errors] messages of the body, when it has them *)
      }
      (** 401, 403, 400, 404 and every status that is not 200, 429 or 5xx *)
  | Errors_in_body of string list
  | Rejected of 'rejected
      (** here, a member of the union other than [Success], [Retry] *)
  | Unknown_typename of string
  | Unreadable_body
  | Answer_too_large of
      { status : int
      ; limit : int
      }
      (** over {!max_answer_bytes} with a 200 or a stopping status; the same
          request gets the same answer. A 429 or 5xx over it retries. *)
  | Not_sent of Masc_http_client.Pool.invalid_request
      (** the pool refused to build the request *)

type step =
  | Published of
      { initial : bool
      ; valid : bool
      ; link : string option
      }
  | Retry_after of
      { seconds : float
      ; reason : retry_reason
      }
  | Stop of result stop_reason

(** An answer that carries no 200 body. *)
type 'rejected unanswered =
  | Retry_later of
      { seconds : float
      ; reason : retry_reason
      }
  | Stopped_by of 'rejected stop_reason

val answered :
  retry_seconds:float ->
  (Masc_http_client.response, Masc_http_client.failure) Stdlib.result ->
  (string, 'rejected unanswered) Stdlib.result
(** The body of a 200, or what the transport or the status says instead.
    {!step} and the app deployment mutations read their answers through it,
    so both follow one retry rule. *)

val graphql_error_messages : Yojson.Safe.t -> string list
(** The messages of a body's [errors]; empty when it has none. *)

val step :
  retry_seconds:float ->
  (Masc_http_client.response, Masc_http_client.failure) Stdlib.result ->
  step
(** What one answer means. A 429 waits for a positive [Retry-After] in whole
    seconds; with none, [0], a negative or an HTTP-date it waits
    [retry_seconds], as every other retry does. *)

val retry_reason_to_string : retry_reason -> string
val stop_reason_to_string : result stop_reason -> string
(** For the log: at most {!max_logged_messages} GraphQL messages, each cut to
    {!max_logged_message_bytes}, then how many were left out. Every other
    text Hive wrote (a result's message, a [__typename], a busy reason) is
    cut to the same bound; so are the busy reason and the transport's
    no-response text in {!retry_reason_to_string}. *)

val max_logged_messages : int
val max_logged_message_bytes : int

val describe_stop : ('rejected -> string) -> 'rejected stop_reason -> string
(** {!stop_reason_to_string} for another mutation's rejection. *)

val cut : string -> string
(** One text Hive wrote, cut to {!max_logged_message_bytes}. *)
