(* See .mli. *)

let sanitize_name name =
  Workspace_utils_backend_setup.sanitize_namespace_segment name

let dirname = "external_attention"

let attention_dir base_path =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path)
    dirname

let attention_path ~base_path ~keeper_name =
  Filename.concat (attention_dir base_path) (sanitize_name keeper_name ^ ".jsonl")

let ensure_attention_dir ~base_path =
  let (_ : string) = Keeper_fs.ensure_dir (attention_dir base_path) in
  ()

let persistence_surface = "keeper_external_attention"

(* Bounded scans serve recent observations and [record]. Gateways that
   admit a message for delivery use [record_original], since a single
   intervening attachment description can displace an earlier row. *)
let dedup_window_bytes = 64 * 1024

(* The surface vocabulary moved to the shared [Surface_ref]
   module; this equation re-exports it so existing consumers keep
   constructing/matching [Keeper_external_attention.Dashboard] etc. *)
type surface_ref = Surface_ref.t =
  | Dashboard of { session_id : string option }
  | Discord of {
      guild_id : string option;
      channel_id : string;
      channel_name : string option;
      parent_channel_id : string option;
      thread_id : string option;
    }
  | Slack of {
      team_id : string option;
      channel_id : string;
      channel_name : string option;
      thread_ts : string option;
    }
  | Webhook of { source : string; event_id : string }
  | Agent
  | Broadcast
  | Gate of { label : string; address : (string * string) list }

type conversation_ref = {
  conversation_id : string;
  surface : surface_ref;
}

type external_message_ref = {
  surface : surface_ref;
  message_id : string;
  reply_to_message_id : string option;
}

type urgency =
  | Mention
  | Direct_message
  | Ambient
  | System
[@@deriving enumerate]

type account_evidence =
  | Account_without_original_proof of Connector_account_ref.t
  | Account_of_original_message of Connector_account_ref.t

type actor = {
  actor_id : string option;
  display_name : string option;
  authority : Keeper_chat_store.speaker_authority;
  account : account_evidence option;
}

type attachment = {
  file_id : string option;
  name : string option;
  media_type : string option;
  bytes : int option;
}

let attachment ~name ~media_type ~bytes =
  { file_id = None; name; media_type
  ; bytes = Option.bind bytes (fun bytes -> if bytes >= 0 then Some bytes else None) }

let with_file_id id file =
  if String.trim id = "" then file else { file with file_id = Some id }

type item = {
  event_id : string;
  dedupe_key : string;
  keeper_name : string;
  conversation : conversation_ref;
  external_message : external_message_ref option;
  source_label : string;
  actor : actor;
  urgency : urgency;
  content_preview : string;
  content_ref : string option;
  received_at : float;
  metadata : (string * string) list;
  attachments : attachment list option;
}

type record_result =
  [ `Recorded
  | `Duplicate of item
  | `Error of string
  ]

type event = Recorded of item

let event_id_of_dedupe_key key =
  Agent_core_sha256.(digest_string key |> to_hex)

let urgency_to_string = function
  | Mention -> "mention"
  | Direct_message -> "direct_message"
  | Ambient -> "ambient"
  | System -> "system"

let urgency_of_string s = List.find_opt (fun v -> String.equal (urgency_to_string v) s) all_of_urgency

let required_float key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Float value) -> Ok value
      | Some (`Int value) -> Ok (float_of_int value)
      | _ -> Error (Printf.sprintf "missing float field %s" key))
  | _ -> Error "expected object"

let required_object key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Assoc _ as obj) -> Ok obj
      | _ -> Error (Printf.sprintf "missing object field %s" key))
  | _ -> Error "expected object"

open Result.Syntax

let surface_ref_to_json = Surface_ref.to_json

let surface_ref_of_json = Surface_ref.of_json

let conversation_ref_to_json c =
  `Assoc
    [
      ("conversation_id", `String c.conversation_id);
      ("surface", surface_ref_to_json c.surface);
    ]

let conversation_ref_of_json json =
  let* conversation_id = Json_util.require_string json "conversation_id" in
  let* surface_json = required_object "surface" json in
  let* surface = surface_ref_of_json surface_json in
  Ok { conversation_id; surface }

let external_message_ref_to_json m =
  `Assoc
    ([ ("surface", surface_ref_to_json m.surface); ("message_id", `String m.message_id) ]
    @ Json_util.string_field_if_present "reply_to_message_id" m.reply_to_message_id)

let external_message_ref_of_json json =
  let* surface_json = required_object "surface" json in
  let* surface = surface_ref_of_json surface_json in
  let* message_id = Json_util.require_string json "message_id" in
  Ok { surface; message_id; reply_to_message_id = Json_util.assoc_string_opt "reply_to_message_id" json }

let original_message_proof = "discord_original_message_v1"

let actor_to_json actor =
  `Assoc
    (Json_util.string_field_if_present "actor_id" actor.actor_id
    @ Json_util.string_field_if_present "display_name" actor.display_name
    @ [
        ( "authority",
          `String (Keeper_chat_store.authority_label actor.authority) );
      ]
    @ (match actor.account with
       | None -> []
       | Some (Account_without_original_proof account) ->
         [ "account", Connector_account_ref.to_json account ]
       | Some (Account_of_original_message account) ->
         [ "account", Connector_account_ref.to_json account
         ; "account_proof", `String original_message_proof ]))

let check_actor_account ~surface ~external_message actor =
  match actor.account with
  | None -> Ok ()
  | Some (Account_without_original_proof account | Account_of_original_message account) ->
    (match actor.authority, external_message with
     | Keeper_chat_store.External, Some message
       when String.trim message.message_id <> ""
            && Surface_ref.equal surface message.surface
            && Connector_account_ref.matches_actor account ~surface ~actor_id:actor.actor_id ->
       Ok ()
     | (External | Owner | Keeper | Agent_session), _ ->
       Error "external attention account requires a matching external actor and original message")

let original_message_account item =
  match item.actor.account with
  | Some (Account_of_original_message account) ->
    (match check_actor_account ~surface:item.conversation.surface
             ~external_message:item.external_message item.actor with
     | Ok () -> Some account
     | Error _ -> None)
  | Some (Account_without_original_proof _) | None -> None

let original_message_scope item =
  match original_message_account item, item.external_message with
  | Some account, Some message when Connector_account_ref.is_discord_snowflake message.message_id ->
    Connector_memory_scope.of_surface ~account item.conversation.surface
  | _ -> None

let account_of_actor_json : Yojson.Safe.t -> (account_evidence option, string) result =
  function
  | `Assoc fields ->
    let values key =
      List.filter_map (fun (name, value) -> if String.equal name key then Some value else None) fields
    in
    let* original =
      match values "account_proof" with
      | [] -> Ok false
      | [ `String proof ] -> Ok (String.equal proof original_message_proof)
      | _ -> Error "invalid external attention account proof"
    in
    (match values "account" with
     | [] -> if original then Error "external attention account proof lacks an account" else Ok None
     | [ value ] ->
       let* account = Connector_account_ref.of_json value in
       Ok (Option.map (fun account ->
         if original then Account_of_original_message account else Account_without_original_proof account)
         account)
     | _ -> Error "duplicate external attention account")
  | _ -> Error "invalid external attention actor"

let actor_of_json json =
  let* authority_label = Json_util.require_string json "authority" in
  match Keeper_chat_store.authority_of_label authority_label with
  | None -> Error (Printf.sprintf "unknown actor authority %S" authority_label)
  | Some authority ->
      let* account = account_of_actor_json json in
      Ok
        {
          actor_id = Json_util.assoc_string_opt "actor_id" json;
          display_name = Json_util.assoc_string_opt "display_name" json;
          authority;
          account;
        }

let attachment_to_json { file_id; name; media_type; bytes } =
  `Assoc
    (Json_util.string_field_if_present "file_id" file_id
     @ Json_util.string_field_if_present "name" name
     @ Json_util.string_field_if_present "media_type" media_type
     @ (match bytes with Some bytes -> [ ("bytes", `Int bytes) ] | None -> []))

(* Written only by {!attachment_to_json}, so any other shape is refused. *)
let attachment_of_json json =
  let optional_string field =
    match Json_util.assoc_member_opt field json with
    | None -> Ok None
    | Some (`String value) -> Ok (Some value)
    | Some _ -> Error (Printf.sprintf "attachment %s is not a string" field)
  in
  match json with
  | `Assoc _ ->
      let* file_id = optional_string "file_id" in
      let* name = optional_string "name" in
      let* media_type = optional_string "media_type" in
      let* bytes =
        match Json_util.assoc_member_opt "bytes" json with
        | None -> Ok None
        | Some (`Int bytes) when bytes >= 0 -> Ok (Some bytes)
        | Some _ -> Error "attachment bytes is not a size"
      in
      Ok { file_id; name; media_type; bytes }
  | _ -> Error "attachment is not an object"

let attachments_of_json json =
  match Json_util.assoc_member_opt "attachments" json with
  | None -> Ok None
  | Some (`List items) ->
      let* attachments =
        List.fold_right
          (fun item acc ->
            let* acc = acc in
            let* attachment = attachment_of_json item in
            Ok (attachment :: acc))
          items (Ok [])
      in
      Ok (Some attachments)
  | Some _ -> Error "attachments is not a list"

let item_to_json item =
  `Assoc
    ([ ("event_id", `String item.event_id);
       ("dedupe_key", `String item.dedupe_key);
       ("keeper_name", `String item.keeper_name);
       ("conversation", conversation_ref_to_json item.conversation);
       ("source_label", `String item.source_label);
       ("actor", actor_to_json item.actor);
       ("urgency", `String (urgency_to_string item.urgency));
       ("content_preview", `String item.content_preview);
       ("received_at", `Float item.received_at);
       ("metadata", Json_util.string_assoc_to_json item.metadata);
     ]
    @ (match item.external_message with
      | None -> []
      | Some ref_ -> [ ("external_message", external_message_ref_to_json ref_) ])
    @ Json_util.string_field_if_present "content_ref" item.content_ref
    @ (match item.attachments with
      | None -> []
      | Some attachments -> [ ("attachments", `List (List.map attachment_to_json attachments)) ]))

let item_of_json json =
  let* event_id = Json_util.require_string json "event_id" in
  let* dedupe_key = Json_util.require_string json "dedupe_key" in
  let* keeper_name = Json_util.require_string json "keeper_name" in
  let* conversation_json = required_object "conversation" json in
  let* conversation = conversation_ref_of_json conversation_json in
  let external_message =
    match Json_util.assoc_object_opt "external_message" json with
    | None -> Ok None
    | Some obj ->
        let* msg = external_message_ref_of_json obj in
        Ok (Some msg)
  in
  let* external_message = external_message in
  let* source_label = Json_util.require_string json "source_label" in
  let* actor_json = required_object "actor" json in
  let* actor = actor_of_json actor_json in
  let* () = check_actor_account ~surface:conversation.surface ~external_message actor in
  let* urgency_label = Json_util.require_string json "urgency" in
  let* urgency =
    match urgency_of_string urgency_label with
    | Some urgency -> Ok urgency
    | None -> Error (Printf.sprintf "unknown urgency %S" urgency_label)
  in
  let* content_preview = Json_util.require_string json "content_preview" in
  let* received_at = required_float "received_at" json in
  let metadata =
    match Json_util.assoc_object_opt "metadata" json with
    | None -> Ok []
    | Some obj -> Json_util.string_assoc_of_json obj
  in
  let* metadata = metadata in
  let* attachments = attachments_of_json json in
  Ok
    {
      event_id;
      dedupe_key;
      keeper_name;
      conversation;
      external_message;
      source_label;
      actor;
      urgency;
      content_preview;
      content_ref = Json_util.assoc_string_opt "content_ref" json;
      received_at;
      metadata;
      attachments;
    }

let event_to_json = function
  | Recorded item -> `Assoc [ ("event", `String "recorded"); ("item", item_to_json item) ]

let event_of_json json =
  let* kind = Json_util.require_string json "event" in
  match kind with
  | "recorded" ->
      let* item_json = required_object "item" json in
      let* item = item_of_json item_json in
      Ok (Recorded item)
  | other -> Error (Printf.sprintf "unknown external attention event: %s" other)

let report_read_drop ~reason ~path ~detail =
  Safe_ops.report_persistence_read_drop_counted
    ~surface:persistence_surface ~reason ~path ~detail

type malformed_line_error =
  | Json_syntax_error of string
  | Invalid_payload of string

type read_error =
  | Malformed_line of
      { path : string
      ; line_no : int
      ; cause : malformed_line_error
      }
  | Incomplete_tail of
      { path : string
      ; rows_end : int
      ; end_offset : int
      }
  | Non_regular_file of
      { path : string
      ; kind : Unix.file_kind
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
      }
  | Io_failed of
      { path : string
      ; cause : exn
      }
  | Settlement_failed of
      { path : string
      ; primary_cause : exn option
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure
      }

let malformed_line_error_to_string = function
  | Json_syntax_error detail -> "JSON parse failed: " ^ detail
  | Invalid_payload detail -> "decode failed: " ^ detail
;;

let read_error_to_string = function
  | Malformed_line { path; line_no; cause } ->
    Printf.sprintf
      "%s:%d external attention %s"
      path
      line_no
      (malformed_line_error_to_string cause)
  | Incomplete_tail { path; rows_end; end_offset } ->
    Printf.sprintf
      "%s external attention incomplete tail: complete rows end at byte %d, file ends at byte %d"
      path
      rows_end
      end_offset
  | Non_regular_file { path; kind; cleanup_failure } ->
    let detail = Printf.sprintf "%s external attention is not a regular file: %s"
        path (Fs_compat.file_kind_to_string kind) in
    (match cleanup_failure with
     | None -> detail
     | Some failure -> detail ^ "; transaction settlement also failed: "
         ^ Fs_compat.private_jsonl_operation_failure_to_string failure)
  | Io_failed { path; cause } ->
    Printf.sprintf
      "%s external attention read failed: %s"
      path
      (Printexc.to_string cause)
  | Settlement_failed { path; primary_cause; cleanup_failure } ->
    let cleanup =
      Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure
    in
    (match primary_cause with
     | None ->
       Printf.sprintf
         "%s external attention read succeeded but transaction settlement failed: %s"
         path
         cleanup
     | Some cause ->
       Printf.sprintf
         "%s external attention read failed: %s; transaction settlement also failed: %s"
         path
         (Printexc.to_string cause)
         cleanup)
;;

let parse_line_result ~file_path ~line_no line =
  try
    match event_of_json (Yojson.Safe.from_string line) with
    | Ok event -> Ok event
    | Error detail ->
        report_read_drop
          ~reason:Read_drop_reason.Invalid_payload
          ~path:file_path ~detail;
        Error
          (Malformed_line
             { path = file_path; line_no; cause = Invalid_payload detail })
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | Yojson.Json_error detail ->
      report_read_drop
        ~reason:Read_drop_reason.Json_syntax_error
        ~path:file_path ~detail;
      Error
        (Malformed_line
           { path = file_path; line_no; cause = Json_syntax_error detail })

let parse_line ~file_path line =
  match parse_line_result ~file_path ~line_no:0 line with
  | Ok event -> Some event
  | Error error ->
      Log.Keeper.warn
        "keeper_external_attention: %s"
        (read_error_to_string error);
      None

type 'a snapshot =
  { value : 'a
  ; incomplete_tail : (int * int) option
  }

(* [offset] follows [line_no] complete lines, including blank ones. *)
let fold_rows ~check ~path ~offset ~line_no ~init ~f rows =
  let length = String.length rows in
  let rec loop acc start line_no =
    if start >= length then Ok (acc, line_no)
    else (
      check ();
      let stop =
        match String.index_from_opt rows start '\n' with
        | Some stop -> stop
        | None -> length
      in
      let line = String.sub rows start (stop - start) |> String.trim in
      let line_no = line_no + 1 in
      if String.equal line "" then loop acc (stop + 1) line_no
      else
        match parse_line_result ~file_path:path ~line_no line with
        | Error _ as error -> error
        | Ok event -> loop (f acc ~start ~stop ~line_no event) (stop + 1) line_no)
  in
  loop init offset line_no
;;

let events_of_rows ~path rows =
  fold_rows ~check:ignore ~path ~offset:0 ~line_no:0 ~init:[]
    ~f:(fun events ~start:_ ~stop:_ ~line_no:_ event -> event :: events) rows
  |> Result.map (fun (events, _) -> List.rev events)
;;

let read_snapshot ~path ~missing ~decode =
  let of_rows = function
    | Fs_compat.Private_jsonl_rows.Rows_missing ->
      Ok { value = missing; incomplete_tail = None }
    | Fs_compat.Private_jsonl_rows.Rows_present { rows; rows_end; end_offset } ->
      decode ~path rows
      |> Result.map (fun value ->
        { value
        ; incomplete_tail =
            (if rows_end < end_offset
             then Some (rows_end, end_offset)
             else None)
        })
  in
  let io_failed cause =
    report_read_drop
      ~reason:Read_drop_reason.Entry_load_error
      ~path
      ~detail:(Printexc.to_string cause);
    Error (Io_failed { path; cause })
  in
  let settlement_failed ?primary_cause cleanup_failure =
    report_read_drop
      ~reason:Read_drop_reason.Entry_load_error
      ~path
      ~detail:
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    Error (Settlement_failed { path; primary_cause; cleanup_failure })
  in
  let non_regular_file ?cleanup_failure kind =
    let error = Non_regular_file { path; kind; cleanup_failure } in
    report_read_drop ~reason:Read_drop_reason.Entry_load_error
      ~path ~detail:(read_error_to_string error);
    Error error
  in
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Fs_compat.Private_file_succeeded rows -> of_rows rows
  | Fs_compat.Private_file_succeeded_with_cleanup_failure
      { value = _; cleanup_failure } ->
    settlement_failed cleanup_failure
  | Fs_compat.Private_file_failed (Fs_compat.Private_jsonl_rows.Non_regular_file kind) ->
    non_regular_file kind
  | Fs_compat.Private_file_failed_with_cleanup_failure
      { error = Fs_compat.Private_jsonl_rows.Non_regular_file kind; cleanup_failure } ->
    non_regular_file ~cleanup_failure kind
  | Fs_compat.Private_file_failed (Fs_compat.Private_jsonl_rows.Io_failed cause) ->
    io_failed cause
  | Fs_compat.Private_file_failed_with_cleanup_failure
      { error = Fs_compat.Private_jsonl_rows.Io_failed cause; cleanup_failure } ->
    settlement_failed ~primary_cause:cause cleanup_failure
;;

let read_complete ~path ~missing ~decode =
  let* loaded = read_snapshot ~path ~missing ~decode in
  match loaded.incomplete_tail with
  | None -> Ok loaded.value
  | Some (rows_end, end_offset) ->
    let error = Incomplete_tail { path; rows_end; end_offset } in
    report_read_drop
      ~reason:Read_drop_reason.Invalid_payload
      ~path
      ~detail:(read_error_to_string error);
    Error error

let load_events_result ~base_path ~keeper_name =
  let path = attention_path ~base_path ~keeper_name in
  read_complete ~path ~missing:[] ~decode:events_of_rows

let load_events ~base_path ~keeper_name =
  let path = attention_path ~base_path ~keeper_name in
  match read_snapshot ~path ~missing:[] ~decode:events_of_rows with
  | Ok loaded -> loaded.value
  | Error error ->
      Log.Keeper.warn
        "keeper_external_attention: %s"
        (read_error_to_string error);
      []

let load_recent_events ~base_path ~keeper_name =
  let path = attention_path ~base_path ~keeper_name in
  let open Fs_compat in
  match read_private_jsonl_tail_locked_result
          ~include_crossing_row:true path ~max_bytes:dedup_window_bytes with
  | Private_file_succeeded Private_jsonl_tail.Tail_missing -> []
  | Private_file_succeeded (Private_jsonl_tail.Tail_present { rows; _ }) ->
    (match events_of_rows ~path rows with
     | Ok events -> events
     | Error error ->
       Log.Keeper.warn
         "keeper_external_attention: %s"
         (read_error_to_string error);
       [])
  | Private_file_failed error ->
    Log.Keeper.warn
      "keeper_external_attention: %s"
      (Private_jsonl_tail.error_to_string error);
    []
  | Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ }
  | Private_file_failed_with_cleanup_failure { cleanup_failure; _ } ->
    Log.Keeper.warn
      "keeper_external_attention: %s"
      (private_jsonl_operation_failure_to_string cleanup_failure);
    []

let recorded_item_by_event_id events event_id =
  List.find_map
    (function
      | Recorded item when String.equal item.event_id event_id -> Some item
      | Recorded _ -> None)
    events

(* [load_events] parses the whole file on every call, exactly the
   O(file)-per-call shape the [dedup_window_bytes] comment above already
   warns against for [record]'s dedup scan. A caller resolving a *batch* of
   event_ids (e.g. every stimulus admitted into one turn) must not call
   [load_events] once per id — that reintroduces the same O(N * file) trap
   on the read side. Load once, then resolve every id against that one
   in-memory list via a single pass building an id -> item table (first
   [Recorded] occurrence per id wins, matching [recorded_item_by_event_id]
   exactly), so the whole batch costs one file read regardless of size. *)
module String_map = Map.Make (String)
module String_set = Set.Make (String)

let is_ascii_upper_or_digit = function
  | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

let is_valid_slack_user_id value =
  let length = String.length value in
  length >= 2
  && (value.[0] = 'U' || value.[0] = 'W')
  && String.for_all is_ascii_upper_or_digit value

let add_valid_slack_user acc id =
  let trimmed = String.trim id in
  if is_valid_slack_user_id trimmed then String_set.add trimmed acc else acc

let slack_attention_user_ids ~channel_id events =
  List.fold_left
    (fun acc (Recorded item) ->
       match item.conversation.surface with
       | Surface_ref.Slack { channel_id = item_channel; _ }
         when String.equal item_channel channel_id ->
         let acc =
           match item.actor.authority, item.actor.actor_id with
           | (Keeper_chat_store.External | Keeper_chat_store.Owner), Some id ->
             add_valid_slack_user acc id
           | (Keeper_chat_store.External | Keeper_chat_store.Owner), None
           | (Keeper_chat_store.Keeper | Keeper_chat_store.Agent_session), (Some _ | None) ->
             acc
         in
         List.fold_left add_valid_slack_user acc
           (Slack_wire_text.user_ids item.content_preview)
       | Surface_ref.Slack _
       | Surface_ref.Dashboard _
       | Surface_ref.Discord _
       | Surface_ref.Webhook _
       | Surface_ref.Agent
       | Surface_ref.Broadcast
       | Surface_ref.Gate _ ->
         acc)
    String_set.empty
    events
  |> String_set.elements

type validated_prefix =
  { length : int
  ; line_no : int
  ; digest : Agent_core_sha256.t
  }

(* A path selects a candidate. The freshly locked bytes establish whether
   the candidate still applies, including after a rewrite of the same size. *)
let scan_prefix ~known ~check ~path ~empty ~f rows =
  let length = String.length rows in
  let module Sha = Agent_core_sha256 in
  let start () = 0, 0, Sha.init (), empty in
  let offset, line_no, context, initial =
    match known with
    | Some (prefix, previous) when prefix.length <= length ->
      let context = Sha.feed_string (Sha.init ()) ~len:prefix.length rows in
      if Sha.equal (Sha.get context) prefix.digest
      then prefix.length, prefix.line_no, context, previous
      else start ()
    | Some _ | None -> start ()
  in
  let* value, line_no =
    fold_rows ~check ~path ~offset ~line_no ~init:initial ~f rows in
  let digest = Sha.get (Sha.feed_string context ~off:offset rows) in
  Ok ({ length; line_no; digest }, value)
;;

let path_key path = Agent_core_sha256.(to_raw_string (digest_string path))

type location = { start : int; stop : int; number : int }

(* Only offsets of the first occurrence survive a lookup, never file
   contents, private text or links. Keep one hot log. Readers racing to
   publish different snapshots can only cause the next scan to do more work. *)
let last_locations : (string * (validated_prefix * location String_map.t)) option Atomic.t =
  Atomic.make None

let first_items ~path ~event_ids rows =
  let key = path_key path in
  let known = match Atomic.get last_locations with
    | Some (previous, index) when String.equal previous key -> Some index
    | Some _ | None -> None in
  let remember locations ~start ~stop ~line_no (Recorded item) =
    if String_map.mem item.event_id locations then locations
    else String_map.add item.event_id { start; stop; number = line_no } locations in
  let* ((_, locations) as index) =
    scan_prefix ~known ~check:ignore ~path ~empty:String_map.empty ~f:remember rows in
  Atomic.set last_locations (Some (key, index));
  let pick result id =
    let* found = result in
    if String_map.mem id found then Ok found
    else
      match String_map.find_opt id locations with
      | None -> Ok found
      | Some { start; stop; number } ->
        let line = String.trim (String.sub rows start (stop - start)) in
        let* Recorded original = parse_line_result ~file_path:path ~line_no:number line in
        Ok (String_map.add id original found)
  in
  let* found = List.fold_left pick (Ok String_map.empty) event_ids in
  Ok (List.filter_map (fun id ->
    Option.map (fun item -> id, item) (String_map.find_opt id found)) event_ids)
;;

let recorded_items_by_event_ids ~base_path ~keeper_name ~event_ids =
  let path = attention_path ~base_path ~keeper_name in
  let name = __FUNCTION__ in
  (* Finding a row hashes the whole log, and reads it all when the lookup
     before was in another log, so a worker does it. *)
  read_complete ~path ~missing:[] ~decode:(fun ~path rows ->
    Domain_pool_ref.submit_cpu_or_inline ~name (fun () -> first_items ~path ~event_ids rows))
;;

let discord_message_dedupe_key ~conversation_id ~message_id =
  Printf.sprintf "discord:%s:%s" conversation_id message_id
;;

let recent_recorded_item ~base_path ~keeper_name ~event_id =
  let path = attention_path ~base_path ~keeper_name in
  let open Fs_compat in
  match read_private_jsonl_tail_locked_result
          ~include_crossing_row:true path ~max_bytes:dedup_window_bytes with
  | Private_file_succeeded (Private_jsonl_tail.Tail_missing
      | Tail_present { incomplete_tail = true; _ }) -> Ok None
  | Private_file_succeeded (Private_jsonl_tail.Tail_present { rows; incomplete_tail = false; _ }) ->
    events_of_rows ~path rows
    |> Result.map (fun events -> recorded_item_by_event_id events event_id)
    |> Result.map_error read_error_to_string
  | Private_file_failed error ->
    Error (Private_jsonl_tail.error_to_string error)
  | Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ }
  | Private_file_failed_with_cleanup_failure { cleanup_failure; _ } ->
    Error (private_jsonl_operation_failure_to_string cleanup_failure)
;;

(* Strict snapshots use the same path mutex and descriptor lock. The timestamp
   describes admission, but is not an ordering key: the Librarian consumes
   external evidence by its durable admission-row cursor even after rollback. *)
type search = Recent | Entire

let access ~search ~base_path ~keeper_name ~event_id ~when_missing =
  try
    ensure_attention_dir ~base_path;
    let path = attention_path ~base_path ~keeper_name in
    let find_existing bytes =
      if bytes <> "" && bytes.[String.length bytes - 1] <> '\n'
      then Error "external admission log has an incomplete final row"
      else match search with
      | Recent ->
        let events =
          bytes |> String.split_on_char '\n'
          |> List.filter_map (fun line ->
            if String.trim line = "" then None else parse_line ~file_path:path line)
        in
        Ok (recorded_item_by_event_id events event_id)
      | Entire ->
        first_items ~path ~event_ids:[event_id] bytes
        |> Result.map (List.assoc_opt event_id)
        |> Result.map_error read_error_to_string
    in
    let decide bytes =
      match find_existing bytes with
      | Error detail -> Fs_compat.Refuse_update (`Error detail)
      | Ok (Some existing) -> Fs_compat.Confirm_existing (`Duplicate existing)
      | Ok None -> when_missing ()
    in
    let outcome = match search with
      | Entire -> Fs_compat.reconcile_private_file_durable_locked_result path decide
      | Recent ->
        Fs_compat.update_private_file_tail_durable_locked_result
          ~include_crossing_row:true path ~max_bytes:dedup_window_bytes
          (fun bytes -> match decide bytes with
           | Fs_compat.Append_confirmed (row, result) -> Some row, result
           | Confirm_existing result | Refuse_update result -> None, result)
    in
    match outcome with
    | Fs_compat.Private_file_succeeded result -> result
    | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
      Log.Keeper.warn
        "keeper_external_attention: admission committed with transaction settlement failure path=%s: %s"
        path (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      value
    | Fs_compat.Private_file_failed error ->
      `Error (Fs_compat.durable_append_error_to_string error)
    | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      `Error (Printf.sprintf "%s; transaction settlement also failed: %s"
                (Fs_compat.durable_append_error_to_string error)
                (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure))
  with
  | Eio.Cancel.Cancelled _ as cancellation -> raise cancellation
  | exception_ -> `Error (Printexc.to_string exception_)
;;

let confirm_original ~base_path ~keeper_name ~event_id =
  match access ~search:Entire ~base_path ~keeper_name ~event_id
          ~when_missing:(fun () -> Fs_compat.Refuse_update `Missing) with
  | `Duplicate item -> Ok (Some item)
  | `Missing -> Ok None
  | `Error detail -> Error detail
;;

let admit_with_clock ~search ~now ~base_path item =
  match check_actor_account ~surface:item.conversation.surface
          ~external_message:item.external_message item.actor with
  | Ok () ->
    access ~search ~base_path ~keeper_name:item.keeper_name ~event_id:item.event_id
      ~when_missing:(fun () ->
        let item = { item with received_at = now () } in
        let row = Yojson.Safe.to_string (event_to_json (Recorded item)) ^ "\n" in
        match search with
        | Recent -> Fs_compat.Append_confirmed (row, `Added item)
        | Entire ->
          (* The first delivery must see the same optional fields and
             admission time as a reader of the persisted bytes. *)
          (match event_of_json (Yojson.Safe.from_string row) with
           | Ok (Recorded original) -> Fs_compat.Append_confirmed (row, `Added original)
           | Error detail -> Fs_compat.Refuse_update (`Error detail)))
  | Error detail -> `Error detail
;;

(* Two facts the timeline needs later and only this moment has. They sit in
   the item's metadata, so its routing identity and text stay as received. *)
let activity_team_key = "activity_slack_team_id"
let activity_masked_key = "activity_masked_text"

let activity_channel item =
  match item.conversation.surface with
  | Discord { guild_id; _ } -> Some (External_activity.Discord { guild_id })
  | Slack { team_id; _ } ->
      let team_id = match List.assoc_opt activity_team_key item.metadata with
        | Some _ as observed -> observed
        | None -> team_id in
      Some (External_activity.Slack { team_id })
  | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _ -> None

let activity_text item =
  List.assoc_opt activity_masked_key item.metadata
  |> Option.value ~default:item.content_preview

(* Keep just the IDs at admission. Replaying an item never parses
   filenames, generated tables or a different body from a retry. *)
let authored_mentions_key = "authored_mentions"

let authored_mentions (item : item) =
  match List.filter (fun (key, _) -> String.equal key authored_mentions_key) item.metadata with
  | [] | _ :: _ :: _ -> []
  | [ _, encoded ] ->
    (match Yojson.Safe.from_string encoded with
     | json -> Keeper_lane_mentions.ids_of_json json |> Result.value ~default:[]
     | exception Yojson.Json_error _ -> [])

let with_activity_facts ?slack_activity_team_id ?activity_text ?authored_text ~base_path item =
  let team = match item.conversation.surface, slack_activity_team_id with
    | Slack { team_id; _ }, Some observed when team_id <> Some observed -> [activity_team_key, observed]
    | (Slack _ | Discord _ | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _), (Some _ | None) -> [] in
  let redaction =
    Keeper_chat_store_redaction.redaction_for ~base_dir:base_path ~keeper_name:item.keeper_name in
  let masked =
    let written = Option.value activity_text ~default:item.content_preview in
    let text = Keeper_secret_redaction.redact_text redaction written in
    if String.equal text item.content_preview then [] else [activity_masked_key, text] in
  (* A file name can hold a secret. The original service ID is the lookup
     key, so only redacted names and media types travel with that ID. *)
  let mask = Option.map (Keeper_secret_redaction.redact_text redaction) in
  let attachments =
    Option.map (List.map (fun (file : attachment) ->
      { file with name = mask file.name; media_type = mask file.media_type }))
      item.attachments in
  let mentions =
    match authored_text with
    | None -> []
    | Some input ->
      let ids =
        Keeper_secret_redaction.redact_text redaction input
        |> Keeper_chat_store_turn_append.user_line_mentions ~extra_mentions:[]
      in
      match ids with
      | [] -> []
      | _ ->
        let encoded = Keeper_lane_mentions.ids_to_json ids in
        [authored_mentions_key, Yojson.Safe.to_string encoded]
  in
  let metadata = List.filter (fun (key, _) -> key <> authored_mentions_key) item.metadata in
  { item with metadata = metadata @ team @ masked @ mentions; attachments }

let observe ~search ?slack_activity_team_id ?activity_text ?authored_text ~base_path item =
  match with_activity_facts ?slack_activity_team_id ?activity_text ?authored_text ~base_path item with
  | exception (Eio.Cancel.Cancelled _ as cancellation) -> raise cancellation
  (* Without the masked text the item would read as holding no secret, so it
     is refused like any other failed write. *)
  | exception exception_ -> `Error (Printexc.to_string exception_)
  | item ->
    let capture channel =
      External_activity_capture.chat ~base_path ~keeper:item.keeper_name
        ?room:(External_activity_capture.room item.conversation.surface) ~key:item.event_id
        channel ~source:(External_activity.Attention { event_id = item.event_id }) ~uploads:[] in
    let notify = match activity_channel item with
      | Some channel -> capture channel
      | None -> ignore in
    let result = admit_with_clock ~search ~now:Time_compat.now ~base_path item in
    (match result with
     | `Added original ->
         notify (match original.urgency with Ambient -> Ambient | Direct_message | Mention | System -> Message)
     | `Duplicate _ | `Error _ -> ());
    result
;;

let record_original ?slack_activity_team_id ?activity_text ?authored_text ~base_path item =
  match observe ~search:Entire ?slack_activity_team_id ?activity_text ?authored_text ~base_path item with
  | `Added original -> Ok (`Recorded original)
  | `Duplicate original -> Ok (`Duplicate original)
  | `Error detail -> Error detail
;;

let recent_result = function
  | `Added _ -> `Recorded
  | `Duplicate original -> `Duplicate original
  | `Error detail -> `Error detail

let record ?slack_activity_team_id ?activity_text ?authored_text ~base_path item =
  observe ~search:Recent ?slack_activity_team_id ?activity_text ?authored_text ~base_path item
  |> recent_result
;;

module For_testing = struct
  let record_with_clock ~now ~base_path item =
    admit_with_clock ~search:Recent ~now ~base_path item |> recent_result
end

let store_read_error ~base_path ~keeper_name =
  match load_events_result ~base_path ~keeper_name with
  | Ok _ -> None
  | Error error -> Some (read_error_to_string error)

(* One validation snapshot per inventory entry. *)
let last_validated = Atomic.make String_map.empty

let validate_rows ~known ~check ~path rows =
  if rows = "" then Ok None
  else
    let key = path_key path in
    let known = Option.map (fun prefix -> prefix, ()) (String_map.find_opt key known) in
    let* prefix, () =
      scan_prefix ~known ~check ~path ~empty:()
        ~f:(fun () ~start:_ ~stop:_ ~line_no:_ _ -> ()) rows
    in
    Ok (Some (key, prefix))
;;

let validate_stores ~check ~base_path names =
  let decode = validate_rows ~known:(Atomic.get last_validated) ~check in
  let observe valid keeper_name =
    check ();
    let path = attention_path ~base_path ~keeper_name in
    match read_complete ~path ~missing:None ~decode with
    | Ok None -> valid, (keeper_name, None)
    | Ok (Some (key, prefix)) -> String_map.add key prefix valid, (keeper_name, None)
    | Error err -> valid, (keeper_name, Some (read_error_to_string err))
  in
  let valid, results = List.fold_left_map observe String_map.empty names in
  check ();
  Atomic.set last_validated valid;
  results

let store_read_errors ~base_path = function
  | [] -> []
  | [ keeper_name ] -> [ keeper_name, store_read_error ~base_path ~keeper_name ]
  | _ :: _ :: _ as names ->
    Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__
      (fun ~check -> validate_stores ~check ~base_path names)
