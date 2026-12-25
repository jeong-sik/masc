(** Standalone GraphQL schema types, Query fields, Mutation field, and Node
    loader for the workspace Wiki:
    - [Query.wikiIndex], [Query.wikiPages], [Query.wikiLog], [Query.wikiLint],
      [Query.wikiPage], [Query.wikiSearch]
    - [Mutation.saveWikiPage]
    - [Node] resolution for [WikiPage]

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Blocking disk reads offload via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type wiki_page_view

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  }

type 'ctx bundle =
  { query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** Execute on a pool domain ([Graphql_execution.create]'s
            [pool_fields]): the roots and [WikiPage.detail] read the page files,
            and every other field takes its value from what was read. *)
  ; mutation_fields : ('ctx, unit) Gql_field_error.Schema.field list
  ; wiki_page_typ : ('ctx, wiki_page_view option) Gql_field_error.Schema.typ
  ; load_wiki_page_node :
      base_path:string -> string -> wiki_page_view Graphql_node_ref.loaded
  }

val make_bundle :
  page_info_typ:
    ('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  start_mutation:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  'ctx bundle
(** Builds all Wiki GraphQL types, the 6 [Query] fields (in exact schema order:
    [wikiIndex], [wikiPages], [wikiLog], [wikiLint], [wikiPage], [wikiSearch]),
    [Mutation.saveWikiPage], and the [WikiPage] [Node] type + loader once with
    the schema. *)
