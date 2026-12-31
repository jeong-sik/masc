(** GraphQL API Stage 1 contract tests
    (RFC a-client-asks-by-name-and-the-shape-is-written-once §5). *)

let () =
  let open Alcotest in
  run "Graphql_api"
    (List.concat
       [ Test_graphql_api_schema.suites
       ; Test_graphql_api_goals.suites
       ; Test_graphql_api_runtimes.suites
       ; Test_graphql_api_knowledge.suites
       ; Test_graphql_api_work.suites
       ; Test_graphql_api_people.suites
       ; Test_graphql_api_keeper_reads.suites
       ; Test_graphql_api_keeper_tool_calls.suites
       ; Test_graphql_api_patches.suites
       ; Test_graphql_api_patchbay_view.suites
       ; Test_graphql_api_patchbay_groups.suites
       ; Test_graphql_api_patchbay_dock.suites
       ])
