(* See [keeper_chat_slack_receipt.mli]. *)

module Laws = Connector_laws

type t =
  { tell : answer:Ids.Turn_ref.t option -> (unit, Laws.failed_reply) result -> unit
  ; mutable evidence : Laws.effect_evidence
  ; mutable in_flight : bool
  ; mutable pending : Ids.Turn_ref.t option Laws.pending_reply
  }

let create tell =
  { tell
  ; evidence = Laws.No_evidence
  ; in_flight = false
  ; pending = Laws.No_pending_reply
  }
;;

let remember t evidence = t.evidence <- Laws.combine_effect t.evidence evidence
let uploaded t report = t.evidence <- Connector_upload.record_visibility t.evidence report

(* Authorization, pacing, and a rejected 429 do not publish an answer.
   A lost response to a request already issued might. *)
let on_post t = function
  | Slack_rest_client.In_flight -> t.in_flight <- true
  | Slack_rest_client.Rejected_429 -> t.in_flight <- false
;;

let written ?acknowledge t ~after_failure request =
  t.in_flight <- false;
  match request () with
  | Ok _ as result ->
    (match acknowledge with
     | Some acknowledge -> acknowledge ()
     | None -> remember t Laws.Committed);
    result
  | Error failure as result ->
    remember t (after_failure failure);
    result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    if t.in_flight then remember t Laws.Uncertain;
    Printexc.raise_with_backtrace exn backtrace
;;

let post t request =
  written t request ~after_failure:(fun error ->
    match Slack_rest_client.send_effect error with
    | Slack_rest_client.Not_sent | Slack_rest_client.Refused _ -> Laws.No_evidence
    | Slack_rest_client.Maybe_sent -> Laws.Uncertain)
;;

let stream ?acknowledge t ~chunks ~blocks request =
  let carries_text =
    List.exists
      (function
        | Slack_chat_stream.Markdown_text text -> not (String.equal text "")
        | Slack_chat_stream.Task_update _ | Slack_chat_stream.Plan_update _ -> false)
      chunks
  in
  if (not carries_text) && List.is_empty blocks
  then request ()
  else
    written ?acknowledge t request ~after_failure:(fun error ->
      match Keeper_chat_slack_stream.stream_refusal error with
      | Keeper_chat_slack_stream.Ended_by_slack
      | Keeper_chat_slack_stream.Method_paused
      | Keeper_chat_slack_stream.Applied_nothing
      | Keeper_chat_slack_stream.Stop_delivery _ -> Laws.No_evidence
      | Keeper_chat_slack_stream.Maybe_applied _ -> Laws.Uncertain)
;;

let pending t = t.pending
let await t preview = t.pending <- Laws.await_reply preview t.pending
let confirm t answer = t.pending <- Laws.confirm_reply answer t.pending
let retract_preview t = t.pending <- Laws.retract_preview t.pending

let settle t ~answer result =
  t.pending <- Laws.No_pending_reply;
  t.tell ~answer (Result.map_error (fun _ -> Laws.failure_after t.evidence) result)
;;

let settle_interrupted t =
  let interruption = Laws.interrupt_reply t.evidence t.pending in
  t.pending <- Laws.No_pending_reply;
  match interruption with
  | Laws.Silent -> ()
  | Laws.Completed answer -> t.tell ~answer (Ok ())
  | Laws.Incomplete reason -> t.tell ~answer:None (Error reason)
;;
