(** Explicit Memory writes through the Keeper's write tool. *)

let () =
  match Array.to_list Sys.argv with
  | [_; "measure"; part; python; adapter; model; cases; output] ->
    Keeper_question_experiment.run ~part ~python ~adapter ~model ~cases ~output
  | _ ->
  Alcotest.run
    "keeper_memory_write"
    (List.concat
       [ Test_keeper_memory_write_commits.suites
       ; Test_keeper_memory_write_recall.suites
       ; Test_keeper_memory_write_sources.suites
       ; Test_keeper_memory_write_search.suites
       ; Test_keeper_memory_write_question.suites
       ; Test_keeper_memory_write_failures.suites
       ])
