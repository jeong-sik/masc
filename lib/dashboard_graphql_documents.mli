(** The persisted documents of the Dashboard bundle this server serves (RFC
    the-registry-knows-who-reads-each-field §3.5 「찾기」 2): the file
    {!file_name} the build puts beside the bundle's other files, read through
    {!Web_dashboard} like them.

    The file is read and checked once for each version of it. A bundle a
    launch manifest or an install receipt names is chosen at startup and
    holds one version for the life of the process. An unbound source tree is
    asked on each use whether its file changed, as its assets are, and read
    again only then. *)

val file_name : string
(** [persisted-documents.json] *)

type unavailable =
  | Unreadable of Web_dashboard.asset_load_error
      (** [Asset_not_manifested]: the bundle has no such file. *)
  | Refused of Graphql_persisted_documents.refusal
      (** The file was read and one of its entries is out of form, so none
          is used. *)

val unavailable_to_string : unavailable -> string

val current : unit -> (Graphql_persisted_documents.t, unavailable) result

type lookup_error =
  | Unknown of Graphql_persisted_documents.unknown
  | Unavailable of unavailable

val find : string -> (string, lookup_error) result
(** The text of a document id, from {!current}. *)

val lookup_error_to_string : lookup_error -> string

val log_startup : unit -> unit
(** Read the file now and write one log line: how many documents and the
    bundle hash, or why no document id will be answered. *)
