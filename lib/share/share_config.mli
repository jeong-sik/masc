(** The [share] table of runtime.toml: what the operator chose to show to the
    members of an account server (RFC accounts-read-a-running-installation
    3.4). Nothing is shared until a list names it.

    {v
    [share]
    board_hearths = []   # a sub-board's slug is a hearth too
    wiki_pages = []      # slug
    artifacts = []       # artifact id
    v} *)

type t

val reserved_wiki_page : string
(** ["search"]. A page of this name cannot be chosen: the shared search route
    has its path. *)

val empty : t
(** Shares nothing. A missing table, a missing file and an empty list all give
    this. *)

val board_hearths : t -> string list
(** Trimmed and lowercased, as the Board stores a hearth, without duplicates. *)

val wiki_pages : t -> string list
(** Trimmed names that pass {!Wiki_page_name.validate_page_name}, without
    duplicates. *)

val artifacts : t -> string list
(** Artifact ids that pass {!Published_artifact.valid_id}, without duplicates. *)

val mem_hearth : t -> string -> bool
(** [mem_hearth t name] ignores case and surrounding blanks in [name]. *)

val mem_wiki_page : t -> string -> bool
(** [mem_wiki_page t slug] is [true] only for a chosen name exactly. *)

val mem_artifact : t -> string -> bool

val normalize_hearth : string -> string
(** Trimmed and lowercased, as the Board stores a hearth. *)

val equal : t -> t -> bool
(** Whether two tables choose the same names, in whatever order they are
    written. *)

val of_toml : Otoml.t -> (t, string) result
(** Reads the [share] table of a parsed runtime.toml. An unknown key, a value
    that is not an array of strings, an empty entry, a wiki slug that no page
    can have and an artifact id of the wrong shape are errors: a typo must not
    quietly share less than the operator wrote. *)

val load : base_path:string -> (t, string) result
(** {!of_toml} on the runtime.toml of [base_path]. A missing file is {!empty};
    an unreadable or unparsable one is an error. *)

val cached : base_path:string -> (t, string) result
(** {!load}, read once per process for each [base_path]. The shared routes read
    it when the first one is asked, and an edit of runtime.toml takes effect
    after a restart. A failed read is kept too. *)

val active : base_path:string -> (t, string) result option
(** What {!cached} holds for [base_path]: [None] until the first shared route
    was asked in this process. It never reads the file. *)
