(** The label values of
    [masc_workspace_telemetry_drop_total{event_family=...,event_kind=...}],
    which dashboards match on. *)

let test_labels () =
  List.iter
    (fun ((event : Workspace_telemetry_drop_event.t), event_family, event_kind) ->
       Alcotest.(check (list (pair string string)))
         (event_family ^ "/" ^ event_kind)
         [ "event_family", event_family; "event_kind", event_kind ]
         (Workspace_telemetry_drop_event.to_metric_labels event))
    [ Agent_session_bound, "agent_lifecycle", "session_bound"
    ; Task_transition Masc_domain.Claim, "task_transition", "claim"
    ]
;;

let () =
  Alcotest.run
    "workspace_telemetry_drop_non_eio"
    [ "labels", [ Alcotest.test_case "each event has its labels" `Quick test_labels ] ]
;;
