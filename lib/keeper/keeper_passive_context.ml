module Scope = Keeper_world_observation_message_scope

module Delivery_keys = Set.Make (struct
    type t = Keeper_chat_delivery_identity.delivery_key

    let compare = Keeper_chat_delivery_identity.delivery_key_compare
  end)

type error =
  | Upper_bound_not_found of { row_id : string }
  | Quoted_row_not_found of { row_id : string }

let error_to_string = function
  | Upper_bound_not_found { row_id } ->
    Printf.sprintf "no passive row %s in this conversation" row_id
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

let newest_row_id ~conversation_id messages =
  match List.rev (passive_rows ~conversation_id messages) with
  | newest :: _ -> Some newest.id
  | [] -> None
;;

let select ~conversation_id ~upper_bound_row_id messages =
  let rows = passive_rows ~conversation_id messages in
  match position rows upper_bound_row_id with
  | None -> Error (Upper_bound_not_found { row_id = upper_bound_row_id })
  | Some upper ->
    (* A quote names rows of this conversation only, so a quote another
       conversation recorded has no position here and moves nothing. *)
    let read = read_position ~rows messages in
    let eligible = List.filteri (fun index _ -> index > read && index <= upper) rows in
    let quoted = List_util.take_last Scope.default_recent_direct_limit eligible in
    (* Newest first, so the head is the position the quote reaches. *)
    (match List.rev_map (fun (row : Keeper_chat_store.chat_message) -> row.id) quoted with
     | [] -> Ok None
     | through_row_id :: older ->
       Ok
         (Some
            { Keeper_chat_store.through_row_id
            ; earlier_row_ids = List.rev older
            ; omitted_older = List.length eligible - List.length quoted
            }))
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
