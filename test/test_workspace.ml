(** Tests for Workspace module *)

let () =
  Eio_guard.enable ();
  Random.init 42;
  Alcotest.run "Workspace"
    (List.concat
       [ Test_workspace_sessions.suites
       ; Test_workspace_messages.suites
       ; Test_workspace_task_rules.suites
       ; Test_workspace_backlog_read.suites
       ; Test_workspace_backlog_commit.suites
       ; Test_workspace_verdicts.suites
       ; Test_workspace_cancel.suites
       ; Test_workspace_orphans.suites
       ; Test_workspace_observation.suites
       ])
