(* See keeper_chat_reply_draft.mli for why the preview and the final are kept
   apart. *)

type preview =
  | Nothing_open
  | Writing of
      { response : Keeper_chat_events.text_response
      ; text : string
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

let append_text t ~response delta =
  if String.equal delta "" then t
  else
    let preview =
      match t.preview with
      | Writing open_ when same_response open_.response response ->
          Writing { open_ with text = open_.text ^ delta }
      | Writing _ | Nothing_open -> Writing { response; text = delta }
    in
    { t with preview }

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

let preview t =
  match t.preview with
  | Nothing_open -> ""
  | Writing { text; response = _ } -> text

let final t =
  match t.settled, t.preview with
  | Some (projection, _), (Nothing_open | Writing _) -> Some projection
  | None, Writing { response = Keeper_chat_events.Server_text; text } ->
      if String.equal (String.trim text) "" then None
      else Some (Keeper_chat_blocks.Connector_text text)
  | None, Writing { response = Keeper_chat_events.Observed_response _; text = _ }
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
