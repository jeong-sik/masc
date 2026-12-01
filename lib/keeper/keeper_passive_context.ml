module Scope = Keeper_world_observation_message_scope

module Delivery_keys = Set.Make (struct
    type t = Keeper_chat_delivery_identity.delivery_key

    let compare = Keeper_chat_delivery_identity.delivery_key_compare
  end)

type error =
  | Trigger_id_not_a_message_id of { message_id : string }
  | Quoted_row_not_found of { row_id : string }

let error_to_string = function
  | Trigger_id_not_a_message_id { message_id } ->
    Printf.sprintf "trigger id %S is not a Discord message id" message_id
  | Quoted_row_not_found { row_id } ->
    Printf.sprintf "quoted row %s is not a passive row of this conversation" row_id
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
      | Keeper_chat_store.Passive_row -> in_conversation ~conversation_id message
      | Keeper_chat_store.Conversation -> false)
    messages
;;

let position rows row_id =
  List.find_index
    (fun (row : Keeper_chat_store.chat_message) -> String.equal row.id row_id)
    rows
;;

(* Deliveries that have a reply. A failed request fills the same terminal slot,
   so the role decides: only the Keeper's own reply counts. *)
let replied_deliveries messages =
  List.fold_left
    (fun replied (message : Keeper_chat_store.chat_message) ->
      match message.role with
      | Keeper_chat_store.Role.Assistant ->
        (match message.delivery_provenance with
         | Some { Keeper_chat_delivery_identity.delivery_key; transcript_slot }
           when Keeper_chat_delivery_identity.transcript_slot_equal transcript_slot
                  Keeper_chat_delivery_identity.Terminal_result ->
           Delivery_keys.add delivery_key replied
         | Some _ | None -> replied)
      | Keeper_chat_store.Role.User
      | Keeper_chat_store.Role.System
      | Keeper_chat_store.Role.Tool
      | Keeper_chat_store.Role.Request_failure -> replied)
    Delivery_keys.empty
    messages
;;

(* Position of the newest passive row any reply has read; [-1] before the first. *)
let read_position ~rows messages =
  let replied = replied_deliveries messages in
  List.fold_left
    (fun furthest (message : Keeper_chat_store.chat_message) ->
      match message.passive_quote, message.delivery_provenance with
      | Some quote, Some { Keeper_chat_delivery_identity.delivery_key; _ }
        when Delivery_keys.mem delivery_key replied ->
        (match position rows quote.through_row_id with
         | Some reached -> Int.max furthest reached
         | None -> furthest)
      | Some _, (Some _ | None) | None, (Some _ | None) -> furthest)
    (-1)
    messages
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

let before_trigger ~trigger_message_id (row : Keeper_chat_store.chat_message) =
  match row.external_message_id with
  | Some message_id ->
    is_message_id message_id && older_message ~than:trigger_message_id message_id
  | None -> false
;;

let select_before ~trigger_message_id ~rows messages =
  (* A quote names rows of this conversation only, so a quote another
     conversation recorded has no position here and moves nothing. *)
  let read = read_position ~rows messages in
  let eligible =
    List.filteri
      (fun index row -> index > read && before_trigger ~trigger_message_id row)
      rows
  in
  let quoted = List_util.take_last Scope.default_recent_direct_limit eligible in
  (* Newest first, so the head is the position the quote reaches. *)
  match List.rev_map (fun (row : Keeper_chat_store.chat_message) -> row.id) quoted with
  | [] -> None
  | through_row_id :: older ->
    Some
      { Keeper_chat_store.through_row_id
      ; earlier_row_ids = List.rev older
      ; omitted_older = List.length eligible - List.length quoted
      }
;;

let select ~conversation_id ~trigger_message_id messages =
  if is_message_id trigger_message_id
  then
    Ok
      (select_before ~trigger_message_id
         ~rows:(passive_rows ~conversation_id messages)
         messages)
  else Error (Trigger_id_not_a_message_id { message_id = trigger_message_id })
;;

type line =
  { speaker : string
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
      Ok
        { speaker = Scope.preview_text (Scope.speaker_display row)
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
