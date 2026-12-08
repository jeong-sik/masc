module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

let ( let* ) = Result.bind

let schema_version = 1
let request_id_prefix = "patchbay-addon:"
let request_id_hex_len = 64

let is_blank s = String.length (String.trim s) = 0

let require_non_blank ~field s =
  if is_blank s
  then Error (Printf.sprintf "%s must not be empty or whitespace-only" field)
  else Ok ()

let require_addon_segment ~field s =
  let* () = require_non_blank ~field s in
  if String.contains s '/' || String.contains s ':'
  then
    Error
      (Printf.sprintf "%s %S must not contain '/' or ':'" field s)
  else Ok ()

let sha256_hex data =
  data |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

let len_prefixed parts =
  let buf = Buffer.create 64 in
  List.iter
    (fun part -> Printf.bprintf buf "%d:%s" (String.length part) part)
    parts;
  Buffer.contents buf

let is_lower_hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')

let hex_digest_of_request_id request_id =
  let prefix_len = String.length request_id_prefix in
  let expected_len = prefix_len + request_id_hex_len in
  if not (String.starts_with ~prefix:request_id_prefix request_id)
  then
    Error
      (Printf.sprintf
         "invalid patchbay addon request_id %S: must start with %S"
         request_id
         request_id_prefix)
  else if String.length request_id <> expected_len
  then
    Error
      (Printf.sprintf
         "invalid patchbay addon request_id %S: expected %d chars, got %d"
         request_id
         expected_len
         (String.length request_id))
  else
    let rec check i =
      if i >= expected_len
      then Ok (String.sub request_id prefix_len request_id_hex_len)
      else if is_lower_hex request_id.[i]
      then check (i + 1)
      else
        Error
          (Printf.sprintf
             "invalid patchbay addon request_id %S: non-lowercase-hex char %C \
              at index %d"
             request_id
             request_id.[i]
             i)
    in
    check prefix_len

(* --- Strict closed JSON decoding helpers (explicit 8-ctor Yojson.Safe.t) --- *)

let as_assoc ~context (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    let rec check_dups seen = function
      | [] -> Ok fields
      | (k, _) :: rest ->
        if List.mem k seen
        then Error (Printf.sprintf "%s: duplicate JSON key %S" context k)
        else check_dups (k :: seen) rest
    in
    check_dups [] fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s: expected JSON object" context)

let check_allowed_keys ~context ~allowed_keys fields =
  let rec loop = function
    | [] -> Ok ()
    | (k, _) :: rest ->
      if List.mem k allowed_keys
      then loop rest
      else Error (Printf.sprintf "%s: unexpected JSON key %S" context k)
  in
  loop fields

let decode_closed_object ~context ~allowed_keys json =
  let* fields = as_assoc ~context json in
  let* () = check_allowed_keys ~context ~allowed_keys fields in
  Ok fields

let req_field ~context fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "%s: missing required field %S" context key)

let req_string ~context fields key =
  let* v = req_field ~context fields key in
  match (v : Yojson.Safe.t) with
  | `String s -> Ok s
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error (Printf.sprintf "%s.%s: expected JSON string" context key)

let req_non_blank_string ~context fields key =
  let* s = req_string ~context fields key in
  let* () = require_non_blank ~field:(Printf.sprintf "%s.%s" context key) s in
  Ok s

let req_nullable_non_blank_string ~context fields key =
  let* v = req_field ~context fields key in
  match (v : Yojson.Safe.t) with
  | `Null -> Ok None
  | `String s ->
    let* () = require_non_blank ~field:(Printf.sprintf "%s.%s" context key) s in
    Ok (Some s)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ ->
    Error (Printf.sprintf "%s.%s: expected JSON string or null" context key)

let req_int ~context fields key =
  let* v = req_field ~context fields key in
  match (v : Yojson.Safe.t) with
  | `Int n -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected JSON integer" context key)

let req_list ~context fields key =
  let* v = req_field ~context fields key in
  match (v : Yojson.Safe.t) with
  | `List xs -> Ok xs
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected JSON array" context key)

let opt_string_field fields key =
  match List.assoc_opt key fields with
  | Some (`String s) -> Some s
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null)
  | None -> None

let opt_assoc_field fields key =
  match List.assoc_opt key fields with
  | Some (`Assoc sub) -> Some sub
  | Some (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _)
  | None -> None

let json_of_string_opt = function
  | None -> `Null
  | Some s -> `String s

(* --- 1. Pointer-only payload references --- *)

type payload_ref =
  { kind : FC.payload_ref_kind
  ; id : string
  ; revision_digest : string
  }

let equal_payload_ref (a : payload_ref) (b : payload_ref) =
  FC.equal_payload_ref_kind a.kind b.kind
  && String.equal a.id b.id
  && String.equal a.revision_digest b.revision_digest

let validate_payload_ref (r : payload_ref) =
  let* () = require_non_blank ~field:"payload_ref.id" r.id in
  require_non_blank ~field:"payload_ref.revision_digest" r.revision_digest

let payload_ref_to_yojson (r : payload_ref) =
  `Assoc
    [ ("kind", `String (FC.payload_ref_kind_to_string r.kind))
    ; ("id", `String r.id)
    ; ("revision_digest", `String r.revision_digest)
    ]

let payload_ref_of_yojson json =
  let context = "payload_ref" in
  let* fields =
    decode_closed_object
      ~context
      ~allowed_keys:[ "kind"; "id"; "revision_digest" ]
      json
  in
  let* kind_s = req_string ~context fields "kind" in
  let* kind =
    match FC.payload_ref_kind_of_string kind_s with
    | Some k -> Ok k
    | None -> Error (Printf.sprintf "%s.kind: unknown ref kind %S" context kind_s)
  in
  let* id = req_non_blank_string ~context fields "id" in
  let* revision_digest =
    req_non_blank_string ~context fields "revision_digest"
  in
  Ok ({ kind; id; revision_digest } : payload_ref)

let make_action_completed_ref ~run_id ~installation_id ~action_id ~revision_digest =
  let* () = require_addon_segment ~field:"run_id" run_id in
  let* () = require_addon_segment ~field:"installation_id" installation_id in
  let* () = require_non_blank ~field:"action_id" action_id in
  let* () = require_non_blank ~field:"revision_digest" revision_digest in
  Ok
    ({ kind = FC.Addon_output_ref
     ; id = Printf.sprintf "%s/%s:act:%s" run_id installation_id action_id
     ; revision_digest
     }
     : payload_ref)

let make_observation_output_ref ~run_id ~installation_id ~output_id ~revision_digest =
  let* () = require_addon_segment ~field:"run_id" run_id in
  let* () = require_addon_segment ~field:"installation_id" installation_id in
  let* () = require_non_blank ~field:"output_id" output_id in
  let* () =
    if String.starts_with ~prefix:"act:" output_id
    then
      Error
        (Printf.sprintf
           "output_id %S must not start with reserved prefix \"act:\""
           output_id)
    else Ok ()
  in
  let* () = require_non_blank ~field:"revision_digest" revision_digest in
  Ok
    ({ kind = FC.Addon_output_ref
     ; id = Printf.sprintf "%s/%s:%s" run_id installation_id output_id
     ; revision_digest
     }
     : payload_ref)

(* --- 2. Deterministic request_id & colon-free receipt paths --- *)

let make_request_id
    ~patch_id
    ~cable_id
    ~run_id
    ~installation_id
    ~action_id
    ~subject_key
    ~input_revision_digest
  =
  let* () = require_non_blank ~field:"patch_id" patch_id in
  let* () = require_non_blank ~field:"cable_id" cable_id in
  let* () = require_addon_segment ~field:"run_id" run_id in
  let* () = require_addon_segment ~field:"installation_id" installation_id in
  let* () = require_non_blank ~field:"action_id" action_id in
  let* () = require_non_blank ~field:"subject_key" subject_key in
  let* () =
    require_non_blank ~field:"input_revision_digest" input_revision_digest
  in
  let framed =
    len_prefixed
      [ patch_id
      ; cable_id
      ; run_id
      ; installation_id
      ; action_id
      ; subject_key
      ; input_revision_digest
      ]
  in
  Ok (request_id_prefix ^ sha256_hex framed)

let receipts_dir ~masc_dir =
  Filename.concat (Filename.concat masc_dir "patchbay") "addon-receipts"

let receipt_path ~masc_dir ~request_id =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* hex = hex_digest_of_request_id request_id in
  Ok (Filename.concat (receipts_dir ~masc_dir) (hex ^ ".json"))

(* --- 3. Exact Lane_addon_runtime wire builders & decoders --- *)

let resolve_live_instances ~run_id ~installation_id inspect_json =
  let* () = require_addon_segment ~field:"run_id" run_id in
  let* () = require_addon_segment ~field:"installation_id" installation_id in
  let context = "lane_addon_inspect" in
  let* top = as_assoc ~context inspect_json in
  let* instances = req_list ~context top "instances" in
  let rec collect acc = function
    | [] -> Ok (List.sort_uniq String.compare acc)
    | (entry : Yojson.Safe.t) :: rest ->
      (match entry with
       | `Assoc fields ->
         let is_live =
           match opt_string_field fields "runtime_presence" with
           | Some "live" -> true
           | Some _ | None -> false
         in
         let same_run =
           match opt_string_field fields "run_id" with
           | Some r -> String.equal r run_id
           | None -> false
         in
         let same_inst =
           match opt_assoc_field fields "configuration" with
           | Some cfg ->
             (match opt_string_field cfg "id" with
              | Some id -> String.equal id installation_id
              | None -> false)
           | None -> false
         in
         let next_acc =
           if is_live && same_run && same_inst
           then
             match opt_string_field fields "instance_id" with
             | Some iid when not (is_blank iid) -> iid :: acc
             | Some _ | None -> acc
           else acc
         in
         collect next_acc rest
       | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
         Error (Printf.sprintf "%s.instances: expected object entry" context))
  in
  collect [] instances

let build_act_request ~instance_id ~request_id ~action_id ~subject_key ~refs =
  let* () = require_non_blank ~field:"instance_id" instance_id in
  let* _hex = hex_digest_of_request_id request_id in
  let* () = require_non_blank ~field:"action_id" action_id in
  let* () = require_non_blank ~field:"subject_key" subject_key in
  let rec encode_refs acc = function
    | [] -> Ok (List.rev acc)
    | (r : payload_ref) :: rest ->
      let* () = validate_payload_ref r in
      encode_refs (payload_ref_to_yojson r :: acc) rest
  in
  let* encoded_refs = encode_refs [] refs in
  let action_obj =
    `Assoc
      [ ("action_id", `String action_id)
      ; ("subject_key", `String subject_key)
      ; ("refs", `List encoded_refs)
      ]
  in
  Ok
    (`Assoc
       [ ("instance_id", `String instance_id)
       ; ("expected_incarnation", `String instance_id)
       ; ("request_id", `String request_id)
       ; ("action", action_obj)
       ])

let build_action_status_request ~instance_id ~request_id =
  let* () = require_non_blank ~field:"instance_id" instance_id in
  let* _hex = hex_digest_of_request_id request_id in
  Ok
    (`Assoc
       [ ("instance_id", `String instance_id)
       ; ("request_id", `String request_id)
       ])

type lane_worker_state =
  | Worker_queued
  | Worker_running
  | Worker_confirmed of
      { result_json : Yojson.Safe.t
      ; result_revision_digest : string
      }
  | Worker_failed_before_effect of string option
  | Worker_outcome_unknown of string option

let equal_lane_worker_state a b =
  match a, b with
  | Worker_queued, Worker_queued -> true
  | Worker_running, Worker_running -> true
  | ( Worker_confirmed { result_json = j1; result_revision_digest = d1 }
    , Worker_confirmed { result_json = j2; result_revision_digest = d2 } ) ->
    String.equal d1 d2
    && String.equal (Yojson.Safe.to_string j1) (Yojson.Safe.to_string j2)
  | Worker_failed_before_effect d1, Worker_failed_before_effect d2 ->
    Option.equal String.equal d1 d2
  | Worker_outcome_unknown d1, Worker_outcome_unknown d2 ->
    Option.equal String.equal d1 d2
  | ( Worker_queued
    , ( Worker_running
      | Worker_confirmed _
      | Worker_failed_before_effect _
      | Worker_outcome_unknown _ ) )
  | ( Worker_running
    , ( Worker_queued
      | Worker_confirmed _
      | Worker_failed_before_effect _
      | Worker_outcome_unknown _ ) )
  | ( Worker_confirmed _
    , ( Worker_queued
      | Worker_running
      | Worker_failed_before_effect _
      | Worker_outcome_unknown _ ) )
  | ( Worker_failed_before_effect _
    , ( Worker_queued
      | Worker_running
      | Worker_confirmed _
      | Worker_outcome_unknown _ ) )
  | ( Worker_outcome_unknown _
    , ( Worker_queued
      | Worker_running
      | Worker_confirmed _
      | Worker_failed_before_effect _ ) ) -> false

let decode_lane_action_receipt ~expected_instance_id ~expected_request_id json =
  let* () =
    require_non_blank ~field:"expected_instance_id" expected_instance_id
  in
  let* _hex = hex_digest_of_request_id expected_request_id in
  let context = "lane_action_receipt" in
  let* fields =
    decode_closed_object
      ~context
      ~allowed_keys:
        [ "instance_id"
        ; "incarnation"
        ; "request_id"
        ; "requester"
        ; "executor"
        ; "input_sha256"
        ; "action"
        ; "state"
        ; "result"
        ; "detail"
        ]
      json
  in
  let* instance_id = req_non_blank_string ~context fields "instance_id" in
  let* incarnation = req_non_blank_string ~context fields "incarnation" in
  let* request_id = req_non_blank_string ~context fields "request_id" in
  let* _requester = req_non_blank_string ~context fields "requester" in
  let* _input_sha256 = req_non_blank_string ~context fields "input_sha256" in
  let* executor_json = req_field ~context fields "executor" in
  let* () =
    match (executor_json : Yojson.Safe.t) with
    | `Null | `Assoc _ -> Ok ()
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      Error (Printf.sprintf "%s.executor: expected object or null" context)
  in
  let* action_json = req_field ~context fields "action" in
  let* () =
    match (action_json : Yojson.Safe.t) with
    | `Assoc _ -> Ok ()
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      Error (Printf.sprintf "%s.action: expected JSON object" context)
  in
  let* () =
    if not (String.equal instance_id expected_instance_id)
    then
      Error
        (Printf.sprintf
           "%s: instance_id mismatch (expected %S, got %S)"
           context
           expected_instance_id
           instance_id)
    else if not (String.equal incarnation instance_id)
    then
      Error
        (Printf.sprintf
           "%s: incarnation %S <> instance_id %S"
           context
           incarnation
           instance_id)
    else if not (String.equal request_id expected_request_id)
    then
      Error
        (Printf.sprintf
           "%s: request_id mismatch (expected %S, got %S)"
           context
           expected_request_id
           request_id)
    else Ok ()
  in
  let* detail = req_nullable_non_blank_string ~context fields "detail" in
  let* result_raw = req_field ~context fields "result" in
  let* result_opt =
    match (result_raw : Yojson.Safe.t) with
    | `Null -> Ok None
    | `Assoc _ as obj -> Ok (Some obj)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      Error (Printf.sprintf "%s.result: expected JSON object or null" context)
  in
  let* state = req_string ~context fields "state" in
  match state with
  | "queued" -> Ok Worker_queued
  | "running" -> Ok Worker_running
  | "confirmed" ->
    (match result_opt with
     | None ->
       Error
         (Printf.sprintf
            "%s: confirmed receipt requires a retained object result"
            context)
     | Some result_json ->
       let result_revision_digest =
         sha256_hex (Yojson.Safe.to_string result_json)
       in
       Ok (Worker_confirmed { result_json; result_revision_digest }))
  | "failed_before_effect" -> Ok (Worker_failed_before_effect detail)
  | "outcome_unknown" -> Ok (Worker_outcome_unknown detail)
  | other -> Error (Printf.sprintf "%s.state: unknown state %S" context other)

(* --- 4. Crash-safe 4-phase Add-on chain receipt ledger --- *)

type terminal_outcome =
  | Action_confirmed of { result_revision_digest : string }
  | Action_aborted of { reason : string }

let equal_terminal_outcome a b =
  match a, b with
  | ( Action_confirmed { result_revision_digest = d1 }
    , Action_confirmed { result_revision_digest = d2 } ) -> String.equal d1 d2
  | Action_aborted { reason = r1 }, Action_aborted { reason = r2 } ->
    String.equal r1 r2
  | Action_confirmed _, Action_aborted _
  | Action_aborted _, Action_confirmed _ -> false

let terminal_outcome_to_yojson = function
  | Action_confirmed { result_revision_digest } ->
    `Assoc
      [ ("kind", `String "confirmed")
      ; ("result_revision_digest", `String result_revision_digest)
      ]
  | Action_aborted { reason } ->
    `Assoc [ ("kind", `String "aborted"); ("reason", `String reason) ]

let terminal_outcome_of_yojson json =
  let context = "chain_receipt.outcome" in
  let* fields = as_assoc ~context json in
  let* kind = req_string ~context fields "kind" in
  match kind with
  | "confirmed" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:[ "kind"; "result_revision_digest" ]
        fields
    in
    let* result_revision_digest =
      req_non_blank_string ~context fields "result_revision_digest"
    in
    Ok (Action_confirmed { result_revision_digest })
  | "aborted" ->
    let* () =
      check_allowed_keys ~context ~allowed_keys:[ "kind"; "reason" ] fields
    in
    let* reason = req_non_blank_string ~context fields "reason" in
    Ok (Action_aborted { reason })
  | other -> Error (Printf.sprintf "%s: unknown kind %S" context other)

type chain_phase =
  | Preparing_dispatch
  | Dispatched_to_worker of { instance_id : string }
  | Settled_pending_emit of
      { instance_id : string option
      ; outcome : terminal_outcome
      }
  | Emitted of
      { instance_id : string option
      ; outcome : terminal_outcome
      }

let equal_chain_phase a b =
  match a, b with
  | Preparing_dispatch, Preparing_dispatch -> true
  | ( Dispatched_to_worker { instance_id = i1 }
    , Dispatched_to_worker { instance_id = i2 } ) -> String.equal i1 i2
  | ( Settled_pending_emit { instance_id = i1; outcome = o1 }
    , Settled_pending_emit { instance_id = i2; outcome = o2 } ) ->
    Option.equal String.equal i1 i2 && equal_terminal_outcome o1 o2
  | ( Emitted { instance_id = i1; outcome = o1 }
    , Emitted { instance_id = i2; outcome = o2 } ) ->
    Option.equal String.equal i1 i2 && equal_terminal_outcome o1 o2
  | ( Preparing_dispatch
    , (Dispatched_to_worker _ | Settled_pending_emit _ | Emitted _) )
  | ( Dispatched_to_worker _
    , (Preparing_dispatch | Settled_pending_emit _ | Emitted _) )
  | ( Settled_pending_emit _
    , (Preparing_dispatch | Dispatched_to_worker _ | Emitted _) )
  | ( Emitted _
    , (Preparing_dispatch | Dispatched_to_worker _ | Settled_pending_emit _) )
    -> false

let chain_phase_to_yojson = function
  | Preparing_dispatch -> `Assoc [ ("state", `String "preparing_dispatch") ]
  | Dispatched_to_worker { instance_id } ->
    `Assoc
      [ ("state", `String "dispatched_to_worker")
      ; ("instance_id", `String instance_id)
      ]
  | Settled_pending_emit { instance_id; outcome } ->
    `Assoc
      [ ("state", `String "settled_pending_emit")
      ; ("instance_id", json_of_string_opt instance_id)
      ; ("outcome", terminal_outcome_to_yojson outcome)
      ]
  | Emitted { instance_id; outcome } ->
    `Assoc
      [ ("state", `String "emitted")
      ; ("instance_id", json_of_string_opt instance_id)
      ; ("outcome", terminal_outcome_to_yojson outcome)
      ]

let chain_phase_of_yojson json =
  let context = "chain_receipt.phase" in
  let* fields = as_assoc ~context json in
  let* state = req_string ~context fields "state" in
  match state with
  | "preparing_dispatch" ->
    let* () = check_allowed_keys ~context ~allowed_keys:[ "state" ] fields in
    Ok Preparing_dispatch
  | "dispatched_to_worker" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:[ "state"; "instance_id" ]
        fields
    in
    let* instance_id = req_non_blank_string ~context fields "instance_id" in
    Ok (Dispatched_to_worker { instance_id })
  | "settled_pending_emit" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:[ "state"; "instance_id"; "outcome" ]
        fields
    in
    let* instance_id =
      req_nullable_non_blank_string ~context fields "instance_id"
    in
    let* outcome_json = req_field ~context fields "outcome" in
    let* outcome = terminal_outcome_of_yojson outcome_json in
    Ok (Settled_pending_emit { instance_id; outcome })
  | "emitted" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:[ "state"; "instance_id"; "outcome" ]
        fields
    in
    let* instance_id =
      req_nullable_non_blank_string ~context fields "instance_id"
    in
    let* outcome_json = req_field ~context fields "outcome" in
    let* outcome = terminal_outcome_of_yojson outcome_json in
    Ok (Emitted { instance_id; outcome })
  | other -> Error (Printf.sprintf "%s: unknown state %S" context other)

type chain_receipt =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; run_id : string
  ; installation_id : string
  ; action_id : string
  ; subject_key : string
  ; input_revision_digest : string
  ; phase : chain_phase
  }

let equal_chain_receipt (a : chain_receipt) (b : chain_receipt) =
  String.equal a.request_id b.request_id
  && String.equal a.patch_id b.patch_id
  && String.equal a.cable_id b.cable_id
  && String.equal a.run_id b.run_id
  && String.equal a.installation_id b.installation_id
  && String.equal a.action_id b.action_id
  && String.equal a.subject_key b.subject_key
  && String.equal a.input_revision_digest b.input_revision_digest
  && equal_chain_phase a.phase b.phase

let chain_receipt_to_yojson (r : chain_receipt) =
  `Assoc
    [ ("schema_version", `Int schema_version)
    ; ("request_id", `String r.request_id)
    ; ("patch_id", `String r.patch_id)
    ; ("cable_id", `String r.cable_id)
    ; ("run_id", `String r.run_id)
    ; ("installation_id", `String r.installation_id)
    ; ("action_id", `String r.action_id)
    ; ("subject_key", `String r.subject_key)
    ; ("input_revision_digest", `String r.input_revision_digest)
    ; ("phase", chain_phase_to_yojson r.phase)
    ]

let chain_receipt_of_yojson json =
  let context = "addon_chain_receipt" in
  let* fields =
    decode_closed_object
      ~context
      ~allowed_keys:
        [ "schema_version"
        ; "request_id"
        ; "patch_id"
        ; "cable_id"
        ; "run_id"
        ; "installation_id"
        ; "action_id"
        ; "subject_key"
        ; "input_revision_digest"
        ; "phase"
        ]
      json
  in
  let* version = req_int ~context fields "schema_version" in
  let* () =
    if version = schema_version
    then Ok ()
    else
      Error
        (Printf.sprintf
           "%s: unsupported schema_version %d (expected %d)"
           context
           version
           schema_version)
  in
  let* request_id = req_string ~context fields "request_id" in
  let* _hex = hex_digest_of_request_id request_id in
  let* patch_id = req_non_blank_string ~context fields "patch_id" in
  let* cable_id = req_non_blank_string ~context fields "cable_id" in
  let* run_id = req_non_blank_string ~context fields "run_id" in
  let* installation_id = req_non_blank_string ~context fields "installation_id" in
  let* action_id = req_non_blank_string ~context fields "action_id" in
  let* subject_key = req_non_blank_string ~context fields "subject_key" in
  let* input_revision_digest =
    req_non_blank_string ~context fields "input_revision_digest"
  in
  let* expected_request_id =
    make_request_id
      ~patch_id
      ~cable_id
      ~run_id
      ~installation_id
      ~action_id
      ~subject_key
      ~input_revision_digest
  in
  let* () =
    if String.equal request_id expected_request_id
    then Ok ()
    else
      Error
        (Printf.sprintf
           "%s: request_id %S does not match identity tuple (expected %S)"
           context
           request_id
           expected_request_id)
  in
  let* phase_json = req_field ~context fields "phase" in
  let* phase = chain_phase_of_yojson phase_json in
  Ok
    ({ request_id
     ; patch_id
     ; cable_id
     ; run_id
     ; installation_id
     ; action_id
     ; subject_key
     ; input_revision_digest
     ; phase
     }
     : chain_receipt)

let write_receipt_atomic ~masc_dir (r : chain_receipt) =
  let* path = receipt_path ~masc_dir ~request_id:r.request_id in
  Fs_compat.mkdir_p (receipts_dir ~masc_dir);
  let payload = Yojson.Safe.to_string (chain_receipt_to_yojson r) ^ "\n" in
  Result.map_error
    (Printf.sprintf "failed to persist addon chain receipt %s: %s" r.request_id)
    (Fs_compat.save_file_atomic_strict path payload)

let read_receipt ~masc_dir ~request_id =
  let* path = receipt_path ~masc_dir ~request_id in
  match Fs_compat.load_file_opt path with
  | None -> Ok None
  | Some raw ->
    let* json =
      try Ok (Yojson.Safe.from_string raw) with
      | Yojson.Json_error msg ->
        Error
          (Printf.sprintf
             "corrupt addon chain receipt JSON for %s: %s"
             request_id
             msg)
    in
    let* (r : chain_receipt) = chain_receipt_of_yojson json in
    if not (String.equal r.request_id request_id)
    then
      Error
        (Printf.sprintf
           "addon chain receipt mismatch: path %S contains %S"
           request_id
           r.request_id)
    else Ok (Some r)

type dispatch_admission =
  | Admit_prepare of chain_receipt
  | Already_in_flight of chain_receipt
  | Pending_terminal_settlement of chain_receipt
  | Skip_already_emitted of chain_receipt

let acquire_dispatch
    ~masc_dir
    ~patch_id
    ~cable_id
    ~run_id
    ~installation_id
    ~action_id
    ~subject_key
    ~input_revision_digest
  =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* request_id =
    make_request_id
      ~patch_id
      ~cable_id
      ~run_id
      ~installation_id
      ~action_id
      ~subject_key
      ~input_revision_digest
  in
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    let (r : chain_receipt) =
      { request_id
      ; patch_id
      ; cable_id
      ; run_id
      ; installation_id
      ; action_id
      ; subject_key
      ; input_revision_digest
      ; phase = Preparing_dispatch
      }
    in
    let* () = write_receipt_atomic ~masc_dir r in
    Ok (Admit_prepare r)
  | Some (existing : chain_receipt) ->
    let same_identity =
      String.equal existing.patch_id patch_id
      && String.equal existing.cable_id cable_id
      && String.equal existing.run_id run_id
      && String.equal existing.installation_id installation_id
      && String.equal existing.action_id action_id
      && String.equal existing.subject_key subject_key
      && String.equal existing.input_revision_digest input_revision_digest
    in
    if not same_identity
    then
      Error
        (Printf.sprintf
           "addon chain receipt identity mismatch for %s"
           request_id)
    else
      (match existing.phase with
       | Preparing_dispatch | Dispatched_to_worker _ ->
         Ok (Already_in_flight existing)
       | Settled_pending_emit _ -> Ok (Pending_terminal_settlement existing)
       | Emitted _ -> Ok (Skip_already_emitted existing))

let require_existing_receipt ~masc_dir ~request_id =
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | Some r -> Ok r
  | None ->
    Error (Printf.sprintf "addon chain receipt %s not found" request_id)

let mark_dispatched_to_worker ~masc_dir ~request_id ~instance_id =
  let* () = require_non_blank ~field:"instance_id" instance_id in
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  match existing.phase with
  | Preparing_dispatch ->
    let (updated : chain_receipt) =
      { existing with phase = Dispatched_to_worker { instance_id } }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  | Dispatched_to_worker { instance_id = prev } ->
    if String.equal prev instance_id
    then Ok existing
    else
      Error
        (Printf.sprintf
           "addon chain receipt %s already dispatched to %S (cannot change to \
            %S)"
           request_id
           prev
           instance_id)
  | Settled_pending_emit _ | Emitted _ ->
    Error
      (Printf.sprintf
         "addon chain receipt %s already terminal; cannot mark dispatched"
         request_id)

let abort_before_worker ~masc_dir ~request_id ~reason =
  let* () = require_non_blank ~field:"reason" reason in
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  let outcome = Action_aborted { reason } in
  match existing.phase with
  | Preparing_dispatch ->
    let (updated : chain_receipt) =
      { existing with
        phase = Settled_pending_emit { instance_id = None; outcome }
      }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  | Settled_pending_emit { instance_id = None; outcome = prev_out }
    when equal_terminal_outcome prev_out outcome -> Ok existing
  | Settled_pending_emit _ | Dispatched_to_worker _ | Emitted _ ->
    Error
      (Printf.sprintf
         "cannot abort_before_worker for addon chain receipt %s in current phase"
         request_id)

type settlement_result =
  | Still_in_progress of chain_receipt
  | Settled_ready of chain_receipt

let format_abort_reason ~tag = function
  | None -> tag
  | Some detail -> tag ^ ":" ^ detail

let settle_from_worker_state ~masc_dir ~request_id ~instance_id ~worker_state =
  let* () = require_non_blank ~field:"instance_id" instance_id in
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  let commit_terminal outcome =
    let (updated : chain_receipt) =
      { existing with
        phase =
          Settled_pending_emit { instance_id = Some instance_id; outcome }
      }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok (Settled_ready updated)
  in
  let apply_to_active () =
    match worker_state with
    | Worker_queued | Worker_running ->
      (match existing.phase with
       | Preparing_dispatch ->
         let (updated : chain_receipt) =
           { existing with phase = Dispatched_to_worker { instance_id } }
         in
         let* () = write_receipt_atomic ~masc_dir updated in
         Ok (Still_in_progress updated)
       | Dispatched_to_worker _ | Settled_pending_emit _ | Emitted _ ->
         Ok (Still_in_progress existing))
    | Worker_confirmed { result_json = _; result_revision_digest } ->
      commit_terminal (Action_confirmed { result_revision_digest })
    | Worker_failed_before_effect detail ->
      commit_terminal
        (Action_aborted
           { reason = format_abort_reason ~tag:"failed_before_effect" detail })
    | Worker_outcome_unknown detail ->
      commit_terminal
        (Action_aborted
           { reason = format_abort_reason ~tag:"outcome_unknown" detail })
  in
  match existing.phase with
  | Preparing_dispatch -> apply_to_active ()
  | Dispatched_to_worker { instance_id = prev } ->
    if String.equal prev instance_id
    then apply_to_active ()
    else
      Error
        (Printf.sprintf
           "addon chain receipt %s instance mismatch (recorded %S, got %S)"
           request_id
           prev
           instance_id)
  | Settled_pending_emit { instance_id = prev_inst; outcome = prev_outcome } ->
    let requested_outcome =
      match worker_state with
      | Worker_confirmed { result_json = _; result_revision_digest } ->
        Some (Action_confirmed { result_revision_digest })
      | Worker_failed_before_effect detail ->
        Some
          (Action_aborted
             { reason = format_abort_reason ~tag:"failed_before_effect" detail })
      | Worker_outcome_unknown detail ->
        Some
          (Action_aborted
             { reason = format_abort_reason ~tag:"outcome_unknown" detail })
      | Worker_queued | Worker_running -> None
    in
    (match requested_outcome with
     | Some o
       when Option.equal String.equal prev_inst (Some instance_id)
            && equal_terminal_outcome prev_outcome o ->
       Ok (Settled_ready existing)
     | Some _ | None ->
       Error
         (Printf.sprintf
            "conflicting terminal settlement for addon chain receipt %s"
            request_id))
  | Emitted _ ->
    Error
      (Printf.sprintf "addon chain receipt %s already emitted" request_id)

let mark_emitted ~masc_dir ~request_id =
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  match existing.phase with
  | Preparing_dispatch | Dispatched_to_worker _ ->
    Error
      (Printf.sprintf
         "cannot mark addon chain receipt %s emitted before worker settles"
         request_id)
  | Settled_pending_emit { instance_id; outcome } ->
    let (updated : chain_receipt) =
      { existing with phase = Emitted { instance_id; outcome } }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  | Emitted _ -> Ok existing

type recovery_action =
  | Reconcile_preparing of chain_receipt
  | Poll_worker_status of
      { receipt : chain_receipt
      ; instance_id : string
      }
  | Reemit_action_completed of
      { receipt : chain_receipt
      ; out_jack : FC.out_jack
      ; output_ref : payload_ref
      }
  | Finalize_aborted of chain_receipt

let is_receipt_json_file name =
  (not (String.starts_with ~prefix:"." name))
  && Filename.check_suffix name ".json"
  && not (Filename.check_suffix name ".tmp.json")

let recover_one ~masc_dir ~request_id =
  let* (receipt : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  match receipt.phase with
  | Emitted _ -> Ok None
  | Preparing_dispatch -> Ok (Some (Reconcile_preparing receipt))
  | Dispatched_to_worker { instance_id } ->
    Ok (Some (Poll_worker_status { receipt; instance_id }))
  | Settled_pending_emit
      { instance_id = _; outcome = Action_confirmed { result_revision_digest } }
    ->
    let* output_ref =
      make_action_completed_ref
        ~run_id:receipt.run_id
        ~installation_id:receipt.installation_id
        ~action_id:receipt.action_id
        ~revision_digest:result_revision_digest
    in
    let (out_jack : FC.out_jack) =
      FC.
        { owner =
            Mod_addon
              { run_id = receipt.run_id
              ; installation_id = receipt.installation_id
              }
        ; port = Out_addon_action_completed receipt.action_id
        }
    in
    Ok (Some (Reemit_action_completed { receipt; out_jack; output_ref }))
  | Settled_pending_emit { instance_id = _; outcome = Action_aborted _ } ->
    Ok (Some (Finalize_aborted receipt))

let recover_all ~masc_dir =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let dir = receipts_dir ~masc_dir in
  match Fs_compat.path_kind ~follow:false dir with
  | Fs_compat.Missing -> Ok []
  | Fs_compat.Other ->
    Error
      (Printf.sprintf "addon receipts path %S exists and is not a directory" dir)
  | Fs_compat.Directory ->
    let* entries =
      try Ok (Sys.readdir dir |> Array.to_list) with
      | Sys_error msg ->
        Error
          (Printf.sprintf "failed to read addon receipts dir %S: %s" dir msg)
    in
    let json_files =
      entries |> List.filter is_receipt_json_file |> List.sort String.compare
    in
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | name :: rest ->
        let stem = Filename.chop_suffix name ".json" in
        let request_id = request_id_prefix ^ stem in
        let* action_opt = recover_one ~masc_dir ~request_id in
        let acc =
          match action_opt with
          | None -> acc
          | Some act -> act :: acc
        in
        loop acc rest
    in
    loop [] json_files

(* --- 5. Plain-Korean multi-stage workflow chain templates --- *)

type workflow_chain_template =
  { preset_id : FC.slug
  ; title : string
  ; summary : string
  ; requires_operator_authority : bool
  ; mounted : FC.module_addr list
  ; cables : BL.cable_edge list
  ; layout : BL.rack_layout
  }

let format_jack_errors errs =
  errs |> List.map FC.jack_error_to_string |> String.concat "; "

let validate_and_layout_chain ~preset_slug_str ~title ~summary ~mounted ~cables =
  let* preset_id = FC.validate_slug preset_slug_str in
  let rec check_cables = function
    | [] -> Ok ()
    | (edge : BL.cable_edge) :: rest ->
      let* () =
        Result.map_error format_jack_errors (FC.validate_out_jack edge.from_jack)
      in
      let* () =
        Result.map_error format_jack_errors (FC.validate_in_jack edge.to_jack)
      in
      let* () =
        Result.map_error
          FC.jack_error_to_string
          (FC.validate_cable_payload_refs edge.from_jack edge.to_jack)
      in
      check_cables rest
  in
  let* () = check_cables cables in
  let edges =
    List.map
      (fun (c : BL.cable_edge) -> (c.from_jack.FC.owner, c.to_jack.FC.target))
      cables
  in
  let* () =
    Result.map_error
      (fun errs ->
         errs |> List.map FC.cycle_error_to_string |> String.concat "; ")
      (FC.validate_turnless_cycles
         [ FC.{ patch_id = FC.slug_to_string preset_id; edges } ])
  in
  let* layout =
    Result.map_error
      BL.layout_error_to_string
      (BL.compute ~mounted ~cables ())
  in
  let requires_operator_authority =
    List.exists
      (fun (c : BL.cable_edge) ->
         FC.requires_operator_authority_in_port c.to_jack.FC.port)
      cables
  in
  Ok
    ({ preset_id
     ; title
     ; summary
     ; requires_operator_authority
     ; mounted
     ; cables
     ; layout
     }
     : workflow_chain_template)

let build_observation_delivery_chain
    ~schedule_id
    ~addon_run_id
    ~addon_installation_id
    ~output_id
    ~team_group
  =
  let* () = require_non_blank ~field:"schedule_id" schedule_id in
  let* () = require_addon_segment ~field:"addon_run_id" addon_run_id in
  let* () =
    require_addon_segment ~field:"addon_installation_id" addon_installation_id
  in
  let* () = require_non_blank ~field:"output_id" output_id in
  let* () =
    if String.starts_with ~prefix:"act:" output_id
    then Error "output_id must not start with reserved prefix \"act:\""
    else Ok ()
  in
  let* team_slug = FC.validate_slug team_group in
  let sched_mod = FC.Mod_schedule schedule_id in
  let addon_mod =
    FC.Mod_addon
      { run_id = addon_run_id; installation_id = addon_installation_id }
  in
  let team_mod = FC.Mod_group team_slug in
  let cables : BL.cable_edge list =
    [ BL.
        { id = "schedule-to-addon-refresh"
        ; from_jack = FC.{ owner = sched_mod; port = Out_schedule_tick }
        ; to_jack = FC.{ target = addon_mod; port = In_addon_refresh }
        }
    ; BL.
        { id = "addon-output-to-team"
        ; from_jack = FC.{ owner = addon_mod; port = Out_addon_output output_id }
        ; to_jack = FC.{ target = team_mod; port = In_group_dispatch_one }
        }
    ]
  in
  validate_and_layout_chain
    ~preset_slug_str:"chain-observation-delivery"
    ~title:"정기 관측 → 산출물 수집 → 담당 팀 전달"
    ~summary:
      "정기 일정이 울리면 Add-on이 최신 상태를 관측하고, 새 산출물이 커밋되면 \
       쉬고 있는 담당 팀원 1명에게 자동으로 전달하는 3단 연쇄 체인입니다."
    ~mounted:[ sched_mod; addon_mod; team_mod ]
    ~cables

let build_verification_deliberation_chain
    ~addon_run_id
    ~addon_installation_id
    ~action_id
    ~fusion_preset
    ~team_group
  =
  let* () = require_addon_segment ~field:"addon_run_id" addon_run_id in
  let* () =
    require_addon_segment ~field:"addon_installation_id" addon_installation_id
  in
  let* () = require_non_blank ~field:"action_id" action_id in
  let* fusion_slug = FC.validate_slug fusion_preset in
  let* team_slug = FC.validate_slug team_group in
  let tasks_mod = FC.Mod_tasks in
  let addon_mod =
    FC.Mod_addon
      { run_id = addon_run_id; installation_id = addon_installation_id }
  in
  let fusion_mod = FC.Mod_fusion fusion_slug in
  let team_mod = FC.Mod_group team_slug in
  let cables : BL.cable_edge list =
    [ BL.
        { id = "task-to-addon-act"
        ; from_jack = FC.{ owner = tasks_mod; port = Out_task_submitted }
        ; to_jack = FC.{ target = addon_mod; port = In_addon_act action_id }
        }
    ; BL.
        { id = "addon-act-to-fusion"
        ; from_jack =
            FC.{ owner = addon_mod; port = Out_addon_action_completed action_id }
        ; to_jack = FC.{ target = fusion_mod; port = In_fusion_deliberate }
        }
    ; BL.
        { id = "fusion-settled-to-team"
        ; from_jack = FC.{ owner = fusion_mod; port = Out_fusion_settled }
        ; to_jack = FC.{ target = team_mod; port = In_group_dispatch_one }
        }
    ]
  in
  validate_and_layout_chain
    ~preset_slug_str:"chain-verification-deliberation"
    ~title:"태스크 제출 → 자동 검증 실행 → 다중 모델 합의 → 담당 팀 전달"
    ~summary:
      "태스크가 제출되면 Add-on 자동 실행 결과를 근거 포인터로 넘겨 다중 모델 \
       합의(Fusion)를 수행하고, 확정된 결론을 담당 팀에 배정하는 4단 연쇄 \
       체인입니다."
    ~mounted:[ tasks_mod; addon_mod; fusion_mod; team_mod ]
    ~cables
