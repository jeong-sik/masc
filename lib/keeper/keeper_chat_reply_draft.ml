(* See keeper_chat_reply_draft.mli for why the preview and the final are kept
   apart. *)

type preview =
  | Nothing_open
  | Writing of
      { response : Keeper_chat_events.text_response
      ; parts_rev : string list
      ; stable_rev : string list
      }

type t =
  { preview : preview
  ; settled : (Keeper_chat_blocks.connector_projection * Ids.Turn_ref.t) option
  }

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

let settle t (details : Keeper_chat_events.reply_details) =
  { t with
    settled =
      Some
        ( Keeper_chat_blocks.connector_projection
            ~turn_outcome:details.turn_outcome ~reply:(Some details.reply)
        , details.turn_ref )
  }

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

let final t =
  match t.settled, t.preview with
  | Some (projection, _), (Nothing_open | Writing _) -> Some projection
  | None, Writing { response = Keeper_chat_events.Server_text; parts_rev; _ } ->
      let text = text_of_parts parts_rev in
      if String.equal (String.trim text) "" then None
      else Some (Keeper_chat_blocks.Connector_text text)
  | None, Writing { response = Keeper_chat_events.Observed_response _; _ }
  | None, Nothing_open ->
      None

let answer_turn t =
  match t.settled with
  | Some (Keeper_chat_blocks.Connector_text _, turn) -> Some turn
  | Some
      ( ( Keeper_chat_blocks.Connector_status _
        | Keeper_chat_blocks.Connector_no_visible_reply ),
        _ )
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
      | None, None, _ | None, Some _, Connector_laws.Settle -> 0., 0.
      | Some _, _, _ | None, Some _, (Preview | Retire) ->
        let now = t.now () in
        let local =
          match t.last, intent with
          | Some last, (Connector_laws.Retire | Preview) -> t.interval -. (now -. last)
          | None, (Retire | Preview) | (None | Some _), Settle -> 0.
        in
        remaining_at t now, local
    in
    match Connector_laws.pace intent (retry > 0.) (local > 0.) with
    | Write_now -> Send
    | Coalesce -> Merge
    | Wait_then_write -> Wait (max retry local)
end
