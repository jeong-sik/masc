(* See [keeper_chat_slack_live.mli]. *)

open Keeper_chat_slack_stream
module Api = Slack_chat_stream
module Calls = Keeper_chat_slack_calls
module Deck = Keeper_chat_slack_deck
module First_preview = Keeper_chat_reply_draft.First_preview
module Post = Keeper_chat_slack_post
module Questions = Keeper_chat_slack_questions
module Receipt = Keeper_chat_slack_receipt
module Text = Keeper_chat_slack_text

type t =
  { transport : stream_transport option
  ; calls : Calls.t
  ; receipt : Receipt.t
  ; first_preview : First_preview.t
  ; questions : Questions.t
  ; mentionable : string list
  ; extra_mentionable : unit -> string list
  ; mutable stream : stream
  ; mutable deck : Deck.t
  ; mutable earlier : string list
      (* The stream messages this run ended before the one it writes to now:
         past 50 cards, or when Slack ended one. Newest first. *)
  ; mutable mentions : string list  (* whom the text on the stream may mention *)
  }

let not_started = function
  | Some (_ : stream_transport) -> Not_started
  | None -> Unavailable
;;

let create ?transport ~calls ~receipt ~questions ~mentionable ~extra_mentionable () =
  { transport
  ; calls
  ; receipt
  ; first_preview = First_preview.create `Slack
  ; questions
  ; mentionable
  ; extra_mentionable
  ; stream = not_started transport
  ; deck = Deck.create ()
  ; earlier = []
  ; mentions = mentionable
  }
;;

let stream t = t.stream
let mentions t = t.mentions
let current_mentions t = Post.merge_mentionable t.mentionable (t.extra_mentionable ())

(* The close decision is made at each write, including stream
   replacements, after pacing and under the thread's status lock. *)
let last_session_status t =
  if Questions.reply_waits t.questions
  then Post.Session_suspended
  else Post.Session_active
;;

let last_plan_phase t =
  if Questions.reply_waits t.questions then Plan_awaiting_approval else Plan_completed
;;

let working_phase t =
  match Questions.plan_phase t.questions with
  | Some phase -> phase
  | None ->
    if Questions.reply_waits t.questions then Plan_awaiting_approval else Plan_working
;;

let nothing_open t = not (Deck.any_open t.deck || Questions.any_open t.questions)

(* ------------------------------------------------------------------ *)
(* Ending a message *)

(* Keep the stream available to {!stop_interrupted} while its stop is
   waiting for a session write or authorization. Once the POST starts,
   an interrupted discard must not repeat a possibly applied stop or
   bypass Retry-After. A returned refusal still proceeds to deletion. *)
let stop_before_delete t (transport : stream_transport) ~ts ~session_status ~next =
  match
    transport.stop_stream ~wait:Api.Wait_once ~ts ~chunks:[] ~blocks:[] ~session_status
  with
  | result ->
    t.stream <- next;
    Result.iter_error (log_failed_call "chat.stopStream") result
  | exception exn when Calls.stop_was_posted t.calls ->
    t.stream <- next;
    raise exn
;;

(* Only an acknowledged deletion rules out a surviving copy.
   Keep the session [processing] and carry cards to the replacement. *)
let replace t =
  Calls.restart_preview t.calls;
  let delete transport ts text_state =
    stop_before_delete t transport ~ts ~session_status:Post.Session_processing
      ~next:Not_started;
    match transport.delete_stream ~ts with
    | Ok () -> Receipt.retract_preview t.receipt
    | Error failure ->
      let may_remain wire before_append error =
        t.stream <- Unconfirmed_preview { response = None; wire; before_append; error }
      in
      (match text_state with
       | No_text -> ()
       | Streaming_text { wire; _ } -> may_remain wire None failure
       | Text_uncertain { wire; confirmed; error; _ } -> may_remain wire confirmed error);
      log_failed_delete ~what:"replaced stream" ts failure
  in
  match t.transport, t.stream with
  | Some transport, Open { ts; card_ids; text_state; _ } ->
    Deck.carry t.deck card_ids;
    delete transport ts text_state
  | Some transport, Stopped_by_user { ts; text_state; _ } -> delete transport ts text_state
  | Some _, Unconfirmed_preview preview ->
    t.stream <- Unconfirmed_preview { preview with response = None }
  | None, _ | Some _, (Not_started | Finished | Unavailable) -> ()
;;

let retire_text t = if stream_has_markdown t.stream then replace t

let discard t =
  Deck.carry_none t.deck;
  Calls.restart_preview t.calls;
  match t.transport with
  | None -> Ok ()
  | Some transport ->
    let current =
      match t.stream with
      | Open { ts; _ } | Stopped_by_user { ts; _ } ->
        (* Slack refuses to delete a message that is still streaming
           ([cant_delete_message]) and deletes it once the stream stops,
           right after (RFC §6). The messages before it were stopped when
           the run moved on from them. *)
        stop_before_delete t transport ~ts ~session_status:(last_session_status t)
          ~next:Finished;
        [ ts ]
      | Not_started | Finished | Unavailable | Unconfirmed_preview _ -> []
    in
    let messages = List.rev_append t.earlier current in
    t.earlier <- [];
    List.fold_left
      (fun settled ts ->
         match transport.delete_stream ~ts with
         | Ok () -> settled
         | Error error ->
           log_failed_delete ~what:"stream" ts error;
           (match settled with
            | Ok () -> Error error
            | Error _ -> settled))
      (Ok ())
      messages
;;

let start_run t =
  First_preview.run_started t.first_preview;
  Result.iter_error
    (fun error ->
       Log.Keeper.warn "keeper_chat_slack: stale stream cleanup failed: %s"
         (Format.asprintf "%a" Post.pp_error error))
    (discard t);
  t.stream <- not_started t.transport;
  t.deck <- Deck.create ()
;;

(* ------------------------------------------------------------------ *)
(* Cards *)

let opened t ~ts ~cards ~plan_phase ~text_state =
  Deck.started_with t.deck cards;
  let message =
    { ts
    ; card_ids = List.map card_id cards
    ; has_plan = Option.is_some plan_phase
    ; plan_phase
    ; text_state
    }
  in
  t.stream <- Open message;
  message
;;

(* A new message carries every card still open, then [also]. With none there is
   nothing to start. *)
let start_with_cards t (transport : stream_transport) ~also =
  match Deck.for_next_message t.deck ~also with
  | [] -> t.stream <- Not_started
  | _ :: _ as cards ->
    let phase = working_phase t in
    (match transport.start_stream ~chunks:(plan_chunk phase :: task_chunks cards) with
     | Ok ts ->
       ignore
         (opened t ~ts ~cards ~plan_phase:(Some phase) ~text_state:No_text : open_stream)
     | Error error ->
       (* A start Slack may have applied is not sent again: a second
          stream message would repeat the first. *)
       log_failed_call "chat.startStream" error;
       t.stream <- Unavailable)
;;

let on_next_message t transport ~ended ~also =
  t.earlier <- ended :: t.earlier;
  start_with_cards t transport ~also
;;

let is_on message card = List.mem (card_id card) message.card_ids

(* Slack would drop the card past its limit: this message ends,
   with its cards as they now are, and a new one carries the open
   cards on. Keep the session [suspended] while an approval is
   pending, otherwise [processing]. *)
let roll_over t (transport : stream_transport) message shown =
  let { ts; card_ids; _ } = message in
  Deck.not_taken t.deck (List.filter (is_on message) shown);
  let held = Deck.untaken t.deck card_ids in
  let session_status =
    if Questions.any_open t.questions || Questions.reply_waits t.questions
    then Post.Session_suspended
    else Post.Session_processing
  in
  let stop ~wait ~chunks =
    transport.stop_stream ~wait ~ts ~chunks ~blocks:[] ~session_status
  in
  (* The closed cards may or may not be on the ended message; a
     card shown complete twice is better than one left running. *)
  let go_on_with_held () = on_next_message t transport ~ended:ts ~also:(closed_cards held) in
  match stop ~wait:Api.Wait_once ~chunks:(task_chunks held) with
  | Ok () ->
    Deck.taken t.deck held;
    on_next_message t transport ~ended:ts ~also:[]
  | Error Api.Stopped_by_user -> t.stream <- stopped_by_person message
  | Error
      (( Api.Not_in_streaming_state
       | Api.Rate_limited _
       | Api.Server_error _
       | Api.Transport _ ) as error) ->
    log_failed_call "chat.stopStream" error;
    go_on_with_held ()
  | Error ((Api.Streaming_mode_mismatch | Api.Rejected _) as error) ->
    (* Slack took none of it: a stop with no card still ends the
       message, which would show streaming until Slack ends it. *)
    log_failed_call "chat.stopStream" error;
    Result.iter_error
      (log_failed_call "chat.stopStream")
      (stop ~wait:Api.Return_at_once ~chunks:[]);
    go_on_with_held ()
;;

let append_cards t (transport : stream_transport) message shown =
  let { ts; plan_phase; _ } = message in
  let card_ids =
    message.card_ids
    @ List.filter_map
        (fun card -> if is_on message card then None else Some (card_id card))
        shown
  in
  let works_again =
    message.has_plan
    && List.exists card_is_open shown
    && plan_phase <> Some Plan_working
    && not (Questions.any_open t.questions)
  in
  let title, plan_phase =
    if works_again then [ plan_chunk Plan_working ], Some Plan_working else [], plan_phase
  in
  match transport.append_stream ~ts ~chunks:(title @ task_chunks shown) with
  | Ok () ->
    Deck.taken t.deck shown;
    t.stream <- Open { message with card_ids; plan_phase }
  | Error Api.Not_in_streaming_state ->
    (* Slack ends a stream 10 minutes after it starts. A card that
       closed without Slack taking it goes on the new message too:
       the ended one shows it as Slack left it. *)
    Deck.not_taken t.deck shown;
    on_next_message t transport ~ended:ts
      ~also:(closed_cards (Deck.untaken t.deck card_ids))
  | Error Api.Stopped_by_user -> t.stream <- stopped_by_person message
  | Error
      (( Api.Streaming_mode_mismatch
       | Api.Rate_limited _
       | Api.Rejected _
       | Api.Server_error _
       | Api.Transport _ ) as error) ->
    (* The message's last call carries these cards again. *)
    log_failed_call "chat.appendStream" error;
    Deck.not_taken t.deck shown;
    t.stream <- Open { message with card_ids }
;;

let show_cards t event =
  match t.transport, Deck.on_event t.deck event with
  | None, _ | Some _, [] -> ()
  | Some transport, (_ :: _ as changed) ->
    (match t.stream with
     | Unavailable | Unconfirmed_preview _ | Finished | Stopped_by_user _ ->
       (* The person stopped the stream: masc writes no more cards on it
          (RFC §3.3). *)
       ()
     | Not_started ->
       if List.exists card_is_open changed then start_with_cards t transport ~also:[]
     | Open message ->
       (* A card closed on an earlier message stays there; a card still
          open was written again on this one. *)
       let shown = List.filter (fun card -> is_on message card || card_is_open card) changed in
       let added = List.filter (fun card -> not (is_on message card)) shown in
       if List.is_empty shown
       then ()
       else if List.length message.card_ids + List.length added > max_cards_per_message
       then roll_over t transport message shown
       else append_cards t transport message shown)
;;

let show_phase t phase =
  match t.transport, t.stream with
  | Some transport, Open message when message.has_plan && message.plan_phase <> Some phase ->
    (match transport.append_stream ~ts:message.ts ~chunks:[ plan_chunk phase ] with
     | Ok () -> t.stream <- Open { message with plan_phase = Some phase }
     | Error Api.Stopped_by_user -> t.stream <- stopped_by_person message
     | Error
         (( Api.Not_in_streaming_state
          | Api.Streaming_mode_mismatch
          | Api.Rate_limited _
          | Api.Rejected _
          | Api.Server_error _
          | Api.Transport _ ) as error) -> log_failed_call "chat.appendStream" error)
  | None, _
  | ( Some _
    , ( Open _
      | Not_started
      | Finished
      | Unavailable
      | Unconfirmed_preview _
      | Stopped_by_user _ ) ) -> ()
;;

(* ------------------------------------------------------------------ *)
(* The growing text *)

(* The first preview and the one after a card stream expires have the
   same delivery semantics. A lost start cannot be appended to or deleted. *)
let start_with_text t (transport : stream_transport) ~response ~wire ~cards ~phase =
  let plan_phase =
    match cards with
    | [] -> None
    | _ :: _ -> Some (Option.value (Questions.plan_phase t.questions) ~default:phase)
  in
  let chunks =
    Option.to_list (Option.map plan_chunk plan_phase)
    @ task_chunks cards
    @ [ Api.Markdown_text wire ]
  in
  match transport.start_stream ~chunks with
  | Ok ts ->
    Calls.preview_sent t.calls;
    First_preview.acknowledged t.first_preview;
    let text_state = Streaming_text { response; wire } in
    ignore (opened t ~ts ~cards ~plan_phase ~text_state : open_stream)
  | Error error ->
    log_failed_call "chat.startStream" error;
    t.stream
    <- (match stream_refusal error with
        | Maybe_applied error ->
          Unconfirmed_preview
            { response = Some response; wire; before_append = None; error }
        | Ended_by_slack | Method_paused | Applied_nothing | Stop_delivery _ -> Unavailable)
;;

(* [confirmed]: the text that Slack acknowledged on this message before.
   [expired]: what to do when Slack has ended the message. *)
let append_text t (transport : stream_transport) message ~chunks ~plan_phase ~response ~wire
    ~confirmed ~expired =
  match transport.append_stream ~ts:message.ts ~chunks with
  | Ok () ->
    Calls.preview_sent t.calls;
    First_preview.acknowledged t.first_preview;
    t.stream
    <- Open { message with plan_phase; text_state = Streaming_text { response; wire } }
  | Error Api.Stopped_by_user -> t.stream <- stopped_by_person message
  | Error Api.Not_in_streaming_state -> expired ()
  | Error
      (( Api.Rate_limited _
       | Api.Rejected _
       | Api.Streaming_mode_mismatch
       | Api.Server_error _
       | Api.Transport _ ) as error) ->
    log_failed_call "chat.appendStream" error;
    Calls.preview_sent t.calls;
    (match stream_refusal error with
     | Maybe_applied error ->
       t.stream
       <- Open
            { message with
              text_state = Text_uncertain { response; wire; confirmed; error }
            }
     | Ended_by_slack | Method_paused | Applied_nothing | Stop_delivery _ -> ())
;;

let add_first_text t transport message ~response ~wire =
  let completes =
    message.has_plan && nothing_open t && message.plan_phase <> Some Plan_completed
  in
  let title, plan_phase =
    if completes
    then [ plan_chunk Plan_completed ], Some Plan_completed
    else [], message.plan_phase
  in
  append_text t transport message ~response ~wire ~plan_phase ~confirmed:None
    ~chunks:(title @ [ Api.Markdown_text wire ])
    ~expired:(fun () ->
      let cards = closed_cards (Deck.untaken t.deck message.card_ids) in
      t.earlier <- message.ts :: t.earlier;
      t.stream <- Not_started;
      start_with_text t transport ~response ~wire ~cards ~phase:Plan_completed)
;;

let extend_text t (transport : stream_transport) message ~response ~owner ~shown ~wire =
  let added =
    String.sub wire (String.length shown) (String.length wire - String.length shown)
  in
  append_text t transport message ~response ~wire ~plan_phase:message.plan_phase
    ~confirmed:(Some shown)
    ~chunks:[ Api.Markdown_text added ]
    ~expired:(fun () ->
      Deck.carry t.deck message.card_ids;
      t.stream <- Not_started;
      Calls.restart_preview t.calls;
      match transport.delete_stream ~ts:message.ts with
      | Ok () -> ()
      | Error error ->
        (* Slack refused the added text. Only the last acknowledged
           prefix may remain, owned by its original response. *)
        t.stream
        <- Unconfirmed_preview
             { response = Some owner; wire = shown; before_append = None; error };
        log_failed_delete ~what:"expired text stream" message.ts error)
;;

(* The completed words of the draft as Slack would show them. [None] when there
   are none, or when they pass what the answer's first piece may hold. *)
let wire_of_draft t draft =
  match Text.without_trailing_space (Keeper_chat_reply_draft.stable_preview draft) with
  | "" -> None
  | words ->
    if not (stream_has_markdown t.stream) then t.mentions <- current_mentions t;
    (* A chart fence streams only once it is whole, and then as a chart
       at the end, not as code. *)
    let drawn = Text.draw_reply ~open_fence:Keeper_chat_slack_chart.Hold words in
    let preview = Text.without_trailing_space drawn.text in
    let wire = Text.markdown_of_text ~allow_subteam:true ~mentionable:t.mentions preview in
    (* The limit as [reply_pieces] counts it, every mention escaped: text
       past the answer's first piece would not be its prefix. *)
    let fits =
      Text.fallback_chars preview + Text.fallback_chars drawn.visual_fallback
      <= Text.slack_post_text_limit
      && Slack_limits.utf_16_units
           (Text.markdown_of_text ~allow_subteam:false ~mentionable:[] preview)
         <= Slack_limits.markdown_text_chars
    in
    if fits && not (String.equal wire "") then Some wire else None
;;

let show_text t ~response draft =
  (* Check the budget before rendering the growing draft, resolving
     mentions or parsing chart fences. The final write has its own path. *)
  let when_due ~starting show =
    if Calls.preview_is_due t.calls ~starting then Option.iter show (wire_of_draft t draft)
  in
  match t.transport, t.stream with
  | None, _
  | ( Some _
    , ( Unavailable
      | Unconfirmed_preview _
      | Finished
      | Stopped_by_user _
      | Open { text_state = Text_uncertain _; _ } ) ) -> ()
  | Some transport, Not_started ->
    when_due ~starting:true (fun wire ->
      start_with_text t transport ~response ~wire
        ~cards:(Deck.for_fresh_message t.deck ~also:[])
        ~phase:(if nothing_open t then Plan_completed else Plan_working))
  | Some transport, Open ({ text_state = No_text; _ } as message) ->
    when_due ~starting:false (fun wire -> add_first_text t transport message ~response ~wire)
  | ( Some transport
    , Open
        ({ text_state = Streaming_text { response = owner; wire = shown }; _ } as message) )
    ->
    when_due ~starting:false (fun wire ->
      if
        Keeper_chat_events.same_text_response owner response
        && String.length wire > String.length shown
        && String.starts_with ~prefix:shown wire
      then extend_text t transport message ~response ~owner ~shown ~wire)
;;

(* ------------------------------------------------------------------ *)
(* The last message *)

type line = stream_transport

type place =
  | On_message of line * open_stream
  | On_new_message of line
  | May_be_shown of Post.error
  | Off_stream

let place t =
  match t.transport, t.stream with
  | Some transport, Open message -> On_message (transport, message)
  | Some transport, Stopped_by_user { ts; has_plan; plan_phase; text_state } ->
    (* No card goes on a stream the person stopped. *)
    On_message (transport, { ts; card_ids = []; has_plan; plan_phase; text_state })
  | Some transport, Not_started -> On_new_message transport
  | Some _, Unconfirmed_preview { error; _ } -> May_be_shown error
  | None, _ | Some _, (Finished | Unavailable) -> Off_stream
;;

let fail_cards t = Deck.fail_open t.deck
let fresh_cards t = Deck.for_fresh_message t.deck ~also:[]

(* A successful terminal start leaves a real stream until stop succeeds.
   Keep its identity while the final stop is pending, even for cards alone. *)
let start_last ?acknowledge t (line : line) ~cards ~plan_phase ~wire =
  let chunks =
    Option.to_list (Option.map plan_chunk plan_phase)
    @ task_chunks cards
    @ text_chunks wire
  in
  Receipt.stream ?acknowledge t.receipt ~chunks ~blocks:[] (fun () ->
    line.start_stream ~chunks)
  |> Result.map (fun ts ->
    let text_state =
      if String.equal wire ""
      then No_text
      else Streaming_text { response = Keeper_chat_events.Server_text; wire }
    in
    opened t ~ts ~cards ~plan_phase ~text_state)
;;

let delete_last t (line : line) message =
  let deleted = line.delete_stream ~ts:message.ts in
  if Result.is_ok deleted then t.stream <- Finished;
  deleted
;;

let finish t (line : line) message ~chunks ~blocks =
  let { ts; card_ids; _ } = message in
  let held = task_chunks (Deck.untaken t.deck card_ids) in
  let session_status = last_session_status t in
  let end_with chunks =
    match
      line.stop_stream ~wait:Api.Return_at_once ~ts ~chunks ~blocks:[] ~session_status
    with
    | Ok () -> t.stream <- Finished
    | Error error -> log_failed_call "chat.stopStream" error
  in
  match
    Receipt.stream t.receipt ~chunks ~blocks (fun () ->
      line.stop_stream ~wait:Api.Wait_once ~ts ~chunks:(held @ chunks) ~blocks
        ~session_status)
  with
  | Ok () ->
    t.stream <- Finished;
    Ended_as_asked
  | Error error ->
    log_failed_call "chat.stopStream" error;
    (match stream_refusal error with
     | Ended_by_slack ->
       t.stream <- Finished;
       Refused
     | Method_paused -> Refused
     | Applied_nothing ->
       (* What the call carried goes out another way. The stream still
          ends, with its cards as they now are, or it would show streaming
          until Slack ends it. *)
       end_with held;
       Refused
     | Maybe_applied error -> Failed error
     | Stop_delivery error ->
       (* A complete text survives a refused feedback block. A draft
          stays provisional until the last piece has been confirmed. *)
       let withdraw preview =
         (match discard t with
          | Ok () -> Receipt.retract_preview t.receipt
          | Error _ -> Receipt.remember t.receipt preview);
         Withdrawn error
       in
       (match Receipt.pending t.receipt with
        | Connector_laws.Confirmed_reply _ ->
          end_with [];
          Failed error
        | Connector_laws.Awaiting_reply preview -> withdraw preview
        | Connector_laws.No_pending_reply -> withdraw Connector_laws.No_evidence))
;;

(* Slack would otherwise show the stream open until its 10 minutes run out.
   Nothing here waits out a rate limit: the call ends within its request
   timeout. *)
let stop_interrupted t =
  let stop (transport : stream_transport) ~ts ~card_ids =
    if not (Calls.stop_waits_out_a_limit t.calls)
    then (
      Deck.fail_open t.deck;
      match
        transport.stop_stream ~wait:Api.Return_at_once ~ts
          ~chunks:(task_chunks (Deck.untaken t.deck card_ids))
          ~blocks:[] ~session_status:(last_session_status t)
      with
      | Ok () -> t.stream <- Finished
      | Error error -> log_failed_call "chat.stopStream" error)
  in
  match t.transport, t.stream with
  | Some transport, Open { ts; card_ids; _ } -> stop transport ~ts ~card_ids
  | Some transport, Stopped_by_user { ts; _ } -> stop transport ~ts ~card_ids:[]
  | None, _ | Some _, (Not_started | Finished | Unavailable | Unconfirmed_preview _) -> ()
;;
