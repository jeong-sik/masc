module A = External_activity
module Attention = Keeper_external_attention
module By_keeper = Map.Make (String)
module By_event = Map.Make (String)

(* About 160 Hangul syllables: the two lines a timeline row has for it. The
   whole message is in the Keeper's conversation. *)
let preview_bytes = 480

type message =
  | Shown of { author : string option; author_id : string option; text : string; truncated : bool }
  | Missing
  | Withheld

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

let message ~redact row items =
  match List.find_opt (same_place row) items with
  | None -> if items = [] then Missing else Withheld
  | Some item ->
    (* Redact before cutting: half a secret no longer matches its pattern. *)
    let whole = String.trim (redact (Attention.activity_text item)) in
    let text = String_util.utf8_prefix ~max_bytes:preview_bytes whole in
    Shown { author = Option.map redact item.actor.display_name; author_id = item.actor.actor_id;
            text; truncated = String.length text < String.length whole }

let to_json message =
  let optional = function Some value -> `String value | None -> `Null in
  match message with
  | Missing -> `Assoc ["status", `String "missing"]
  | Withheld -> `Assoc ["status", `String "withheld"]
  | Shown { author; author_id; text; truncated } ->
      `Assoc ["status", `String "shown"; "author", optional author; "author_id", optional author_id;
              "text", `String text; "truncated", `Bool truncated]

(* One read of the record for all of a Keeper's rows on the page. *)
let of_keeper ~base_path keeper wanted =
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
      let redaction = Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name:keeper in
      let redact = Keeper_secret_redaction.redact_text redaction in
      List.map (fun (row, event_id) ->
        row.id, message ~redact row (By_event.find event_id items)) wanted

let messages ~base_path rows sources =
  let inbound = List.fold_left (fun groups row ->
    match List.assoc_opt row.id sources with
    | Some (A.Attention { event_id }) ->
        By_keeper.update row.keeper
          (fun known -> Some ((row, event_id) :: Option.value known ~default:[])) groups
    (* No writer keeps a reply's or a post's source yet. *)
    | Some (A.Operation_reply _ | A.Posted_message _) | None -> groups) By_keeper.empty rows in
  if By_keeper.is_empty inbound then []
  else
    (* A record grows with the Keeper's history and is decoded whole. The
       redaction snapshot belongs to one domain, so it is taken there too. *)
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      By_keeper.fold (fun keeper wanted found -> of_keeper ~base_path keeper wanted @ found) inbound [])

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
