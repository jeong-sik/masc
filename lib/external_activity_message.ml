module A = External_activity
module Attention = Keeper_external_attention
module Rich = External_activity_rich
module By_keeper = Map.Make (String)
module By_id = Map.Make (String)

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
      rich : (string * Yojson.Safe.t) list;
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
  reply : A.outcome option;
}

let chat_row = function
  | `Assoc fields ->
      let text key = match List.assoc_opt key fields with
        | Some (`String value) -> Some value
        | Some _ | None -> None in
      (match text "id", text "keeper", text "service" with
       | Some id, Some keeper, Some ("discord" | "slack" as service) ->
           let reply = match text "kind" with
             | Some "reply" -> Option.bind (text "state") A.outcome_of_status
             | Some _ | None -> None in
           Some { id; keeper; service; tenant = text "tenant_id"; room = text "label"; reply }
       | _ -> None)
  | _ -> None

(* An attention id names a channel and a message but not the workspace, so one
   id can stand for a message in each of two workspaces. *)
let same_place row (item : Attention.item) =
  String.equal item.keeper_name row.keeper
  && Option.map A.origin (Attention.activity_channel item) = Some (row.service, row.tenant)
  && External_activity_capture.room item.conversation.surface = row.room

(* Redact before cutting: half a secret no longer matches its pattern. *)
let preview raw =
  let whole = String.trim raw in
  let text = String_util.utf8_prefix ~max_bytes:preview_bytes whole in
  text, String.length text < String.length whole

type presentation = Feed | Full_text

let present mode raw =
  let shown = Rich.display_text raw in
  match mode with Feed -> preview shown | Full_text -> shown, false

(* The page has already been restricted to its reader. Reuse its exact
   operation references, grouped per Keeper, without another store read.
   A later message in the thread does not by itself answer this one. *)
let bot_thread_replies outgoing =
  let replies = lazy (List.fold_left (fun index (row, address) ->
    match address, row.reply with
    | Answer { operation_id; _ }, Some outcome when String.equal row.service "slack" ->
      By_id.update operation_id (fun prior ->
        Some ((row.tenant, row.room, outcome) :: Option.value ~default:[] prior)) index
    | Answer _, _ | Sent_row _, _ -> index) By_id.empty outgoing)
  in
  fun row item ->
    match Slack_message_admission.bot_thread_operation item with
    | None -> []
    | Some operation ->
      let matches = Option.value ~default:[] (By_id.find_opt operation (Lazy.force replies)) in
      let states = List.filter_map (fun (tenant, room, outcome) ->
        if tenant = row.tenant && room = row.room then Some (`String (A.status outcome)) else None)
          matches in
      ["bot_thread_replies", `List states]

let message ~mode ~redact ~media ~bot_replies row items =
  match List.filter (same_place row) items with
  | [] -> if items = [] then Missing else Withheld
  | _ :: _ :: _ -> Withheld
  | [ item ] ->
    let content = redact (Attention.activity_text item) in
    let text, truncated = present mode content in
    let attachments = match mode with
      | Full_text -> None
      | Feed ->
        Option.map (List.map (fun (file : Attention.attachment) ->
          { name = Option.map redact file.name; media_type = Option.map redact file.media_type;
            bytes = file.bytes }))
          item.attachments in
    let context =
      match item.external_message with
      | None -> []
      | Some original -> Rich.context ~keeper:row.keeper ~message_id:original.message_id
          item.conversation.surface in
    let rich = match mode with
      | Full_text -> context
      | Feed -> context @ Rich.document ~content None @ media item @ bot_replies row item in
    Shown { author = Option.map redact item.actor.display_name; author_id = item.actor.actor_id;
            text; truncated; attachments; writer = Sender; rich }

(* Only the operation's terminal answer is the Keeper's reply. A request
   failure shares that slot and a settled failure has its own; neither is
   what the channel received as an answer. *)
let is_assistant = function
  | Keeper_chat_store.Role.Assistant -> true
  | User | System | Request_failure | Tool -> false

let operation_answered = function
  | Keeper_chat_delivery_identity.Operation operation_id -> Some operation_id
  | Operation_checkpoint _ | Operation_native _ | Workspace_message _
  | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _ -> None

(* The Discord reply route writes an operator's reply under its own key. *)
let sent_by (row : Keeper_chat_store.chat_message) =
  match row.delivery_provenance with
  | Some { delivery_key = Keeper_chat_delivery_identity.Operator_reply _; _ } -> Operator
  | Some
      { delivery_key =
          ( Operation _ | Operation_checkpoint _ | Operation_native _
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

(* A post to another channel can have no tenant on the receipt. When
   both sides give one they must agree, even for a unique chat row id. *)
let belongs_to row surface =
  let matches service tenant = String.equal row.service service &&
    match row.tenant, tenant with
    | Some observed, Some original -> String.equal observed original
    | None, _ -> true
    | Some _, None -> false
  in
  match surface with
  | Surface_ref.Discord { guild_id; _ } -> matches "discord" guild_id
  | Slack { team_id; _ } -> matches "slack" team_id
  | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _ -> false

(* A sent row lists the files the provider accepted. A reply's source
   attachments, when available, are separately labelled as media. *)
let sent_files (row : Keeper_chat_store.chat_message) =
  List.filter_map (fun block ->
    match block with
    | Keeper_chat_blocks.Attach { name; mime_type; size_bytes; _ } ->
        Some { name = Some name; media_type = mime_type;
               bytes = size_bytes }
    | Text _ | Heading _ | Unordered_list _ | Callout _ | Table _ | Code _ | Mermaid _
    | Chart _ | Svg _ | Voice _ | Image _ | Link _ | Status _ | Trace _
    | Thinking _ -> None)
    (Option.value row.blocks ~default:[])

let outgoing ~mode ~base_path ~redaction row wanted conversation =
  match List.filter (fun message -> addressed_by message wanted) conversation with
  | [] -> Missing
  | [ ({ surface = Some surface; _ } as message) ] when belongs_to row surface ->
      let message =
        match mode with
        | Feed -> message
        | Full_text ->
          { message with blocks = None; attachments = None; audio = None; approval_lifecycle = None }
      in
      let message = Keeper_chat_store_redaction.redact_message redaction message in
      let text, truncated = present mode message.content in
      let attachments = match mode, wanted with
        | Full_text, _ | Feed, Answer _ -> None
        | Feed, Sent_row _ -> Some (sent_files message) in
      let context =
        match message.conversation_id, surface with
        | None, Surface_ref.Discord { thread_id = None; _ }
        | None, Slack { thread_ts = None; _ } -> []
        | (None | Some _), (Discord _ | Slack _ | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _) ->
          Rich.context ~keeper:row.keeper surface
      in
      let rich = match mode with
      | Full_text -> context
      | Feed -> context @ Rich.document ~content:message.content message.blocks
        @ Rich.media ~base_path ~keeper:row.keeper message in
      Shown { author = None; author_id = None; text; truncated; attachments;
              writer = sent_by message; rich }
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
  | Shown { author; author_id; text; truncated; attachments; writer; rich } ->
      let files = match attachments with
        | None -> []
        | Some files -> ["attachments", `List (List.map attachment_json files)] in
      let writer = match writer with
        | Sender -> "sender" | Keeper -> "keeper" | Operator -> "operator" in
      `Assoc (["status", `String "shown"; "author", optional author; "author_id", optional author_id;
               "text", `String text; "truncated", `Bool truncated; "writer", `String writer] @ files @ rich)

(* The attention index holds only requested event ids. Do not resolve a
   duplicate id by recency, even when the page includes multiple workspaces. *)
let inbound_of_keeper ~base_path keeper wanted =
  if wanted = [] then [] else
  match Attention.load_events_result ~base_path ~keeper_name:keeper with
  | Error error ->
      Log.Keeper.warn "activity messages left out for keeper %s: %s" keeper
        (Attention.read_error_to_string error);
      []
  | Ok events ->
      let selected = List.fold_left (fun index (_, id) ->
        By_id.add id [] index) By_id.empty wanted in
      let items = List.fold_left (fun index (Attention.Recorded item) ->
        match By_id.find_opt item.event_id index with
        | None -> index
        | Some prior -> By_id.add item.event_id (item :: prior) index) selected events
        |> By_id.map List.rev in
      List.map (fun (row, event_id) -> row, By_id.find event_id items) wanted

(* Select the whole page in one scan per Keeper, including incoming files.
   An attention entry is still readable if the conversation has been removed.
   In that case it has no canonical media, and never falls back to a remote
   URL or to a guessed filename. *)
let per_keeper ~mode ~base_path keeper incoming outgoing_rows =
  let records = inbound_of_keeper ~base_path keeper incoming in
  let with_files = match mode with
    | Full_text -> []
    | Feed -> List.filter_map (fun (row, items) ->
      match List.filter (same_place row) items with
      | [ ({ attachments = Some (_ :: _); external_message = Some _; _ } as item) ] -> Some item
      | _ -> None) records in
  let select chat =
    List.exists (fun (_, address) -> addressed_by chat address) outgoing_rows
    || List.exists (fun item -> Rich.origin_matches item chat) with_files in
  let history =
    if with_files = [] && outgoing_rows = [] then Some []
    else
      match Keeper_chat_store.load_captured_result ~select ~base_dir:base_path ~keeper_name:keeper with
      | Error error ->
          Log.Keeper.warn "activity conversation unavailable for keeper %s: %s" keeper
            (Keeper_chat_store.strict_decode_error_to_string error);
          None
      | Ok captured -> Some (List.map Keeper_chat_store.captured_row_message captured)
  in
  let redaction = Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name:keeper in
  let redact = Keeper_secret_redaction.redact_text redaction in
  let media (item : Attention.item) =
    match item.attachments, history with
    | Some (_ :: _), Some chat ->
      (match List.filter (Rich.origin_matches item) chat with
       | [canonical] -> Rich.media ~base_path ~keeper
           (Keeper_chat_store_redaction.redact_message redaction canonical)
       | [] | _ :: _ :: _ -> [])
    | (None | Some []), _ | Some (_ :: _), None -> [] in
  let bot_replies = bot_thread_replies outgoing_rows in
  let incoming = List.map (fun (row, items) ->
    row.id, message ~mode ~redact ~media ~bot_replies row items) records in
  match history with
  | None -> incoming
  | Some conversation ->
    List.rev_append incoming (List.map (fun (row, address) ->
      row.id, outgoing ~mode ~base_path ~redaction row address conversation) outgoing_rows)

let group key row groups =
  By_keeper.update row.keeper (fun known -> Some ((row, key) :: Option.value known ~default:[])) groups

let messages ~mode ~base_path rows sources =
  let sources = By_id.of_list sources in
  let inbound, outbound = List.fold_left (fun (inbound, outbound) row ->
    match By_id.find_opt row.id sources with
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
      let outgoing keeper = Option.value ~default:[] (By_keeper.find_opt keeper outbound) in
      let all = By_keeper.union (fun _ () () -> Some ())
        (By_keeper.map (fun _ -> ()) inbound) (By_keeper.map (fun _ -> ()) outbound) in
      By_keeper.fold (fun keeper () found ->
        let incoming = Option.value ~default:[] (By_keeper.find_opt keeper inbound) in
        List.rev_append (per_keeper ~mode ~base_path keeper incoming (outgoing keeper)) found)
        all [])

let enrich ~mode ~base_path page =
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
                let found = By_id.of_list (messages ~mode ~base_path rows sources) in
                let enrich entry =
                  match entry, Option.bind (chat_row entry) (fun row -> By_id.find_opt row.id found) with
                  | `Assoc values, Some message -> `Assoc (("message", to_json message) :: values)
                  | _ -> entry in
                `Assoc (List.map (function
                  | "entries", _ -> "entries", `List (List.map enrich entries)
                  | pair -> pair) fields))
       | _ -> page)
  | _ -> page

let enrich_page ~base_path page = enrich ~mode:Feed ~base_path page

let full_message ~id ~base_path ~readers =
  A.chat_receipt ~id ~base_path ~readers
  |> Result.map (enrich ~mode:Full_text ~base_path)
