(* See [keeper_chat_discord_message.mli]. *)

module Calls = Keeper_chat_discord_calls
module Laws = Connector_laws
module Receipt = Keeper_chat_discord_receipt
module Rest = Discord_rest_client
module Text = Keeper_chat_discord_text

type retry =
  | Retry_available of Keeper_chat_events.text_response
  | Retry_spent of
      Keeper_chat_events.text_response * Keeper_chat_events.text_response option

type standing =
  | Not_requested
    (* No create-message request has been sent for this reply. *)
  | Preview_refused
    (* No preview can have landed. Only the terminal write remains. *)
  | Unanswered of retry
    (* Keep the owners of POSTs that may have landed. A refused retry
       leaves only the first owner eligible for nonce recovery. *)
  | Created of
      { id : string
      ; confirmed : string option
      ; held_response : Keeper_chat_events.text_response option
      }
    (* A lost PATCH makes the body unknown. Keep the owner of text that
       may still be present, separately from the trail or progress notice. *)

type t =
  { nonce : Rest.nonce
  ; standing : standing
  }

type writer =
  { calls : Calls.t
  ; receipt : Receipt.t
  ; first_preview : Keeper_chat_reply_draft.First_preview.t
  }

let not_requested nonce = { nonce; standing = Not_requested }

let created_id t =
  match t.standing with
  | Created { id; _ } -> Some id
  | Not_requested | Preview_refused | Unanswered _ -> None
;;

let holds_text t =
  match t.standing with
  | Created { held_response; _ } -> Option.is_some held_response
  | Not_requested | Preview_refused | Unanswered _ -> false
;;

(* ------------------------------------------------------------------ *)
(* The live draft *)

let progress_notice = "응답을 준비하고 있습니다."

(* The body, and the response whose words it shows. *)
let drawn ~retire ~trail draft =
  let trail = Keeper_chat_tool_trail.fenced trail in
  match Laws.retire retire (Option.is_some trail) with
  | Laws.Clear_text -> progress_notice, None
  | Laws.Replace_trail | Laws.No_change ->
    let content, shows_words = Text.live draft ~trail in
    ( content
    , if shows_words then Keeper_chat_reply_draft.preview_response draft else None )
;;

let shown w ~id ~content ~response =
  Calls.preview_sent w.calls;
  if Option.is_some response then Keeper_chat_reply_draft.First_preview.acknowledged w.first_preview;
  Created { id; confirmed = Some content; held_response = response }
;;

(* Only a provider pause leaves this preview slot available. *)
let after_failed_post w error ~unchanged ~refused ~uncertain =
  Calls.remember_limit w.calls error;
  Log.Keeper.warn "keeper_chat_discord: streaming POST failed: %s"
    (Format.asprintf "%a" Rest.pp_error error);
  match error with
  | Rest.Rate_limited _ ->
    Calls.preview_sent w.calls;
    unchanged
  | Rest.Request_refused _
  | Rest.Delivery_withdrawn
  | Rest.Delivery_unverified
  | Rest.Network _
  | Rest.Http_status _
  | Rest.Discord_api _
  | Rest.Other _ ->
    if Rest.rejected_before_effect error then refused else Unanswered uncertain
;;

let post w t content =
  Calls.post w.calls (Receipt.text_flight w.receipt) ~nonce:t.nonce ~content
;;

let first_post w t ~content owner =
  match post w t content with
  | Ok id -> shown w ~id ~content ~response:(Some owner)
  | Error error ->
    after_failed_post w error ~unchanged:t.standing ~refused:Preview_refused
      ~uncertain:(Retry_available owner)
;;

let second_post w t ~first ~content owner =
  match post w t content with
  | Error error ->
    after_failed_post w error ~unchanged:t.standing
      ~refused:(Unanswered (Retry_spent (first, None)))
      ~uncertain:(Retry_spent (first, Some owner))
  | Ok id ->
    (* A nonce can return the previously landed, shorter draft. *)
    (match
       Calls.edit w.calls (Receipt.text_flight w.receipt) ~message_id:id ~content
     with
     | Ok () -> shown w ~id ~content ~response:(Some owner)
     | Error error ->
       Calls.remember_limit w.calls error;
       Calls.preview_sent w.calls;
       Log.Keeper.warn "keeper_chat_discord: retried POST PATCH failed: %s"
         (Format.asprintf "%a" Rest.pp_error error);
       Created { id; confirmed = None; held_response = Some owner })
;;

let redraw w t ~id ~held_response ~retire ~delay ~content response =
  match
    Calls.edit_preview w.calls (Receipt.text_flight w.receipt) ~retire ~delay
      ~message_id:id ~content
  with
  | Ok () -> shown w ~id ~content ~response
  | Error error ->
    Log.Keeper.warn "keeper_chat_discord: streaming PATCH failed (msg=%s): %s" id
      (Format.asprintf "%a" Rest.pp_error error);
    if Rest.rejected_before_effect error
    then t.standing
    else (
      let held_response =
        match response with
        | Some _ -> response
        | None -> held_response
      in
      Created { id; confirmed = None; held_response })
;;

let show w t ~retire ~trail draft =
  (* Only draw a growing preview once a write is possible. *)
  let when_due write =
    match Calls.preview_delay w.calls ~retire with
    | None -> t
    | Some delay ->
      let content, response = drawn ~retire ~trail draft in
      { t with standing = write ~delay ~content response }
  in
  match t.standing with
  | Preview_refused | Unanswered (Retry_spent _) -> t
  | Not_requested ->
    when_due (fun ~delay:_ ~content response ->
      Option.fold response ~none:t.standing ~some:(first_post w t ~content))
  | Unanswered (Retry_available first) ->
    when_due (fun ~delay:_ ~content response ->
      Option.fold response ~none:t.standing ~some:(second_post w t ~first ~content))
  | Created { id; confirmed; held_response } ->
    when_due (fun ~delay ~content response ->
      if
        String.equal content ""
        || (confirmed = Some content && held_response = response)
      then t.standing
      else redraw w t ~id ~held_response ~retire ~delay ~content response)
;;

(* ------------------------------------------------------------------ *)
(* The answer *)

let send_text w content =
  Calls.send_text w.calls (Receipt.text_flight w.receipt) content
;;

let send_part w content =
  Receipt.observe w.receipt
    (Receipt.unless_cancelled w.receipt ~may_exist:false (fun () -> send_text w content))
;;

(* The channel no longer takes this answer, so its first half goes too:
   left there, it would read as the whole. *)
let retire_draft w message_id =
  match Calls.delete w.calls ~message_id with
  | Ok () -> true
  | Error _ ->
    Log.Keeper.warn "keeper_chat_discord: deletion of the withdrawn draft was not confirmed";
    false
;;

let rewrite w ~may_exist message_id content =
  let result, draft_gone =
    Receipt.unless_cancelled w.receipt ~may_exist (fun () ->
      let result =
        Calls.deliver w.calls (fun () ->
          Calls.edit w.calls (Receipt.text_flight w.receipt) ~message_id ~content)
      in
      let gone =
        match result with
        | Error error when Calls.withdrawn error -> retire_draft w message_id
        | Ok () | Error _ -> false
      in
      result, gone)
  in
  Receipt.observe w.receipt ~may_exist:(may_exist && not draft_gone) result
;;

let write_first w t ~selected content =
  let is_selected response = Some response = selected in
  match t.standing with
  | Not_requested | Preview_refused -> send_part w content
  | Created { id; held_response; _ } ->
    rewrite w ~may_exist:(Option.exists is_selected held_response) id content
  | Unanswered retry ->
    (* The nonce can return a shorter draft or a new message containing
       the full text. Only a successful PATCH confirms the head. *)
    let may_exist =
      match retry with
      | Retry_available first -> is_selected first
      | Retry_spent (first, second) ->
        is_selected first || Option.exists is_selected second
    in
    (match
       Receipt.unless_cancelled w.receipt ~may_exist (fun () ->
         Calls.deliver w.calls (fun () -> post w t content))
     with
     | Ok id -> rewrite w ~may_exist:true id content
     | Error error ->
       Log.Keeper.warn "keeper_chat_discord: final POST failed: %s"
         (Format.asprintf "%a" Rest.pp_error error);
       Receipt.observe w.receipt ~may_exist (Error error))
;;

let write w t ~selected ~text ~trail =
  let chunks, supplement = Text.final_parts ~text ~trail in
  let rec send_rest = function
    | content :: rest -> Result.bind (send_part w content) (fun () -> send_rest rest)
    | [] -> Option.fold supplement ~none:(Ok ()) ~some:(send_text w)
  in
  match chunks with
  | [] -> Ok ()
  | first :: rest ->
    Result.bind (write_first w t ~selected first) (fun () -> send_rest rest)
;;
