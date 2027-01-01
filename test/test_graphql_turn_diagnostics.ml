(** Tests for GraphQL [Query.keeperTurnDiagnostics]:
    1. RBAC ([CanReadState]) & [reads_keeper] privacy isolation before input
       validation, plus strict canonical [turnRef] validation.
    2. Absent/error closed union arms across all 5 diagnostic sub-fields
       ([turnRecord], [turnTranscript], [cacheOutcome],
       [providerInputManifest], [providerInputPart]).
    3. Unified multi-field populated read verifying roundtrip JSON parity,
       [includeReplyEvidence], sibling isolation when one sub-field is absent,
       and exclusion from the cross-caller GraphQL response cache.
    4. [field_permissions] RBAC matrix and [schema.graphql] SDL parity. *)

open Masc

module Snapshot = Keeper_provider_input_snapshot
module Wire = Llm_provider.Request_wire_observer

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_turn_diagnostics_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let rec mkdir_p path =
  if String.equal path "" || String.equal path "/" || String.equal path "."
  then ()
  else if Sys.file_exists path
  then ()
  else (
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with
  | Unix.Unix_error _ | Sys_error _ -> ()
;;

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg
;;

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)
;;

let with_diagnostics_workspace f =
  Config_dir_resolver.reset ();
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      Masc_test_deps.with_workspace base_path @@ fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)
;;

let make_worker_caller ?(actor = "user-diag-1") ~narrowing () :
    Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string actor) in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-diag-1")
  in
  { principal = Authz_types.Principal.Human user_id
  ; binding = Auth_gate.Session session_id
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Worker
  ; narrowing
  }
;;

let exec_ok ~config
    ?(caller = make_worker_caller ~narrowing:Auth.Unnarrowed ())
    ?(reads_keeper = fun _ -> true)
    ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ~reads_keeper
      ~allow_mutations:false ?variables_json ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s" resp.body);
  Yojson.Safe.from_string resp.body
;;

let error_list json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errs -> to_list errs
;;

let error_messages json =
  let open Yojson.Safe.Util in
  List.map (fun e -> e |> member "message" |> to_string) (error_list json)
;;

let first_error_code json =
  let open Yojson.Safe.Util in
  match error_list json with
  | [] -> None
  | err :: _ -> (
      match err |> member "extensions" with
      | `Null -> None
      | ext -> ext |> member "code" |> to_string_option)
;;

let seed_persisted_keeper ~base_path ~config name =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name
  in
  write_file path
    "[keeper]\n\
     activation_mode = \"manual\"\n\
     sandbox_profile = \"docker\"\n\
     sandbox_image = \"base\"\n\
     instructions = \"Diagnostics test keeper.\"\n";
  let meta =
    ok_or_fail ("meta fixture " ^ name)
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String name) ]))
  in
  ok_or_fail ("replace_snapshot " ^ name)
    (Keeper_meta_store.replace_snapshot config meta)
;;

let make_turn_record ~keeper ~trace_id ~absolute_turn () : Turn_record.t =
  { request_observations = []
  ; execution_ids = []
  ; keeper
  ; agent_name = keeper ^ "-agent"
  ; turn_kind = Turn_record.Direct
  ; trace_id
  ; absolute_turn
  ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn
  ; prompt_link = Prompt_capture_link.Legacy_prompt_link
  ; blocks =
      [ { Turn_record.block = Prompt_block_id.Keeper_instructions
        ; bytes = 4
        ; digest = String.make 64 'a'
        }
      ]
  ; input_components =
      Some [ { component = Turn_record.Tool_schemas; bytes = 256 } ]
  ; tool_surface_ref = None
  ; runtime_profile = "local"
  ; selected_model = Some "fixture-model"
  ; finish_reason = Some "completed"
  ; context_window = Some 200_000
  ; provider_context_window = None
  ; price_input_per_million = None
  ; price_output_per_million = None
  ; request_latency_ms = Some 420
  ; ttfrc_ms = None
  ; request_wire_observation =
      Some { runtime_profile = "local"; body_bytes = 4096 }
  ; model_input_window = None
  ; response_observed_model_input = None
  ; refused_model_input = None
  ; raw_trace_run_ref = None
  ; sampling =
      { temperature = None
      ; top_p = None
      ; max_tokens = None
      ; enable_thinking = Some true
      }
  ; usage =
      { input_tokens = Some 1200
      ; output_tokens = Some 240
      ; cache_creation_input_tokens = None
      ; cache_read_input_tokens = Some 800
      ; scope = Runtime_usage_scope.Per_request
      ; input_provenance = Some Turn_input_provenance.Measured_request
      }
  ; turn_output_tokens = None
  ; causal_origin = None
  ; ts = 1_781_200_000.0
  }
;;

let full_diagnostics_query =
  {|query TurnDiagnosticsAll(
      $keeper: String!,
      $turnRef: String!,
      $includeReplyEvidence: Boolean,
      $partIndex: Int!,
      $missingPartIndex: Int!
    ) {
      keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {
        keeper
        turnRef
        turnRecord {
          __typename
          ... on KeeperTurnRecordDiagnosticReady { skippedRows recordJson }
          ... on KeeperTurnRecordNotFound { notFoundDetail }
          ... on KeeperTurnRecordUnavailable { unavailableDetail }
        }
        turnTranscript {
          __typename
          ... on KeeperTurnTranscriptReady {
            found
            user { role content ts }
            assistant { role content ts }
          }
          ... on KeeperTurnTranscriptUnavailable { detail }
        }
        cacheOutcome {
          __typename
          ... on KeeperCacheOutcomeReady { readingJson }
          ... on KeeperCacheOutcomeError { code message }
        }
        providerInputManifest(includeReplyEvidence: $includeReplyEvidence) {
          __typename
          ... on KeeperProviderInputManifestReady { manifestJson }
          ... on KeeperProviderInputManifestNotFound { notFoundDetail }
          ... on KeeperProviderInputManifestUnavailable { unavailableDetail }
        }
        part0: providerInputPart(
          includeReplyEvidence: $includeReplyEvidence,
          index: $partIndex
        ) {
          __typename
          ... on KeeperProviderInputPartReady { partJson }
          ... on KeeperProviderInputPartInvalidIndex { invalidDetail }
          ... on KeeperProviderInputPartNotFound { notFoundDetail }
          ... on KeeperProviderInputPartUnavailable { unavailableDetail }
        }
        missingPart: providerInputPart(index: $missingPartIndex) {
          __typename
          ... on KeeperProviderInputPartReady { partJson }
          ... on KeeperProviderInputPartInvalidIndex { invalidDetail }
          ... on KeeperProviderInputPartNotFound { notFoundDetail }
          ... on KeeperProviderInputPartUnavailable { unavailableDetail }
        }
      }
    }|}
;;

(* ------------------------------------------------------------------------- *)
(* 1. RBAC, reads_keeper privacy gate, and strict canonical turnRef          *)
(* ------------------------------------------------------------------------- *)

let test_rbac_and_input_validation () =
  with_diagnostics_workspace @@ fun ~base_path:_ ~config ->
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read")
  in
  let narrowed_caller =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "no-read"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanVote ]
           })
      ()
  in
  let narrowed_resp =
    exec_ok ~config ~caller:narrowed_caller
      "{ keeperTurnDiagnostics(keeper: \"alpha\", turnRef: \"trace#1\") { keeper } }"
  in
  Alcotest.(check (option string))
    "narrowed worker lacks CanReadState -> FORBIDDEN" (Some "FORBIDDEN")
    (first_error_code narrowed_resp);
  (* Privacy gate MUST fire BEFORE turnRef validation so denied callers never
     learn whether a keeper or turnRef is valid. *)
  let denied_resp =
    exec_ok ~config
      ~reads_keeper:(fun _ -> false)
      "{ keeperTurnDiagnostics(keeper: \"private-keeper\", turnRef: \"not-a-turn-ref\") { keeper } }"
  in
  Alcotest.(check (option string))
    "reads_keeper denial -> FORBIDDEN before turnRef validation"
    (Some "FORBIDDEN")
    (first_error_code denied_resp);
  let invalid_ref_resp =
    exec_ok ~config
      "{ keeperTurnDiagnostics(keeper: \"alpha\", turnRef: \"not-a-turn-ref\") { keeper } }"
  in
  Alcotest.(check bool)
    "invalid turnRef errors" true
    (error_messages invalid_ref_resp <> []);
  Alcotest.(check (option string))
    "invalid turnRef omits FORBIDDEN code" None
    (first_error_code invalid_ref_resp);
  let noncanonical_resp =
    exec_ok ~config
      "{ keeperTurnDiagnostics(keeper: \"alpha\", turnRef: \"trace#01\") { keeper } }"
  in
  Alcotest.(check bool)
    "noncanonical turnRef errors" true
    (error_messages noncanonical_resp <> []);
  Alcotest.(check (option string))
    "noncanonical turnRef omits FORBIDDEN code" None
    (first_error_code noncanonical_resp)
;;

(* ------------------------------------------------------------------------- *)
(* 2. Absent and error closed union arms                                     *)
(* ------------------------------------------------------------------------- *)

let test_absent_and_error_unions () =
  with_diagnostics_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let resp =
    exec_ok ~config
      ~variables_json:
        (`Assoc
          [ ("keeper", `String "unknown-keeper")
          ; ("turnRef", `String "trace-missing#9")
          ; ("includeReplyEvidence", `Bool false)
          ; ("partIndex", `Int (-1))
          ; ("missingPartIndex", `Int 0)
          ])
      full_diagnostics_query
  in
  Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages resp);
  let diag = resp |> member "data" |> member "keeperTurnDiagnostics" in
  Alcotest.(check string) "keeper echoed" "unknown-keeper"
    (diag |> member "keeper" |> to_string);
  Alcotest.(check string) "turnRef echoed" "trace-missing#9"
    (diag |> member "turnRef" |> to_string);
  Alcotest.(check string)
    "turnRecord absent -> KeeperTurnRecordNotFound" "KeeperTurnRecordNotFound"
    (diag |> member "turnRecord" |> member "__typename" |> to_string);
  let tr = diag |> member "turnTranscript" in
  Alcotest.(check string)
    "turnTranscript absent -> KeeperTurnTranscriptReady(found=false)"
    "KeeperTurnTranscriptReady"
    (tr |> member "__typename" |> to_string);
  Alcotest.(check bool) "turnTranscript.found is false" false
    (tr |> member "found" |> to_bool);
  Alcotest.(check int) "turnTranscript.user empty" 0
    (tr |> member "user" |> to_list |> List.length);
  Alcotest.(check int) "turnTranscript.assistant empty" 0
    (tr |> member "assistant" |> to_list |> List.length);
  let co = diag |> member "cacheOutcome" in
  Alcotest.(check string)
    "cacheOutcome unknown keeper -> KeeperCacheOutcomeError"
    "KeeperCacheOutcomeError"
    (co |> member "__typename" |> to_string);
  Alcotest.(check string) "cacheOutcome error code is UNKNOWN_KEEPER"
    "UNKNOWN_KEEPER"
    (co |> member "code" |> to_string);
  Alcotest.(check string)
    "providerInputManifest absent -> NotFound"
    "KeeperProviderInputManifestNotFound"
    (diag |> member "providerInputManifest" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "providerInputPart(index: -1) -> InvalidIndex"
    "KeeperProviderInputPartInvalidIndex"
    (diag |> member "part0" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "providerInputPart(index: 0) absent -> NotFound"
    "KeeperProviderInputPartNotFound"
    (diag |> member "missingPart" |> member "__typename" |> to_string)
;;

(* ------------------------------------------------------------------------- *)
(* 3. Populated unified read, partial isolation, and response cache bypass   *)
(* ------------------------------------------------------------------------- *)

let test_populated_unified_read_and_no_response_cache () =
  with_diagnostics_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let keeper = "diag-alpha" in
  let trace_id = "trace-diag-1" in
  let absolute_turn = 7 in
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let turn_ref_str = Ids.Turn_ref.to_string turn_ref in
  seed_persisted_keeper ~base_path ~config keeper;
  let receipt = Agent_core_sha256.digest_string "prompt preparation" in
  let record =
    { (make_turn_record ~keeper ~trace_id ~absolute_turn ()) with
      prompt_link = Prompt_capture_link.Prompt_receipt receipt }
  in
  Dated_jsonl.append
    (Keeper_types_support.keeper_turn_record_store config keeper)
    (Turn_record.to_json record);
  Keeper_chat_store.append_turn ~base_dir:base_path ~keeper_name:keeper
    ~user_content:"hello diagnostics" ~user_attachments:[] ~turn_ref
    ~assistant_content:"diagnostics reply" ();
  let wire : Wire.observation =
    { phase = Wire.Pre_dispatch_serialization
    ; capture_id = Some "capture-diag-7"
    ; provider = "openai-compatible"
    ; model = "fixture-model"
    ; http_codec = "responses"
    ; stream = true
    ; body_bytes = 4096
    ; body_sha256 = String.make 64 'b'
    ; message_rows = None
    }
  in
  let tool =
    Agent_core.Tool.create ~name:"masc_status"
      ~description:"read current status" ~parameters:[] (fun _ ->
        Ok
          { Agent_core.Types.content = "ok"
          ; content_blocks = None
          ; _meta = None
          })
  in
  ignore
    (Snapshot.write_with_reservation ~prompt_link:(Snapshot.Prompt_receipt receipt) None
       ~config ~keeper ~trace_id ~absolute_turn
       ~runtime_profile:"local" ~reply_request_node_id:None
       ~automatic_memory_digest:None ~wire
       ~system_prompt:"exact diagnostics system prompt"
       ~messages:[ Agent_core.Types.text_message Agent_core.Types.User "ping" ]
       ~tools:[ tool ]);
  Graphql_response_cache.For_testing.clear_response_cache ();
  let vars =
    `Assoc
      [ ("keeper", `String keeper)
      ; ("turnRef", `String turn_ref_str)
      ; ("includeReplyEvidence", `Bool true)
      ; ("partIndex", `Int 0)
      ; ("missingPartIndex", `Int 99)
      ]
  in
  let resp = exec_ok ~config ~variables_json:vars full_diagnostics_query in
  Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages resp);
  let diag = resp |> member "data" |> member "keeperTurnDiagnostics" in
  (* 1. Exact turn record *)
  let tr_rec = diag |> member "turnRecord" in
  Alcotest.(check string) "turnRecord Ready" "KeeperTurnRecordDiagnosticReady"
    (tr_rec |> member "__typename" |> to_string);
  Alcotest.(check int) "turnRecord skippedRows = 0" 0
    (tr_rec |> member "skippedRows" |> to_int);
  let decoded_record =
    ok_or_fail "Turn_record.of_json"
      (Turn_record.of_json
         (Yojson.Safe.from_string (tr_rec |> member "recordJson" |> to_string)))
  in
  Alcotest.(check string) "decoded record keeper" keeper decoded_record.keeper;
  Alcotest.(check string) "decoded record turn_ref" turn_ref_str
    (Ids.Turn_ref.to_string decoded_record.turn_ref);
  (* 2. Turn transcript *)
  let transcript = diag |> member "turnTranscript" in
  Alcotest.(check string) "turnTranscript Ready" "KeeperTurnTranscriptReady"
    (transcript |> member "__typename" |> to_string);
  Alcotest.(check bool) "turnTranscript.found is true" true
    (transcript |> member "found" |> to_bool);
  let user_lines = transcript |> member "user" |> to_list in
  let asst_lines = transcript |> member "assistant" |> to_list in
  Alcotest.(check int) "1 user line" 1 (List.length user_lines);
  Alcotest.(check string) "user role USER" "USER"
    (List.hd user_lines |> member "role" |> to_string);
  Alcotest.(check string) "user content" "hello diagnostics"
    (List.hd user_lines |> member "content" |> to_string);
  Alcotest.(check int) "1 assistant line" 1 (List.length asst_lines);
  Alcotest.(check string) "assistant role ASSISTANT" "ASSISTANT"
    (List.hd asst_lines |> member "role" |> to_string);
  Alcotest.(check string) "assistant content" "diagnostics reply"
    (List.hd asst_lines |> member "content" |> to_string);
  (* 3. Cache outcome *)
  let co = diag |> member "cacheOutcome" in
  Alcotest.(check string) "cacheOutcome Ready" "KeeperCacheOutcomeReady"
    (co |> member "__typename" |> to_string);
  let reading =
    ok_or_fail "Keeper_cache_outcome_reading.of_json"
      (Keeper_cache_outcome_reading.of_json
         (Yojson.Safe.from_string (co |> member "readingJson" |> to_string)))
  in
  Alcotest.(check string) "cache reading keeper" keeper reading.keeper;
  Alcotest.(check string) "cache reading turn_ref" turn_ref_str
    (Ids.Turn_ref.to_string reading.turn_ref);
  (match reading.outcome with
   | Keeper_cache_outcome_reading.Turn_not_in_ledger -> ()
   | Keeper_cache_outcome_reading.Ledger_row_unreadable _
   | Keeper_cache_outcome_reading.Not_per_request _
   | Keeper_cache_outcome_reading.First_request _ ->
       Alcotest.fail "expected Turn_not_in_ledger for unseeded cost ledger");
  (* 4. Provider input manifest *)
  let mf = diag |> member "providerInputManifest" in
  Alcotest.(check string) "providerInputManifest Ready"
    "KeeperProviderInputManifestReady"
    (mf |> member "__typename" |> to_string);
  let mf_json =
    Yojson.Safe.from_string (mf |> member "manifestJson" |> to_string)
  in
  Alcotest.(check string) "manifest schema" Snapshot.manifest_schema
    (mf_json |> member "schema" |> to_string);
  Alcotest.(check string) "manifest keeper" keeper
    (mf_json |> member "keeper" |> to_string);
  Alcotest.(check int) "manifest has 3 parts (system + message + tool)" 3
    (mf_json |> member "parts" |> to_list |> List.length);
  Alcotest.(check bool) "legacy clients still see their exact manifest shape" false
    (List.mem_assoc "prompt_capture_id" (to_assoc mf_json));
  let manifest_at ?issue ?turn_status ?(record_receipt = receipt) path =
    let sources = Masc_test_graphql.sources ~reads_keeper:(String.equal keeper) () in
    let request = Httpun.Request.create `GET path in
    let sources =
      { sources with
        include_input_prompt_link = Server_routes_http_pages.accepts_input_prompt_link request
      ; include_turn_evidence = Server_routes_http_pages.accepts_turn_evidence request }
    in
    let caller = make_worker_caller ~narrowing:Auth.Unnarrowed () in
    let response = Graphql_api.handle_query_http ~config ~caller ~sources
        ~allow_mutations:false ~variables_json:vars ~query:full_diagnostics_query ()
      |> Masc_test_graphql.response_of_http in
    let diagnostics = Yojson.Safe.from_string response.body
        |> member "data" |> member "keeperTurnDiagnostics" in
    let record_json = diagnostics |> member "turnRecord" |> member "recordJson"
        |> to_string |> Yojson.Safe.from_string in
    Alcotest.(check (option string)) "receipt uniqueness across all retained turns"
      issue (record_json |> member "prompt_capture_issue" |> to_string_option);
    Alcotest.(check (option string)) "turn membership is an independent projection"
      turn_status (record_json |> member "turn_ref_status" |> to_string_option);
    if sources.include_input_prompt_link then
      Alcotest.(check string) "the turn supplies its own preparation"
        (Agent_core_sha256.to_hex record_receipt)
        (record_json |> member "prompt_capture_id" |> to_string)
    else
      Alcotest.(check bool) "old clients keep the closed turn record" false
        (List.mem_assoc "prompt_capture_id" (to_assoc record_json));
    diagnostics |> member "providerInputManifest" |> member "manifestJson" |> to_string
    |> Yojson.Safe.from_string
  in
  let exact_record suffix =
    let path = "/turn-records?turn_ref=" ^ Uri.pct_encode turn_ref_str ^ suffix in
    match Server_dashboard_http_keeper_turn_reads.keeper_turn_record_lookup_response
            ~config ~keeper_name:keeper (Httpun.Request.create `GET path) with
    | Some (`OK, page) -> page |> member "entries" |> index 0 |> member "record"
    | _ -> Alcotest.fail "an exact request must read the stored turn"
  in
  Alcotest.(check bool) "REST legacy shape" false
    (List.mem_assoc "prompt_capture_id" (to_assoc (exact_record "")));
  Alcotest.(check string) "REST preparation" (Agent_core_sha256.to_hex receipt)
    (exact_record "&keeperInputPreparation=promptCaptureId" |> member "prompt_capture_id" |> to_string);
  let both = "keeperInputPreparation=promptCaptureId&keeperTurnEvidence=retained" in
  let query = "/graphql?" ^ both in
  let single = exact_record "&keeperTurnEvidence=retained" in
  Alcotest.(check string) "one retained turn" "unique"
    (single |> member "turn_ref_status" |> to_string);
  Alcotest.(check bool) "turn evidence does not opt into the receipt" false
    (List.mem_assoc "prompt_capture_id" (to_assoc single));
  List.iter (fun opt ->
    Alcotest.(check bool) "no implicit turn evidence" false
      (List.mem_assoc "turn_ref_status" (to_assoc (exact_record opt))))
    [ ""; "&keeperInputPreparation=promptCaptureId"; "&keeperTurnEvidence=other"
    ; "&keeperTurnEvidence=retained&keeperTurnEvidence=retained" ];
  ignore (manifest_at ~turn_status:"unique" query);
  ignore (manifest_at "/graphql?keeperTurnEvidence=retained&keeperTurnEvidence=retained");
  let opted = manifest_at "/graphql?keeperInputPreparation=promptCaptureId" in
  Alcotest.(check string) "preparation from the archive" (Agent_core_sha256.to_hex receipt)
    (opted |> member "prompt_capture_id" |> to_string);
  Alcotest.(check string) "tracing identity stays independent" "capture-diag-7"
    (opted |> member "wire" |> member "capture_id" |> to_string);
  List.iter (fun path ->
    let manifest = manifest_at path in
    Alcotest.(check bool) "no implicit or ambiguous opt-in" false
      (List.mem_assoc "prompt_capture_id" (to_assoc manifest)))
    ["/graphql"; "/graphql?keeperInputPreparation=unknown";
     "/graphql?keeperInputPreparation=promptCaptureId&keeperInputPreparation=promptCaptureId"];
  (* 5. Provider input part 0 Ready + part 99 NotFound without degrading siblings *)
  let p0 = diag |> member "part0" in
  Alcotest.(check string) "part0 Ready" "KeeperProviderInputPartReady"
    (p0 |> member "__typename" |> to_string);
  let p0_json = Yojson.Safe.from_string (p0 |> member "partJson" |> to_string) in
  Alcotest.(check string) "part0 schema" Snapshot.part_schema
    (p0_json |> member "schema" |> to_string);
  Alcotest.(check string) "part0 exact text" "exact diagnostics system prompt"
    (p0_json |> member "text" |> to_string);
  Alcotest.(check string) "part 99 NotFound without failing siblings"
    "KeeperProviderInputPartNotFound"
    (diag |> member "missingPart" |> member "__typename" |> to_string);
  (* Re-execute identical query: must NEVER be served from cross-caller response cache *)
  let hits_before = Graphql_response_cache.For_testing.response_cache_hit_count () in
  ignore (exec_ok ~config ~variables_json:vars full_diagnostics_query);
  let hits_after = Graphql_response_cache.For_testing.response_cache_hit_count () in
  Alcotest.(check int) "keeperTurnDiagnostics excluded from response cache"
    hits_before hits_after;
  (* Retained turn multiplicity and reuse of a preparation are separate.
     A one-row page must not make two different receipts look unambiguous. *)
  let store = Keeper_types_support.keeper_turn_record_store config keeper in
  let newest () =
    match Server_keeper_turn_records.read ~store ~limit:1 with
    | Ok ([newest], 0) -> newest
    | _ -> Alcotest.fail "expected one recent row"
  in
  let project () = Server_keeper_turn_records.client_encoder
      ~store ~include_prompt_link:true ~include_turn_evidence:true (newest ()) in
  let other = Agent_core_sha256.digest_string "another preparation" in
  let different = { record with prompt_link = Prompt_capture_link.Prompt_receipt other } in
  Dated_jsonl.append store (Turn_record.to_json different);
  let projected = project () in
  Alcotest.(check string) "second attempt exists outside the page" "multiple"
    (projected |> member "turn_ref_status" |> to_string);
  Alcotest.(check string) "selected receipt remains exact" (Agent_core_sha256.to_hex other)
    (projected |> member "prompt_capture_id" |> to_string);
  Alcotest.(check bool) "separate receipts are not duplicate claims" false
    (List.mem_assoc "prompt_capture_issue" (to_assoc projected));
  Alcotest.(check string) "exact REST sees retained attempts" "multiple"
    (exact_record ("&" ^ both) |> member "turn_ref_status" |> to_string);
  ignore (manifest_at ~record_receipt:other ~turn_status:"multiple" query);
  let retry = { record with usage = { record.usage with cache_read_input_tokens = Some 100 } } in
  Dated_jsonl.append store (Turn_record.to_json retry);
  let projected = project () in
  Alcotest.(check string) "reused receipt also has a repeated turn" "multiple"
    (projected |> member "turn_ref_status" |> to_string);
  Alcotest.(check string) "the other claim lies outside the recent page"
    "duplicate" (projected |> member "prompt_capture_issue" |> to_string);
  Dated_jsonl.append store (Turn_record.to_json
    (make_turn_record ~keeper ~trace_id ~absolute_turn:(absolute_turn + 1) ()));
  Alcotest.(check int) "the selected turn is no longer recent" (absolute_turn + 1)
    (newest ()).absolute_turn;
  Alcotest.(check string) "the unrelated turn stays unique" "unique"
    (project () |> member "turn_ref_status" |> to_string);
  let absent = make_turn_record ~keeper ~trace_id ~absolute_turn:(absolute_turn + 2) () in
  let outside = Server_keeper_turn_records.client_encoder
      ~store ~include_prompt_link:false ~include_turn_evidence:true absent in
  Alcotest.(check string) "the retained index must witness the candidate" "unverified"
    (outside |> member "turn_ref_status" |> to_string);
  let legacy = newest () in
  Dated_jsonl.append store (Turn_record.to_json legacy);
  Alcotest.(check string) "legacy rows count even without a preparation id" "multiple"
    (project () |> member "turn_ref_status" |> to_string);
  ignore (manifest_at ~issue:"duplicate" ~turn_status:"multiple" query);
  ignore (manifest_at ~issue:"duplicate" "/graphql?keeperInputPreparation=promptCaptureId");
  let historical = exact_record "&keeperInputPreparation=promptCaptureId" in
  Alcotest.(check string) "REST exact lookup reports the same duplicate" "duplicate"
    (historical |> member "prompt_capture_issue" |> to_string);
  Alcotest.(check bool) "the legacy response never receives an unknown key" false
    (List.mem_assoc "prompt_capture_issue" (to_assoc (exact_record "")))
;;

(* ------------------------------------------------------------------------- *)
(* 4. GraphQL RBAC permission table and schema.graphql byte-for-byte parity  *)
(* ------------------------------------------------------------------------- *)

let read_schema_file () =
  let candidates = [ "../schema.graphql"; "schema.graphql" ] in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> In_channel.with_open_bin path In_channel.input_all
  | None -> Alcotest.fail "schema.graphql not found in test working directory"
;;

let test_field_permissions_and_sdl_parity () =
  Alcotest.(check bool)
    "field_permissions declares Query.keeperTurnDiagnostics as CanReadState"
    true
    (List.exists
       (fun (parent, field, gate) ->
         String.equal parent "Query"
         && String.equal field "keeperTurnDiagnostics"
         && gate = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let expected = read_schema_file () in
  let actual = Graphql_api.sdl () in
  Alcotest.(check string) "schema.graphql byte-for-byte parity" expected actual
;;

let () =
  Alcotest.run "graphql_turn_diagnostics"
    [ ( "keeper_turn_diagnostics"
      , [ Alcotest.test_case "RBAC, reads_keeper gate, and turnRef validation"
            `Quick test_rbac_and_input_validation
        ; Alcotest.test_case "absent and error closed union arms" `Quick
            test_absent_and_error_unions
        ; Alcotest.test_case
            "populated unified read, sibling isolation, and no response cache"
            `Quick test_populated_unified_read_and_no_response_cache
        ; Alcotest.test_case "field_permissions and schema.graphql SDL parity"
            `Quick test_field_permissions_and_sdl_parity
        ] )
    ]
;;
