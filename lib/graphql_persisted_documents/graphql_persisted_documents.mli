(** The Dashboard's persisted documents (RFC
    the-registry-knows-who-reads-each-field §3.5). No I/O here.

    The file is the one Relay's [persistConfig] writes
    ([dashboard/package.json]): one JSON object whose keys are the SHA-256 of
    each document, in lowercase hex, and whose values are the documents.

    A document id is [<app>~<version>~<hash>], the form Hive gives a persisted
    document of an app deployment: [@graphql-hive/core] 0.24.0
    [cjs/client/persisted-documents.js:13-49] ([name~version~hash], three
    parts) and [:146] (the CDN path is the id with [~] as [/]), and the
    [persistedDocumentHash] pattern of Hive's usage report JSON schema, which
    the RFC quotes (§3.5 「보내기」). The Dashboard's app is {!app_name}, its
    version the bundle hash of the file it was built with. *)

type t

type refusal =
  | Not_json of string  (** The JSON parser's message. *)
  | Not_an_object
  | Hash_out_of_form of string
      (** A key that is not 64 lowercase hex digits, cut to 64 bytes. *)
  | Duplicate_hash of Agent_core_sha256.t
  | Text_not_a_string of Agent_core_sha256.t  (** The key whose value is not a string. *)
  | Digest_mismatch of { hash : Agent_core_sha256.t; digest : Agent_core_sha256.t }
      (** The SHA-256 of the entry's text is [digest], not its key. *)

val of_file : string -> (t, refusal) result
(** All entries or none: one entry out of form refuses the whole file. *)

val refusal_to_string : refusal -> string

val bundle_hash : t -> Agent_core_sha256.t
(** The SHA-256 of the file's bytes. In lowercase hex it is the version the
    Dashboard built from the same bytes puts in its document ids. *)

val count : t -> int

val entries : t -> (Agent_core_sha256.t * string) list
(** Each hash and its text, in hash order. *)

val app_name : string
(** [masc-dashboard] *)

type unknown =
  | Id_out_of_form  (** Not three parts in the form Hive's pattern gives. *)
  | Other_app
  | Not_in_bundle

val find : t -> string -> (string, unknown) result
(** The text of a document id. The version is not compared: any bundle's
    id names a document this file holds when the hash is in it, and the
    hash is the SHA-256 of the text (RFC §3.5 「찾기」 2). *)

val unknown_to_string : unknown -> string
