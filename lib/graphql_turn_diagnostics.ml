module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Snapshot = Keeper_provider_input_snapshot
module Message = Agent_core.Types
module Search = Keeper_memory_search_request

open Result.Syntax

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  ; include_input_prompt_link : bool
  ; include_turn_evidence : bool
  }

type diagnostics_scope =
  { td_config : Workspace.config
  ; td_keeper : string
  ; td_turn_ref : Ids.Turn_ref.t
  ; td_include_input_prompt_link : bool
  ; td_include_turn_evidence : bool
  }

(* ------------------------------------------------------------------------- *)
(* Captured memory-search tool_use_id helper (exact parity with REST          *)
(* /provider-input/part?reply_evidence=1)                                     *)
(* ------------------------------------------------------------------------- *)

let assistant_index_for_result index (manifest : Snapshot.manifest) =
  let rec walk assistant_index = function
    | [] -> None
    | (part : Snapshot.part) :: rest ->
        let role =
          match part.part_kind with
          | Snapshot.Message { role; origin = _ } -> Some role
          | Snapshot.System_prompt | Snapshot.Tool_schema _ -> None
        in
        if part.part_index = index then (
          match role with
          | Some Message.Tool -> assistant_index
          | Some (Message.Assistant | Message.System | Message.User) | None ->
              None)
        else
          match role with
          | Some Message.Tool -> walk assistant_index rest
          | Some Message.Assistant -> walk (Some part.part_index) rest
          | Some (Message.System | Message.User) | None -> walk None rest
  in
  walk None manifest.mf_parts
;;

let rec unique_json_fields (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
      List.length (List.sort_uniq String.compare (List.map fst fields))
      = List.length fields
      && List.for_all (fun (_, value) -> unique_json_fields value) fields
  | `List values -> List.for_all unique_json_fields values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> true
;;

let decode_captured_message text =
  match
    let json = Yojson.Safe.from_string text in
    if not (unique_json_fields json) then None
    else Some (Keeper_context_core_message_json.message_of_json json)
  with
  | outcome -> outcome
  | exception (Yojson.Json_error _ | Invalid_argument _) -> None
;;

let captured_tool_input ~descriptor_id tool_use_id (message : Message.message) =
  if message.role <> Message.Assistant then None
  else
    let calls =
      List.filter_map
        (function
          | Message.ToolUse { id; name; input }
            when String.equal id tool_use_id ->
              Some (name, input)
          | Message.ToolUse _ | Message.ToolResult _ | Message.Text _
          | Message.Thinking _ | Message.ReasoningDetails _
          | Message.RedactedThinking _ | Message.ToolReference _
          | Message.Image _ | Message.Document _ | Message.Audio _ ->
              None)
        message.content
    in
    match (calls, Keeper_tool_descriptor.find_id descriptor_id) with
    | [ (name, input) ], Some descriptor ->
        if
          List.exists (String.equal name)
            (Keeper_tool_descriptor.keeper_model_names descriptor)
        then Some input
        else None
    | _, _ -> None
;;

let result_payload (message : Message.message) =
  if message.role <> Message.Tool then None
  else
    match message.content with
    | [ Message.ToolResult
          { tool_use_id; content; outcome; json; content_blocks }
      ]
      when String.trim tool_use_id <> ""
           && message.tool_call_id = Some tool_use_id
           && Option.is_none content_blocks
           && not (Message.tool_result_outcome_is_error outcome) -> (
        match Yojson.Safe.from_string content with
        | payload
          when unique_json_fields payload
               && Option.fold ~none:true ~some:(Yojson.Safe.equal payload) json
          ->
            Some (tool_use_id, payload)
        | _ | (exception Yojson.Json_error _) -> None)
    | []
    | _ :: _ :: _
    | [ ( Message.ToolResult _ | Text _ | Thinking _ | ReasoningDetails _
        | RedactedThinking _ | ToolUse _ | ToolReference _ | Image _
        | Document _ | Audio _ ) ] ->
        None
;;

let captured_search_tool_use_id ~config (manifest : Snapshot.manifest)
    (part : Snapshot.part_content) =
  let open Option.Syntax in
  let snapshot = manifest.mf_snapshot in
  let* _ = snapshot.reply_request_node_id in
  let index = part.pc_part.part_index in
  let* assistant_index = assistant_index_for_result index manifest in
  let* result_msg = decode_captured_message part.pc_text in
  let* tool_use_id, payload = result_payload result_msg in
  let* assistant_part =
    Result.to_option
      (Snapshot.read_manifest_part ~config ~keeper:snapshot.keeper
         ~turn_ref:snapshot.turn_ref ~index:assistant_index manifest)
  in
  let* assistant_msg = decode_captured_message assistant_part.pc_text in
  let* input =
    captured_tool_input ~descriptor_id:"keeper.memory.search" tool_use_id
      assistant_msg
  in
  if Snapshot.reply_omits_messages ~config manifest ~parts:[ assistant_index; index ]
  then None
  else
    let* _search = Search.captured ~input ~payload in
    Some tool_use_id
;;

(* ------------------------------------------------------------------------- *)
(* Internal carriers & enum helpers                                           *)
(* ------------------------------------------------------------------------- *)

type turn_record_ready =
  { tr_skipped_rows : int
  ; tr_record_json : string
  }

type transcript_role =
  | Tr_user
  | Tr_assistant
  | Tr_request_failure
[@@deriving enumerate]

let transcript_role_name = function
  | Tr_user -> "USER"
  | Tr_assistant -> "ASSISTANT"
  | Tr_request_failure -> "REQUEST_FAILURE"
;;

let transcript_role_of_chat_role = function
  | Keeper_chat_types.Role.User -> Ok Tr_user
  | Keeper_chat_types.Role.Assistant -> Ok Tr_assistant
  | Keeper_chat_types.Role.Request_failure -> Ok Tr_request_failure
  | Keeper_chat_types.Role.System | Keeper_chat_types.Role.Tool ->
      Error "unexpected non-transcript role in turn transcript"
;;

type transcript_line =
  { tl_role : transcript_role
  ; tl_content : string
  ; tl_ts : float
  }

type transcript_ready =
  { ttr_found : bool
  ; ttr_user : transcript_line list
  ; ttr_assistant : transcript_line list
  }

let transcript_lines_of_messages msgs =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (m : Keeper_chat_types.chat_message) :: rest ->
        let* tl_role = transcript_role_of_chat_role m.role in
        loop ({ tl_role; tl_content = m.content; tl_ts = m.ts } :: acc) rest
  in
  loop [] msgs
;;

type cache_outcome_error_code =
  | Coe_unknown_keeper
  | Coe_meta_unavailable
  | Coe_ledger_unreadable
[@@deriving enumerate]

let cache_outcome_error_code_name = function
  | Coe_unknown_keeper -> "UNKNOWN_KEEPER"
  | Coe_meta_unavailable -> "META_UNAVAILABLE"
  | Coe_ledger_unreadable -> "LEDGER_UNREADABLE"
;;

type cache_outcome_error =
  { coe_code : cache_outcome_error_code
  ; coe_message : string
  }

let keeper_born_at ~config ~keeper =
  match Keeper_meta_store.read_meta_presence config keeper with
  | Error detail ->
      Error { coe_code = Coe_meta_unavailable; coe_message = detail }
  | Ok Keeper_meta_store.Meta_absent ->
      Error
        { coe_code = Coe_unknown_keeper
        ; coe_message = Printf.sprintf "unknown keeper: %s" keeper
        }
  | Ok (Keeper_meta_store.Meta_not_current detail) ->
      Error { coe_code = Coe_meta_unavailable; coe_message = detail }
  | Ok (Keeper_meta_store.Meta_present meta) -> (
      let created_at = meta.Keeper_meta_contract.created_at in
      match Workspace_resilience.Time.parse_iso8601_opt created_at with
      | Some born_at -> Ok born_at
      | None ->
          Error
            { coe_code = Coe_meta_unavailable
            ; coe_message =
                Printf.sprintf "keeper %s: created_at %S is not an ISO 8601 time"
                  keeper created_at
            })
;;

(* ------------------------------------------------------------------------- *)
(* GraphQL schema construction                                                *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (authorized, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  (* 1. Exact Turn Record *)
  let turn_record_ready_typ =
    Schema.obj "KeeperTurnRecordDiagnosticReady"
      ~fields:
        [ Schema.field "skippedRows"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : turn_record_ready) -> r.tr_skipped_rows)
        ; Schema.field "recordJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : turn_record_ready) -> r.tr_record_json)
        ]
  in
  let turn_record_not_found_typ =
    Schema.obj "KeeperTurnRecordNotFound"
      ~fields:
        [ Schema.field "notFoundDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let turn_record_unavailable_typ =
    Schema.obj "KeeperTurnRecordUnavailable"
      ~fields:
        [ Schema.field "unavailableDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let turn_record_result_typ :
      (ctx, [ `KeeperTurnRecordDiagnosticResult ]) Schema.abstract_typ =
    Schema.union "KeeperTurnRecordDiagnosticResult"
  in
  let turn_record_as_ready =
    Schema.add_type turn_record_result_typ turn_record_ready_typ
  in
  let turn_record_as_not_found =
    Schema.add_type turn_record_result_typ turn_record_not_found_typ
  in
  let turn_record_as_unavailable =
    Schema.add_type turn_record_result_typ turn_record_unavailable_typ
  in

  (* 2. Turn Transcript *)
  let transcript_role_typ =
    Schema.enum "KeeperTurnTranscriptRole"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (transcript_role_name v) ~value:v)
           all_of_transcript_role)
  in
  let transcript_line_typ =
    Schema.obj "KeeperTurnTranscriptLine"
      ~fields:
        [ Schema.field "role"
            ~typ:(Schema.non_null transcript_role_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (l : transcript_line) -> l.tl_role)
        ; Schema.field "content"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (l : transcript_line) -> l.tl_content)
        ; Schema.field "ts"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (l : transcript_line) -> l.tl_ts)
        ]
  in
  let transcript_ready_typ =
    Schema.obj "KeeperTurnTranscriptReady"
      ~fields:
        [ Schema.field "found"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : transcript_ready) -> r.ttr_found)
        ; Schema.field "user"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null transcript_line_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : transcript_ready) -> r.ttr_user)
        ; Schema.field "assistant"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null transcript_line_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : transcript_ready) -> r.ttr_assistant)
        ]
  in
  let transcript_unavailable_typ =
    Schema.obj "KeeperTurnTranscriptUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let transcript_result_typ :
      (ctx, [ `KeeperTurnTranscriptResult ]) Schema.abstract_typ =
    Schema.union "KeeperTurnTranscriptResult"
  in
  let transcript_as_ready =
    Schema.add_type transcript_result_typ transcript_ready_typ
  in
  let transcript_as_unavailable =
    Schema.add_type transcript_result_typ transcript_unavailable_typ
  in

  (* 3. Cache Outcome *)
  let cache_outcome_error_code_typ =
    Schema.enum "KeeperCacheOutcomeErrorCode"
      ~values:
        (List.map
           (fun v ->
             Schema.enum_value (cache_outcome_error_code_name v) ~value:v)
           all_of_cache_outcome_error_code)
  in
  let cache_outcome_ready_typ =
    Schema.obj "KeeperCacheOutcomeReady"
      ~fields:
        [ Schema.field "readingJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (json_str : string) -> json_str)
        ]
  in
  let cache_outcome_error_typ =
    Schema.obj "KeeperCacheOutcomeError"
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null cache_outcome_error_code_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : cache_outcome_error) -> e.coe_code)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : cache_outcome_error) -> e.coe_message)
        ]
  in
  let cache_outcome_result_typ :
      (ctx, [ `KeeperCacheOutcomeResult ]) Schema.abstract_typ =
    Schema.union "KeeperCacheOutcomeResult"
  in
  let cache_outcome_as_ready =
    Schema.add_type cache_outcome_result_typ cache_outcome_ready_typ
  in
  let cache_outcome_as_error =
    Schema.add_type cache_outcome_result_typ cache_outcome_error_typ
  in

  (* 4. Provider Input Manifest *)
  let manifest_ready_typ =
    Schema.obj "KeeperProviderInputManifestReady"
      ~fields:
        [ Schema.field "manifestJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (json_str : string) -> json_str)
        ]
  in
  let manifest_not_found_typ =
    Schema.obj "KeeperProviderInputManifestNotFound"
      ~fields:
        [ Schema.field "notFoundDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let manifest_unavailable_typ =
    Schema.obj "KeeperProviderInputManifestUnavailable"
      ~fields:
        [ Schema.field "unavailableDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let manifest_result_typ :
      (ctx, [ `KeeperProviderInputManifestResult ]) Schema.abstract_typ =
    Schema.union "KeeperProviderInputManifestResult"
  in
  let manifest_as_ready =
    Schema.add_type manifest_result_typ manifest_ready_typ
  in
  let manifest_as_not_found =
    Schema.add_type manifest_result_typ manifest_not_found_typ
  in
  let manifest_as_unavailable =
    Schema.add_type manifest_result_typ manifest_unavailable_typ
  in

  (* 5. Provider Input Part *)
  let part_ready_typ =
    Schema.obj "KeeperProviderInputPartReady"
      ~fields:
        [ Schema.field "partJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (json_str : string) -> json_str)
        ]
  in
  let part_invalid_index_typ =
    Schema.obj "KeeperProviderInputPartInvalidIndex"
      ~fields:
        [ Schema.field "invalidDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let part_not_found_typ =
    Schema.obj "KeeperProviderInputPartNotFound"
      ~fields:
        [ Schema.field "notFoundDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let part_unavailable_typ =
    Schema.obj "KeeperProviderInputPartUnavailable"
      ~fields:
        [ Schema.field "unavailableDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let part_result_typ :
      (ctx, [ `KeeperProviderInputPartResult ]) Schema.abstract_typ =
    Schema.union "KeeperProviderInputPartResult"
  in
  let part_as_ready = Schema.add_type part_result_typ part_ready_typ in
  let part_as_invalid_index =
    Schema.add_type part_result_typ part_invalid_index_typ
  in
  let part_as_not_found = Schema.add_type part_result_typ part_not_found_typ in
  let part_as_unavailable =
    Schema.add_type part_result_typ part_unavailable_typ
  in

  (* Root Turn Diagnostics Object *)
  let diagnostics_typ =
    Schema.obj "KeeperTurnDiagnostics"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : diagnostics_scope) -> s.td_keeper)
        ; Schema.field "turnRef"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : diagnostics_scope) ->
              Ids.Turn_ref.to_string s.td_turn_ref)
        ; Schema.field "turnRecord"
            ~typ:(Schema.non_null turn_record_result_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : diagnostics_scope) ->
              let store =
                Keeper_types_support.keeper_turn_record_store s.td_config
                  s.td_keeper
              in
              match
                Server_keeper_turn_records.read_exact ~store ~keeper:s.td_keeper
                  ~turn_ref:s.td_turn_ref
              with
              | Error err ->
                  turn_record_as_unavailable
                    (Server_keeper_turn_records.exact_error_to_string err)
              | Ok (None, _) ->
                  turn_record_as_not_found
                    "No turn record with this Turn_ref exists for this Keeper"
              | Ok (Some record, skipped_rows) ->
                  turn_record_as_ready
                    { tr_skipped_rows = skipped_rows
                    ; tr_record_json =
                        Yojson.Safe.to_string
                          (Server_keeper_turn_records.client_encoder ~store
                             ~include_prompt_link:s.td_include_input_prompt_link
                             ~include_turn_evidence:s.td_include_turn_evidence record)
                    })
        ; Schema.field "turnTranscript"
            ~typ:(Schema.non_null transcript_result_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : diagnostics_scope) ->
              match
                Keeper_chat_store.load_turn_transcript_result
                  ~base_dir:s.td_config.base_path ~keeper_name:s.td_keeper
                  ~turn_ref:s.td_turn_ref
              with
              | Error err ->
                  transcript_as_unavailable
                    (Keeper_chat_history_page.error_to_string err)
              | Ok transcript -> (
                  match
                    ( transcript_lines_of_messages transcript.user
                    , transcript_lines_of_messages transcript.assistant )
                  with
                  | Ok ttr_user, Ok ttr_assistant ->
                      transcript_as_ready
                        { ttr_found = ttr_user <> [] || ttr_assistant <> []
                        ; ttr_user
                        ; ttr_assistant
                        }
                  | Error detail, _ | _, Error detail ->
                      transcript_as_unavailable detail))
        ; Schema.field "cacheOutcome"
            ~typ:(Schema.non_null cache_outcome_result_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : diagnostics_scope) ->
              match keeper_born_at ~config:s.td_config ~keeper:s.td_keeper with
              | Error err -> cache_outcome_as_error err
              | Ok born_at -> (
                  match
                    Keeper_cache_outcome.read ~config:s.td_config
                      ~keeper:s.td_keeper ~turn_ref:s.td_turn_ref ~born_at
                  with
                  | Error (Keeper_cache_outcome.Ledger_unreadable _ as err) ->
                      cache_outcome_as_error
                        { coe_code = Coe_ledger_unreadable
                        ; coe_message =
                            Keeper_cache_outcome.read_error_to_string err
                        }
                  | Ok reading ->
                      cache_outcome_as_ready
                        (Yojson.Safe.to_string
                           (Keeper_cache_outcome_reading.to_json reading))))
        ; Schema.field "providerInputManifest"
            ~typ:(Schema.non_null manifest_result_typ)
            ~args:Arg.[ Arg.arg "includeReplyEvidence" ~typ:Arg.bool ]
            ~resolve:(fun _ (s : diagnostics_scope) include_reply_evidence ->
              let include_reply_evidence =
                Option.value ~default:false include_reply_evidence
              in
              match
                Snapshot.read_manifest ~config:s.td_config ~keeper:s.td_keeper
                  ~turn_ref:s.td_turn_ref
              with
              | Ok manifest ->
                  manifest_as_ready
                    (Yojson.Safe.to_string
                       (Snapshot.manifest_to_json ~include_reply_evidence
                          ~include_prompt_link:s.td_include_input_prompt_link manifest))
              | Error
                  ((Snapshot.Snapshot_not_found _ | Snapshot.Part_not_found _)
                   as err) ->
                  manifest_as_not_found (Snapshot.read_error_to_string err)
              | Error
                  (( Snapshot.Unknown_keeper _ | Snapshot.Store_read_failed _
                   | Snapshot.Malformed_snapshot _
                   | Snapshot.Artifact_unreadable _ ) as err) ->
                  manifest_as_unavailable (Snapshot.read_error_to_string err))
        ; Schema.field "providerInputPart"
            ~typ:(Schema.non_null part_result_typ)
            ~args:
              Arg.
                [ Arg.arg "includeReplyEvidence" ~typ:Arg.bool
                ; Arg.arg "index" ~typ:(Arg.non_null Arg.int)
                ]
            ~resolve:(fun _ (s : diagnostics_scope) include_reply_evidence index ->
              if index < 0 then
                part_as_invalid_index (Printf.sprintf "invalid index: %d" index)
              else
                let include_reply_evidence =
                  Option.value ~default:false include_reply_evidence
                in
                let read =
                  if include_reply_evidence then
                    let* manifest =
                      Snapshot.read_manifest ~config:s.td_config
                        ~keeper:s.td_keeper ~turn_ref:s.td_turn_ref
                    in
                    let+ part =
                      Snapshot.read_manifest_part ~config:s.td_config
                        ~keeper:s.td_keeper ~turn_ref:s.td_turn_ref ~index
                        manifest
                    in
                    let memory_search_tool_use_id =
                      captured_search_tool_use_id ~config:s.td_config manifest
                        part
                    in
                    Snapshot.part_content_to_json ?memory_search_tool_use_id part
                  else
                    Snapshot.read_part ~config:s.td_config ~keeper:s.td_keeper
                      ~turn_ref:s.td_turn_ref ~index
                    |> Result.map (fun part -> Snapshot.part_content_to_json part)
                in
                match read with
                | Ok json -> part_as_ready (Yojson.Safe.to_string json)
                | Error
                    ((Snapshot.Snapshot_not_found _ | Snapshot.Part_not_found _)
                     as err) ->
                    part_as_not_found (Snapshot.read_error_to_string err)
                | Error
                    (( Snapshot.Unknown_keeper _ | Snapshot.Store_read_failed _
                     | Snapshot.Malformed_snapshot _
                     | Snapshot.Artifact_unreadable _ ) as err) ->
                    part_as_unavailable (Snapshot.read_error_to_string err))
        ]
  in
  [ Schema.io_field "keeperTurnDiagnostics"
      ~doc:
        "Unified per-turn diagnostics for one exact Keeper turn (exact turn \
         record, transcript, prompt cache outcome, provider-input manifest, \
         and provider-input part). Each sub-field executes lazily when \
         selected and returns a closed result union."
      ~typ:(Schema.non_null diagnostics_typ)
      ~args:
        Arg.
          [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "turnRef" ~typ:(Arg.non_null Arg.string)
          ]
      ~resolve:(fun info () keeper turn_ref ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperTurnDiagnostics"
        in
        let* () =
          Graphql_keeper_access.readable ~reads_keeper:auth.reads_keeper keeper
        in
        match Ids.Turn_ref.of_string turn_ref with
        | None -> Error (Gql_field_error.Failed "invalid turnRef")
        | Some parsed
          when not (String.equal (Ids.Turn_ref.to_string parsed) turn_ref) ->
            Error (Gql_field_error.Failed "noncanonical turnRef")
        | Some parsed ->
            Ok
              { td_config = auth.config
              ; td_keeper = keeper
              ; td_turn_ref = parsed
              ; td_include_input_prompt_link = auth.include_input_prompt_link
              ; td_include_turn_evidence = auth.include_turn_evidence
              })
  ]
;;
