open Keeper_chat_types
open Keeper_chat_store_paths
open Keeper_chat_store_row_codec
open Keeper_chat_store_delivery_rules

type strict_decode_cause =
  | Invalid_surface of string
  | Unknown_speaker_authority of string
  | Missing_speaker_authority
  | Invalid_row_contract of string
  | Unreadable_file of string

type strict_decode_error =
  { location : string
  ; cause : strict_decode_cause
  }

let strict_decode_error_to_string { location; cause } =
  match cause with
  | Invalid_surface detail ->
    Printf.sprintf "%s invalid surface field: %s" location detail
  | Unknown_speaker_authority label ->
    Printf.sprintf "%s unknown speaker_authority %S" location label
  | Missing_speaker_authority ->
    Printf.sprintf "%s speaker_id/speaker_name without speaker_authority" location
  | Invalid_row_contract detail -> Printf.sprintf "%s %s" location detail
  | Unreadable_file detail -> detail

type parsed_line =
  { message : chat_message option
  ; strict_decode_error : strict_decode_cause option
  }

let json_error_result ~file_path detail =
  report_persistence_read_drop
    ~reason:Read_drop_reason.Json_syntax_error
    ~path:file_path
    ~detail;
  { message = None; strict_decode_error = None }

let is_trim_space = function
  | ' ' | '\012' | '\n' | '\r' | '\t' -> true
  | _ -> false
;;

let is_blank_string s =
  let len = String.length s in
  let rec loop idx =
    if idx >= len
    then true
    else if is_trim_space (String.unsafe_get s idx)
    then loop (idx + 1)
    else false
  in
  loop 0
;;

let nonblank_string_of_field = function
  | Some (`String value) when not (is_blank_string value) -> Some value
  | Some _ | None -> None
;;

let string_of_field_default ~default = function
  | Some (`String value) -> value
  | Some _ | None -> default
;;

type scanned_row_fields =
  { mutable id : Yojson.Safe.t option
  ; mutable role : Yojson.Safe.t option
  ; mutable content : Yojson.Safe.t option
  ; mutable ts : Yojson.Safe.t option
  ; mutable attachments : Yojson.Safe.t option
  ; mutable mentions : Yojson.Safe.t option
  ; mutable tool_call_id : Yojson.Safe.t option
  ; mutable execution_id : Yojson.Safe.t option
  ; mutable tool_call_name : Yojson.Safe.t option
  ; mutable surface : Yojson.Safe.t option
  ; mutable conversation_id : Yojson.Safe.t option
  ; mutable external_message_id : Yojson.Safe.t option
  ; mutable workspace_id : Yojson.Safe.t option
  ; mutable sender_workspace_id : Yojson.Safe.t option
  ; mutable dashboard_sender : Yojson.Safe.t option
  ; mutable speaker_id : Yojson.Safe.t option
  ; mutable speaker_name : Yojson.Safe.t option
  ; mutable speaker_authority : Yojson.Safe.t option
  ; mutable audio : Yojson.Safe.t option
  ; mutable blocks : Yojson.Safe.t option
  ; mutable turn_ref : Yojson.Safe.t option
  ; mutable reply_capture : Yojson.Safe.t option
  ; mutable failure_kind : Yojson.Safe.t option
  ; mutable stream_lifecycle : Yojson.Safe.t option
  ; mutable approval_lifecycle : Yojson.Safe.t option
  ; mutable delivery_key : Yojson.Safe.t option
  ; mutable transcript_slot : Yojson.Safe.t option
  ; mutable disposition : Yojson.Safe.t option
  ; mutable passive_quote : Yojson.Safe.t option
  ; mutable first_unknown : string option
  }

let scan_row_fields fields =
  let acc =
    { id = None
    ; role = None
    ; content = None
    ; ts = None
    ; attachments = None
    ; mentions = None
    ; tool_call_id = None
    ; execution_id = None
    ; tool_call_name = None
    ; surface = None
    ; conversation_id = None
    ; external_message_id = None
    ; workspace_id = None
    ; sender_workspace_id = None
    ; dashboard_sender = None
    ; speaker_id = None
    ; speaker_name = None
    ; speaker_authority = None
    ; audio = None
    ; blocks = None
    ; turn_ref = None
    ; reply_capture = None
    ; failure_kind = None
    ; stream_lifecycle = None
    ; approval_lifecycle = None
    ; delivery_key = None
    ; transcript_slot = None
    ; disposition = None
    ; passive_quote = None
    ; first_unknown = None
    }
  in
  let rec loop = function
    | [] -> acc
    | (key, value) :: rest ->
      (match key with
       | "id" -> if Option.is_none acc.id then acc.id <- Some value
       | "role" -> if Option.is_none acc.role then acc.role <- Some value
       | "content" -> if Option.is_none acc.content then acc.content <- Some value
       | "ts" -> if Option.is_none acc.ts then acc.ts <- Some value
       | "attachments" ->
         if Option.is_none acc.attachments then acc.attachments <- Some value
       | "mentions" -> if Option.is_none acc.mentions then acc.mentions <- Some value
       | "tool_call_id" ->
         if Option.is_none acc.tool_call_id then acc.tool_call_id <- Some value
       | "execution_id" ->
         if Option.is_none acc.execution_id then acc.execution_id <- Some value
       | "tool_call_name" ->
         if Option.is_none acc.tool_call_name then acc.tool_call_name <- Some value
       | "surface" -> if Option.is_none acc.surface then acc.surface <- Some value
       | "conversation_id" ->
         if Option.is_none acc.conversation_id then acc.conversation_id <- Some value
       | "external_message_id" ->
         if Option.is_none acc.external_message_id
         then acc.external_message_id <- Some value
       | "workspace_id" ->
         if Option.is_none acc.workspace_id then acc.workspace_id <- Some value
       | "sender_workspace_id" ->
         if Option.is_none acc.sender_workspace_id then acc.sender_workspace_id <- Some value
       | "dashboard_sender" ->
         if Option.is_none acc.dashboard_sender then acc.dashboard_sender <- Some value
       | "speaker_id" ->
         if Option.is_none acc.speaker_id then acc.speaker_id <- Some value
       | "speaker_name" ->
         if Option.is_none acc.speaker_name then acc.speaker_name <- Some value
       | "speaker_authority" ->
         if Option.is_none acc.speaker_authority then acc.speaker_authority <- Some value
       | "audio" -> if Option.is_none acc.audio then acc.audio <- Some value
       | "blocks" -> if Option.is_none acc.blocks then acc.blocks <- Some value
       | "turn_ref" -> if Option.is_none acc.turn_ref then acc.turn_ref <- Some value
       | "reply_capture" ->
         if Option.is_none acc.reply_capture then acc.reply_capture <- Some value
       | "failure_kind" ->
         if Option.is_none acc.failure_kind then acc.failure_kind <- Some value
       | "stream_lifecycle" ->
         if Option.is_none acc.stream_lifecycle then acc.stream_lifecycle <- Some value
       | "approval_lifecycle" ->
         if Option.is_none acc.approval_lifecycle
         then acc.approval_lifecycle <- Some value
       | "delivery_key" ->
         if Option.is_none acc.delivery_key then acc.delivery_key <- Some value
       | "transcript_slot" ->
         if Option.is_none acc.transcript_slot then acc.transcript_slot <- Some value
       | "disposition" ->
         if Option.is_none acc.disposition then acc.disposition <- Some value
       | "passive_quote" ->
         if Option.is_none acc.passive_quote then acc.passive_quote <- Some value
       (* Retired label-only [source] is tolerated without restoring [surface]. *)
       | "source" -> ()
       | unknown ->
         if Option.is_none acc.first_unknown then acc.first_unknown <- Some unknown);
      loop rest
  in
  loop fields
;;

let decode_audio_fields ~file_path fields =
  let token = ref None in
  let mime = ref None in
  let duration_sec = ref None in
  let message_text = ref None in
  let audio_url = ref None in
  let device_id = ref None in
  let expired = ref None in
  List.iter
    (fun (key, value) ->
       match key with
       | "token" -> if Option.is_none !token then token := Some value
       | "mime" -> if Option.is_none !mime then mime := Some value
       | "duration_sec" ->
         if Option.is_none !duration_sec then duration_sec := Some value
       | "message_text" ->
         if Option.is_none !message_text then message_text := Some value
       | "audio_url" -> if Option.is_none !audio_url then audio_url := Some value
       | "device_id" -> if Option.is_none !device_id then device_id := Some value
       | "expired" -> if Option.is_none !expired then expired := Some value
       | _ -> ())
    fields;
  let str_opt = function
    | Some (`String s) -> Some s
    | Some _ | None -> None
  in
  match str_opt !token, str_opt !mime with
  | Some token, Some mime ->
    let duration_sec =
      match !duration_sec with
      | Some (`Float f) -> Some f
      | Some _ | None -> None
    in
    let message_text = Option.value (str_opt !message_text) ~default:"" in
    let audio_url = str_opt !audio_url in
    let device_id = str_opt !device_id in
    let expired =
      match !expired with
      | Some (`Bool b) -> b
      | Some _ | None -> false
    in
    Some { token; audio_url; mime; duration_sec; message_text; device_id; expired }
  | _ ->
    (* audio without token+mime is malformed; drop the field but
       keep the row (text-only render). *)
    report_persistence_read_drop
      ~reason:Read_drop_reason.Invalid_payload
      ~path:file_path
      ~detail:"audio field missing token/mime";
    None
;;

let decode_attachment_fields fields =
  let id = ref None in
  let att_type = ref None in
  let name = ref None in
  let size = ref None in
  let mime_type = ref None in
  let data = ref None in
  let width = ref None in
  let height = ref None in
  List.iter
    (fun (key, value) ->
       match key with
       | "id" -> if Option.is_none !id then id := Some value
       | "type" -> if Option.is_none !att_type then att_type := Some value
       | "name" -> if Option.is_none !name then name := Some value
       | "size" -> if Option.is_none !size then size := Some value
       | "mime_type" -> if Option.is_none !mime_type then mime_type := Some value
       | "data" -> if Option.is_none !data then data := Some value
       | "width" -> if Option.is_none !width then width := Some value
       | "height" -> if Option.is_none !height then height := Some value
       | _ -> ())
    fields;
  let id = string_of_field_default ~default:"" !id in
  let data = string_of_field_default ~default:"" !data in
  (* The type word must decode to a media kind. A missing or unknown word
     drops this attachment (the same malformed-entry rule as a missing id
     above) instead of fabricating a type the model-input dispatch would
     then misclassify. *)
  let att_type =
    match !att_type with
    | Some (`String raw) -> Attachment_store.media_kind_of_string raw
    | Some _ | None -> None
  in
  if String.equal id "" || String.equal data ""
  then None
  else (
    let int_nonneg = function
      | Some (`Int i) when i >= 0 -> Some i
      | Some _ | None -> None
    in
    match att_type with
    | None -> None
    | Some att_type ->
    Some
      { id
      ; att_type
      ; name = string_of_field_default ~default:"" !name
      ; size = (match !size with Some (`Int i) -> i | Some _ | None -> 0)
      ; mime_type = string_of_field_default ~default:"" !mime_type
      ; data
      ; width = int_nonneg !width
      ; height = int_nonneg !height
      })
;;

let parse_json_decoded ~file_path json : parsed_line =
  try
    match json with
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      let detail = "chat row must be an object" in
      report_persistence_read_drop
        ~reason:Read_drop_reason.Invalid_payload
        ~path:file_path
        ~detail;
      report_persistence_read_drop
        ~reason:Read_drop_reason.Invalid_payload
        ~path:file_path
        ~detail:"chat row missing role and readable text/structured payload";
      { message = None; strict_decode_error = Some (Invalid_row_contract detail) }
    | `Assoc fields ->
      let scanned = scan_row_fields fields in
      let role_label = string_of_field_default ~default:"" scanned.role in
      let parsed_role = Role.of_label role_label in
      let content = string_of_field_default ~default:"" scanned.content in
      let ts =
        match scanned.ts with
        | Some (`Float f) -> Some f
        | Some _ | None -> None
      in
      let tool_call_id = nonblank_string_of_field scanned.tool_call_id in
      let execution_id_result =
        match scanned.execution_id with
        | None -> Ok None
        | Some (`String raw) when not (is_blank_string raw) ->
          Ok (Some (Ids.Execution_id.of_string raw))
        | Some (`String _) -> Error "row execution_id must not be blank"
        | Some _ -> Error "row execution_id must be a string"
      in
      let execution_id =
        match execution_id_result with
        | Ok execution_id -> execution_id
        | Error _ -> None
      in
      let tool_call_name = nonblank_string_of_field scanned.tool_call_name in
      let surface, surface_error =
        match scanned.surface with
        | None -> None, None
        | Some surface_json -> (
            match Surface_ref.of_json surface_json with
            | Ok s -> Some s, None
            | Error detail ->
                (* A persisted surface is the row's only typed routing
                   identity. One that does not decode cannot be read as
                   "no surface": that would move a connector message into
                   unscoped global history. Both readers refuse the row —
                   the permissive reader drops it (counted here as a read
                   drop), the strict reader stops at it. *)
                report_persistence_read_drop
                  ~reason:Read_drop_reason.Invalid_payload
                  ~path:file_path
                  ~detail:(Printf.sprintf "invalid surface field: %s" detail);
                None, Some (Invalid_surface detail))
      in
      let conversation_id = nonblank_string_of_field scanned.conversation_id in
      let external_message_id = nonblank_string_of_field scanned.external_message_id in
      let workspace_id = nonblank_string_of_field scanned.workspace_id in
      let sender_workspace_id = nonblank_string_of_field scanned.sender_workspace_id in
      let speaker, speaker_error =
        let speaker_id = nonblank_string_of_field scanned.speaker_id in
        let speaker_name = nonblank_string_of_field scanned.speaker_name in
        match nonblank_string_of_field scanned.speaker_authority with
        | Some label -> (
            match authority_of_label label with
            | Some speaker_authority ->
                Some { speaker_id; speaker_name; speaker_authority }, None
            | None ->
                (* Unknown authority label: surface it instead of guessing
                   a class; the row itself stays valid. *)
                report_persistence_read_drop
                  ~reason:Read_drop_reason.Invalid_payload
                  ~path:file_path
                  ~detail:
                    (Printf.sprintf "unknown speaker_authority %S" label);
                None, Some (Unknown_speaker_authority label))
        | None ->
            (match speaker_id, speaker_name with
             | None, None -> None, None
             | _ ->
                 (* id/name without an authority class never comes from our
                    writer; report so the producer gets fixed. *)
                 report_persistence_read_drop
                   ~reason:Read_drop_reason.Invalid_payload
                   ~path:file_path
                   ~detail:"speaker_id/speaker_name without speaker_authority";
                 None, Some Missing_speaker_authority)
      in
      let dashboard_sender, dashboard_sender_error =
        let refuse detail =
          (* Only the stream writes this field, from a parsed user id, on a
             line its route received from a person; any other value is a
             broken writer. The row stays valid. *)
          let detail = "dashboard_sender " ^ detail in
          report_persistence_read_drop
            ~reason:Read_drop_reason.Invalid_payload
            ~path:file_path
            ~detail;
          None, Some (Invalid_row_contract detail)
        in
        match scanned.dashboard_sender with
        | None -> None, None
        | Some (`String value) ->
          (match speaker, speaker_error with
           | Some { speaker_authority = Owner; _ }, (Some _ | None) ->
             (match Authz_types.User_id.of_string value with
              | Ok person -> Some person, None
              | Error error -> refuse (Authz_id.error_to_string error))
           | Some { speaker_authority = Keeper | External | Agent_session; _ }, (Some _ | None)
           | None, None -> refuse "on a line that is not an owner's"
           (* The speaker's own error was reported and is the row's strict
              cause; the field is dropped with it. *)
           | None, Some (_ : strict_decode_cause) -> None, None)
        | Some (_ : Yojson.Safe.t) -> refuse "is not a string"
      in
      let strict_decode_error =
        match surface_error, speaker_error with
        | Some _, (Some _ | None) -> surface_error
        | None, Some _ -> speaker_error
        | None, None -> dashboard_sender_error
      in
      let audio =
        match scanned.audio with
        | Some (`Assoc audio_fields) -> decode_audio_fields ~file_path audio_fields
        | Some _ | None -> None
      in
      let attachments =
        match scanned.attachments with
        | Some (`List att_list) ->
            let atts =
              List.filter_map
                (function
                  | `Assoc att_fields -> decode_attachment_fields att_fields
                  | _ -> None)
                att_list
            in
            if atts = [] then None else Some atts
        | Some _ | None -> None
      in
      let mentions =
        (* Absent field = pre-P4 row or no mentions; both read as [].
           Entries that cannot mint an id are reported and skipped — the
           row itself stays valid (losing one malformed mention must not
           drop the whole line from the lane). *)
        match scanned.mentions with
        | None -> []
        | Some (`List items) ->
            List.filter_map
              (fun item ->
                match item with
                | `String value -> (
                    match Keeper_identity.Keeper_id.of_string value with
                    | Some _ as id -> id
                    | None ->
                        report_persistence_read_drop
                          ~reason:
                            Read_drop_reason.Invalid_payload
                          ~path:file_path
                          ~detail:
                            (Printf.sprintf "empty mention entry %S" value);
                        None)
                | _ ->
                    report_persistence_read_drop
                      ~reason:
                        Read_drop_reason.Invalid_payload
                      ~path:file_path
                      ~detail:"non-string mention entry";
                    None)
              items
        | Some _ ->
            report_persistence_read_drop
              ~reason:Read_drop_reason.Invalid_payload
              ~path:file_path
              ~detail:"mentions field is not a list";
            []
      in
      let blocks =
        match scanned.blocks with
        | None -> None
        | Some blocks_json -> (
            match Keeper_chat_blocks.blocks_of_yojson blocks_json with
            | Some _ as blocks -> blocks
            | None ->
                report_persistence_read_drop
                  ~reason:Read_drop_reason.Invalid_payload
                  ~path:file_path
                  ~detail:"invalid blocks field";
                None)
      in
      let contract_result =
        match scanned.first_unknown with
        | None -> Ok ()
        | Some key -> Error (Printf.sprintf "unknown chat row field %S" key)
      in
      let strict_decode_error =
        match contract_result with
        | Ok () -> strict_decode_error
        | Error detail ->
          report_persistence_read_drop ~reason:Read_drop_reason.Invalid_payload
            ~path:file_path ~detail;
          Some (Invalid_row_contract detail)
      in
      let turn_ref =
        (* Parse the join key; a malformed value is surfaced as
           a read drop and reads as [None] — never repaired. *)
        match nonblank_string_of_field scanned.turn_ref with
        | None -> None
        | Some s -> (
            match Ids.Turn_ref.of_string s with
            | Some _ as tr -> tr
            | None ->
                report_persistence_read_drop
                  ~reason:Read_drop_reason.Invalid_payload
                  ~path:file_path
                  ~detail:(Printf.sprintf "invalid turn_ref %S" s);
                None)
      in
      let failure_kind =
        match scanned.failure_kind with
        | None -> None
        | Some (`String raw) ->
          (match parsed_role with
           | Some Role.Request_failure ->
             (match Keeper_request_failure.Failure_kind.of_wire raw with
              | Some _ as kind -> kind
              | None ->
                report_persistence_read_drop
                  ~reason:Read_drop_reason.Invalid_payload
                  ~path:file_path
                  ~detail:(Printf.sprintf "unknown failure_kind %S" raw);
                None)
           | Some (Role.User | Role.Assistant | Role.System | Role.Tool) | None ->
             report_persistence_read_drop
               ~reason:Read_drop_reason.Invalid_payload
               ~path:file_path
               ~detail:"failure_kind present on non-request_failure chat row";
             None)
        | Some _ ->
          report_persistence_read_drop
            ~reason:Read_drop_reason.Invalid_payload
            ~path:file_path
            ~detail:"failure_kind field is not a string";
          None
      in
      let stream_lifecycle =
        match scanned.stream_lifecycle with
        | None -> None
        | Some stream_lifecycle_json ->
            parse_stream_lifecycle ~path:file_path stream_lifecycle_json
      in
      let approval_lifecycle =
        match scanned.approval_lifecycle with
        | None -> None
        | Some lifecycle_json ->
          parse_approval_lifecycle ~path:file_path lifecycle_json
      in
      let delivery_provenance =
        (* Same read-drop convention as [turn_ref]: a malformed persisted
           value is surfaced and reads as [None] — the row stays valid.
           This reader only renders, so it can carry on without the
           provenance; [provenance_of_line] decodes the same pair through
           the same function but must fail its transaction instead, because
           a skipped row there would answer "not appended yet" for a
           delivery that is already on disk. *)
        match scanned.delivery_key, scanned.transcript_slot with
        | None, None -> None
        | delivery_key_opt, transcript_slot_opt ->
          let pair_fields =
            match delivery_key_opt, transcript_slot_opt with
            | Some k, Some s -> [ "delivery_key", k; "transcript_slot", s ]
            | Some k, None -> [ "delivery_key", k ]
            | None, Some s -> [ "transcript_slot", s ]
            | None, None -> []
          in
          (match
             Keeper_chat_delivery_identity.delivery_provenance_of_fields pair_fields
           with
           | Ok None -> None
           | Ok (Some provenance) -> Some provenance
           | Error detail ->
               report_persistence_read_drop
                 ~reason:Read_drop_reason.Invalid_payload
                 ~path:file_path
                 ~detail:(Printf.sprintf "invalid delivery provenance: %s" detail);
               None)
      in
      let disposition =
        (* An absent field is an ordinary row. A value that is present and not
           known is not read as an ordinary row: that would show a passive row
           as conversation, so the row is dropped and reported below. *)
        match scanned.disposition with
        | None -> Ok Conversation
        | Some (`String "passive") -> Ok Passive_row
        | Some (`String "fork_exchange") ->
          if mentions = [] && Option.exists is_fork_provenance delivery_provenance
          then Ok Fork_exchange
          else Error "channel exchange has no exact delivery or carries mentions"
        | Some (`Assoc _ as reaction) ->
          (* A reaction row is a user row. It is not the message the reaction was
             put on, so it may not carry a message id of its own. *)
          (match parsed_role, external_message_id with
           | Some Role.User, None ->
             Result.map (fun reaction -> Reaction_row reaction) (reaction_of_json reaction)
           | Some Role.User, Some _ -> Error "a reaction row has no message id of its own"
           | ( ( Some (Role.Assistant | Role.System | Role.Tool | Role.Request_failure)
               | None )
             , (Some _ | None) ) -> Error "a reaction row is a user row")
        | Some other ->
            Error
              (Printf.sprintf "unknown chat row disposition %s"
                 (Yojson.Safe.to_string other))
      in
      let passive_quote =
        (* A quote says how far a conversation has been read, so one that cannot
           be trusted is not read as absent: the row is dropped and reported. It
           belongs only to a conversation user row. *)
        match scanned.passive_quote with
        | None -> Ok None
        | Some quote_json ->
          (match disposition, parsed_role with
           | Ok Conversation, Some Role.User ->
             Result.map Option.some (passive_quote_of_json quote_json)
           | Ok (Passive_row | Fork_exchange | Reaction_row _), Some Role.User
           | ( Ok (Conversation | Passive_row | Fork_exchange | Reaction_row _)
             , ( Some (Role.Assistant | Role.System | Role.Tool | Role.Request_failure)
               | None ) )
           | Error _, _ -> Error "passive_quote belongs only to a conversation user row")
      in
      let row_kind =
        Result.bind disposition (fun disposition ->
          Result.map (fun quote -> disposition, quote) passive_quote)
      in
      let reply_capture_result =
        match scanned.reply_capture with
        | None -> Ok None
        | Some json ->
          let is_conversation = match row_kind with
            | Ok (Conversation, _) -> true
            | Ok ((Passive_row | Fork_exchange | Reaction_row _), _) | Error _ -> false in
          let is_terminal_result =
            Option.exists (fun (provenance : Keeper_chat_delivery_identity.delivery_provenance) ->
              Keeper_chat_delivery_identity.transcript_slot_equal
                provenance.transcript_slot Keeper_chat_delivery_identity.Terminal_result)
              delivery_provenance
          in
          if not (is_conversation && is_terminal_result && Option.is_some turn_ref
                  && Option.exists (Role.equal Role.Assistant) parsed_role)
          then Error "reply capture belongs to a terminal assistant row with a turn"
          else
            let keys = List.map fst fields in
            if List.length keys <> List.length (List.sort_uniq String.compare keys)
            then Error "reply capture row contains duplicate fields"
            else
              match Keeper_reply_capture.availability_of_json json with
              | Ok receipt -> Ok (Some receipt)
              | Error _ -> Error "invalid reply capture metadata"
      in
      let reply_capture, strict_decode_error =
        let strict_decode_error =
          match row_kind, strict_decode_error with
          | Error detail, None -> Some (Invalid_row_contract detail)
          | Error _, Some _ | Ok _, (Some _ | None) -> strict_decode_error
        in
        match reply_capture_result with
        | Ok receipt -> receipt, strict_decode_error
        | Error detail ->
          report_persistence_read_drop ~reason:Read_drop_reason.Invalid_payload ~path:file_path ~detail;
          let strict_decode_error = match strict_decode_error with
            | Some _ -> strict_decode_error
            | None -> Some (Invalid_row_contract detail) in
          None, strict_decode_error
      in
      let delivery_execution_identity_valid =
        match delivery_provenance with
        | Some provenance ->
          (match validate_delivery_fields ~provenance fields with
           | Ok () -> true
           | Error detail ->
             report_persistence_read_drop
               ~reason:Read_drop_reason.Invalid_payload ~path:file_path
               ~detail:(Printf.sprintf "invalid delivery row identity: %s" detail);
             false)
        | None ->
          (match execution_id_result with
           | Ok _ -> true
           | Error detail ->
            report_persistence_read_drop
              ~reason:Read_drop_reason.Invalid_payload
              ~path:file_path
              ~detail:(Printf.sprintf "invalid execution identity: %s" detail);
            false)
      in
      let has_structured_payload =
        Option.is_some audio
        || Option.exists (fun values -> values <> []) attachments
        || Option.exists (fun values -> values <> []) blocks
        (* A Gate lifecycle row's payload is its typed phase. The store used to
           compose a sentence beside it, so the row also had text and passed
           here by accident; with the sentence gone the row is all typed field,
           and dropping it would delete the durable record of an external
           effect on read. *)
        || Option.is_some failure_kind
        || Option.is_some approval_lifecycle
        || Option.exists (fun provenance ->
             Keeper_chat_delivery_identity.transcript_slot_is_internal
               provenance.Keeper_chat_delivery_identity.transcript_slot) delivery_provenance
      in
      let message =
        match row_kind with
        | Error detail ->
            report_persistence_read_drop
              ~reason:Read_drop_reason.Invalid_payload
              ~path:file_path
              ~detail;
            None
        | Ok (disposition, passive_quote) ->
        if Option.is_some surface_error then None
        else if not delivery_execution_identity_valid then None
        else if role_label = "" || (content = "" && not has_structured_payload) then (
          report_persistence_read_drop
            ~reason:Read_drop_reason.Invalid_payload
            ~path:file_path
            ~detail:"chat row missing role and readable text/structured payload";
          None)
        else
          match contract_result, parsed_role with
          | Error _, _ -> None
          | Ok _, None ->
              (* An unknown role cannot participate in any lane
                 semantics (watermark, pending, rendering); surface it
                 instead of carrying an untyped row. *)
              report_persistence_read_drop
                ~reason:Read_drop_reason.Invalid_payload
                ~path:file_path
                ~detail:(Printf.sprintf "unknown chat row role %S" role_label);
              None
          | Ok _, Some Role.Tool when tool_call_name = None ->
              report_persistence_read_drop
                ~reason:Read_drop_reason.Invalid_payload
                ~path:file_path
                ~detail:"tool chat row missing non-empty tool_call_name";
              None
          | Ok (),
            Some
              (( Role.User
               | Role.Assistant
               | Role.System
               | Role.Request_failure
               | Role.Tool ) as role) ->
              (match nonblank_string_of_field scanned.id, ts with
               | None, _ ->
                   report_persistence_read_drop
                     ~reason:Read_drop_reason.Invalid_payload
                     ~path:file_path
                     ~detail:"chat row missing nonblank id";
                   None
               | Some _, None ->
                   (* [encode_line] always writes a float [ts]; a row without one
                      cannot be ordered, paged or joined, so it is dropped. *)
                   report_persistence_read_drop
                     ~reason:Read_drop_reason.Invalid_payload
                     ~path:file_path
                     ~detail:"chat row missing float ts";
                   None
               | Some id, Some ts ->
                   Some
                     { id; role; content; ts; attachments; tool_call_id; execution_id;
                       tool_call_name; surface; conversation_id;
                       external_message_id; workspace_id; sender_workspace_id; dashboard_sender; speaker;
                       audio; blocks;
                       mentions; turn_ref; reply_capture; failure_kind; stream_lifecycle;
                       approval_lifecycle; delivery_provenance; disposition;
                       passive_quote })
      in
      { message; strict_decode_error }
  with Yojson.Json_error detail -> json_error_result ~file_path detail

let parse_line_decoded ~file_path (line : string) : parsed_line =
  try parse_json_decoded ~file_path (Yojson.Safe.from_string line) with
  | Yojson.Json_error detail -> json_error_result ~file_path detail

let parse_line ~file_path line =
  (parse_line_decoded ~file_path line).message
;;
