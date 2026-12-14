(test
 (name test_tui_graphql_board)
 (modules test_tui_graphql_board)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/board_posts_graphql/board_posts_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/board_post_graphql/board_post_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/fusion_board_post_graphql/fusion_board_post_graphql.atd)
 (libraries masc_test_deps masc_tui_core masc_tui_protocol uri yojson))
