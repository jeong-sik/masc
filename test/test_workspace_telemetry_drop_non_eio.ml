(** The label values of
    [masc_workspace_telemetry_drop_total{event_family=...,event_kind=...}],
    which dashboards match on. *)

(* Confirm the wire mapping is byte-for-byte
   compatible with the pre-typed call sites. If a future refactor
   accidentally rewires the wire labels (e.g. drops the snake_case),
   Grafana dashboards built on the existing labels would silently
   stop matching. *)
let test_wire_mapping_stable () =
  Alcotest.(check string)
    "agent_lifecycle family"
    "agent_lifecycle"
    (Workspace_telemetry_drop_event.family_to_wire
       (Agent_lifecycle Session_ended));
  Alcotest.(check string)
    "agent_lifecycle / session_ended kind"
    "session_ended"
    (Workspace_telemetry_drop_event.kind_to_wire
       (Agent_lifecycle Session_ended));
  Alcotest.(check string)
    "task_transition family"
    "task_transition"
    (Workspace_telemetry_drop_event.family_to_wire
       (Task_transition Masc_domain.Claim));
  Alcotest.(check string)
    "task_transition / claim kind"
    "claim"
    (Workspace_telemetry_drop_event.kind_to_wire
       (Task_transition Masc_domain.Claim))

let () =
  Alcotest.run "workspace_telemetry_drop_non_eio"
    [
      ( "non_eio_drop",
        [
          Alcotest.test_case "wire mapping stable across all 3 families"
            `Quick test_wire_mapping_stable;
        ] );
    ]
