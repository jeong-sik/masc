(** 1Password references in Keeper secret scopes (RFC
    a-secret-goes-only-where-its-reader-is, layer 2).

    A scope's [refs.toml] names env values by reference:
    {v
    [env]
    TEST_ACCOUNT_PASSWORD = "op://masc/test-account/password"
    v}
    The server reads each reference with [op read] at fixed times only and
    keeps the value in memory. It never writes the value under [.masc]. *)

module One_password_ref : sig
  type t = private string

  val parse : string -> (t, string) result
  (** [op://vault/item/field] or [op://vault/item/section/field], each part
      letters, digits, ['-'], ['_'], ['.'] or spaces, with an optional
      [?key=value] query such as [?attribute=otp]. Anything else is an
      [Error] that never repeats the text: an operator may have pasted the
      secret itself where its reference belongs. *)

  val to_string : t -> string
  val equal : t -> t -> bool
end

val refs_file_name : string

val parse_refs_table :
  table:string -> file:string -> string -> ((string * One_password_ref.t) list, string) result
(** The [[table]] of a references file, in file order; [file] names it in an
    [Error]. Another table or a value that is not a reference is an [Error]
    that names the key, never the value. The caller checks the names. *)

val parse_refs_file : string -> ((string * One_password_ref.t) list, string) result
(** {!parse_refs_table} of the [[env]] table of a scope's [refs.toml]. *)

type lookup =
  | Value of string
  | Not_read
      (** Never read since the server started, or read under another
          reference than the scope names now. *)
  | Read_failed of string  (** The reason, from [op] or from its settings. *)

val lookup : root:string -> name:string -> One_password_ref.t -> lookup
(** What the last read of [name] in the scope at [root] found. Never runs
    [op]. *)

val values_under : roots:string list -> string list
(** Every value read for the scopes at [roots], for redaction. *)

val generation : unit -> int
(** Changes whenever a read stores a result, so a cache of {!values_under}
    knows to build again. *)

type read_summary =
  { read : int
  ; failed : int
  ; skipped_in_flight : int  (** Another read of the same name was running. *)
  }

val empty_summary : read_summary

val read_scopes :
  base_path:string ->
  secrets_dir:string ->
  on_read:(unit -> unit) ->
  (string * (string * One_password_ref.t) list) list ->
  read_summary
(** Read every reference of each [(root, refs)] once with
    [op read --no-newline], one read at a time per name. [op] gets
    [OP_SERVICE_ACCOUNT_TOKEN] from the token file runtime.toml names, and
    HOME; nothing else from the server's environment. When no scope holds a
    reference it reads neither the token nor runs [op]. A missing setting, a
    token file under the config root or [secrets_dir] (both read by Keeper
    sandboxes), or a failed [op]
    stores [Read_failed] for each reference it covers. [on_read] runs after
    each reference, so a caller under a progress watchdog can report that it
    is not stuck. The token file must be absolute, owned by the server's user in a
    folder only that user can write, readable by its owner alone, and [op]
    must be an absolute path. *)
