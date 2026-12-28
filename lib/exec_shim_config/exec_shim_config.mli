(** The config file of [masc-exec-shim]: its grammar and what it refuses.

    Two programs read it. The shim reads its machine's file for every request.
    The server reads a machine's file before it gives that machine a new shim,
    because a shim that refuses its config runs no command there.

    The file has one [key=value] per line. {!Exec_shim.parse_config} describes
    the keys and every refusal. *)

val default_base_path : string
(** [= "/usr/local/bin:/usr/bin:/bin"]: the payload's [PATH] unless [path=]
    names one. *)

val default_payload_path : string list
(** {!default_base_path} split on [:]. *)

val system_read_roots : string list
(** What the Effect box opens read-only on every machine. No declared root and
    no [remote_root] may overlap one, and a [path] entry has to lie in one of
    them or in [read_roots]. *)

type t =
  { remote_root : string
  ; env_allowlist : string list
  ; payload_path : string list  (** [path=] entries, or {!default_payload_path} *)
  ; env_file : string option
  ; scratch_root : string
        (** [scratch_root=], or {!Exec_ssh_protocol.default_scratch_root} *)
  ; read_roots : string list
  ; write_roots : string list
  }

val parse : string -> (t, string) result
(** The file's text, or what is wrong with it. The reason names a key, a line
    or an entry's number, never text from the file. *)

val render : t -> string
(** The file that {!parse} reads back as this config, unless the config breaks
    one of its rules. *)

(** {1 Paths as they are spelled}

    Neither function looks at the filesystem. *)

val is_beneath : ancestor:string -> path:string -> bool
(** [path] is [ancestor] or lies under it. Both must already be normal
    absolute paths. *)

val beneath_any : string list -> string -> bool
(** [beneath_any ancestors path]: whether [path] is one of [ancestors] or lies
    under one, after [.], [..] and repeated slashes are folded on both sides. *)
