let () =
  Alcotest.run
    "Workspace tasks"
    (List.concat
       [ Test_workspace_tasks_claim.suites
       ; Test_workspace_tasks_transition.suites
       ; Test_workspace_tasks_events.suites
       ; Test_workspace_tasks_roster.suites
       ; Test_workspace_tasks_gc.suites
       ; Test_workspace_tasks_archive.suites
       ; Test_workspace_tasks_links.suites
       ])
