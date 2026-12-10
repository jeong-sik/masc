(** Every page of the wiki, read from disk and parsed.

    The dashboard routes under [/api/v1/wiki] and the GraphQL wiki fields read
    the pages through {!load}, so a page that does not parse is reported the
    same way by all of them: as an {!unreadable_page} with its reason, never
    dropped. *)

val read_file_safe : string -> (string, string) result
(** Reads one wiki file. An I/O failure comes back as the operating system's
    own message. A cancelled fiber is not caught. *)

type readable_page =
  { slug : string
  ; file : string
  ; sha256 : string
  ; fm : Wiki_page.frontmatter
  ; updated : string
  ; body : string
  ; links : Wiki_link.link list
  ; embeds : Wiki_link.embed list
  ; sources : Wiki_sources.t
  }

type unreadable_page =
  { file : string
  ; reason : string
  }

type loaded_page =
  | Loaded_readable of readable_page
  | Loaded_unreadable of unreadable_page

val load : base_path:string -> (loaded_page list, string) result
(** Reads and parses every page file under the wiki root. [Error] when the
    directory itself cannot be listed. *)
