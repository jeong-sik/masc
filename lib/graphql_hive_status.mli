(** [Query.graphqlHiveStatus] (RFC the-registry-knows-who-reads-each-field
    §5 stages 1c and 3b): the operator's read of the [[graphql_hive]]
    settings, of layer 1, the schema publish, and of layer 3, the usage
    report. Every state is a closed enum or a union member, as the OCaml
    variants are. No token is in it. Each member names its reason field
    apart ([offReason], [retryReason], [stopReason]): one selection over the
    union may not give one key two enum types. *)

type off_reason =
  | Settings_off  (** Hive absent or refused, or a publish key is off *)
  | No_stamped_commit
  | Not_started  (** the engine is not ready, or the first try has not run *)

type publish =
  | Off of off_reason
  | Status of Graphql_hive_publisher.status
  | Ended of Graphql_hive_fiber.ended  (** the publish fiber died *)

type usage_off_reason =
  | Usage_settings_off  (** Hive absent or refused, or a layer 3 key is off *)
  | Usage_not_started  (** the engine is not ready yet *)

type usage =
  | Usage_off of usage_off_reason
  | Usage_token_unread of string
      (** the [hive_usage] record did not read at start, so no buffer *)
  | Usage_running of Graphql_hive_usage_reporter.status
  | Usage_ended of Graphql_hive_fiber.ended  (** the sending fiber died *)

type snapshot =
  { settings : Graphql_hive_settings.t option  (** [None]: not read yet *)
  ; publish : publish
  ; deployment : Graphql_hive_app_deployer.status option
        (** layer 4's upload; [None] while layer 1, which it waits for, has
            not published, and until the first attempt ends *)
  ; usage : usage
  }

val publish_of :
  Graphql_hive_settings.t option -> Graphql_hive_publisher.running -> publish
(** Settings decide first: a publish that is off by settings is [Settings_off]
    whatever the server installed. *)

val deployment_of :
  publish ->
  (unit -> Graphql_hive_app_deployer.status option) ->
  Graphql_hive_app_deployer.status option
(** Reads the upload only once the schema is published or was already. *)

val usage_of :
  Graphql_hive_settings.t option -> Graphql_hive_usage_reporter.running -> usage
(** Settings decide first, as for {!publish_of}. *)

val snapshot : unit -> snapshot
(** The installed settings and the publisher's and the usage buffer's
    status, read once. *)

val status_type : unit -> ('ctx, snapshot option) Gql_field_error.Schema.typ
