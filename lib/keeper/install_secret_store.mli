(** The install store (RFC a-secret-goes-only-where-its-reader-is, layer 3):
    secret values the server itself reads for this installation, one record
    each. Keepers never get them.

    {b Place.} [<base-path>/.masc/install-secrets/]. It follows the rule of
    RFC §3 for every place that holds a secret:
    - outside the config root ([<base-path>/.masc/config]), which Docker and
      microVM Keepers mount read-only;
    - outside [<base-path>/.masc/secrets/], whose files are projected into
      Docker Keepers;
    - outside shell startup files;
    - outside every host path a Docker or microVM Keeper mounts with [-v]
      (the playground under [.masc/playground/], the config root, the
      board/task/goal stores, the GitHub identity and [.masc/microvm/]).

    {b A record} is one of two sources, never both:
    - [Local]: the file [<place>/<record>] holding the value. It must be a
      regular file with one link, owned by the server's user, readable by its
      owner alone (chmod 600), in folders that only that user can write. One
      final newline is not part of the value.
    - [One_password]: a reference in [<place>/refs.toml]
      {v
      [records]
      hive_registry = "op://masc/hive/registry-token"
      v}
      The server reads each reference with [op read] when it starts
      ({!read_refs_at_start}) and keeps the value in memory, as a Keeper
      scope's references are read ({!Keeper_secret_ref}). A changed value in
      1Password is read at the next start.

    {b A value} is visible ASCII, ['!'] through ['~'], because it goes into
    an HTTP header. A space, a line break, a control character or a byte past
    ASCII refuses the record. No refusal repeats the value.

    No environment variable is read. *)

type record =
  | Hive_registry  (** Hive token: publish schema, app deployments *)
  | Hive_usage  (** Hive token: report usage *)
  | Hive_cdn  (** Hive CDN access key of the target *)

val all_records : record list

val record_name : record -> string
(** The record's file name and its key in [refs.toml]. *)

val dirname : string
(** ["install-secrets"]. *)

val place : base_path:string -> string
(** [<base-path>/.masc/install-secrets]. *)

val record_path : base_path:string -> record -> string
(** Where a [Local] record lives. *)

val refs_table : string
(** ["records"], the one table of the store's [refs.toml]. *)

type source =
  | Local of Fs_compat.owned_regular_file_snapshot
      (** The file as it was read; a later read with another snapshot means
          the operator changed the file. *)
  | One_password of Keeper_secret_ref.One_password_ref.t

type read =
  | Value of
      { value : string
      ; source : source
      }
  | Not_configured of
      { record : record
      ; place : string
      }
      (** No file and no reference, or an empty value. *)
  | Read_failed of
      { record : record
      ; place : string
      ; reason : string
      }
      (** The file or [refs.toml] could not be read or is refused, the record
          is both a file and a reference, its reference was not read or
          failed, or its value is not visible ASCII. [reason] names the file
          or the reference, never the value. *)

val read : base_path:string -> record -> read
(** The record now. A [Local] record is read from disk on each call. A
    [One_password] record answers what the read at start found and never
    runs [op]. *)

val read_refs_at_start :
  base_path:string ->
  on_read:(unit -> unit) ->
  (Keeper_secret_ref.read_summary, string) result
(** Reads every reference of [refs.toml] once with [op read], as
    {!Keeper_secret_ref.read_scopes} does for Keeper scopes. The server calls
    it when it starts. A record that also has a file is not read: {!read}
    refuses it whatever op answers. [Error] when [refs.toml] does not load;
    then no record with a reference reads. *)

val redaction_files : base_path:string -> string list
(** The [Local] record files, for the output redaction of every Keeper. The
    values read for references are kept by {!Keeper_secret_ref} under the
    root {!place}, so redaction asks [values_under] for that root too. *)
