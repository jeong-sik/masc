(* Field names carry a per-record prefix. Four records here shared [bytes],
   four shared [index], and two shared [artifact]; OCaml gives an unqualified
   field to the last record that declared it, so every unannotated access was
   resolving against whichever record happened to be defined last. That cost
   twelve build repairs in one merge burst (#32298) and two more after it. *)
type message =
  { msg_index : int
  ; msg_role : Agent_core.Types.role
  ; msg_origin : Agent_core.Types.message_origin option
  ; msg_artifact : Keeper_capture_row.artifact
  ; msg_media : (string * Agent_core.History.stored) list
  }

type tool_schema =
  { ts_index : int
  ; ts_name : string
  ; ts_artifact : Keeper_capture_row.artifact
  }

type pending_ordinary_digest =
  { bound_message_index : int
  ; bound_messages : Agent_core.Types.message list
  ; source : Keeper_memory_os_recall.ordinary_digest_proof
  }

let bind_ordinary_digest ?fleet_context ~outside_text source messages =
  let matches (message : Agent_core.Types.message) =
    match fleet_context with
    | Some projection -> Keeper_fleet_context.matches_outside projection ~issued:outside_text message
    | None ->
      message.role = User && message.name = None && message.tool_call_id = None
      && message.metadata = [] && message.content = [ Text outside_text ]
  in
  let rec find_unique index found = function
    | [] -> found
    | (message : Agent_core.Types.message) :: rest ->
      let next = index + 1 in
      (match message.origin with
      | Outside_context when matches message ->
        (match found with
        | None -> find_unique next (Some { bound_message_index = index; bound_messages = messages; source }) rest
        | Some _ -> None)
      | Outside_context | System_context | Recovery_instruction ->
        find_unique next found rest
      | Conversation | Historical_system_context | Tool_result_followup | Agent_instruction ->
        find_unique next None rest)
  in
  find_unique 0 None messages
;;

type ordinary_digest =
  { captured_message_index : int
  ; snapshot_revision : int
  ; snapshot_sha256 : Agent_core.Checkpoint_objects.digest
  ; facts : Keeper_memory_os_recall.ordinary_fact list
  }

type world_use = For_current_decision | For_comparison [@@deriving enumerate]

type captured_world_fact =
  { fact_id : string
  ; revision : int
  ; updated_seq : int
  ; claim : string
  ; selection_use : world_use option
  }

type automatic_world_recall =
  { world_message_index : int
  ; world_facts : captured_world_fact list
  }

let world_use_token = function
  | For_current_decision -> "current_decision"
  | For_comparison -> "comparison"
;;

type prompt_link =
  | Legacy_prompt_link
  | No_prompt_receipt
  | Prompt_receipt of Agent_core_sha256.t

type t =
  { keeper : string
  ; trace_id : string
  ; absolute_turn : int
  ; turn_ref : Ids.Turn_ref.t
  ; runtime_profile : string
  ; captured_at : float
  ; wire : Llm_provider.Request_wire_observer.observation
  ; reply_request_node_id : string option
  ; prompt_link : prompt_link
  ; reply_capture_id : Keeper_reply_capture.id option
  ; automatic_memory_digest : ordinary_digest option
  ; automatic_world_recall : automatic_world_recall option
  ; system_prompt : Keeper_capture_row.artifact option
  ; messages : message list
  ; tool_schemas : tool_schema list
  }

(* One retained part of a request, in the order the request carries them:
   the system prompt, the messages, the tool schemas. [part_index] is the
   position in that order, so a part request names one part of one row. *)
type part_kind =
  | System_prompt
  | Message of
      { role : Agent_core.Types.role
      ; origin : Agent_core.Types.message_origin option
      }
  | Tool_schema of { name : string }

type part =
  { part_index : int
  ; part_kind : part_kind
  ; part_bytes : int
  ; part_sha256 : Agent_core_sha256.t
  }

type manifest =
  { mf_snapshot : t
  ; mf_parts : part list
  }

type part_content =
  { pc_keeper : string
  ; pc_turn_ref : Ids.Turn_ref.t
  ; pc_part : part
  ; pc_text : string
  }

type read_error =
  | Unknown_keeper of string
  | Store_read_failed of Dated_jsonl.read_error
  | Malformed_snapshot of string
  | Snapshot_not_found of Ids.Turn_ref.t
  | Artifact_unreadable of Keeper_capture_row.artifact_error
  | Part_not_found of
      { turn_ref : Ids.Turn_ref.t
      ; index : int
      }

open Result.Syntax
open Keeper_capture_row

let read_error_to_string = function
  | Unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | Store_read_failed error -> Dated_jsonl.read_error_to_string error
  | Malformed_snapshot detail -> "provider-input snapshot is malformed: " ^ detail
  | Snapshot_not_found turn_ref ->
    Printf.sprintf
      "no provider-input snapshot for %s"
      (Ids.Turn_ref.to_string turn_ref)
  | Artifact_unreadable error ->
    Keeper_capture_row.artifact_error_to_string ~store:"provider-input" error
  | Part_not_found { turn_ref; index } ->
    Printf.sprintf
      "provider-input for %s has no part %d"
      (Ids.Turn_ref.to_string turn_ref)
      index
;;

(* The JSON keys keep their old spelling: the prefixes name fields in OCaml,
   not the persisted schema, and renaming those would strand every row already
   on disk. *)
let message_origin_fields = function
  | None -> []
  | Some origin -> [ "origin", `String (Agent_core.Types.message_origin_to_string origin) ]
;;

let message_to_json message =
  let media =
    List.map
      (fun (media_type, stored) -> Agent_core.History.stored_source_to_json ~media_type stored)
      message.msg_media
  in
  `Assoc
    ([ "index", `Int message.msg_index
     ; "role", `String (Agent_core.Types.role_to_string message.msg_role)
     ; "artifact", artifact_to_json message.msg_artifact
     ; "media", `List media
     ]
     @ message_origin_fields message.msg_origin)
;;

let tool_schema_to_json tool =
  `Assoc
    [ "index", `Int tool.ts_index
    ; "name", `String tool.ts_name
    ; "artifact", artifact_to_json tool.ts_artifact
    ]
;;

let ordinary_digest_summary (digest : ordinary_digest) =
  let fact (source : Keeper_memory_os_recall.ordinary_fact) =
    `Assoc [ "memory_id", `String source.memory_id; "fact_version", `String source.fact_version ]
  in
  [ "snapshot_revision", `Int digest.snapshot_revision
  ; "facts", `List (List.map fact digest.facts)
  ]
;;

let ordinary_digest_to_json digest =
  `Assoc
    ([ "message_index", `Int digest.captured_message_index
     ; "snapshot_sha256", `String (digest.snapshot_sha256 :> string)
     ]
     @ ordinary_digest_summary digest)
;;

let world_recall_fact_to_json ~include_details
      (fact : captured_world_fact) =
  let details =
    if include_details then
      ("claim", `String fact.claim)
      :: (match fact.selection_use with
          | None -> []
          | Some use ->
            [ "selection_use", `String (world_use_token use) ])
    else []
  in
  `Assoc
    ([ "fact_id", `String fact.fact_id
     ; "revision", `Int fact.revision
     ; "updated_seq", `Int fact.updated_seq
     ] @ details)
;;

let world_recall_to_json ~index_key ~index ~include_details recall =
  `Assoc
    [ index_key, `Int index
    ; "facts", `List (List.map (world_recall_fact_to_json ~include_details) recall.world_facts)
    ]
;;

module Wire_rows = Llm_provider.Request_wire_observer

let matches_archive (wire : Wire_rows.observation) messages rows =
  Wire_rows.matches_history rows ~http_codec:wire.http_codec ~roles:(List.map (fun row -> row.msg_role) messages)
;;

let save_reply_message_rows ~config ~keeper ~capture ~captured_at ~messages
    (wire : Wire_rows.observation) =
  match wire.message_rows with
  | Some rows when matches_archive wire messages rows ->
    let contents =
      `Assoc
        [ "reply_capture_id", Keeper_reply_capture.id_to_json capture
        ; "body_sha256", `String wire.body_sha256
        ; "message_rows", Wire_rows.message_layout_to_yojson rows
        ]
    in
    let store = Keeper_types_support.keeper_provider_input_message_rows_store config keeper in
    Dated_jsonl.append_at store ~ts:captured_at contents
  | None | Some _ -> ()
;;

let prompt_link_fields = function
  | Legacy_prompt_link -> []
  | No_prompt_receipt -> [ "prompt_capture_id", `Null ]
  | Prompt_receipt id -> [ "prompt_capture_id", `String (Agent_core_sha256.to_hex id) ]
;;

let to_json snapshot =
  let ordinary =
    match snapshot.automatic_memory_digest with
    | None -> []
    | Some digest -> [ "automatic_memory_digest", ordinary_digest_to_json digest ]
  in
  let schema, automatic =
    match snapshot.automatic_world_recall, snapshot.automatic_memory_digest with
    | Some recall, _ ->
      "masc.provider-input-snapshot.v4",
      ("automatic_world_recall",
       world_recall_to_json ~index_key:"message_index" ~index:recall.world_message_index ~include_details:true recall)
      :: ordinary
    | None, Some _ -> "masc.provider-input-snapshot.v3", ordinary
    | None, None -> "masc.provider-input-snapshot.v2", []
  in
  let schema, automatic =
    match snapshot.reply_capture_id with
    | None -> schema, automatic
    | Some id -> "masc.provider-input-snapshot.v5",
      ("reply_capture_id", Keeper_reply_capture.id_to_json id) :: automatic
  in
  let schema, automatic =
    match snapshot.prompt_link with
    | Legacy_prompt_link -> schema, automatic
    | (Prompt_receipt _ | No_prompt_receipt) as link ->
      "masc.provider-input-snapshot.v6", prompt_link_fields link @ automatic
  in
  `Assoc
    ([ "schema", `String schema
    ; "keeper", `String snapshot.keeper
    ; "trace_id", `String snapshot.trace_id
    ; "absolute_turn", `Int snapshot.absolute_turn
    ; "turn_ref", Ids.Turn_ref.to_yojson snapshot.turn_ref
    ; "runtime_profile", `String snapshot.runtime_profile
    ; "captured_at", `Float snapshot.captured_at
    ; ( "wire"
      , Llm_provider.Request_wire_observer.observation_to_yojson
          { snapshot.wire with message_rows = None } )
    ; ( "reply_request_node_id"
      , match snapshot.reply_request_node_id with
        | Some node_id -> `String node_id
        | None -> `Null )
    ; ( "system_prompt"
      , match snapshot.system_prompt with
        | Some artifact -> artifact_to_json artifact
        | None -> `Null )
    ; "messages", `List (List.map message_to_json snapshot.messages)
    ; "tool_schemas", `List (List.map tool_schema_to_json snapshot.tool_schemas)
     ]
     @ automatic)
;;

let indexed_list ~name decode values =
  let rec loop index reversed = function
    | [] -> Ok (List.rev reversed)
    | value :: rest ->
      let* item_index, item = decode value in
      if item_index <> index
      then Error (Printf.sprintf "%s index %d is not contiguous" name item_index)
      else loop (index + 1) (item :: reversed) rest
  in
  loop 0 [] values
;;

let stored_media_of_json = function
  | `List values ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | value :: rest ->
        match Agent_core.History.stored_source_of_json value with
        | Agent_core.History.Decoded_stored_source { media_type; stored } ->
          loop ((media_type, stored) :: acc) rest
        | Invalid_stored_source error ->
          Error ("message.media: " ^ Agent_core.History.decode_error_to_string error)
        | Not_stored_source -> Error "message.media holds a value that is not a stored source"
    in
    loop [] values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    Error "message.media must be a list"
;;

let message_origin_of_fields fields =
  match List.assoc_opt "origin" fields with
  | None -> Ok None
  | Some value ->
    let* origin = nonempty_string "message.origin" value in
    (match Agent_core.Types.message_origin_of_string origin with
     | Some origin -> Ok (Some origin)
     | None -> Error "message.origin is unknown")
;;

let message_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"message"
      ~required:[ "index"; "role"; "artifact"; "media" ]
      ~optional:[ "origin" ]
      json
  in
  let* index_json = field "index" fields in
  let* index = nonnegative_int "message.index" index_json in
  let* role_json = field "role" fields in
  let* role_text = nonempty_string "message.role" role_json in
  let* role =
    match Agent_core.Types.role_of_string role_text with
    | Some role -> Ok role
    | None -> Error "message.role is not a known provider role"
  in
  let* origin = message_origin_of_fields fields in
  let* artifact_json = field "artifact" fields in
  let* artifact = artifact_of_json artifact_json in
  let* media_json = field "media" fields in
  let* media = stored_media_of_json media_json in
  Ok
    ( index
    , { msg_index = index
      ; msg_role = role
      ; msg_origin = origin
      ; msg_artifact = artifact
      ; msg_media = media
      } )
;;

let tool_schema_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"tool_schema"
      ~required:[ "index"; "name"; "artifact" ]
      json
  in
  let* index_json = field "index" fields in
  let* index = nonnegative_int "tool_schema.index" index_json in
  let* name_json = field "name" fields in
  let* name = nonempty_string "tool_schema.name" name_json in
  let* artifact_json = field "artifact" fields in
  let* artifact = artifact_of_json artifact_json in
  Ok (index, { ts_index = index; ts_name = name; ts_artifact = artifact })
;;

let list_field name decode fields =
  let* json = field name fields in
  match json with
  | `List values -> indexed_list ~name decode values
  | _ -> Error (name ^ " must be a list")
;;

let snapshot_fields =
  [ "schema"
  ; "keeper"
  ; "trace_id"
  ; "absolute_turn"
  ; "turn_ref"
  ; "runtime_profile"
  ; "captured_at"
  ; "wire"
  ; "system_prompt"
  ; "messages"
  ; "tool_schemas"
  ]

let ordinary_digest_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"automatic digest"
      ~required:[ "message_index"; "snapshot_revision"; "snapshot_sha256"; "facts" ]
      json
  in
  let* index = field "message_index" fields in
  let* captured_message_index = nonnegative_int "automatic digest message index" index in
  let* revision = field "snapshot_revision" fields in
  let* snapshot_revision =
    match revision with
    | `Int positive when positive > 0 -> Ok positive
    | _ -> Error "automatic digest snapshot revision must be positive"
  in
  let* snapshot_hash = field "snapshot_sha256" fields in
  let* snapshot_hash = nonempty_string "automatic digest snapshot SHA-256" snapshot_hash in
  let* snapshot_sha256 = Agent_core.Checkpoint_objects.digest_of_hex snapshot_hash in
  let decode_id name fields =
    let* value = field name fields in
    match value with
    | `String id when Keeper_memory_os_types.is_ordinary_memory_id id -> Ok id
    | _ -> Error ("invalid automatic digest " ^ name)
  in
  let decode_fact json =
    let* fact_fields =
      Json_decode_fields.object_fields
        ~context:"automatic digest fact"
        ~required:[ "memory_id"; "fact_version" ]
        json
    in
    let* memory_id = decode_id "memory_id" fact_fields in
    let* fact_version = decode_id "fact_version" fact_fields in
    Ok ({ memory_id; fact_version } : Keeper_memory_os_recall.ordinary_fact)
  in
  let* fact_values = field "facts" fields in
  match fact_values with
  | `List (_ :: _ as values) ->
    let rec decode_facts parsed = function
      | [] -> Ok (List.rev parsed)
      | value :: more ->
        let* fact = decode_fact value in
        decode_facts (fact :: parsed) more
    in
    let* facts = decode_facts [] values in
    let ids = List.map (fun (fact : Keeper_memory_os_recall.ordinary_fact) -> fact.memory_id) facts in
    if List.length (List.sort_uniq String.compare ids) <> List.length ids
    then Error "automatic digest repeats a memory ID"
    else Ok { captured_message_index; snapshot_revision; snapshot_sha256; facts }
  | _ -> Error "automatic digest must carry at least one fact"
;;

let world_recall_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"World recall"
      ~required:[ "message_index"; "facts" ]
      json
  in
  let* index = field "message_index" fields in
  let* world_message_index = nonnegative_int "World recall message index" index in
  let decode_selection_use = function
    | None -> Ok None
    | Some (`String value) ->
      (match List.find_opt
               (fun use -> String.equal (world_use_token use) value)
               all_of_world_use with
       | Some _ as use -> Ok use
       | None -> Error "invalid World recall selection use")
    | Some _ -> Error "invalid World recall selection use"
  in
  let rec decode_facts parsed = function
    | [] -> Ok (List.rev parsed)
    | json :: rest ->
      let* fact =
        Json_decode_fields.object_fields
          ~context:"World recall fact"
          ~required:[ "fact_id"; "claim"; "revision"; "updated_seq" ]
          ~optional:[ "selection_use" ]
          json
      in
      let* selection_use = decode_selection_use (List.assoc_opt "selection_use" fact) in
      (match
         ( List.assoc "fact_id" fact
         , List.assoc "claim" fact
         , List.assoc "revision" fact
         , List.assoc "updated_seq" fact )
       with
       | `String fact_id, `String claim, `Int revision, `Int updated_seq
         when World_memory_types.is_world_fact_id fact_id
              && String.trim claim <> "" && revision > 0 && updated_seq > 0 ->
         let fact : captured_world_fact =
           { fact_id; claim; revision; updated_seq; selection_use }
         in
         decode_facts (fact :: parsed) rest
       | _, _, _, _ -> Error "invalid World recall fact")
  in
  let* fact_values = field "facts" fields in
  match fact_values with
  | `List (_ :: _ as values) ->
    let* world_facts = decode_facts [] values in
    let ids = List.map (fun (fact : captured_world_fact) -> fact.fact_id) world_facts in
    if List.length (List.sort_uniq String.compare ids) <> List.length ids
    then Error "World recall repeats a fact ID"
    else Ok { world_message_index; world_facts }
  | _ -> Error "World recall must carry at least one fact"
;;

let prompt_link_of_json = function
  | `Null -> Ok No_prompt_receipt
  | `String raw ->
    (match Agent_core_sha256.of_hex raw with
     | Ok id when String.equal (Agent_core_sha256.to_hex id) raw -> Ok (Prompt_receipt id)
     | Ok _ | Error _ -> Error "invalid prompt capture id")
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error "prompt capture id must be null or a SHA-256 digest"
;;

let of_json = function
  | `Assoc fields ->
    let* schema_json = field "schema" fields in
    let* schema = nonempty_string "schema" schema_json in
    let bound_fields = "reply_request_node_id" :: snapshot_fields in
    let read_reply_node () =
      let* value = field "reply_request_node_id" fields in
      match value with
      | `Null -> Ok None
      | value -> nonempty_string "reply_request_node_id" value |> Result.map Option.some
    in
    let read_ordinary () =
      let* digest = field "automatic_memory_digest" fields in
      ordinary_digest_of_json digest
    in
    let v6 = String.equal schema "masc.provider-input-snapshot.v6" in
    let* prompt_link =
      if v6 then
        let* json = field "prompt_capture_id" fields in
        prompt_link_of_json json
      else Ok Legacy_prompt_link
    in
    let* reply_capture_id, fields, schema =
      if v6 then (
        match List.assoc_opt "reply_capture_id" fields with
        | None -> Ok (None, fields, schema)
        | Some json ->
          let* id = Keeper_reply_capture.id_of_json json in
          Ok (Some id, fields, schema))
      else if String.equal schema "masc.provider-input-snapshot.v5" then
        let* id_json = field "reply_capture_id" fields in
        let* id = Keeper_reply_capture.id_of_json id_json in
        let fields = List.remove_assoc "reply_capture_id" fields in
        let shape =
          if List.mem_assoc "automatic_world_recall" fields then "masc.provider-input-snapshot.v4"
          else if List.mem_assoc "automatic_memory_digest" fields then "masc.provider-input-snapshot.v3"
          else "masc.provider-input-snapshot.v2"
        in
        Ok (Some id, fields, shape)
      else Ok (None, fields, schema)
    in
    let exact ?optional required =
      Json_decode_fields.object_members
        ~context:"provider-input snapshot"
        ~required
        ?optional
        fields
    in
    let* reply_request_node_id, automatic_memory_digest, automatic_world_recall =
      match schema with
      | "masc.provider-input-snapshot.v6" ->
        let* () = exact ("prompt_capture_id" :: bound_fields)
            ~optional:[ "reply_capture_id"; "automatic_memory_digest"; "automatic_world_recall" ] in
        let* node = read_reply_node () in
        let optional name decode =
          match List.assoc_opt name fields with
          | None -> Ok None
          | Some json -> Result.map Option.some (decode json)
        in
        let* ordinary = optional "automatic_memory_digest" ordinary_digest_of_json in
        let* world = optional "automatic_world_recall" world_recall_of_json in
        if Option.is_some node <> Option.is_some reply_capture_id then
          Error "reply capture and reply request node must be present together"
        else if Option.is_none node && (Option.is_some ordinary || Option.is_some world) then
          Error "automatic recall needs a bound reply request"
        else Ok (node, ordinary, world)
      | "masc.provider-input-snapshot.v1" ->
        let* () = exact snapshot_fields in
        Ok (None, None, None)
      | "masc.provider-input-snapshot.v2" ->
        let* () = exact bound_fields in
        let* node = read_reply_node () in
        Ok (node, None, None)
      | "masc.provider-input-snapshot.v3" ->
        let* () = exact ("automatic_memory_digest" :: bound_fields) in
        let* node = read_reply_node () in
        (match node with
         | None -> Error "automatic digest needs a bound reply request"
         | Some _ ->
           let* digest = read_ordinary () in
           Ok (node, Some digest, None))
      | "masc.provider-input-snapshot.v4" ->
        let* () =
          exact
            ("automatic_world_recall" :: bound_fields)
            ~optional:[ "automatic_memory_digest" ]
        in
        let* node = read_reply_node () in
        (match node with
         | None -> Error "World recall needs a bound reply request"
         | Some _ ->
           let* recall = field "automatic_world_recall" fields in
           let* recall = world_recall_of_json recall in
           let* ordinary =
             if List.mem_assoc "automatic_memory_digest" fields
             then Result.map Option.some (read_ordinary ())
             else Ok None
           in
           Ok (node, ordinary, Some recall))
      | unknown -> Error ("unknown schema " ^ unknown)
    in
    let* () =
      match reply_capture_id, reply_request_node_id with
      | Some _, None -> Error "reply capture needs a bound request node"
      | (Some _ | None), Some _ | None, None -> Ok ()
    in
    let* keeper_json = field "keeper" fields in
    let* keeper = nonempty_string "keeper" keeper_json in
    let* trace_json = field "trace_id" fields in
    let* trace_id = nonempty_string "trace_id" trace_json in
    let* absolute_turn_json = field "absolute_turn" fields in
    let* absolute_turn = nonnegative_int "absolute_turn" absolute_turn_json in
    let* turn_ref_json = field "turn_ref" fields in
    let* turn_ref =
      match Ids.Turn_ref.of_yojson turn_ref_json with
      | Ok turn_ref -> Ok turn_ref
      | Error detail -> Error detail
    in
    let expected_turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
    let* () =
      if Ids.Turn_ref.equal turn_ref expected_turn_ref
      then Ok ()
      else Error "turn_ref does not match trace_id and absolute_turn"
    in
    let* runtime_json = field "runtime_profile" fields in
    let* runtime_profile = nonempty_string "runtime_profile" runtime_json in
    let* captured_at_json = field "captured_at" fields in
    let* captured_at =
      match captured_at_json with
      | `Float value when Float.is_finite value && value >= 0. -> Ok value
      | `Int value when value >= 0 -> Ok (Float.of_int value)
      | _ -> Error "captured_at must be a non-negative finite number"
    in
    let* wire_json = field "wire" fields in
    let* wire =
      match Llm_provider.Request_wire_observer.observation_of_yojson wire_json with
      | Ok wire -> Ok wire
      | Error detail -> Error detail
    in
    let* system_prompt_json = field "system_prompt" fields in
    let* system_prompt =
      match system_prompt_json with
      | `Null -> Ok None
      | json -> Result.map Option.some (artifact_of_json json)
    in
    let* messages = list_field "messages" message_of_json fields in
    let check_carrier index origin =
      match List.nth_opt messages index with
      | Some message
        when message.msg_role = User
             && Option.fold ~none:true ~some:(( = ) origin) message.msg_origin -> Ok ()
      | Some _ | None -> Error "memory evidence must name the matching user context"
    in
    let* () = match automatic_memory_digest with
      | None -> Ok ()
      | Some digest -> check_carrier digest.captured_message_index Outside_context in
    let* () = match automatic_world_recall with
      | None -> Ok ()
      | Some recall -> check_carrier recall.world_message_index System_context in
    let* tool_schemas = list_field "tool_schemas" tool_schema_of_json fields in
    Ok
      { keeper
      ; trace_id
      ; absolute_turn
      ; turn_ref
      ; runtime_profile
      ; captured_at
      ; wire
      ; reply_request_node_id
      ; prompt_link
      ; reply_capture_id
      ; automatic_memory_digest
      ; automatic_world_recall
      ; system_prompt
      ; messages
      ; tool_schemas
      }
  | _ -> Error "snapshot must be an object"
;;

let artifacts_of_snapshot snapshot =
  Option.to_list snapshot.system_prompt
  @ List.map (fun message -> message.msg_artifact) snapshot.messages
  @ List.map (fun tool -> tool.ts_artifact) snapshot.tool_schemas
;;

let snapshot_of_recent_entry = function
  | Dated_jsonl.Malformed_json { path; line_number; detail } ->
    Error
      (Malformed_snapshot
         (Printf.sprintf
            "%s:%s: %s"
            path
            (Option.fold ~none:"?" ~some:string_of_int line_number)
            detail))
  | Dated_jsonl.Parsed json ->
    Result.map_error (fun detail -> Malformed_snapshot detail) (of_json json)
;;

(* The artifacts of the last snapshot. Its row names one artifact for every
   message and tool schema of that request, and each is decoded and checked.
   Finding the row lists the store's directories and reads a file, so it is a
   job of the other kind. *)
let with_latest_snapshot store ~empty f =
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Dated_jsonl.find_latest_entry_result store Option.some)
  with
  | Error error -> Error (Store_read_failed error)
  | Ok None -> Ok empty
  | Ok (Some entry) ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      let* latest = snapshot_of_recent_entry entry in
      f latest)
;;

let latest_reusable_artifacts store =
  with_latest_snapshot store ~empty:(reusable [])
    (fun latest -> Ok (reusable (artifacts_of_snapshot latest)))
;;

(* What the pool computes for one artifact: the bytes and their digest. The
   digest is a C routine that does not yield, and a turn's snapshot hashes
   every message in the request; until 2026-09-05 that ran on the main
   domain once per turn (RFC main-domain-scheduler-latency section 8.8). *)
type payload = Tool_blob_store.prepared_payload

let payload_bytes = Tool_blob_store.prepared_bytes
let payload_sha256 = Tool_blob_store.prepared_sha256

let payload_of_string payload_bytes =
  Tool_blob_store.prepare_payload ~bytes:payload_bytes
;;

let message_payload (message : Agent_core.Types.message) =
  Keeper_context_core_message_json.message_to_json message
  |> Yojson.Safe.to_string
  |> payload_of_string
;;

let tool_schema_payload (tool : Agent_core.Tool.t) =
  let json = Agent_core.Tool.schema_to_json tool in
  Schema_observation.encode
    ~site:Provider_snapshot_encode ~schema:tool.Agent_core.Tool.schema
    (fun () -> Yojson.Safe.to_string json)
  |> payload_of_string
;;

type reservation =
  { observed : Llm_provider.Request_wire_observer.observation
  ; reserved_id : Keeper_reply_capture.id
  ; claimed : bool Atomic.t
  }

let reserve observed =
  let reserved_id = Keeper_reply_capture.mint_id () in
  reserved_id, { observed; reserved_id; claimed = Atomic.make false }
;;

let claim reservation wire =
  match reservation with
  | Some r when r.observed == wire && not (Atomic.exchange r.claimed true) -> r.reserved_id
  | Some _ | None -> Keeper_reply_capture.mint_id ()
;;

type writer =
  config:Workspace.config ->
  keeper:string ->
  trace_id:string ->
  absolute_turn:int ->
  runtime_profile:string ->
  wire:Llm_provider.Request_wire_observer.observation ->
  reply_request_node_id:string option ->
  automatic_memory_digest:pending_ordinary_digest option ->
  system_prompt:string ->
  messages:Agent_core.Types.message list ->
  tools:Agent_core.Tool.t list ->
  Keeper_reply_capture.id option

let write_with_reservation ?(prompt_link = Legacy_prompt_link) reservation
      ~(config : Workspace.config)
      ~keeper
      ~trace_id
      ~absolute_turn
      ~runtime_profile
      ~(wire : Llm_provider.Request_wire_observer.observation)
      ~reply_request_node_id
      ~automatic_memory_digest
      ~system_prompt
      ~messages
      ~tools
  =
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let committed_reply = ref None in
  let write () =
    (* Serialising and hashing every message and tool schema is pure, so the
       CPU pool does it, as it decodes the last snapshot for reuse. Map
       updates and the append stay on this fiber; each new blob's addressing
       and durable put use the IO pool. *)
    let work = Schema_observation.capture (fun () ->
      Schema_observation.measure ~site:Worker_work (fun () ->
        let automatic_memory_digest =
          match reply_request_node_id, automatic_memory_digest with
          | Some _, Some { bound_message_index; bound_messages; source }
            when (messages == bound_messages || messages = bound_messages)
                 && Option.fold ~none:true
                      ~some:(fun rows ->
                        Wire_rows.matches_history rows ~http_codec:wire.http_codec
                          ~roles:(List.map (fun (m : Agent_core.Types.message) -> m.role) messages)
                        && Wire_rows.references rows bound_message_index)
                      wire.message_rows ->
            Some { captured_message_index = bound_message_index
                 ; snapshot_revision = source.snapshot_revision
                 ; snapshot_sha256 = source.snapshot_digest ()
                 ; facts = source.facts
                 }
          | None, _ | Some _, _ -> None
        in
        ( (if String.equal system_prompt "" then None else Some (payload_of_string system_prompt))
        , List.map message_payload messages
        , List.map tool_schema_payload tools
        , automatic_memory_digest )))
    in
    let system_payload, message_payloads, tool_payloads, automatic_memory_digest =
      Schema_observation.measure ~site:Worker_queue_and_await
        (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work)
    in
    let blob_store = Tool_blob_store.create ~base_path:config.base_path in
    let reusable =
      let store = Keeper_types_support.keeper_provider_input_store config keeper in
      match latest_reusable_artifacts store with
      | Ok reusable -> reusable
      | Error error ->
        Log.Keeper.warn
          ~keeper_name:keeper
          "provider-input artifact reuse unavailable: %s"
          (read_error_to_string error);
        reusable []
    in
    let system_prompt, reusable =
      match system_payload with
      | None -> None, reusable
      | Some payload ->
        let artifact, reusable =
          store_artifact
            blob_store
            ~reusable
            (* No space: the agent-core blob marker is space-delimited, so a
               spaced mime parameter breaks decode_from_agent_core (#32332),
               and make_artifact_ref now rejects such a media type outright
               rather than writing a marker that cannot be read back. *)
            ~mime:"text/plain;charset=utf-8"
            payload
        in
        Some artifact, reusable
    in
    let (reusable, _), messages =
      List.fold_left_map
        (fun (reusable, index) ((message : Agent_core.Types.message), payload) ->
           let artifact, reusable =
             store_artifact
               blob_store
               ~reusable
               ~mime:"application/vnd.masc.provider-input-message+json"
               payload
           in
           ( (reusable, index + 1)
           , { msg_index = index
             ; msg_role = message.role
             ; msg_origin = Some message.origin
             ; msg_artifact = artifact
             ; msg_media = List.concat_map Agent_core.History.stored_media message.content
             } ))
        (reusable, 0)
        (List.combine messages message_payloads)
    in
    let _, tool_schemas =
      List.fold_left_map
        (fun (reusable, index) ((tool : Agent_core.Tool.t), payload) ->
           let artifact, reusable =
             store_artifact
               blob_store
               ~reusable
               ~mime:"application/vnd.masc.provider-input-tool-schema+json"
               payload
           in
           ( reusable, index + 1 )
           , { ts_index = index
             ; ts_name = tool.schema.name
             ; ts_artifact = artifact
             })
        (reusable, 0)
        (List.combine tools tool_payloads)
    in
    let reply_capture_id = Option.map (fun _ -> claim reservation wire) reply_request_node_id in
    let snapshot =
      { keeper
      ; trace_id
      ; absolute_turn
      ; turn_ref
      ; runtime_profile
      ; captured_at = Time_compat.now ()
      ; wire
      ; reply_request_node_id
      ; prompt_link
      ; reply_capture_id
      ; automatic_memory_digest
      ; automatic_world_recall = None
      ; system_prompt
      ; messages
      ; tool_schemas
      }
    in
    Dated_jsonl.append_notifying_commit ~ts:snapshot.captured_at
      (Keeper_types_support.keeper_provider_input_store config keeper)
      (to_json snapshot)
      ~on_committed:(fun () -> committed_reply := reply_capture_id);
    Option.iter (fun capture ->
      save_reply_message_rows ~config ~keeper ~capture ~captured_at:snapshot.captured_at
        ~messages wire)
      reply_capture_id
  in
  match write () with
  | () -> !committed_reply
  | exception (Eio.Cancel.Cancelled _ as error) -> raise error
  | exception exn ->
    Log.Keeper.warn
      ~keeper_name:keeper
      "provider-input snapshot write failed trace=%s turn=%d: %s"
      trace_id
      absolute_turn
      (Printexc.to_string exn);
    !committed_reply
;;

let write_best_effort : writer = write_with_reservation None

let find_snapshot ?id ~config ~keeper turn_ref =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else
    let store = Keeper_types_support.keeper_provider_input_store config keeper in
    let wanted_trace = Ids.Turn_ref.trace_id turn_ref in
    let wanted_turn = Ids.Turn_ref.absolute_turn turn_ref in
    let wanted_capture = Option.map Keeper_reply_capture.id_to_json id in
    let may_match entry =
      match entry with
      | Dated_jsonl.Malformed_json _ -> true
      | Dated_jsonl.Parsed json ->
        (match wanted_capture, json with
         | Some capture, `Assoc fields ->
           List.exists (fun (key, value) -> String.equal key "reply_capture_id" && value = capture) fields
         | _ -> true)
    in
    match
      Dated_jsonl.find_latest_entry_result store (fun entry ->
        if not (may_match entry) then None
        else match snapshot_of_recent_entry entry with
        | Error error -> Some (Error error)
        | Ok snapshot
          when Ids.Turn_ref.equal snapshot.turn_ref turn_ref
               && String.equal snapshot.keeper keeper
               && (match id, snapshot.reply_capture_id with
                   | None, _ -> true
                   | Some expected, Some actual -> Keeper_reply_capture.equal_id expected actual
                   | Some _, None -> false) ->
          Some (Ok snapshot)
        | Ok snapshot
          when Option.is_none id
               && String.equal snapshot.trace_id wanted_trace
               && snapshot.absolute_turn < wanted_turn ->
          (* A trace appends its turns in order, so the entries before this one
             are older turns of it: the turn asked for was never written here.
             Reading on would decode every remaining snapshot, and a live
             store is 79-231 MB of them. *)
          Some (Error (Snapshot_not_found turn_ref))
        | Ok _ -> None)
    with
    | Error error -> Error (Store_read_failed error)
    | Ok None -> Error (Snapshot_not_found turn_ref)
    | Ok (Some result) -> result
;;

let artifact_reference artifact =
  Keeper_capture_row.artifact_reference artifact |> Result.map_error (fun error -> Artifact_unreadable error)
;;

let fetch_artifact store artifact =
  Keeper_capture_row.fetch_artifact store artifact
  |> Result.map_error (fun error -> Artifact_unreadable error)
;;

let part_artifacts snapshot =
  let system_prompt =
    match snapshot.system_prompt with
    | None -> []
    | Some artifact -> [ System_prompt, artifact ]
  in
  let messages =
    List.map
      (fun message ->
         Message { role = message.msg_role; origin = message.msg_origin },
         message.msg_artifact)
      snapshot.messages
  in
  let tool_schemas =
    List.map
      (fun tool -> Tool_schema { name = tool.ts_name }, tool.ts_artifact)
      snapshot.tool_schemas
  in
  List.mapi
    (fun index (kind, artifact) -> index, kind, artifact)
    (system_prompt @ messages @ tool_schemas)
;;

(* The digest comes from the row's artifact marker, so listing a request reads
   no blob. A request of 212 messages and 57 tool schemas used to read, hash
   and parse every one of them to answer a list (#37752). *)
let rec parts_of reversed = function
  | [] -> Ok (List.rev reversed)
  | (index, kind, artifact) :: rest ->
    let* reference = artifact_reference artifact in
    parts_of
      ({ part_index = index
       ; part_kind = kind
       ; part_bytes = artifact.art_bytes
       ; part_sha256 = reference.sha256
       }
       :: reversed)
      rest
;;

let manifest_of_snapshot snapshot =
  let* parts = parts_of [] (part_artifacts snapshot) in
  Ok { mf_snapshot = snapshot; mf_parts = parts }
;;

let latest_manifest ~config ~keeper =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else
    let store = Keeper_types_support.keeper_provider_input_store config keeper in
    with_latest_snapshot store ~empty:None (fun latest ->
      if not (String.equal keeper latest.keeper)
      then Error (Malformed_snapshot "keeper does not own the input archive")
      else Result.map Option.some (manifest_of_snapshot latest))
;;

let read_manifest ~config ~keeper ~turn_ref =
  let* snapshot = find_snapshot ~config ~keeper turn_ref in
  manifest_of_snapshot snapshot
;;

let read_reply_manifest ~config ~keeper ~turn_ref ~id =
  let* snapshot = find_snapshot ~id ~config ~keeper turn_ref in
  manifest_of_snapshot snapshot
;;

let read_reply_message_rows ~config manifest =
  let snapshot = manifest.mf_snapshot in
  Option.bind snapshot.reply_capture_id (fun capture ->
    let store =
      Keeper_types_support.keeper_provider_input_message_rows_store config snapshot.keeper
    in
    let capture_json = Keeper_reply_capture.id_to_json capture in
    let find = function
      | Dated_jsonl.Parsed (`Assoc fields)
        when List.assoc_opt "reply_capture_id" fields = Some capture_json ->
        let decode fields =
          let* () =
            Json_decode_fields.object_members ~context:"reply message rows"
              ~required:[ "reply_capture_id"; "body_sha256"; "message_rows" ] fields
          in
          let* json = field "message_rows" fields in
          Wire_rows.message_layout_of_yojson json
        in
        let rows =
          if List.assoc_opt "body_sha256" fields = Some (`String snapshot.wire.body_sha256)
          then
            match decode fields with
            | Ok rows when matches_archive snapshot.wire snapshot.messages rows -> Some rows
            | Ok _ | Error _ -> None
          else None
        in
        Some rows
      | Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _ -> None
    in
    match Dated_jsonl.find_latest_entry_on_day_result store ~ts:snapshot.captured_at find with
    | Ok (Some rows) -> rows
    | Ok None | Error _ -> None
    | exception (Invalid_argument _ | Unix.Unix_error _ | Stack_overflow) -> None)
;;

let message_part_index manifest index =
  if Option.is_some manifest.mf_snapshot.system_prompt then index + 1 else index
;;

let reply_omits_messages ~config manifest ~parts =
  match read_reply_message_rows ~config manifest with
  | None -> false
  | Some rows ->
    let offset = message_part_index manifest 0 in
    List.exists (fun part -> not (Wire_rows.references rows (part - offset))) parts
;;

(* Only a part this row lists is read. The blob store is shared by the whole
   workspace, so a digest alone must not open any blob in it. *)
let read_snapshot_part ~(config : Workspace.config) ~index snapshot =
  match
    List.find_opt
      (fun (candidate, _, _) -> candidate = index)
      (part_artifacts snapshot)
  with
  | None -> Error (Part_not_found { turn_ref = snapshot.turn_ref; index })
  | Some (index, kind, artifact) ->
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let* sha256, text = fetch_artifact store artifact in
    Ok
      { pc_keeper = snapshot.keeper
      ; pc_turn_ref = snapshot.turn_ref
      ; pc_part =
          { part_index = index
          ; part_kind = kind
          ; part_bytes = artifact.art_bytes
          ; part_sha256 = sha256
          }
      ; pc_text = text
      }
;;

let read_part ~config ~keeper ~turn_ref ~index =
  let* snapshot = find_snapshot ~config ~keeper turn_ref in
  read_snapshot_part ~config ~index snapshot
;;

let read_manifest_part ~config ~keeper ~turn_ref ~index manifest =
  let snapshot = manifest.mf_snapshot in
  if String.equal snapshot.keeper keeper && Ids.Turn_ref.equal snapshot.turn_ref turn_ref
  then read_snapshot_part ~config ~index snapshot
  else Error (Malformed_snapshot "manifest does not belong to the requested Keeper turn")
;;

let manifest_schema = "masc.provider-input-manifest.v1"
let part_schema = "masc.provider-input-part.v1"

let part_to_json ~include_message_origin part =
  let kind =
    match part.part_kind with
    | System_prompt -> [ "kind", `String "system_prompt" ]
    | Message { role; origin } ->
      [
        "kind", `String "message"
      ; "role", `String (Agent_core.Types.role_to_string role)
      ]
      @ (if include_message_origin then message_origin_fields origin else [])
    | Tool_schema { name } -> [ "kind", `String "tool_schema"; "name", `String name ]
  in
  `Assoc
    (("index", `Int part.part_index)
     :: kind
     @ [ "bytes", `Int part.part_bytes
       ; "sha256", `String (Agent_core_sha256.to_hex part.part_sha256)
       ])
;;

(* The manifest is an HTTP answer, so its [wire] is written field by field.
   The observation's derived encoder writes the constant constructor of
   [phase] as a one-element list, ["Pre_dispatch_serialization"]: that is how
   a row is stored, and [of_json] reads it back, but a client reading the
   answer expects a string, and both clients refused every real manifest for
   it. The record pattern names every field, so a field added to the
   observation fails to build here until it is given its public name. *)
let public_phase : Llm_provider.Request_wire_observer.phase -> string = function
  | Llm_provider.Request_wire_observer.Pre_dispatch_serialization ->
    "Pre_dispatch_serialization"
;;

let public_wire_to_json
    { Llm_provider.Request_wire_observer.phase
    ; capture_id
    ; provider
    ; model
    ; http_codec
    ; stream
    ; body_bytes
    ; body_sha256
    ; message_rows = _
    }
  =
  `Assoc
    [ "phase", `String (public_phase phase)
    ; "capture_id", (match capture_id with None -> `Null | Some id -> `String id)
    ; "provider", `String provider
    ; "model", `String model
    ; "http_codec", `String http_codec
    ; "stream", `Bool stream
    ; "body_bytes", `Int body_bytes
    ; "body_sha256", `String body_sha256
    ]
;;

let manifest_to_json
      ?(include_prompt_link = false)
      ?(include_reply_evidence = false)
      ?(include_message_origin = false)
      ?wire_message_rows
      manifest
  =
  let snapshot = manifest.mf_snapshot in
  let reply_request =
    match include_reply_evidence, snapshot.reply_request_node_id with
    | true, Some node_id -> [ "reply_request", `Assoc [ "node_id", `String node_id ] ]
    | false, _ | true, None -> [] in
  let wire_message_rows =
    match include_reply_evidence, wire_message_rows with
    | true, Some (Wire_rows.Grouped rows) ->
      [ "wire_message_rows",
        `List (List.map (fun group -> `List (List.map (fun index -> `Int index) group))
          rows.source_indices_by_wire_row) ]
    | true, Some (Wire_rows.Chat _ as chat) ->
      [ "wire_message_rows", Wire_rows.message_layout_to_yojson chat ]
    | false, _ | true, None -> []
  in
  let automatic =
    match include_reply_evidence, snapshot.automatic_memory_digest with
    | true, Some digest ->
      [ "automatic_memory_digest",
        `Assoc (("part_index", `Int (message_part_index manifest digest.captured_message_index))
                :: ordinary_digest_summary digest)
      ]
    | false, _ | true, None -> []
  in
  let automatic_world =
    match include_reply_evidence, snapshot.automatic_world_recall with
    | true, Some recall ->
      [ "automatic_world_recall",
        world_recall_to_json ~index_key:"part_index" ~index:(message_part_index manifest recall.world_message_index)
          ~include_details:false recall ]
    | false, _ | true, None -> []
  in
  `Assoc
    ([ "schema", `String manifest_schema
     ; "keeper", `String snapshot.keeper
     ; "trace_id", `String snapshot.trace_id
     ; "absolute_turn", `Int snapshot.absolute_turn
     ; "turn_ref", Ids.Turn_ref.to_yojson snapshot.turn_ref
     ; "runtime_profile", `String snapshot.runtime_profile
     ; "captured_at", `Float snapshot.captured_at
     ; "wire", public_wire_to_json snapshot.wire
     ; "parts", `List (List.map (part_to_json ~include_message_origin) manifest.mf_parts)
     ]
     @ (if include_prompt_link then prompt_link_fields snapshot.prompt_link else [])
     @ reply_request
     @ wire_message_rows
     @ automatic
     @ automatic_world)
;;

let part_content_to_json ?memory_search_tool_use_id ?(include_message_origin = false) content =
  `Assoc
    ([ "schema", `String part_schema
    ; "keeper", `String content.pc_keeper
    ; "turn_ref", Ids.Turn_ref.to_yojson content.pc_turn_ref
    ; "part", part_to_json ~include_message_origin content.pc_part
    ; "text", `String content.pc_text
    ] @ Option.to_list (Option.map (fun id -> "memory_search_tool_use_id", `String id) memory_search_tool_use_id))
;;
