module Scope = Keeper_world_observation_message_scope
module Request_id = Keeper_chat_delivery_identity.Request_id

type error =
  | Trigger_id_not_a_message_id of { message_id : string }
  | Quoted_row_not_found of { row_id : string }
  | Quote_trigger_id_unavailable of { operation_id : string }
  | Operation_unread of
      { operation_id : string
      ; detail : string
      }

let error_to_string = function
  | Trigger_id_not_a_message_id { message_id } ->
    Printf.sprintf "trigger id %S is not a Discord message id" message_id
  | Quoted_row_not_found { row_id } ->
    Printf.sprintf "quoted row %s is not a passive row of this conversation" row_id
  | Quote_trigger_id_unavailable { operation_id } ->
    Printf.sprintf "succeeded quote %s has no valid recorded Discord trigger ID" operation_id
  | Operation_unread { operation_id; detail } ->
    Printf.sprintf "operation %s could not be read: %s" operation_id detail
;;

let in_conversation ~conversation_id (message : Keeper_chat_store.chat_message) =
  Option.equal String.equal message.conversation_id (Some conversation_id)
;;

(* The conversation's passive rows, oldest first. A row's index in this list is
   its position. *)
let passive_rows ~conversation_id messages =
  List.filter
    (fun (message : Keeper_chat_store.chat_message) ->
      match message.disposition with
      | Keeper_chat_store.Passive_row | Keeper_chat_store.Reaction_row _ ->
        in_conversation ~conversation_id message
      | Keeper_chat_store.Conversation | Keeper_chat_store.Fork_exchange -> false)
    messages
;;

(* The operation whose user row recorded a quote. *)
let quoting_operation (message : Keeper_chat_store.chat_message) =
  let open Keeper_chat_delivery_identity in
  match message.delivery_provenance with
  | Some { delivery_key; transcript_slot }
    when transcript_slot_equal transcript_slot Accepted_user ->
    (match delivery_key with
     | Operation operation_id -> Some operation_id
     | Operation_checkpoint _
     | Operation_native _
     | Fusion_run _
     | Workspace_message _
     | Connector_message _
     | Approval_lifecycle _
     | Autonomous_turn _
     | Operator_reply _ -> None)
  | Some _ | None -> None
;;

type recorded_quote =
  { reached : int
  ; operation_id : Request_id.t
  ; trigger_id : string option
  }

let recorded_quotes ~conversation_id ~rows messages =
  let positions = Hashtbl.create (List.length rows) in
  List.iteri
    (fun index (row : Keeper_chat_store.chat_message) ->
      Hashtbl.replace positions row.id index)
    rows;
  List.filter_map
    (fun (message : Keeper_chat_store.chat_message) ->
      if not (in_conversation ~conversation_id message) then None
      else
        match message.passive_quote, quoting_operation message with
        | Some quote, Some operation_id ->
          Option.map
            (fun reached -> { reached; operation_id; trigger_id = message.external_message_id })
            (Hashtbl.find_opt positions quote.through_row_id)
        | Some _, None | None, (Some _ | None) -> None)
    messages
  |> List.stable_sort (fun left right -> Int.compare right.reached left.reached)
;;

(* A Discord message id is a snowflake: decimal digits without a leading zero,
   larger for a later message. *)
let is_message_id value =
  String.length value > 0
  && value.[0] <> '0'
  && String.for_all Char.Ascii.is_digit value
;;

(* Without leading zeros a shorter decimal is the smaller number. *)
let older_message ~than message_id =
  match Int.compare (String.length message_id) (String.length than) with
  | 0 -> String.compare message_id than < 0
  | by_length -> by_length < 0
;;

let message_precedes_trigger ~trigger_message_id message_id =
  is_message_id trigger_message_id
  && is_message_id message_id
  && older_message ~than:trigger_message_id message_id
;;

(* The Discord message a row is ordered by: its own, or the one reacted to. *)
let ordering_message_id (row : Keeper_chat_store.chat_message) =
  match row.disposition with
  | Keeper_chat_store.Passive_row -> row.external_message_id
  | Keeper_chat_store.Reaction_row reaction -> Some reaction.reacted_message_id
  | Keeper_chat_store.Conversation | Keeper_chat_store.Fork_exchange -> None
;;

let is_reaction (row : Keeper_chat_store.chat_message) =
  match row.disposition with
  | Keeper_chat_store.Reaction_row _ -> true
  | Keeper_chat_store.Conversation | Keeper_chat_store.Passive_row | Keeper_chat_store.Fork_exchange -> false
;;

(* Messages and reactions are cut to the limit separately, so a burst of
   reactions does not push a message out of the quote. The kept rows stay in
   transcript order. *)
let newest_within_limits eligible =
  let reactions, messages = List.partition is_reaction eligible in
  let newest rows =
    List_util.take_last Scope.default_recent_direct_limit rows
    |> List.map (fun (row : Keeper_chat_store.chat_message) -> row.id)
  in
  let kept = newest messages @ newest reactions in
  List.filter
    (fun (row : Keeper_chat_store.chat_message) -> List.mem row.id kept)
    eligible
;;

let uncovered_before ~conversation_id ~succeeded ~trigger_message_id ~rows messages =
  let open Result.Syntax in
  let covered ~before message_id =
    Option.fold ~none:false ~some:(fun than -> older_message ~than message_id) before
  in
  (* Traverse file positions backwards. The greatest successful trigger ID
     among quotes that reach this position also covers their eligible rows. *)
  let rec extend ~position ~message_id before pending =
    match pending with
    | quote :: rest
      when quote.reached >= position && not (covered ~before message_id) ->
      let* next =
        match succeeded quote.operation_id with
        | Error detail ->
          Error
            (Operation_unread
               { operation_id = Request_id.to_string quote.operation_id; detail })
        | Ok false -> Ok before
        | Ok true ->
          (match quote.trigger_id with
           | Some id when is_message_id id ->
             if covered ~before id then Ok before else Ok (Some id)
           | Some _ | None ->
             Error
               (Quote_trigger_id_unavailable
                  { operation_id = Request_id.to_string quote.operation_id }))
      in
      extend ~position ~message_id next rest
    | _ -> Ok (before, pending)
  in
  let rec collect position before pending eligible = function
    | [] -> Ok eligible
    | (row : Keeper_chat_store.chat_message) :: rest ->
      (match ordering_message_id row with
       | Some id when message_precedes_trigger ~trigger_message_id id ->
         let* before, pending = extend ~position ~message_id:id before pending in
         let eligible = if covered ~before id then eligible else row :: eligible in
         collect (position - 1) before pending eligible rest
       | Some _ | None -> collect (position - 1) before pending eligible rest)
  in
  collect (List.length rows - 1) None (recorded_quotes ~conversation_id ~rows messages) [] (List.rev rows)
;;

let make_quote eligible =
  let quoted = newest_within_limits eligible in
  match List.rev_map (fun (row : Keeper_chat_store.chat_message) -> row.id) quoted with
  | [] -> None
  | through_row_id :: older ->
    Some
      { Keeper_chat_store.through_row_id
      ; earlier_row_ids = List.rev older
      ; omitted_older = List.length eligible - List.length quoted
      }
;;

let select ~succeeded ~conversation_id ~trigger_message_id messages =
  if is_message_id trigger_message_id
  then
    let rows = passive_rows ~conversation_id messages in
    uncovered_before ~conversation_id ~succeeded ~trigger_message_id ~rows messages |> Result.map make_quote
  else Error (Trigger_id_not_a_message_id { message_id = trigger_message_id })
;;

type source =
  | Message of { message_id : string option }
  | Reaction of Keeper_chat_store.reaction

type line =
  { speaker_id : string option
  ; source : source
  ; speaker : string
  ; text : string
  }

let quoted_lines ~conversation_id (quote : Keeper_chat_store.passive_quote) messages =
  let rows = passive_rows ~conversation_id messages in
  let line_of row_id =
    match
      List.find_opt
        (fun (row : Keeper_chat_store.chat_message) -> String.equal row.id row_id)
        rows
    with
    | None -> Error (Quoted_row_not_found { row_id })
    | Some row ->
      let speaker_id =
        Option.bind row.speaker (fun (speaker : Keeper_chat_store.speaker) ->
          speaker.speaker_id)
      in
      let source =
        match row.disposition with
        | Keeper_chat_store.Reaction_row reaction -> Reaction reaction
        | Keeper_chat_store.Passive_row | Keeper_chat_store.Conversation | Keeper_chat_store.Fork_exchange ->
          Message { message_id = row.external_message_id }
      in
      Ok
        { speaker_id = Option.map Scope.preview_text speaker_id
        ; source
        ; speaker = Scope.preview_text (Scope.speaker_display row)
        ; text = Scope.preview_text row.content
        }
  in
  let open Result.Syntax in
  let rec read = function
    | [] -> Ok []
    | row_id :: rest ->
      let* line = line_of row_id in
      let* lines = read rest in
      Ok (line :: lines)
  in
  read (quote.earlier_row_ids @ [ quote.through_row_id ])
;;
