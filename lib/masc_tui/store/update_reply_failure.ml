open Masc_tui_core

type read_settlement = { settle_failed_read : 'a. 'a Observed.t -> 'a Observed.t }

let settle_failed ~now ~reason ~retryable slot =
  Observed.settle
    (Observed.answer_failed (Observed.failure ~reason ~retryable ~at:now))
    (Observed.without_value slot)

let err_reply ~now ~source ~ko ~en ~fail err m =
  let m =
    match err with
    | Msg.Workspace_mismatch _ -> m
    | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ -> fail m
  in
  Update_incident.record_http_incident ~now ~source ~context:(Say.make ~ko ~en) err m

let read_err_reply ~now ~source ~ko ~en ~fail err m =
  let failure = Msg.read_failure ~request:(Say.make ~ko ~en) ~at:now err in
  let settle_failed_read slot = Observed.settle (Observed.answer_failed failure) slot in
  err_reply ~now ~source ~ko ~en ~fail:(fail { settle_failed_read }) err m
