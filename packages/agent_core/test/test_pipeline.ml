(** One turn of the internal pipeline, and what a run keeps, replays and settles
    around it, against a scripted provider. *)

let () =
  Alcotest.run
    "Pipeline"
    (List.concat
       [ Test_pipeline_turn.suites
       ; Test_pipeline_terminal.suites
       ; Test_pipeline_resume.suites
       ; Test_pipeline_disposition.suites
       ; Test_pipeline_observers.suites
       ; Test_pipeline_cancellation.suites
       ])
