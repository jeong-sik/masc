module R = Patchbay_panel_receipt
module S = Patchbay_signal
module FC = Patchbay_first_class

open Result.Syntax

type t = {
  event : S.trigger_envelope;
  port : R.emit_port;
}

let of_event (event : S.trigger_envelope) =
  match event.fact with
  | S.Panel_settled -> Some { event; port = R.Emit_settled }
  | S.Panel_degraded -> Some { event; port = R.Emit_degraded }
  | S.Tool_called _ | S.Tool_succeeded _ | S.Tool_failed _ | S.Turn_closed
  | S.Approval _ | S.Task_submitted | S.Task_created | S.Task_transitioned _
  | S.Goal_phase_changed _ | S.Goal_measured | S.Goal_criterion_reviewed
  | S.Verification_verdict _ | S.Addon_output_committed _
  | S.Addon_exact_requested _ | S.Addon_action_completed _ | S.Schedule_tick _ | S.Group_all_idle
  | S.Board_post_published | S.Board_comment_published | S.Board_upvoted
  | S.Walk_ended _ | S.Check_ended _ | S.Connector_message _ | S.Connector_answer _
  | S.Owner_mentioned _ | S.Tool_input _ ->
      None

let event t = t.event

let read ~masc_dir terminal =
  let source = terminal.event in
  let* preset = match source.source with
    | FC.Mod_panel preset -> Ok (FC.slug_to_string preset)
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
    | FC.Mod_addon _ | FC.Mod_utility _ | FC.Mod_walk _ ->
        Error "the source is not a panel module" in
  let* pointer = match source.refs with
    | [r] when FC.equal_payload_ref_kind r.kind FC.Panel_run_ref -> Ok r
    | [] | [_] | _ :: _ :: _ -> Error "the terminal must name exactly its panel run" in
  let* receipt = R.read_receipt ~masc_dir ~request_id:pointer.id in
  match receipt with
  | None -> Ok None
  | Some receipt ->
      let+ body = R.delivery_body ~masc_dir ~receipt ~event_id:source.event_id
          ~preset_slug:preset ~subject_key:source.subject_key ~port:terminal.port
          ~expected_digest:pointer.revision_digest in
      Some body
