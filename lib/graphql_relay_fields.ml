module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Relay = Graphql_relay_connection

let page_info () =
  Schema.obj "PageInfo"
    ~fields:
      [ Schema.field "hasNextPage"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Relay.page_info) ->
            p.has_next_page)
      ; Schema.field "hasPreviousPage"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Relay.page_info) ->
            p.has_previous_page)
      ; Schema.field "startCursor"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Relay.page_info) ->
            p.start_cursor)
      ; Schema.field "endCursor"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Relay.page_info) ->
            p.end_cursor)
      ]

let edge_fields node_typ =
  [ Schema.field "cursor"
      ~typ:(Schema.non_null Schema.string)
      ~args:Arg.[]
      ~resolve:(fun _ (e : 'a Relay.edge) -> e.cursor)
  ; Schema.field "node"
      ~typ:(Schema.non_null node_typ)
      ~args:Arg.[]
      ~resolve:(fun _ (e : 'a Relay.edge) -> e.node)
  ]

let edge ~prefix node_typ =
  Schema.obj (prefix ^ "Edge") ~fields:(edge_fields node_typ)

let page_fields ~edge_typ ~page_info_typ ~edges ~page_info =
  [ Schema.field "edges"
      ~typ:(Schema.non_null (Schema.list (Schema.non_null edge_typ)))
      ~args:Arg.[]
      ~resolve:(fun _ row -> edges row)
  ; Schema.field "pageInfo"
      ~typ:(Schema.non_null page_info_typ)
      ~args:Arg.[]
      ~resolve:(fun _ row -> page_info row)
  ]

let counted_fields ?total_count_doc ~edge_typ ~page_info_typ () =
  page_fields ~edge_typ ~page_info_typ
    ~edges:(fun (c : 'a Relay.connection) -> c.edges)
    ~page_info:(fun c -> c.page_info)
  @ [ Schema.field "totalCount" ?doc:total_count_doc
        ~typ:(Schema.non_null Schema.int)
        ~args:Arg.[]
        ~resolve:(fun _ (c : 'a Relay.connection) -> c.total_count)
    ]
