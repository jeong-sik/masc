(* See keeper_chat_reply_draft.mli for why the preview and the final are kept
   apart. *)

type preview =
  | Nothing_open
  | Writing of
      { response : Keeper_chat_events.text_response
      ; parts_rev : string list
      ; stable_rev : string list
      }

type settlement =
  { projection : Keeper_chat_blocks.connector_projection
  ; turn : Ids.Turn_ref.t
  ; selected : Keeper_chat_events.text_response option
  }

type t = { preview : preview; settled : settlement option }

let empty = { preview = Nothing_open; settled = None }

let same_response (a : Keeper_chat_events.text_response)
    (b : Keeper_chat_events.text_response) =
  match a, b with
  | Keeper_chat_events.Observed_response a, Keeper_chat_events.Observed_response b ->
      Int.equal a.response_generation b.response_generation
      && Int.equal a.response_scope b.response_scope
  | Keeper_chat_events.Server_text, Keeper_chat_events.Server_text -> true
  | Keeper_chat_events.Observed_response _, Keeper_chat_events.Server_text
  | Keeper_chat_events.Server_text, Keeper_chat_events.Observed_response _ ->
      false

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

let append_text t ~response delta =
  if String.equal delta "" then t
  else
    let parts, stable =
      match t.preview with
      | Writing w when same_response w.response response -> w.parts_rev, w.stable_rev
      | Writing _ | Nothing_open -> [], []
    in
    let stable_rev =
      match stable_prefix delta with
      | "" -> stable
      | prefix -> prefix :: parts
    in
    { t with preview = Writing { response; parts_rev = delta :: parts; stable_rev } }

let tool_call_started t = { t with preview = Nothing_open }

let attempt_restarted t = { t with preview = Nothing_open }

(* A token extends the draft in constant time. Only materialize the
   response when the connector can publish a preview or a final reply. *)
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
  | Writing { stable_rev; _ } -> text_of_parts stable_rev

let preview_response t =
  match t.preview with
  | Nothing_open -> None
  | Writing { response; _ } -> Some response

let settle t (details : Keeper_chat_events.reply_details) =
  let projection =
    Keeper_chat_blocks.connector_projection
      ~turn_outcome:details.turn_outcome ~reply:(Some details.reply)
  in
  let selected =
    match projection with
    | Keeper_chat_blocks.Connector_status _ | Connector_no_visible_reply -> None
    | Connector_text text ->
      match preview_response t, details.terminal_stream_scope with
      | Some (Observed_response owner as response), Some scope
        when Int.equal owner.response_scope scope -> Some response
      (* The server can replay its canonical answer in chunks without a
         provider scope. Only the complete replay identifies that answer. *)
      | Some Server_text, None when String.equal (preview t) text -> Some Server_text
      | (Some (Observed_response _ | Server_text) | None), (Some _ | None) -> None
  in
  { t with settled = Some { projection; turn = details.turn_ref; selected } }

let selected_response t =
  match t.settled, t.preview with
  | Some { selected; _ }, (Nothing_open | Writing _) -> selected
  | None, Writing { response = Server_text; _ } -> Some Server_text
  | None, (Nothing_open | Writing { response = Observed_response _; _ }) -> None

let final t =
  match t.settled, t.preview with
  | Some { projection; _ }, (Nothing_open | Writing _) -> Some projection
  | None, Writing { response = Keeper_chat_events.Server_text; parts_rev; _ } ->
      let text = text_of_parts parts_rev in
      if String.equal (String.trim text) "" then None
      else Some (Keeper_chat_blocks.Connector_text text)
  | None, Writing { response = Keeper_chat_events.Observed_response _; _ }
  | None, Nothing_open ->
      None

let answer_turn t =
  match t.settled with
  | Some { projection = Keeper_chat_blocks.Connector_text _; turn; _ } -> Some turn
  | Some { projection = (Connector_status _ | Connector_no_visible_reply); _ }
  | None ->
      None

module Pacing = struct
  type t =
    { now : unit -> float
    ; interval : float
    ; mutable last : float option
    ; mutable resume : float option
    }

  type decision = Send | Merge | Wait of float

  (* NDT-OK: only measures elapsed time between writes to an external API. *)
  let monotonic () = Mtime.Span.to_float_ns (Mtime_clock.elapsed ()) /. 1e9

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
