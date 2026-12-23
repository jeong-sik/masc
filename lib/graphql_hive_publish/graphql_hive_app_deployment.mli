(** The Hive registry's app deployment mutations, as data (RFC
    the-registry-knows-who-reads-each-field §3.5 「올리기」). No I/O here.

    Read on 2026-12-22 in the server's public source
    ([graphql-hive/console], [packages/services/api/src/modules/
    app-deployments]), and the document below was validated by the live
    registry without a token the same day:
    - [createAppDeployment] of a name and version that exist answers [ok]
      with the existing deployment, whose [status] tells what is left to do
      ([providers/app-deployments.ts], the unique constraint branch).
    - [addDocumentsToAppDeployment] takes at most 100 documents a request
      ([module.graphql.ts]) and refuses an activated deployment. Hive parses
      each document and validates it against the target's latest valid schema.
    - [activateAppDeployment] of an active deployment answers [ok]; of a
      retired one, an error.

    CLI 0.70.2 sends [addPreprocessedDocumentsToAppDeployment], where the
    client validates and hashes instead of Hive. *)

type deployment =
  { target : Graphql_hive_settings.Target.t
  ; app_name : string
  ; app_version : string
  }

type document =
  { hash : string
  ; body : string
  }

val max_documents_per_request : int

val create_body : deployment -> string
val add_documents_body : deployment -> document list -> string
val activate_body : deployment -> string

(** Hive's [AppDeploymentStatus]. *)
type state =
  | Pending
  | Active
  | Retired

(** The mutation's [error]: its message, then what its details name. *)
type rejection =
  { message : string
  ; details : string list
  }

type answer = (Masc_http_client.response, Masc_http_client.failure) result
type unanswered = rejection Graphql_hive_schema_publish.unanswered

val read_created : retry_seconds:float -> answer -> (state, unanswered) result

val read_added :
  retry_seconds:float -> documents:document list -> answer -> (unit, unanswered) result
(** [documents] is the request's list: Hive names a refused document by its
    index there, and the rejection names its hash. *)

val read_activated : retry_seconds:float -> answer -> (unit, unanswered) result

val stop_reason_to_string : rejection Graphql_hive_schema_publish.stop_reason -> string
(** Bounded as {!Graphql_hive_schema_publish.stop_reason_to_string}. *)
