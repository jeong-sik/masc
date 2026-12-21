module A = External_activity
module Attention = Keeper_external_attention
module By_keeper = Map.Make (String)
module By_event = Map.Make (String)

(* About 160 Hangul syllables: the two lines a timeline row has for it. The
   whole message is in the Keeper's conversation. *)
let preview_bytes = 480

type attachment = { name : string option; media_type : string option; bytes : int option }

(* Who wrote a shown message: the sender an inbound row names, the Keeper, or
   an operator who replied from the dashboard on the Keeper's account. *)
type writer = Sender | Keeper | Operator

type message =
  | Shown of {
      author : string option;
      author_id : string option;
      text : string;
      truncated : bool;
      attachments : attachment list option;
      writer : writer;
    }
  | Missing
  | Withheld

(* Where an outgoing row's text lives in the Keeper's conversation. *)
type address =
  | Answer of { operation_id : string; turn_ref : string }
  | Sent_row of string  (* written by its own send: a post or a fork's reply *)

type row = {
  id : string;
  keeper : string;
  service : string;
  tenant : string option;
  room : string option;
}

let chat_row = function
  | `Assoc fields ->
      let text key = match List.assoc_opt key fields with
        | Some (`String value) -> Some value
        | Some _ | None -> None in
      (match text "id", text "keeper", text "service" with
       | Some id, Some keeper, Some ("discord" | "slack" as service) ->
           Some { id; keeper; service; tenant = text "tenant_id"; room = text "label" }
       | _ -> None)
  | _ -> None

(* An attention id names a channel and a message but not the workspace, so one
   id can stand for a message in each of two workspaces. *)
let same_place row (item : Attention.item) =
  String.equal item.keeper_name row.keeper
  && Option.map A.origin (Attention.activity_channel item) = Some (row.service, row.tenant)
  && External_activity_capture.room item.conversation.surface = row.room

(* Redact before cutting: half a secret no longer matches its pattern. *)
let preview ~redact raw =
  let whole = String.trim (redact raw) in
  let text = String_util.utf8_prefix ~max_bytes:preview_bytes whole in
  text, String.length text < String.length whole

let message ~redact row items =
  match List.find_opt (same_place row) items with
  | None -> if items = [] then Missing else Withheld
  | Some item ->
    let text, truncated = preview ~redact (Attention.activity_text item) in
    let attachments = Option.map (List.map (fun (file : Attention.attachment) ->
      { name = Option.map redact file.name; media_type = Option.map redact file.media_type;
        bytes = file.bytes }))
      item.attachments in
    Shown { author = Option.map redact item.actor.display_name; author_id = item.actor.actor_id;
            text; truncated; attachments; writer = Sender }

(* Only the operation's terminal answer is the Keeper's reply. A request
   failure shares that slot and a settled failure has its own; neither is
   what the channel received as an answer. *)
let is_assistant = function
  | Keeper_chat_store.Role.Assistant -> true
  | User | System | Request_failure | Tool -> false

let operation_answered = function
  | Keeper_chat_delivery_identity.Operation operation_id -> Some operation_id
  | Operation_checkpoint _ | Operation_native _ | Fusion_run _ | Workspace_message _
  | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _ -> None

(* The Discord reply route writes an operator's reply under its own key. *)
let sent_by (row : Keeper_chat_store.chat_message) =
  match row.delivery_provenance with
  | Some { delivery_key = Keeper_chat_delivery_identity.Operator_reply _; _ } -> Operator
  | Some
      { delivery_key =
          ( Operation _ | Operation_checkpoint _ | Operation_native _ | Fusion_run _
          | Workspace_message _ | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _ );
        _ }
  | None -> Keeper

let is_terminal_result = function
  | Keeper_chat_delivery_identity.Terminal_result -> true
  | Accepted_user | Tool_call _ | Tool_delivery _ | Settled_failure | Approval_request
  | Approval_resolution | Approval_replay | Approval_replay_correction
  | Approval_continuation | Autonomous_input_binding _ -> false

let answer_of (row : Keeper_chat_store.chat_message) =
  match row.delivery_provenance, row.turn_ref with
  | Some { delivery_key; transcript_slot }, Some turn
    when is_assistant row.role && is_terminal_result transcript_slot ->
      Option.map (fun operation_id ->
        Answer { operation_id = Keeper_chat_delivery_identity.Request_id.to_string operation_id;
                 turn_ref = Ids.Turn_ref.to_string turn })
        (operation_answered delivery_key)
  | Some _, _ | None, _ -> None

let addressed_by (row : Keeper_chat_store.chat_message) = function
  | Answer _ as wanted -> answer_of row = Some wanted
  | Sent_row id -> row.role = Keeper_chat_store.Role.Assistant && String.equal row.id id

let surface_service = function
  | Some (Surface_ref.Discord _) -> Some "discord"
  | Some (Surface_ref.Slack _) -> Some "slack"
  | Some (Surface_ref.Dashboard _ | Webhook _ | Agent | Broadcast | Gate _) | None -> None

(* A row that its own send wrote, a post's or a fork reply's, records the
   files that went out as Attach blocks without a source; a turn's reply
   blocks can differ from what the channel received. *)
let sent_files ~redact (row : Keeper_chat_store.chat_message) =
  List.filter_map (fun block ->
    match block with
    | Keeper_chat_blocks.Attach { name; mime_type; size_bytes; _ } ->
        Some { name = Some (redact name); media_type = Option.map redact mime_type;
               bytes = size_bytes }
    | Text _ | Heading _ | Unordered_list _ | Callout _ | Table _ | Code _ | Mermaid _
    | Chart _ | Svg _ | Voice _ | Image _ | Link _ | Fusion _ | Status _ | Trace _
    | Thinking _ -> None)
    (Option.value row.blocks ~default:[])

let outgoing ~redact row wanted conversation =
  match List.filter (fun message -> addressed_by message wanted) conversation with
  | [] -> Missing
  | [ message ] when surface_service message.surface = Some row.service ->
      let text, truncated = preview ~redact message.content in
      let attachments = match wanted with
        | Answer _ -> None
        | Sent_row _ -> Some (sent_files ~redact message) in
      Shown { author = None; author_id = None; text; truncated; attachments;
              writer = sent_by message }
  (* Another service's row, or two rows under one id from two processes. *)
  | [ _ ] | _ :: _ :: _ -> Withheld

let attachment_json { name; media_type; bytes } =
  `Assoc ["name", (match name with Some value -> `String value | None -> `Null);
          "media_type", (match media_type with Some value -> `String value | None -> `Null);
          "bytes", (match bytes with Some value -> `Int value | None -> `Null)]

let to_json message =
  let optional = function Some value -> `String value | None -> `Null in
  match message with
  | Missing -> `Assoc ["status", `String "missing"]
  | Withheld -> `Assoc ["status", `String "withheld"]
  | Shown { author; author_id; text; truncated; attachments; writer } ->
      let files = match attachments with
        | None -> []
        | Some files -> ["attachments", `List (List.map attachment_json files)] in
      let writer = match writer with
        | Sender -> "sender" | Keeper -> "keeper" | Operator -> "operator" in
      `Assoc (["status", `String "shown"; "author", optional author; "author_id", optional author_id;
               "text", `String text; "truncated", `Bool truncated; "writer", `String writer] @ files)

let redactor ~base_path keeper =
  let redaction = Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name:keeper in
  Keeper_secret_redaction.redact_text redaction

(* One read of the record for all of a Keeper's inbound rows on the page. *)
let inbound_of_keeper ~base_path keeper wanted =
  match Attention.load_events_result ~base_path ~keeper_name:keeper with
  | Error error ->
      Log.Keeper.warn "activity messages left out for keeper %s: %s" keeper
        (Attention.read_error_to_string error);
      []
  | Ok events ->
      (* The routing lookup keeps the first event id globally. For display
         retain the first matching place, even when two workspaces share
         that id. Index only the ids requested by this page. *)
      let selected = List.fold_left (fun index (_, id) ->
        By_event.add id [] index) By_event.empty wanted in
      let items = List.fold_left (fun index (Attention.Recorded item) ->
        match By_event.find_opt item.event_id index with
        | None -> index
        | Some prior -> By_event.add item.event_id (item :: prior) index) selected events
        |> By_event.map List.rev in
      let redact = redactor ~base_path keeper in
      List.map (fun (row, event_id) ->
        row.id, message ~redact row (By_event.find event_id items)) wanted

(* One scan of the conversation for all of a Keeper's outgoing rows. It reads
   without the transcript's write lock and keeps only the addressed rows; the
   delivery-key index would take that lock and may build its sidecar. *)
let outbound_of_keeper ~base_path keeper wanted =
  let select message = List.exists (fun (_, address) -> addressed_by message address) wanted in
  match Keeper_chat_store.load_captured_result ~select ~base_dir:base_path ~keeper_name:keeper with
  | Error error ->
      Log.Keeper.warn "activity messages left out for keeper %s: %s" keeper
        (Keeper_chat_store.strict_decode_error_to_string error);
      []
  | Ok captured ->
      let conversation = List.map Keeper_chat_store.captured_row_message captured in
      let redact = redactor ~base_path keeper in
      List.map (fun (row, address) -> row.id, outgoing ~redact row address conversation) wanted

let group key row groups =
  By_keeper.update row.keeper (fun known -> Some ((row, key) :: Option.value known ~default:[])) groups

let messages ~base_path rows sources =
  let inbound, outbound = List.fold_left (fun (inbound, outbound) row ->
    match List.assoc_opt row.id sources with
    | Some (A.Attention { event_id }) -> group event_id row inbound, outbound
    | Some (A.Operation_reply { operation_id; turn_ref }) ->
        inbound, group (Answer { operation_id; turn_ref }) row outbound
    | Some (A.Posted_message { message_id }) -> inbound, group (Sent_row message_id) row outbound
    | None -> inbound, outbound) (By_keeper.empty, By_keeper.empty) rows in
  if By_keeper.is_empty inbound && By_keeper.is_empty outbound then []
  else
    (* A record grows with the Keeper's history and is decoded whole. The
       redaction snapshot belongs to one domain, so it is taken there too. *)
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      By_keeper.fold (fun keeper wanted found -> inbound_of_keeper ~base_path keeper wanted @ found)
        inbound []
      @ By_keeper.fold (fun keeper wanted found -> outbound_of_keeper ~base_path keeper wanted @ found)
        outbound [])

let enrich_page ~base_path page =
  match page with
  | `Assoc fields ->
      (match List.assoc_opt "entries" fields with
       | Some (`List entries) ->
           let rows = List.filter_map chat_row entries in
           (match A.chat_sources ~base_path (List.map (fun row -> row.id) rows) with
            | Error (Unavailable | Invalid_cursor) ->
                Log.Keeper.warn "activity messages left out: chat sources unavailable"; page
            | Ok [] -> page
            | Ok sources ->
                let found = messages ~base_path rows sources in
                let enrich entry =
                  match entry, Option.bind (chat_row entry) (fun row -> List.assoc_opt row.id found) with
                  | `Assoc values, Some message -> `Assoc (("message", to_json message) :: values)
                  | _ -> entry in
                `Assoc (List.map (function
                  | "entries", _ -> "entries", `List (List.map enrich entries)
                  | pair -> pair) fields))
       | _ -> page)
  | _ -> page
