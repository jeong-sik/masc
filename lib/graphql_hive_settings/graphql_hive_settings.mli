(** The [graphql_hive] table of runtime.toml (RFC
    the-registry-knows-who-reads-each-field §3.1).

    {v
    [graphql_hive]
    target = "<target UUID>"
    registry_url = "https://api.graphql-hive.com/graphql"
    publish_retry_seconds = 300
    publish_timeout_seconds = 55
    usage_url = "https://app.graphql-hive.com/usage"
    usage_interval_seconds = 60
    usage_buffer_records = 50000
    usage_buffer_bytes = 67108864
    usage_client_max_bytes = 256
    usage_timeout_seconds = 10
    cdn_timeout_seconds = 5
    cdn_found_entries = 256
    cdn_missing_entries = 1024
    v}

    No key has a default; the numbers above are examples. The server reads
    the table once when it starts, so a change takes a restart.
    - No table: Hive is off ({!Absent}).
    - A table whose [target] is missing or is not a UUID: every feature is off
      ({!Refused}).
    - A feature key that is missing or is not a positive integer (or, for a
      URL key, not an https URL, or an http URL to a loopback host): that feature alone is
      off, and its state names the key.

    The tokens and the CDN key are not here. They are records of the install
    store ([Install_secret_store]). *)

val table : string
(** ["graphql_hive"], from {!Runtime_toml_namespace}. *)

module Target : sig
  type t = private string

  val parse : string -> t option
  (** Hex digits in the 8-4-4-4-12 groups of a UUID, either case. Hive puts
      the value into CDN addresses as it is, so the [<org>/<project>/<target>]
      form that the CLI also takes is refused. *)

  val to_string : t -> string
end

module Http_url : sig
  type t = private string

  val parse : string -> t option
  (** An [https] URL with a host, or an [http] URL whose host is loopback
      ([localhost], [127.0.0.0/8], [::1]): the token rides in a header. *)

  val to_string : t -> string
end

type key =
  | Registry_url
  | Publish_retry_seconds
  | Publish_timeout_seconds
  | Usage_url
  | Usage_interval_seconds
  | Usage_buffer_records
  | Usage_buffer_bytes
  | Usage_client_max_bytes
  | Usage_timeout_seconds
  | Cdn_timeout_seconds
  | Cdn_found_entries
  | Cdn_missing_entries

val key_name : key -> string
(** The key as runtime.toml spells it inside the table. *)

type problem =
  | Missing
  | Not_positive_integer  (** zero, negative, or not a TOML integer *)
  | Not_http_url
      (** not a string, or neither an https URL with a host nor an http URL
          to a loopback host *)

type key_problem =
  { key : key
  ; problem : problem
  }

type 'a feature =
  | On of 'a
  | Off of key_problem * key_problem list
      (** The first refused key of the feature and the others, in the order
          of {!key}. *)

(** Layer 1 and the layer 4 upload: where the registry answers, how often to
    retry and to look at the [hive_registry] record again, and how long one
    request may take. *)
type publish =
  { registry_url : Http_url.t
  ; retry_seconds : int
  ; timeout_seconds : int
  }

(** Layer 3: usage reports. The report goes to [usage_url] with the target
    appended as one more path segment. *)
type usage =
  { usage_url : Http_url.t
  ; interval_seconds : int
  ; buffer_records : int
  ; buffer_bytes : int
      (** The most bytes of text the usage buffer holds. A request counts the
          length of its document, operation name and set variable names, and
          of its client name and version; once it is made into a record, the
          size of its operation and map entry. Records that share an entry
          each count it. *)
  ; client_max_bytes : int
      (** The longest client name, and the longest client version, a record
          keeps; a longer one leaves the record without a client. *)
  ; send_timeout_seconds : int
  }

(** Layer 4: finding a persisted document on the CDN. *)
type cdn_lookup =
  { fetch_timeout_seconds : int
  ; found_entries : int
  ; missing_entries : int
  }

type configured =
  { target : Target.t
  ; publish : publish feature
  ; usage : usage feature
  ; cdn_lookup : cdn_lookup feature
  ; ignored_keys : string list
        (** Keys of the table that are none of the above, in file order. They
            change nothing; a misspelt feature key also shows as that
            feature's [Missing] key. *)
  }

type refusal =
  | Not_a_table
  | Target_missing
  | Target_not_uuid  (** not a string, or a string that is not a UUID *)
  | Unreadable of string
      (** runtime.toml did not read or parse; the reason. *)

type t =
  | Absent
  | Refused of refusal
  | Configured of configured

val of_toml : Otoml.t -> t
(** Reads the [graphql_hive] table of a parsed runtime.toml. Total: every
    input is one of the states above. *)

val of_text : string -> t
(** {!of_toml} of runtime.toml's text; text that does not parse is
    [Refused (Unreadable _)]. *)

val problems : t -> string list
(** One line per refusal, naming the key, for the log and the Hive status.
    [[]] for {!Absent} and for a table with every feature on and no ignored
    key. *)

val install : t -> unit
(** Stores what the server read at start. *)

val current : unit -> t option
(** What {!install} stored last; [None] until the server has read
    runtime.toml at start. *)
