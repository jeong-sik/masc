(** The Hive registry's [schemaPublish] mutation, as data (RFC
    the-registry-knows-who-reads-each-field §3.2). No I/O here.

    Read on 2026-12-21:
    - Hive Console GraphQL API, https://the-guild.dev/graphql/hive/docs/api-reference/graphql-api :
      endpoint [https://api.graphql-hive.com/graphql] (the example value of
      [graphql_hive.registry_url]), [POST] with a JSON
      body, [Authorization: Bearer <access token>], [Accept:
      application/graphql-response+json] recommended.
    - [@graphql-hive/cli] 0.70.2 on npm, [dist/commands/schema/publish.js]
      and [dist/gql/graphql.d.ts]: the mutation, [SchemaPublishInput]
      ([target: {byId}], [author], [commit], [schema: {sdl}],
      [supportsRetry]) and the seven members of the result union read
      below. [dist/helpers/graphql-request.js]: the registry also reports
      a bad token as a GraphQL [errors] entry, not only as an HTTP status.
      The CLI waits 55 s for an answer under a 60 s gateway timeout; the
      example [graphql_hive.publish_timeout_seconds] follows it.

    The URL and the request timeout come from [[graphql_hive]]. *)

type input =
  { target : Graphql_hive_settings.Target.t
  ; sdl : string
  ; commit : string
  ; author : string
  }

val request_body : input -> string
(** The JSON body: the mutation and its [input]. Breaking changes are
    accepted ([experimental_acceptBreakingChanges]): the server already runs
    this schema. *)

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
  | No_response of Masc_http_client.failure  (** network error or timeout *)
  | Server_error of int  (** 5xx *)
  | Rate_limited  (** 429 *)
  | Publish_busy of string  (** {!Retry} *)

type stop_reason =
  | Refused_status of
      { status : int
      ; messages : string list
            (** the GraphQL [errors] messages of the body, when it has them *)
      }
      (** 401, 403, 400, 404 and every status that is not 200, 429 or 5xx *)
  | Errors_in_body of string list
  | Rejected of result  (** a member of the union other than [Success], [Retry] *)
  | Unknown_typename of string
  | Unreadable_body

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
  | Stop of stop_reason

val step :
  retry_seconds:float ->
  (Masc_http_client.response, Masc_http_client.failure) Stdlib.result ->
  step
(** What one answer means. A 429 waits for its [Retry-After] in whole
    seconds, or [retry_seconds] without one; every other retry waits
    [retry_seconds]. *)

val retry_reason_to_string : retry_reason -> string
val stop_reason_to_string : stop_reason -> string
