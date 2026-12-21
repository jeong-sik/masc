module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  }

type wiki_page_value =
  | Wiki_page_summary of Wiki_index_page.page_row
  | Wiki_page_detail of Wiki_detail_page.t

type wiki_page_view =
  { wiki_base_path : string
  ; wiki_value : wiki_page_value
  }


let wiki_page_error = function
  | Wiki_detail_page.Unavailable detail ->
    Gql_field_error.Failed ("wiki page unavailable: " ^ detail)
  | ( Wiki_detail_page.Invalid_slug _
    | Wiki_detail_page.Not_found _
    | Wiki_detail_page.Unreadable _ ) as refused ->
    Gql_field_error.Failed (Wiki_detail_page.error_message refused)


let load_wiki_page_node ~base_path slug =
  match
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_api.node.wiki_page_lookup" (fun () ->
        Wiki_detail_page.read ~base_path ~slug)
  with
  | Ok page ->
      Graphql_node_ref.Found
        { wiki_base_path = base_path
        ; wiki_value = Wiki_page_detail page
        }
  | Error (Wiki_detail_page.Invalid_slug _ | Wiki_detail_page.Not_found _) ->
      Graphql_node_ref.Hidden
  | Error
      ((Wiki_detail_page.Unreadable _ | Wiki_detail_page.Unavailable _) as
       refused) ->
      Graphql_node_ref.Failed
        (Gql_field_error.message_of_field_error (wiki_page_error refused))

let map_connection_nodes (f : 'a -> 'b)
    (conn : 'a Graphql_relay_connection.connection) :
    'b Graphql_relay_connection.connection =
  {
    conn with
    edges =
      List.map
        (fun (e : 'a Graphql_relay_connection.edge) ->
          { Graphql_relay_connection.node = f e.node; cursor = e.cursor })
        conn.edges;
  }

type 'ctx bundle =
  { query_fields : ('ctx, unit) Schema.field list
  ; mutation_fields : ('ctx, unit) Schema.field list
  ; wiki_page_typ : ('ctx, wiki_page_view option) Schema.typ
  ; load_wiki_page_node :
      base_path:string -> string -> wiki_page_view Graphql_node_ref.loaded
  }

let make_bundle (type ctx)
    ~(page_info_typ : (ctx, Graphql_relay_connection.page_info option) Schema.typ)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (authorized, Gql_field_error.t) result)
  : ctx bundle =
  let make_connection_typ ~prefix
      (node_typ : (ctx, 'a option) Schema.typ) :
      (ctx, 'a Graphql_relay_connection.connection option) Schema.typ =
    let edge_typ = Graphql_relay_fields.edge ~prefix node_typ in
    Schema.obj (prefix ^ "Connection")
      ~fields:
        (Graphql_relay_fields.counted_fields ~edge_typ ~page_info_typ ())
  in
  let module M : sig
    val query_fields : (ctx, unit) Schema.field list
    val save_wiki_page_mutation_fields : (ctx, unit) Schema.field list
    val wiki_page_typ : (ctx, wiki_page_view option) Schema.typ
  end = struct
  (* ------------------------------------------------------------------------- *)
  (* Wiki log                                                                   *)
  (*                                                                           *)
  (* The newest lines of the wiki's log.md. The route [GET /api/v1/wiki/log]    *)
  (* reads the same Wiki_log_page, so the two answers cannot drift apart.      *)
  (* ------------------------------------------------------------------------- *)

  let wiki_log_entry_typ =
    Schema.obj "WikiLogEntry"
      ~fields:
        [ Schema.field "idx"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.idx)
        ; Schema.field "writtenAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.written_at)
        ; Schema.field "action"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.action)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.revision)
        ; Schema.field "page"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.page)
        ; Schema.field "author"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.author)
        ; Schema.field "note"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_log_page.entry) -> e.note)
        ]

  let wiki_log_typ =
    Schema.obj "WikiLog"
      ~fields:
        [ Schema.field "totalLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_log_page.t) -> l.total_lines)
        ; Schema.field "unknownAction"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_log_page.t) -> l.unknown_action)
        ; Schema.field "unreadableLine"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_log_page.t) -> l.unreadable_line)
        ; Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_log_page.t) -> l.limit)
        ; Schema.field "entries"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null wiki_log_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_log_page.t) -> l.entries)
        ]

  (* ------------------------------------------------------------------------- *)
  (* Wiki search                                                                *)
  (*                                                                           *)
  (* The pages that match a query, best first. The route                       *)
  (* [GET /api/v1/wiki/search] answers from the same Wiki_search, so the two   *)
  (* cannot rank or cut one query differently.                                 *)
  (* ------------------------------------------------------------------------- *)

  type wiki_source = Wiki_page.wiki_source =
    | Direct_experience
    | Research
    | Experiment
    | Observation
  [@@deriving enumerate]

  let wiki_source_name = function
    | Direct_experience -> "DIRECT_EXPERIENCE"
    | Research -> "RESEARCH"
    | Experiment -> "EXPERIMENT"
    | Observation -> "OBSERVATION"

  let wiki_source_enum_values =
    List.map
      (fun v -> Schema.enum_value (wiki_source_name v) ~value:v)
      all_of_wiki_source

  let wiki_source_typ = Schema.enum "WikiSource" ~values:wiki_source_enum_values
  let wiki_source_arg_typ = Arg.enum "WikiSource" ~values:wiki_source_enum_values

  let wiki_search_tier_name = function
    | Wiki_search.Whole_query -> "WHOLE_QUERY"
    | Wiki_search.Every_term -> "EVERY_TERM"

  let wiki_search_tier_typ =
    Schema.enum "WikiSearchTier"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (wiki_search_tier_name v) ~value:v)
           Wiki_search.all_of_tier)

  let wiki_search_snippet_typ =
    Schema.obj "WikiSearchSnippet"
      ~fields:
        [ Schema.field "line"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Wiki_search.snippet) -> s.line)
        ; Schema.field "text"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Wiki_search.snippet) -> s.text)
        ]

  (* The wiki lint: what [GET /api/v1/wiki/lint] answers, read from the same
     [Wiki_lint_page.read]. [counts] has one row per kind, zero included;
     the duplicate-title count is the length of [duplicateTitleCandidates]. *)
  let wiki_lint_kind_name = function
    | Wiki_lint.Broken_link_kind -> "BROKEN_LINK"
    | Wiki_lint.Unsupported_link_kind -> "UNSUPPORTED_LINK"
    | Wiki_lint.Broken_media_embed_kind -> "BROKEN_MEDIA_EMBED"
    | Wiki_lint.Broken_wiki_embed_kind -> "BROKEN_WIKI_EMBED"
    | Wiki_lint.Broken_artifact_embed_kind -> "BROKEN_ARTIFACT_EMBED"
    | Wiki_lint.Invalid_embed_kind -> "INVALID_EMBED"
    | Wiki_lint.Unsupported_embed_kind -> "UNSUPPORTED_EMBED"
    | Wiki_lint.Orphan_kind -> "ORPHAN"
    | Wiki_lint.Orphan_unconfirmed_kind -> "ORPHAN_UNCONFIRMED"
    | Wiki_lint.Missing_sources_kind -> "MISSING_SOURCES"
    | Wiki_lint.Hearsay_only_kind -> "HEARSAY_ONLY"
    | Wiki_lint.Unreadable_page_kind -> "UNREADABLE_PAGE"
    | Wiki_lint.Revision_log_gap_kind -> "REVISION_LOG_GAP"
    | Wiki_lint.Revision_log_hole_kind -> "REVISION_LOG_HOLE"

  let wiki_lint_kind_typ =
    Schema.enum "WikiLintKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (wiki_lint_kind_name v) ~value:v)
           Wiki_lint.all_kinds)

  let wiki_lint_count_typ =
    Schema.obj "WikiLintCount"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null wiki_lint_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ ((kind : Wiki_lint.kind), (_ : int)) -> kind)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ ((_ : Wiki_lint.kind), count) -> count)
        ]

  let wiki_lint_finding_typ =
    Schema.obj "WikiLintFinding"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null wiki_lint_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.kind)
        ; Schema.field "subject"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.subject)
        ; Schema.field "page"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.page)
        ; Schema.field "file"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.file)
        ; Schema.field "line"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.line)
        ; Schema.field "target"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.target)
        ; Schema.field "form"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.form)
        ; Schema.field "reason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.reason)
        ; Schema.field "logRevision"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.log_revision)
        ; Schema.field "pageRevision"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) -> f.page_revision)
        ; Schema.field "missingRevision"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (f : Wiki_lint_page.finding_view) ->
              f.missing_revision)
        ]

  let wiki_duplicate_title_candidate_typ =
    Schema.obj "WikiDuplicateTitleCandidate"
      ~fields:
        [ Schema.field "pageA"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
              c.page_a)
        ; Schema.field "titleA"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
              c.title_a)
        ; Schema.field "pageB"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
              c.page_b)
        ; Schema.field "titleB"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
              c.title_b)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Wiki_lint_page.duplicate_title_candidate) ->
              c.reason)
        ]

  let wiki_lint_typ =
    Schema.obj "WikiLint"
      ~fields:
        [ Schema.field "totalFindings"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> List.length l.findings)
        ; Schema.field "orphans"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) ->
              Wiki_lint_page.orphans_of_findings l.findings)
        ; Schema.field "pagesTotal"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.pages_total)
        ; Schema.field "pagesUnreadable"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.pages_unreadable)
        ; Schema.field "logHoleSuppressed"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.log_hole_suppressed)
        ; Schema.field "logUnknownAction"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.log_unknown_action)
        ; Schema.field "logUnreadableLine"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.log_unreadable_line)
        ; Schema.field "counts"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null wiki_lint_count_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) -> l.counts)
        ; Schema.field "duplicateTitleCandidates"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null wiki_duplicate_title_candidate_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) ->
              l.duplicate_title_candidates)
        ; Schema.field "findings"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null wiki_lint_finding_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_lint_page.t) ->
              List.map Wiki_lint_page.finding_view l.findings)
        ]

  (* The wiki index reads through [Wiki_index_page.read]. Canonical page nodes,
     their detail, keyset pages and facets all project that one analysis. *)
  let wiki_unreadable_page_typ =
    Schema.obj "WikiUnreadablePage"
      ~fields:
        [ Schema.field "file"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Wiki_pages.unreadable_page) -> u.file)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Wiki_pages.unreadable_page) -> u.reason)
        ]

  (* ------------------------------------------------------------------------- *)
  (* One wiki page: what [GET /api/v1/wiki/:slug] answers, read from the same  *)
  (* Wiki_detail_page. The link and embed kinds are enums; the value a kind    *)
  (* carries sits in a nullable field beside it.                               *)
  (* ------------------------------------------------------------------------- *)

  type wiki_link_kind =
    | Wiki_link_page
    | Wiki_link_own_file
    | Wiki_link_external
    | Wiki_link_invalid_name
    | Wiki_link_unsupported
  [@@deriving enumerate]

  let wiki_link_kind = function
    | Wiki_detail_page.Link_page -> Wiki_link_page
    | Wiki_detail_page.Link_own_file -> Wiki_link_own_file
    | Wiki_detail_page.Link_external -> Wiki_link_external
    | Wiki_detail_page.Link_invalid_name -> Wiki_link_invalid_name
    | Wiki_detail_page.Link_unsupported _ -> Wiki_link_unsupported

  let wiki_link_kind_name = function
    | Wiki_link_page -> "PAGE"
    | Wiki_link_own_file -> "OWN_FILE"
    | Wiki_link_external -> "EXTERNAL"
    | Wiki_link_invalid_name -> "INVALID_NAME"
    | Wiki_link_unsupported -> "UNSUPPORTED"

  let wiki_link_kind_typ =
    Schema.enum "WikiLinkKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (wiki_link_kind_name v) ~value:v)
           all_of_wiki_link_kind)

  type wiki_embed_kind =
    | Wiki_embed_media
    | Wiki_embed_wiki
    | Wiki_embed_artifact
    | Wiki_embed_invalid
    | Wiki_embed_unsupported
  [@@deriving enumerate]

  let wiki_embed_kind = function
    | Wiki_detail_page.Embed_media _ -> Wiki_embed_media
    | Wiki_detail_page.Embed_wiki -> Wiki_embed_wiki
    | Wiki_detail_page.Embed_artifact -> Wiki_embed_artifact
    | Wiki_detail_page.Embed_invalid _ -> Wiki_embed_invalid
    | Wiki_detail_page.Embed_unsupported _ -> Wiki_embed_unsupported

  let wiki_embed_kind_name = function
    | Wiki_embed_media -> "MEDIA"
    | Wiki_embed_wiki -> "WIKI"
    | Wiki_embed_artifact -> "ARTIFACT"
    | Wiki_embed_invalid -> "INVALID"
    | Wiki_embed_unsupported -> "UNSUPPORTED"

  let wiki_embed_kind_typ =
    Schema.enum "WikiEmbedKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (wiki_embed_kind_name v) ~value:v)
           all_of_wiki_embed_kind)

  type wiki_embed_syntax = Wiki_link.embed_syntax =
    | Obsidian_embed
    | Markdown_media
  [@@deriving enumerate]

  let wiki_embed_syntax_name = function
    | Obsidian_embed -> "OBSIDIAN"
    | Markdown_media -> "MARKDOWN_MEDIA"

  let wiki_embed_syntax_typ =
    Schema.enum "WikiEmbedSyntax"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (wiki_embed_syntax_name v) ~value:v)
           all_of_wiki_embed_syntax)

  let wiki_outgoing_link_typ =
    Schema.obj "WikiOutgoingLink"
      ~fields:
        [ Schema.field "text"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.text)
        ; Schema.field "kind"
            ~typ:(Schema.non_null wiki_link_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> wiki_link_kind l.kind)
        ; Schema.field "target"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.target)
        ; Schema.field "raw"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.raw)
        ; Schema.field "line"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.line)
        ; Schema.field "exists"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) -> l.exists)
        ; Schema.field "shape"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (l : Wiki_detail_page.link_view) ->
              match l.kind with
              | Wiki_detail_page.Link_unsupported shape -> Some shape
              | Wiki_detail_page.Link_page
              | Wiki_detail_page.Link_own_file
              | Wiki_detail_page.Link_external
              | Wiki_detail_page.Link_invalid_name -> None)
        ]

  let wiki_embed_typ =
    Schema.obj "WikiEmbed"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null wiki_embed_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> wiki_embed_kind e.kind)
        ; Schema.field "target"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.target)
        ; Schema.field "label"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.label)
        ; Schema.field "syntax"
            ~typ:(Schema.non_null wiki_embed_syntax_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.syntax)
        ; Schema.field "raw"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.raw)
        ; Schema.field "exists"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) -> e.exists)
        ; Schema.field "path"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Wiki_detail_page.embed_view) ->
              match e.kind with
              | Wiki_detail_page.Embed_media { path } -> path
              | Wiki_detail_page.Embed_wiki
              | Wiki_detail_page.Embed_artifact
              | Wiki_detail_page.Embed_invalid _
              | Wiki_detail_page.Embed_unsupported _ -> None)
        ]

  let wiki_page_project ~summary ~detail view =
    match view.wiki_value with
    | Wiki_page_summary row -> summary row
    | Wiki_page_detail page -> detail page

  let wiki_page_row_map ~base_path rows =
    List.fold_left
      (fun acc (row : Wiki_index_page.page_row) ->
         StringMap.add row.slug
           { wiki_base_path = base_path; wiki_value = Wiki_page_summary row }
           acc)
      StringMap.empty rows

  let wiki_page_slug view =
    wiki_page_project view
      ~summary:(fun (row : Wiki_index_page.page_row) -> row.slug)
      ~detail:(fun (page : Wiki_detail_page.t) -> page.slug)

  let wiki_page_detail_typ =
    Schema.obj "WikiPageDetail"
      ~fields:
        [ Schema.field "bodyMarkdown"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.body)
        ; Schema.field "outgoingLinks"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null wiki_outgoing_link_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.outgoing_links)
        ; Schema.field "embeds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null wiki_embed_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.embeds)
        ; Schema.field "backlinks"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Wiki_detail_page.t) -> p.backlinks)
        ; Schema.field "lintFindings"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null wiki_lint_finding_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Wiki_detail_page.t) ->
              List.map Wiki_lint_page.finding_view p.findings)
        ]

  let wiki_page_typ =
    Schema.obj (Graphql_node_ref.type_name Graphql_node_ref.Wiki_page_node)
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              Graphql_node_ref.encode
                (Graphql_node_ref.Wiki_page (wiki_page_slug view)))
        ; Schema.field "slug"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view -> wiki_page_slug view)
        ; Schema.field "file"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.file)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.file))
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.title)
                ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.title :> string)))
        ; Schema.field "summary"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.summary)
                ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.summary :> string)))
        ; Schema.field "source"
            ~typ:(Schema.non_null wiki_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.source)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.fm.source))
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.author)
                ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.author :> string)))
        ; Schema.field "created"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.created)
                ~detail:(fun (page : Wiki_detail_page.t) -> (page.fm.created :> string)))
        ; Schema.field "updated"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.updated)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.updated))
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.revision)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.fm.revision))
        ; Schema.field "tags"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.tags)
                ~detail:(fun (page : Wiki_detail_page.t) ->
                  List.map (fun (tag : Wiki_page.Tag.t) -> (tag :> string)) page.fm.tags))
        ; Schema.field "backlinkCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.backlink_count)
                ~detail:(fun (page : Wiki_detail_page.t) -> List.length page.backlinks))
        ; Schema.field "outgoingLinkCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.outgoing_link_count)
                ~detail:(fun (page : Wiki_detail_page.t) -> List.length page.outgoing_links))
        ; Schema.field "sourcesCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.sources_count)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.sources.references))
        ; Schema.field "hearsayCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.hearsay_count)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.sources.hearsay))
        ; Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              wiki_page_project view
                ~summary:(fun (row : Wiki_index_page.page_row) -> row.sha256)
                ~detail:(fun (page : Wiki_detail_page.t) -> page.sha256))
        ; Schema.io_field "detail"
            ~typ:(Schema.non_null wiki_page_detail_typ)
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              match view.wiki_value with
              | Wiki_page_detail page -> Ok page
              | Wiki_page_summary row ->
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Wiki_detail_page.read ~base_path:view.wiki_base_path ~slug:row.slug
                  |> Result.map_error wiki_page_error))
        ]

  let wiki_page_connection_typ = make_connection_typ ~prefix:"WikiPage" wiki_page_typ

  let wiki_cursor_slug raw =
    match Wiki_page_name.validate_page_name raw with
    | Ok _ -> Ok raw
    | Error _ -> Error "Invalid Wiki cursor slug"

  let wiki_text_cursor_codec ~prefix ~descending :
      (string * string) Graphql_relay_connection.key_codec =
    {
      prefix;
      encode_key =
        (fun (primary, slug) -> Base64.encode_string primary ^ ":" ^ slug);
      decode_key =
        (fun raw ->
          match String.index_opt raw ':' with
          | None -> Error "Missing Wiki cursor separator"
          | Some sep ->
            let encoded = String.sub raw 0 sep in
            let slug = String.sub raw (sep + 1) (String.length raw - sep - 1) in
            (match Base64.decode encoded with
             | Error _ -> Error "Invalid Wiki cursor primary key"
             | Ok primary -> Result.map (fun slug -> primary, slug) (wiki_cursor_slug slug)));
      equal_key =
        (fun (primary_a, slug_a) (primary_b, slug_b) ->
          String.equal primary_a primary_b && String.equal slug_a slug_b);
      compare_key =
        (fun (primary_a, slug_a) (primary_b, slug_b) ->
          let c =
            if descending then String.compare primary_b primary_a
            else String.compare primary_a primary_b
          in
          if c <> 0 then c else String.compare slug_a slug_b);
    }

  let wiki_rank_cursor_codec : (int * string) Graphql_relay_connection.key_codec =
    {
      prefix = "WikiPageRank";
      encode_key = (fun (rank, slug) -> string_of_int rank ^ ":" ^ slug);
      decode_key =
        (fun raw ->
          match String.index_opt raw ':' with
          | None -> Error "Missing Wiki rank cursor separator"
          | Some sep ->
            let raw_rank = String.sub raw 0 sep in
            let slug = String.sub raw (sep + 1) (String.length raw - sep - 1) in
            (match int_of_string_opt raw_rank with
             | Some rank when rank >= 0 && String.equal (string_of_int rank) raw_rank ->
               Result.map (fun slug -> rank, slug) (wiki_cursor_slug slug)
             | Some _ | None -> Error "Invalid Wiki rank cursor key"));
      equal_key =
        (fun (rank_a, slug_a) (rank_b, slug_b) ->
          Int.equal rank_a rank_b && String.equal slug_a slug_b);
      compare_key =
        (fun (rank_a, slug_a) (rank_b, slug_b) ->
          let c = Int.compare rank_b rank_a in
          if c <> 0 then c else String.compare slug_a slug_b);
    }

  type wiki_page_sort =
    | Wiki_sort_title
    | Wiki_sort_updated
    | Wiki_sort_rank
  [@@deriving enumerate]

  let wiki_page_sort_name = function
    | Wiki_sort_title -> "TITLE"
    | Wiki_sort_updated -> "UPDATED"
    | Wiki_sort_rank -> "RANK"

  let wiki_page_sort_arg_typ =
    Arg.enum "WikiPageSort"
      ~values:
        (List.map
           (fun value -> Schema.enum_value (wiki_page_sort_name value) ~value)
           all_of_wiki_page_sort)

  let wiki_page_sort_domain = function
    | Wiki_sort_title -> Wiki_index_page.Sort_title
    | Wiki_sort_updated -> Wiki_index_page.Sort_updated
    | Wiki_sort_rank -> Wiki_index_page.Sort_rank

  let slice_wiki_page_connection ~base_path ~sort ?first ?after ?last ?before rows =
    let connection =
      match sort with
      | Wiki_index_page.Sort_title ->
        Graphql_relay_connection.slice_by_key
          ~codec:(wiki_text_cursor_codec ~prefix:"WikiPageTitle" ~descending:false)
          ~key_of:(fun (row : Wiki_index_page.page_row) ->
            String.lowercase_ascii row.title, row.slug)
          ?first ?after ?last ?before rows
      | Wiki_index_page.Sort_updated ->
        Graphql_relay_connection.slice_by_key
          ~codec:(wiki_text_cursor_codec ~prefix:"WikiPageUpdated" ~descending:true)
          ~key_of:(fun (row : Wiki_index_page.page_row) -> row.updated, row.slug)
          ?first ?after ?last ?before rows
      | Wiki_index_page.Sort_rank ->
        Graphql_relay_connection.slice_by_key ~codec:wiki_rank_cursor_codec
          ~key_of:(fun (row : Wiki_index_page.page_row) -> row.backlink_count, row.slug)
          ?first ?after ?last ?before rows
    in
    connection
    |> Result.map
         (map_connection_nodes (fun row ->
            { wiki_base_path = base_path; wiki_value = Wiki_page_summary row }))
    |> Result.map_error Gql_field_error.failed

  type wiki_index_view =
    { wiki_index_base : string
    ; wiki_index : Wiki_index_page.t
    }

  type wiki_source_facet_view =
    { facet_source : Wiki_page.wiki_source
    ; facet_count : int
    }

  let wiki_tag_count_typ =
    Schema.obj "WikiTagCount"
      ~fields:
        [ Schema.field "tag"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((tag, _count) : string * int) -> tag)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ ((_tag, count) : string * int) -> count)
        ]

  let wiki_source_count_typ =
    Schema.obj "WikiSourceCount"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null wiki_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (facet : wiki_source_facet_view) -> facet.facet_source)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (facet : wiki_source_facet_view) -> facet.facet_count)
        ]

  let wiki_index_typ =
    Schema.obj "WikiIndex"
      ~fields:
        [ Schema.field "pagesTotal"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (view : wiki_index_view) -> view.wiki_index.pages_total)
        ; Schema.field "pagesReadable"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.wiki_index.pages_readable)
        ; Schema.field "pagesUnreadable"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.wiki_index.pages_unreadable)
        ; Schema.io_field "pages"
            ~typ:(Schema.non_null wiki_page_connection_typ)
            ~args:
              Arg.
                [ Arg.arg "first" ~typ:Arg.int
                ; Arg.arg "after" ~typ:Arg.string
                ; Arg.arg "last" ~typ:Arg.int
                ; Arg.arg "before" ~typ:Arg.string
                ; Arg.arg "tag" ~typ:Arg.string
                ; Arg.arg "source" ~typ:wiki_source_arg_typ
                ; Arg.arg "sort" ~typ:wiki_page_sort_arg_typ
                ]
            ~resolve:(fun _ view first after last before tag source sort ->
              let sort =
                match sort with
                | Some value -> wiki_page_sort_domain value
                | None -> Wiki_index_page.Sort_title
              in
              let rows =
                Wiki_index_page.select_pages ?tag ?source ~sort view.wiki_index.pages
              in
              slice_wiki_page_connection ~base_path:view.wiki_index_base ~sort
                ?first ?after ?last ?before rows)
        ; Schema.field "tags"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null wiki_tag_count_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.wiki_index.tags)
        ; Schema.field "sources"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null wiki_source_count_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ view ->
              List.filter_map
                (fun (raw, count) ->
                   match Wiki_page.source_of_string_opt raw with
                   | Some facet_source -> Some { facet_source; facet_count = count }
                   | None -> None)
                view.wiki_index.sources)
        ; Schema.field "unreadablePages"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null wiki_unreadable_page_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.wiki_index.unreadable_pages)
        ; Schema.field "lint"
            ~typ:(Schema.non_null wiki_lint_typ)
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.wiki_index.lint)
        ]

  type wiki_search_hit_view =
    { search_hit : Wiki_search.hit
    ; search_page : wiki_page_view
    }

  type wiki_search_view =
    { search_result : Wiki_search.t
    ; search_hits : wiki_search_hit_view list
    }

  let attach_wiki_search_hits ~base_path index found =
    let pages = wiki_page_row_map ~base_path index.Wiki_index_page.pages in
    let rec attach acc = function
      | [] -> Ok (List.rev acc)
      | (hit : Wiki_search.hit) :: rest ->
        (match StringMap.find_opt hit.page.slug pages with
         | Some search_page -> attach ({ search_hit = hit; search_page } :: acc) rest
         | None ->
           Error
             (Gql_field_error.Failed
                (Printf.sprintf
                   "wiki search row %s is missing from its shared index"
                   hit.page.slug)))
    in
    match attach [] found.Wiki_search.hits with
    | Ok search_hits -> Ok { search_result = found; search_hits }
    | Error _ as error -> error

  let wiki_search_hit_typ =
    Schema.obj "WikiSearchHit"
      ~fields:
        [ Schema.field "page"
            ~typ:(Schema.non_null wiki_page_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (view : wiki_search_hit_view) -> view.search_page)
        ; Schema.field "score"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.search_hit.score)
        ; Schema.field "matchTier"
            ~typ:(Schema.non_null wiki_search_tier_typ)
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.search_hit.tier)
        ; Schema.field "snippets"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null wiki_search_snippet_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.search_hit.snippets)
        ]

  let wiki_search_typ =
    Schema.obj "WikiSearch"
      ~fields:
        [ Schema.field "query"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (view : wiki_search_view) -> view.search_result.query)
        ; Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.search_result.limit)
        ; Schema.field "results"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null wiki_search_hit_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ view -> view.search_hits)
        ]

  type save_wiki_page_input = {
    input_slug : string;
    input_title : string option;
    input_summary : string option;
    input_source : Wiki_page.wiki_source option;
    input_tags : string list option;
    input_body : string;
    input_note : string option;
    input_expected_sha256 : string option;
    input_expected_revision : int option;
  }

  let save_wiki_page_input_typ =
    Arg.obj "SaveWikiPageInput"
      ~coerce:(fun slug title summary source tags body note expected_sha256 expected_revision ->
        { input_slug = slug
        ; input_title = title
        ; input_summary = summary
        ; input_source = source
        ; input_tags = tags
        ; input_body = body
        ; input_note = note
        ; input_expected_sha256 = expected_sha256
        ; input_expected_revision = expected_revision
        })
      ~fields:
        Arg.
          [ arg "slug" ~typ:(non_null string)
          ; arg "title" ~typ:string
          ; arg "summary" ~typ:string
          ; arg "source" ~typ:wiki_source_arg_typ
          ; arg "tags" ~typ:(list (non_null string))
          ; arg "body" ~typ:(non_null string)
          ; arg "note" ~typ:string
          ; arg "expectedSha256" ~typ:string
          ; arg "expectedRevision" ~typ:int
          ]

  type save_wiki_action =
    | Save_wiki_created
    | Save_wiki_updated

  let save_wiki_action_typ =
    Schema.enum "WikiSaveAction"
      ~values:
        [ Schema.enum_value "CREATED" ~value:Save_wiki_created
        ; Schema.enum_value "UPDATED" ~value:Save_wiki_updated
        ]

  type save_wiki_validation = {
    field : string option;
    message : string;
  }

  let save_wiki_page_success_typ =
    Schema.obj "SaveWikiPageSuccess"
      ~fields:
        [ Schema.field "action"
            ~typ:(Schema.non_null save_wiki_action_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (saved, _) ->
              match saved.Wiki_page_save.action with
              | Wiki_page_save.Created -> Save_wiki_created
              | Wiki_page_save.Updated -> Save_wiki_updated)
        ; Schema.field "slug"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.slug)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.revision)
        ; Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.sha256)
        ; Schema.field "warnings"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.warnings)
        ; Schema.field "missingMediaRefs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (saved, _) -> saved.Wiki_page_save.missing_media_refs)
        ; Schema.field "page"
            ~typ:wiki_page_typ
            ~args:Arg.[]
            ~resolve:(fun _ (_, page) -> page)
        ]

  let save_wiki_page_conflict_typ =
    Schema.obj "SaveWikiPageConflict"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (conflict, _) -> conflict.Wiki_page_save.message)
        ; Schema.field "page"
            ~typ:wiki_page_typ
            ~args:Arg.[]
            ~resolve:(fun _ (_, page) -> page)
        ]

  let save_wiki_page_validation_failure_typ =
    Schema.obj "SaveWikiPageValidationFailure"
      ~fields:
        [ Schema.field "field"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (failure : save_wiki_validation) -> failure.field)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (failure : save_wiki_validation) -> failure.message)
        ]

  let save_wiki_page_unavailable_typ =
    Schema.obj "SaveWikiPageUnavailable"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ message -> message)
        ]

  let save_wiki_page_result_typ : (ctx, [ `SaveWikiPageResult ]) Schema.abstract_typ =
    Schema.union "SaveWikiPageResult"

  let save_wiki_page_as_success =
    Schema.add_type save_wiki_page_result_typ save_wiki_page_success_typ
  let save_wiki_page_as_conflict =
    Schema.add_type save_wiki_page_result_typ save_wiki_page_conflict_typ
  let save_wiki_page_as_validation_failure =
    Schema.add_type save_wiki_page_result_typ save_wiki_page_validation_failure_typ
  let save_wiki_page_as_unavailable =
    Schema.add_type save_wiki_page_result_typ save_wiki_page_unavailable_typ

  let save_wiki_detail_error = function
    | Wiki_detail_page.Invalid_slug message
    | Wiki_detail_page.Not_found message
    | Wiki_detail_page.Unreadable message
    | Wiki_detail_page.Unavailable message -> message

  let save_wiki_page_view ~base_path slug =
    match Wiki_detail_page.read ~base_path ~slug with
    | Ok page -> Ok { wiki_base_path = base_path; wiki_value = Wiki_page_detail page }
    | Error error -> Error (save_wiki_detail_error error)

  let save_wiki_page_mutation_fields =
    [ Schema.io_field "saveWikiPage"
        ~typ:(Schema.non_null save_wiki_page_result_typ)
        ~args:
          Arg.
            [ Arg.arg "input" ~typ:(Arg.non_null save_wiki_page_input_typ) ]
        ~resolve:(fun info () input ->
          match authorize info.ctx ~parent:"Mutation" ~field:"saveWikiPage" with
          | Error msg -> Error msg
          | Ok auth ->
            let config = auth.config in
            let base_path = config.base_path in
            let actor = Auth_gate.actor_of_principal auth.caller.Auth_gate.principal in
            let request =
              { Wiki_page_save.expected_sha256 = input.input_expected_sha256
              ; expected_revision = input.input_expected_revision
              ; title = input.input_title
              ; summary = input.input_summary
              ; source = input.input_source
              ; tags = input.input_tags
              ; body = input.input_body
              ; note = input.input_note
              }
            in
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                 match Wiki_page_save.save ~config ~actor ~slug:input.input_slug request with
                 | Wiki_page_save.Saved saved ->
                   (* The write is already on disk when this read runs, so a
                      failed read still answers Success; [page] is null and the
                      client reads the detail itself. Unavailable would tell the
                      editor the save failed, and its retry would conflict with
                      its own write. *)
                   (match save_wiki_page_view ~base_path saved.slug with
                    | Ok page -> save_wiki_page_as_success (saved, Some page)
                    | Error (_ : string) -> save_wiki_page_as_success (saved, None))
                 | Wiki_page_save.Conflict_cas conflict ->
                   (match conflict.current_revision with
                    | None -> save_wiki_page_as_conflict (conflict, None)
                    | Some _ ->
                      (match save_wiki_page_view ~base_path input.input_slug with
                       | Ok page -> save_wiki_page_as_conflict (conflict, Some page)
                       | Error message -> save_wiki_page_as_unavailable message))
                 | Wiki_page_save.Validation_failed { field; message; _ } ->
                   save_wiki_page_as_validation_failure { field; message }
                 | Wiki_page_save.Unavailable message ->
                   save_wiki_page_as_unavailable message)))
    ]

  let query_fields =
      [ Schema.io_field "wikiIndex"
          ~typ:(Schema.non_null wiki_index_typ)
          ~args:Arg.[]
          ~resolve:(fun info () ->
            match authorize info.ctx ~parent:"Query" ~field:"wikiIndex" with
            | Error msg -> Error msg
            | Ok auth ->
                let base_path = auth.config.base_path in
                (* Reads every page file and the log. *)
                (match
                   Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                     (fun () -> Wiki_index_page.read ~base_path ())
                 with
                 | Ok index ->
                     Ok { wiki_index_base = base_path; wiki_index = index }
                 | Error (Wiki_index_page.Unavailable msg) ->
                     Error
                       (Gql_field_error.Failed ("wiki index unavailable: " ^ msg))))
      ; Schema.io_field "wikiPages"
          ~typ:(Schema.non_null (Schema.list wiki_page_typ))
          ~args:
            Arg.
              [ Arg.arg "slugs"
                  ~typ:(Arg.non_null (Arg.list (Arg.non_null Arg.string)))
              ]
          ~resolve:(fun info () slugs ->
            match authorize info.ctx ~parent:"Query" ~field:"wikiPages" with
            | Error msg -> Error msg
            | Ok auth ->
                let base_path = auth.config.base_path in
                (match
                   Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                     (fun () -> Wiki_index_page.read ~base_path ())
                 with
                 | Error (Wiki_index_page.Unavailable msg) ->
                     Error (Gql_field_error.Failed ("wiki index unavailable: " ^ msg))
                 | Ok index ->
                     let pages = wiki_page_row_map ~base_path index.pages in
                     Ok (List.map (fun slug -> StringMap.find_opt slug pages) slugs)))
      ; Schema.io_field "wikiLog"
          ~typ:(Schema.non_null wiki_log_typ)
          ~args:Arg.[ Arg.arg "limit" ~typ:Arg.int ]
          ~resolve:(fun info () limit ->
            match authorize info.ctx ~parent:"Query" ~field:"wikiLog" with
            | Error msg -> Error msg
            | Ok auth ->
                let base_path = auth.config.base_path in
                (* Reads log.md from disk. *)
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                    Wiki_log_page.read ?limit ~base_path ()
                    |> Result.map_error Gql_field_error.failed))
      ; Schema.io_field "wikiLint"
          ~typ:(Schema.non_null wiki_lint_typ)
          ~args:Arg.[]
          ~resolve:(fun info () ->
            match authorize info.ctx ~parent:"Query" ~field:"wikiLint" with
            | Error msg -> Error msg
            | Ok auth ->
                let base_path = auth.config.base_path in
                (* Reads every page file and the log. *)
                (match
                   Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                     (fun () -> Wiki_lint_page.read ~base_path ())
                 with
                 | Ok lint -> Ok lint
                 | Error (Wiki_lint_page.Invalid_page msg) ->
                     Error (Gql_field_error.Failed msg)
                 | Error (Wiki_lint_page.Unavailable msg) ->
                     Error
                       (Gql_field_error.Failed ("wiki lint unavailable: " ^ msg))))
      ; Schema.io_field "wikiPage"
          ~typ:(Schema.non_null wiki_page_typ)
          ~args:Arg.[ Arg.arg "slug" ~typ:(Arg.non_null Arg.string) ]
          ~resolve:(fun info () slug ->
            match authorize info.ctx ~parent:"Query" ~field:"wikiPage" with
            | Error msg -> Error msg
            | Ok auth ->
                let base_path = auth.config.base_path in
                (* Reads every page file, for the backlinks and the lint. *)
                (match
                   Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                     (fun () -> Wiki_detail_page.read ~base_path ~slug)
                 with
                 | Ok page ->
                     Ok
                       { wiki_base_path = base_path
                       ; wiki_value = Wiki_page_detail page
                       }
                 | Error (Wiki_detail_page.Unavailable detail) ->
                     Error
                       (Gql_field_error.Failed ("wiki page unavailable: " ^ detail))
                 | Error
                     (( Wiki_detail_page.Invalid_slug _
                      | Wiki_detail_page.Not_found _
                      | Wiki_detail_page.Unreadable _ ) as refused) ->
                     Error
                       (Gql_field_error.Failed
                          (Wiki_detail_page.error_message refused))))
      ; Schema.io_field "wikiSearch"
          ~typ:(Schema.non_null wiki_search_typ)
          ~args:
            Arg.
              [ Arg.arg "limit" ~typ:Arg.int
              ; Arg.arg "query" ~typ:(Arg.non_null Arg.string)
              ]
          ~resolve:(fun info () limit query ->
            match authorize info.ctx ~parent:"Query" ~field:"wikiSearch" with
            | Error msg -> Error msg
            | Ok auth ->
                let base_path = auth.config.base_path in
                if String.equal (String.trim query) ""
                then Error (Gql_field_error.Failed "query must not be blank")
                else
                  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                    match Wiki_lint_page.analyse ~base_path with
                    | Error detail ->
                        Error
                          (Gql_field_error.Failed
                             ("wiki pages unavailable: " ^ detail))
                    | Ok analysis ->
                      (match Wiki_search.search_loaded ?limit ~query analysis.loaded with
                       | Error Wiki_search.Blank_query ->
                           Error (Gql_field_error.Failed "query must not be blank")
                       | Error (Wiki_search.Pages_unavailable detail) ->
                           Error
                             (Gql_field_error.Failed
                                ("wiki pages unavailable: " ^ detail))
                       | Ok found ->
                         attach_wiki_search_hits ~base_path
                           (Wiki_index_page.of_analysis ~base_path analysis)
                           found)))
      ]
  end in
  { query_fields = M.query_fields
  ; mutation_fields = M.save_wiki_page_mutation_fields
  ; wiki_page_typ = M.wiki_page_typ
  ; load_wiki_page_node
  }
