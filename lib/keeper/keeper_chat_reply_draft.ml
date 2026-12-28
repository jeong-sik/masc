(* See keeper_chat_reply_draft.mli for why the preview and the final are kept
   apart. *)

type completed_words =
  | Through_end
  | Before_word of string list

type preview =
  | Nothing_open
  | Writing of
      { response : Keeper_chat_events.text_response
      ; parts_rev : string list
      ; completed : completed_words
      }

type selection =
  | Selected of Keeper_chat_events.text_response
  | Prefix_candidate of Keeper_chat_events.text_response
  | No_selection

type settlement =
  { projection : Keeper_chat_blocks.connector_projection
  ; turn : Ids.Turn_ref.t
  ; selected : selection
  }

type t =
  { preview : preview
  ; settled : (settlement * Connector_laws.media_disposition) option
  }

type delivery =
  { projection : Keeper_chat_blocks.connector_projection option
  ; shown : Keeper_chat_blocks.connector_projection option
  ; selected_response : Keeper_chat_events.text_response option
  ; prefix_response : Keeper_chat_events.text_response option
  ; answer_turn : Ids.Turn_ref.t option
  ; media : Connector_laws.media_disposition
  }

let empty = { preview = Nothing_open; settled = None }

let stable_prefix s =
  let rec end_of_word i =
    if i < 0 then ""
    else
      match s.[i] with
      | ' ' | '\n' | '\r' | '\t' ->
        if i + 1 = String.length s then s else String.sub s 0 (i + 1)
      | _ -> end_of_word (i - 1)
  in
  end_of_word (String.length s - 1)

(* Of our four ASCII delimiters, only space can join the first scalar
   of a held word. CR, LF and tab break before it (UAX #29 GB3–5).
   If it joins, withhold the space and all its Prepend characters too,
   even when they arrived in earlier deltas (GB9, GB9a, GB9b). *)
let before_word parts ~first =
  let rec drop_prepend chunk stop rest =
    if stop = 0 then
      match rest with
      | [] -> []
      | previous :: older -> drop_prepend previous (String.length previous) older
    else
      let start = String_util.utf8_char_boundary chunk (stop - 1) in
      let u = Uchar.utf_decode_uchar (String.get_utf_8_uchar chunk start) in
      if Uucp.Break.grapheme_cluster u = `PP then drop_prepend chunk start rest
      else if stop = String.length chunk then chunk :: rest
      else String.sub chunk 0 stop :: rest
  in
  match parts with
  | chunk :: rest when String.ends_with ~suffix:" " chunk ->
    (match Uucp.Break.grapheme_cluster first with
     | `EX | `SM | `ZWJ -> drop_prepend chunk (String.length chunk - 1) rest
     | _ -> parts)
  | [] | _ :: _ -> parts

let completed_words parts previous delta =
  let prefix = stable_prefix delta in
  let offset = String.length prefix in
  if offset = String.length delta then Through_end
  else
    match offset, previous with
    | 0, Before_word _ -> previous
    | _, (Through_end | Before_word _) ->
      let parts = if offset = 0 then parts else prefix :: parts in
      let first = Uchar.utf_decode_uchar (String.get_utf_8_uchar delta offset) in
      Before_word (before_word parts ~first)

let forget_candidate = function
  | Some (({ selected = Prefix_candidate _; _ } as decision), media) ->
    Some ({ decision with selected = No_selection }, media)
  | (Some ({ selected = Selected _ | No_selection; _ }, _) | None) as settled -> settled

let append_text t ~response delta =
  if String.equal delta "" then t
  else
    let parts, stable, settled =
      match t.preview with
      | Writing w when Keeper_chat_events.same_text_response w.response response ->
        w.parts_rev, w.completed, t.settled
      | Writing _ | Nothing_open -> [], Through_end, forget_candidate t.settled
    in
    let completed = completed_words parts stable delta in
    { preview = Writing { response; parts_rev = delta :: parts; completed }; settled }

let tool_call_started t = { preview = Nothing_open; settled = forget_candidate t.settled }

let attempt_restarted t =
  { preview = Nothing_open; settled = Connector_laws.retire_settlement (forget_candidate t.settled) }

(* Each open word is held once, even when it spans many deltas. Only materialize
   the response when the connector can publish a preview or a final reply. *)
let text_of_parts = function
  | [] -> ""
  | [only] -> only
  | parts -> String.concat "" (List.rev parts)

let preview t =
  match t.preview with
  | Nothing_open -> ""
  | Writing { parts_rev; _ } -> text_of_parts parts_rev

let stable_preview t =
  match t.preview with
  | Nothing_open -> ""
  | Writing { completed = Through_end; parts_rev; _ }
  | Writing { completed = Before_word parts_rev; _ } -> text_of_parts parts_rev

let preview_response t =
  match t.preview with
  | Nothing_open -> None
  | Writing { response; _ } -> Some response

let settle t (details : Keeper_chat_events.reply_details) =
  let projection, media =
    Keeper_chat_blocks.connector_delivery
      ~turn_outcome:details.turn_outcome ~reply:(Some details.reply)
  in
  let selected =
    match projection with
    | Keeper_chat_blocks.Connector_status _ | Connector_no_visible_reply -> No_selection
    | Connector_text text | Connector_waiting_text text ->
      match preview_response t, details.terminal_stream_scope with
      | Some (Observed_response owner as response), Some scope
        when Int.equal owner.response_scope scope -> Selected response
      | Some (Observed_response _ as response), None -> Prefix_candidate response
      (* The server can replay its canonical answer in chunks without a
         provider scope. Only the complete replay identifies that answer. *)
      | Some Server_text, None when String.equal (preview t) text -> Selected Server_text
      | (Some Server_text | None), (Some _ | None)
      | Some (Observed_response _), Some _ -> No_selection
  in
  { t with settled = Some ({ projection; turn = details.turn_ref; selected }, media) }

let delivery ~reviewed t =
  let shown projection ~answer_turn =
    if reviewed && Option.is_none answer_turn then None else projection
  in
  match t.settled, t.preview with
  | Some ({ projection; turn; selected }, media), (Nothing_open | Writing _) ->
    let answer_turn =
      match projection with
      | Keeper_chat_blocks.Connector_text _ -> Some turn
      | Connector_waiting_text _ | Connector_status _ | Connector_no_visible_reply -> None
    in
    let selected_response, prefix_response = match selected with
      | Selected response -> Some response, Some response
      | Prefix_candidate response -> None, Some response
      | No_selection -> None, None
    in
    let projection = Some projection in
    { projection
    ; shown = shown projection ~answer_turn
    ; selected_response
    ; prefix_response
    ; answer_turn
    ; media
    }
  | None, preview ->
    (* A server-written reconciliation can be terminal without a provider
       settlement. Never select an empty server stream. Materialize it only
       once, even when the adapter also needs its response identity. *)
    let projection, selected_response =
      match preview with
      | Writing { response = Keeper_chat_events.Server_text; parts_rev; _ } ->
        let text = text_of_parts parts_rev in
        if String.equal (String.trim text) "" then None, None
        else Some (Keeper_chat_blocks.Connector_text text), Some Keeper_chat_events.Server_text
      | Writing { response = Keeper_chat_events.Observed_response _; _ } | Nothing_open ->
        None, None
    in
    { projection
    ; shown = shown projection ~answer_turn:None
    ; selected_response
    ; prefix_response = selected_response
    ; answer_turn = None
    ; media = Connector_laws.Omit_media
    }

(* NDT-OK: measures elapsed time at the connector, independently of wall time. *)
let monotonic () = Mtime.Span.to_float_ns (Mtime_clock.elapsed ()) /. 1e9

module First_preview = struct
  type t =
    { connector : string
    ; mutable started : float option
    }

  let create surface =
    let connector =
      match surface with
      | `Slack -> Gate_connector_announce.slack
      | `Discord -> Gate_connector_announce.discord
    in
    { connector; started = None }
  ;;

  let run_started t = t.started <- Some (monotonic ())

  let acknowledged t =
    match t.started with
    | None -> ()
    | Some start ->
      t.started <- None;
      Otel_metric_store.observe_histogram
        Otel_metric_store.metric_connector_first_text_preview
        ~labels:[ "connector", t.connector ] (monotonic () -. start)
  ;;
end

module Pacing = struct
  type t =
    { now : unit -> float
    ; interval : float
    ; mutable last : float option
    ; mutable resume : float option
    }

  type decision = Send | Merge | Wait of float

  let create ?(now = monotonic) () =
    { now
    ; interval = Env_config_runtime.Transport.connector_preview_interval_sec ()
    ; last = None
    ; resume = None
    }

  let sent t = t.last <- Some (t.now ())
  let restart t = t.last <- None

  let defer t ~seconds =
    if Float.is_finite seconds && seconds > 0. then
      let until = t.now () +. seconds in
      t.resume <- Some (match t.resume with None -> until | Some old -> max old until)

  let remaining_at t now =
    match t.resume with
    | None -> 0.
    | Some until when until <= now -> t.resume <- None; 0.
    | Some until -> until -. now

  let remaining t =
    match t.resume with None -> 0. | Some _ -> remaining_at t (t.now ())

  let plan t intent =
    let retry, local =
      match t.resume, t.last, intent with
      | None, None, _ | None, Some _, (Connector_laws.Settle | Retire) -> 0., 0.
      | Some _, _, _ | None, Some _, Preview ->
        let now = t.now () in
        let local =
          match t.last, intent with
          | Some last, Connector_laws.Preview -> t.interval -. (now -. last)
          | None, Preview | (None | Some _), (Retire | Settle) -> 0.
        in
        remaining_at t now, local
    in
    match Connector_laws.pace intent (retry > 0.) (local > 0.) with
    | Write_now -> Send
    | Coalesce -> Merge
    | Wait_then_write -> Wait retry
end
