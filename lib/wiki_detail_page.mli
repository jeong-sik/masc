(** One wiki page with what the lint and the graph say about it, as the
    dashboard and the TUI read it.

    The route [GET /api/v1/wiki/:slug] and the GraphQL field [Query.wikiPage]
    answer from {!read}, so the two cannot resolve a link, an embed or a
    backlink differently. *)

type link_kind =
  | Link_page
  | Link_own_file
  | Link_external
  | Link_invalid_name
  | Link_unsupported of string  (** Which shape the first step does not read. *)

type link_view =
  { text : string
  ; kind : link_kind
  ; target : string
        (** The slug, file, URL or name; for an unsupported link, the target
            as written. *)
  ; raw : string
  ; line : int
  ; exists : bool option
        (** Whether the page file is there. [None] for a link that is not to a
            page. A name that breaks the page rule is [Some false]. *)
  }

type embed_kind =
  | Embed_media of { path : string option  (** The media file, when it is there. *) }
  | Embed_wiki
  | Embed_artifact
  | Embed_invalid of Wiki_link.embed_kind  (** What the embed meant to be. *)
  | Embed_unsupported of string  (** The scheme the wiki does not read. *)

type embed_view =
  { kind : embed_kind
  ; target : string
  ; label : string option
  ; syntax : Wiki_link.embed_syntax
  ; raw : string
  ; line : int
  ; exists : bool option
        (** [None] when the store that would answer could not be read, and for
            an unsupported scheme, which no store answers for. *)
  }

type t =
  { slug : string
  ; file : string
  ; fm : Wiki_page.frontmatter
  ; updated : string
  ; sha256 : string
  ; body : string
  ; outgoing_links : link_view list
  ; embeds : embed_view list
  ; media_refs : string list
  ; backlinks : string list  (** Pages that link or embed this one, sorted. *)
  ; sources : Wiki_sources.t
  ; findings : Wiki_lint.finding list  (** The lint findings about this page. *)
  }

type error =
  | Invalid_slug of string
  | Not_found of string
  | Unreadable of string
  | Unavailable of string  (** The log or the page directory does not read. *)

val error_message : error -> string

val read : base_path:string -> slug:string -> (t, error) result

val frontmatter_to_json : updated:string -> Wiki_page.frontmatter -> Yojson.Safe.t

val to_json : t -> Yojson.Safe.t
(** The body of [GET /api/v1/wiki/:slug]. *)
