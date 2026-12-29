(** Declarative Runtime TOML parser.

    Parses runtime.toml into a self-standing {!Runtime_schema.config}:

    - [\[providers.<account>\]] — the accounts; unknown fields are rejected with
      their full TOML path
    - [\[runtime.services.<service>\]] — which accounts of a service answer, and
      the models it does not describe itself
    - [\[runtime.orders.<order>\]] — the steps that answer, in order; each step
      becomes one runtime for each of its accounts
    - [\[runtime\]] — the default order and the other places that name an order
      or a step
    - [\[exec.ssh.endpoints.*\]] — SSH remote execution endpoint registry
      (Phase 1 SSH lane, spec §4.2); exposed as
      {!Runtime_schema.config.exec_ssh_endpoints}
    - [\[\[media_readers\]\]] — strict external-reader declarations, preserved
      in source order without selecting or executing a reader; exposed as
      {!Runtime_schema.config.media_readers}

    A table another parser reads is left to it. One that nothing reads
    ({!Runtime_toml_namespace}) is refused. *)

type parse_error =
  { path : string  (** TOML path where the error occurred *)
  ; message : string
  }
[@@deriving show]

val parse_keeper_assignments :
  Otoml.t -> ((string * string) list, parse_error list) result
(** The runtime loader's projection of the explicit keeper assignments.
    Writers can compare this projection before and after a source edit. *)

type editor_transport = Runtime_protocol.editor_transport =
  | Endpoint
  | Command

type editor_semantics = Runtime_protocol.editor_semantics =
  | Http_provider
  | Official_client

type editor_credential_policy = Runtime_protocol.editor_credential_policy =
  | Credentials_optional
  | Credentials_forbidden

type editor_protocol = Runtime_protocol.editor_protocol =
  { protocol : string
  ; transport : editor_transport
  ; semantics : editor_semantics
  ; credential_policy : editor_credential_policy
  ; provider_fields : string list
  ; required_provider_fields : string list
  }

val editor_protocols : editor_protocol list
(** Backend-owned protocols that the structured runtime editor may create.
    Protocols that parse but cannot materialize as a production runtime are
    deliberately absent. *)

val parse_toml : Otoml.t -> (Runtime_schema.config, parse_error list) result
(** Interpret a parsed document without parsing source again. A non-table root
    is refused. Runtime semantic validation and environment-dependent home
    expansion are the same as {!parse_string}. *)

type unread =
  | Not_toml of parse_error
      (** What the TOML parser said. It can quote a line of the file, so it can
          hold a value nobody should see. *)
  | Refused of parse_error list
      (** What MASC refuses in a file that is TOML, at the key to repair, or why
          the file could not be opened. *)

val errors_of_unread : unread -> parse_error list

val read_text : string -> (Runtime_schema.config, unread) result
(** The settings a text states, or why they are not read. *)

val parse_string : string -> (Runtime_schema.config, parse_error list) result
(** Parse a TOML string into a Runtime config.
    Returns [Ok config] on success, [Error errors] with all
    parse errors found. *)

val parse_file : string -> (Runtime_schema.config, parse_error list) result
(** Parse a TOML file into a Runtime config. *)

val read_file : string -> (string * Runtime_schema.config, unread) result
(** {!read_text} of a file, with the text it read. *)

val parse_system_one :
  shipped:(unit -> (Otoml.t, string) result)
  -> Otoml.t
  -> (Runtime_schema.system_one, parse_error list) result
(** The [\[system_one\]] table of a runtime.toml document, read strictly: an
    unknown key, unknown job, or value of the wrong type is an error. The
    optional [routes] table selects a named order or nonempty list per job.
    The common route is exactly one of [order] or [destinations]. Order
    references are checked against the declaration list by {!parse_toml}.
    Each missing common setting is read from the same
    table of [shipped ()], the runtime.toml this masc build carries
    ({!Shipped_runtime_toml.document} when {!parse_toml} asks). [shipped] is
    not called when the table writes every key. A key neither file writes is
    an error: the code holds no value of its own. *)

val shipped_system_one : unit -> (Runtime_schema.system_one, parse_error list) result
(** What a runtime.toml without a [\[system_one\]] table means: that table of
    the runtime.toml this masc build carries. *)
