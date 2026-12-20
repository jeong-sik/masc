open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

type t = {
  failures : int;
  classes : Wire_runtime.tool_series_failure_classes;
}

let of_series (s : Wire_runtime.tool_series_summary) =
  { failures = s.total_failures; classes = s.failure_classes }

let of_sandbox (m : Wire_infra.tool_metrics_24h) =
  let { Wire_infra.dependency_unavailable; policy_rejection; runtime_failure;
        workflow_rejection; operator_cancelled } = m.failure_classes in
  { failures = m.failures;
    classes = { dependency_unavailable; policy_rejection; runtime_failure;
                workflow_rejection; operator_cancelled;
                unclassified = m.failure_unclassified } }

let rows ~compact t =
  let open Wire_keeper_context in
  let item kind =
    let count, short, tone =
      match kind with
      | Dependency_unavailable -> t.classes.dependency_unavailable, "dep", Theme.Status_attention
      | Policy_rejection -> t.classes.policy_rejection, "pol", Theme.Status_attention
      | Runtime_failure -> t.classes.runtime_failure, "rt", Theme.Status_critical
      | Workflow_rejection -> t.classes.workflow_rejection, "wf", Theme.Status_active
      | Operator_cancelled -> t.classes.operator_cancelled, "cancel", Theme.Status_historical
    in
    (if compact then short else tool_failure_class_label kind), count, tone
  in
  [ item Dependency_unavailable; item Runtime_failure; item Policy_rejection
  ; item Workflow_rejection; item Operator_cancelled
  ; (if compact then "uncl" else "unclassified"), t.classes.unclassified, Theme.Status_historical ]

let chart ~title t : Chart.Spec.t =
  let segments =
    List.map
      (fun (label, count, tone) -> Say.literal label, float_of_int count, tone)
      (rows ~compact:true t)
  in
  let total_label =
    Say.make ~ko:(Printf.sprintf "실패 %d" t.failures)
      ~en:(Printf.sprintf "%d failures" t.failures)
  in
  { title; hotkey_hint = None;
    kind = Chart.Spec.Stacked_bar { segments; total_label; unit = Format_val.Count } }
