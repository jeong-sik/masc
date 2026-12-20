module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

let edge ~prefix node_typ =
  Schema.obj (prefix ^ "Edge")
    ~fields:
      [ Schema.field "cursor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : 'a Graphql_relay_connection.edge) -> e.cursor)
      ; Schema.field "node"
          ~typ:(Schema.non_null node_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : 'a Graphql_relay_connection.edge) -> e.node)
      ]
