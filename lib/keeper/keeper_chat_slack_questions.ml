(* See [keeper_chat_slack_questions.mli]. *)

module Approval = Keeper_chat_slack_approval
module Post = Keeper_chat_slack_post
module String_map = Map.Make (String)

type poster =
  wait:Slack_rest_client.rate_limit_wait ->
  content:string ->
  blocks:Yojson.Safe.t list ->
  (string, Post.error) result

type editor =
  ts:string -> content:string -> blocks:Yojson.Safe.t list -> (unit, Post.error) result

type t =
  { keeper_name : string
  ; base_path : string option
  ; now : unit -> float
  ; waits : tool_call_id:string -> approval_id:string -> bool
  ; post : pending:(unit -> bool) -> poster option
  ; edit : editor option
  ; context : Approval.approval_context option
  ; mutable opened : (string * string) list  (* approval id, tool call id *)
  ; mutable cards : Approval.posted_approval String_map.t
  ; mutable registered : string list
  ; mutable reply_waits : bool
  }

let create ~keeper_name ~now ~waits ~post ?base_path ?edit ?context () =
  { keeper_name
  ; base_path
  ; now
  ; waits
  ; post
  ; edit
  ; context
  ; opened = []
  ; cards = String_map.empty
  ; registered = []
  ; reply_waits = false
  }
;;

let waits t ~tool_call_id ~approval_id = t.waits ~tool_call_id ~approval_id
let is_open t approval_id = List.mem_assoc approval_id t.opened
let any_open t = not (List.is_empty t.opened)
let reply_waits t = t.reply_waits
let set_reply_waits t waits = t.reply_waits <- waits

(* A button answers only its own question. Posting it or editing a
   previous card can suspend while another question is answered. Keep
   the card until its settlement event, but title only live questions. *)
let plan_phase t =
  let has_card (approval_id, tool_call_id) =
    if t.waits ~tool_call_id ~approval_id
    then Some (String_map.mem approval_id t.cards)
    else None
  in
  match Connector_laws.approval_hint_for (List.filter_map has_card t.opened) with
  | None -> None
  | Some Connector_laws.On_dashboard ->
    Some Keeper_chat_slack_stream.Plan_awaiting_dashboard_approval
  | Some Connector_laws.On_cards -> Some Keeper_chat_slack_stream.Plan_awaiting_approval
;;

(* ------------------------------------------------------------------ *)
(* A question *)

let forget t approval_id =
  t.registered <- List.filter (fun id -> not (String.equal id approval_id)) t.registered
;;

let register t ~tool_call_id ~approval_id ~tool_call_name =
  match t.context with
  | None -> ()
  | Some { Approval.channel_id; thread_ts; registration } ->
    Slack_tool_approval.register_prompt ~approval_id ~tool_call_id
      ~keeper_name:t.keeper_name ~tool_call_name ~channel_id ?registration ?thread_ts
      ~now:(t.now ()) ();
    t.registered <- approval_id :: t.registered
;;

let posted t ~approval_id ~tool_call_name ts =
  t.cards <- String_map.add approval_id { Approval.ts; tool_call_name } t.cards;
  if Option.is_some t.context
  then Slack_tool_approval.attach_message_ts ~approval_id ~message_ts:ts
;;

let not_posted t ~approval_id error =
  if Option.is_some t.context
  then (
    Slack_tool_approval.remove_prompt ~approval_id;
    forget t approval_id);
  Log.Keeper.warn
    "keeper_chat_slack: failed to post tool approval prompt approval_id=%s: %s"
    approval_id
    (Format.asprintf "%a" Post.pp_error error)
;;

let post_card t (post : poster) ~tool_call_id ~approval_id ~tool_call_name ~args ~question
    ~because =
  match
    Slack_tool_approval.prompt_blocks ~keeper_name:t.keeper_name ~approval_id ~tool_call_name
      ~args ~question ~because
  with
  | None ->
    Log.Keeper.warn
      "keeper_chat_slack: approval prompt omitted (value passes Slack limit) approval_id=%s"
      approval_id
  | Some blocks ->
    register t ~tool_call_id ~approval_id ~tool_call_name;
    let content = Slack_tool_approval.prompt_fallback_text ~tool_call_name ~question in
    (* This authorization covers one attempt. A 429 leaves the
       request available through the Dashboard or TUI. *)
    (match post ~wait:Slack_rest_client.Return_at_once ~content ~blocks with
     | Ok ts -> posted t ~approval_id ~tool_call_name ts
     | Error error -> not_posted t ~approval_id error)
;;

let ask t ~tool_call_id ~approval_id ~tool_call_name ~args ~question ~because =
  if not (is_open t approval_id) then t.opened <- (approval_id, tool_call_id) :: t.opened;
  if not (String_map.mem approval_id t.cards)
  then
    Option.iter
      (fun post ->
         post_card t post ~tool_call_id ~approval_id ~tool_call_name ~args ~question ~because)
      (t.post ~pending:(fun () -> t.waits ~tool_call_id ~approval_id))
;;

(* ------------------------------------------------------------------ *)
(* Its end *)

(* A gateway that claimed a stale question may already have consumed
   the prompt. Only transports without a registry still own such a card. *)
let owns_card t (prompt : Slack_tool_approval.active_prompt option) =
  match prompt with
  | Some { settlement = Slack_tool_approval.Settled_via_slack _; _ } -> false
  | Some
      { settlement =
          Slack_tool_approval.Open | Slack_tool_approval.Timed_out_pending_late _
      ; _
      } -> true
  | None -> Option.is_none t.context
;;

let remove_buttons t ~outcome_label { Approval.ts; tool_call_name } =
  match t.edit with
  | None -> ()
  | Some edit ->
    let blocks =
      Slack_tool_approval.settled_blocks ~tool_call_name ~outcome_label ~actor:None
    in
    let content =
      Slack_tool_approval.settled_fallback_text ~tool_call_name ~outcome_label ~actor:None
    in
    Result.iter_error
      (fun error ->
         Log.Keeper.warn
           "keeper_chat_slack: approval message chat.update failed ts=%s: %s" ts
           (Format.asprintf "%a" Post.pp_error error))
      (edit ~ts ~content ~blocks)
;;

let settle t ~approval_id (outcome : Keeper_chat_events.approval_settlement) =
  let prompt =
    match t.context with
    | None -> None
    | Some _ ->
      (match outcome with
       | Keeper_chat_events.Timed_out ->
         (* The stream may deliver this settlement long after the gate
            timed out. Receiving it cannot start a fresh interval. *)
         let expires_at =
           match t.base_path, List.assoc_opt approval_id t.opened with
           | Some base_path, Some tool_call_id ->
             Keeper_late_approval.pending_deadline (Keeper_late_approval.shared ())
               ~base_path ~keeper_name:t.keeper_name ~tool_call_id ~approval_id
           | None, _ | Some _, None -> None
         in
         Slack_tool_approval.mark_timed_out ~now:(t.now ()) ~expires_at ~approval_id
       | Keeper_chat_events.Answered_approve
       | Keeper_chat_events.Answered_deny
       | Keeper_chat_events.Remembered_approve
       | Keeper_chat_events.Remembered_deny
       | Keeper_chat_events.Remembered_withheld
       | Keeper_chat_events.Stopped_after_approval _
       | Keeper_chat_events.Displaced
       | Keeper_chat_events.Cancelled
       | Keeper_chat_events.Failed -> Slack_tool_approval.take_prompt ~approval_id)
  in
  forget t approval_id;
  t.opened <- List.remove_assoc approval_id t.opened;
  match String_map.find_opt approval_id t.cards with
  | None -> ()
  | Some card ->
    t.cards <- String_map.remove approval_id t.cards;
    if owns_card t prompt
    then
      remove_buttons t ~outcome_label:(Approval.approval_settlement_label outcome) card
;;

let withdraw t ~outcome_label =
  let cards = String_map.bindings t.cards in
  t.cards <- String_map.empty;
  t.opened <- [];
  let ours =
    List.filter_map
      (fun (approval_id, card) ->
         let prompt =
           Option.bind t.context (fun _ -> Slack_tool_approval.take_prompt ~approval_id)
         in
         if owns_card t prompt then Some card else None)
      cards
  in
  if Option.is_some t.context
  then List.iter (fun approval_id -> Slack_tool_approval.remove_prompt ~approval_id) t.registered;
  t.registered <- [];
  fun () -> List.iter (remove_buttons t ~outcome_label) ours
;;

let withdraw_all t ~outcome_label =
  t.reply_waits <- false;
  let edit_cards = withdraw t ~outcome_label in
  edit_cards ()
;;
