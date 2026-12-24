module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

let keeper_group_typ =
  Schema.obj (Graphql_node_ref.type_name Graphql_node_ref.Keeper_group_node)
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Graphql_request_context.keeper_group_row) ->
            Graphql_node_ref.encode
              (Graphql_node_ref.Keeper_group
                 (Graphql_node_ref.Keeper_group_ref.of_group_name g.Graphql_request_context.group_name)))
      ; Schema.field "groupId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Graphql_request_context.keeper_group_row) ->
            Graphql_node_ref.Keeper_group_ref.to_field
              (Graphql_node_ref.Keeper_group_ref.of_group_name g.Graphql_request_context.group_name))
      ; Schema.field "name"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (g : Graphql_request_context.keeper_group_row) -> g.Graphql_request_context.group_name)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (g : Graphql_request_context.keeper_group_row) -> g.Graphql_request_context.keepers)
      ]

let keeper_group_node =
  Graphql_nodes.make_node_entry Graphql_node_ref.Keeper_group_node
    ~load:Graphql_nodes.load_keeper_group_node keeper_group_typ

let keeper_groups_snapshot_typ =
  Schema.obj "KeeperGroupsSnapshot"
    ~fields:
      [ Schema.field "groups"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_group_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_request_context.keeper_groups_snapshot) -> s.Graphql_request_context.groups)
      ; Schema.field "configuredKeeperNames"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_request_context.keeper_groups_snapshot) ->
            s.Graphql_request_context.configured_keeper_names)
      ]

let keeper_groups_unavailable_typ =
  Schema.obj "KeeperGroupsUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let keeper_groups_result_typ :
    (Graphql_request_context.ctx, [ `KeeperGroupsResult ]) Schema.abstract_typ =
  Schema.union "KeeperGroupsResult"

let keeper_groups_as_snapshot =
  Schema.add_type keeper_groups_result_typ keeper_groups_snapshot_typ

let keeper_groups_as_unavailable =
  Schema.add_type keeper_groups_result_typ keeper_groups_unavailable_typ
