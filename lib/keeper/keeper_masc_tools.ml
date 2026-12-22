type t =
  | Full
  | Board_reads
  | No_tools

let reads_the_board = function
  | Tool_name.Board_name.Board_list
  | Board_post_get
  | Board_search -> true
  | Board_cleanup
  | Board_close
  | Board_comment
  | Board_comment_vote
  | Board_curation_read
  | Board_curation_submit
  | Board_delete
  | Board_hearths
  | Board_post
  | Board_post_update
  | Board_profile
  | Board_reaction
  | Board_reopen
  | Board_stats
  | Board_sub_board_create
  | Board_sub_board_delete
  | Board_sub_board_get
  | Board_sub_board_list
  | Board_sub_board_update
  | Board_vote -> false
;;

let any = function
  | Full | Board_reads -> true
  | No_tools -> false
;;

let is_full = function
  | Full -> true
  | Board_reads | No_tools -> false
;;

let covers ~keeper ~surface =
  match keeper, surface with
  | Full, (Full | Board_reads | No_tools) -> true
  | Board_reads, (Board_reads | No_tools) -> true
  | Board_reads, Full -> false
  | No_tools, No_tools -> true
  | No_tools, (Full | Board_reads) -> false
;;
