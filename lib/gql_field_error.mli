(** Typed GraphQL field errors and the synchronous MASC GraphQL schema module.

    Every GraphQL resolver in MASC uses {!Schema}, instantiated once via
    {!Graphql_schema.Make} with {!t} as its [field_error]. Caller authorization
    denials return {!Forbidden}, which serializes with
    [extensions = { "code": "FORBIDDEN" }] while preserving the exact error
    message text. A runtime failure reading the Keeper roster emits
    [extensions.code = "KEEPER_ROSTER_UNAVAILABLE"]. Other resolver failures
    return {!Failed}, which emits no [extensions] object.

    See [docs/rfc/RFC-graphql-denial-has-a-code.md]. *)

type t =
  | Forbidden of string
      (** The caller's role, capability set, principal class, or per-Keeper
          read/ownership check rejected the field. *)
  | Keeper_roster_unavailable of string
      (** [Query.keepers], [Query.node] on a Keeper id, or an edge to a Keeper
          could not read the Keeper census. Only the typed runtime failure of the roster tool
          produces this code. *)
  | Unavailable of string
      (** A backing store or discovery scan is temporarily unavailable.
          Serializes with [extensions = { "code": "UNAVAILABLE" }] and must
          carry a generic message that leaks no paths, Keeper names, or counts. *)
  | Failed of string
      (** Server misconfiguration, input validation, query budget, or backing
          store/I/O failure. *)

val forbidden : string -> t
val unavailable : string -> t
val failed : string -> t

val message_of_field_error : t -> string
val extensions_of_field_error : t -> (string * Yojson.Basic.t) list option

module Schema : sig
  include
    Graphql_intf.Schema
      with type 'a Io.t = 'a
       and type 'a Io.Stream.t = 'a Seq.t
       and type field_error = t
end
