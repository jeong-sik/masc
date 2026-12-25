(test
 (name test_tui_graphql_board)
 (modules test_tui_graphql_board)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/board_posts_graphql/board_posts_graphql.atd)
 (libraries masc_test_deps masc_tui_core masc_tui_protocol uri yojson))
