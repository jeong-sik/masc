module FC = Patchbay_first_class

let ( let* ) = Result.bind

(* 2: a receipt keeps the pointer to the act's subject ([subject_ref]). *)
let schema_version = 2
let request_id_prefix = "patchbay:"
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

let validate_ref_owner ~run_id ~installation_id =
  let* () = require_addon_segment ~field:"run_id" run_id in
  require_addon_segment ~field:"installation_id" installation_id

let sha256_hex data =
  data |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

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

(* --- 1. Pointer-only payload references --- *)

let validate_payload_ref (r : FC.payload_ref) =
  let* () = require_non_blank ~field:"payload_ref.id" r.id in
  require_non_blank ~field:"payload_ref.revision_digest" r.revision_digest

let payload_ref_to_yojson (r : FC.payload_ref) =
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
  Ok ({ kind; id; revision_digest } : FC.payload_ref)

let make_action_completed_ref ~run_id ~installation_id ~action_id ~revision_digest =
  let* () = validate_ref_owner ~run_id ~installation_id in
  let* () = require_non_blank ~field:"action_id" action_id in
  let* () = require_non_blank ~field:"revision_digest" revision_digest in
  Ok
    ({ kind = FC.Addon_output_ref
     ; id = Printf.sprintf "%s/%s:act:%s" run_id installation_id action_id
     ; revision_digest
     }
     : FC.payload_ref)

let make_observation_output_ref ~run_id ~installation_id ~output_id ~revision_digest =
  let* () = validate_ref_owner ~run_id ~installation_id in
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
     : FC.payload_ref)

(* --- 2. Colon-free receipt paths --- *)

let completed_event_prefix = "pb-addon-act-"

let completed_event_id ~request_id =
  Result.map (fun hex -> completed_event_prefix ^ hex) (hex_digest_of_request_id request_id)

let request_of_completed_event ~event_id =
  if not (String.starts_with ~prefix:completed_event_prefix event_id)
  then Error "the event does not identify an action completion"
  else
    let start = String.length completed_event_prefix in
    let hex = String.sub event_id start (String.length event_id - start) in
    let request_id = request_id_prefix ^ hex in
    Result.map (fun _ -> request_id) (hex_digest_of_request_id request_id)

let receipts_dir ~masc_dir =
  Filename.concat (Filename.concat masc_dir "patchbay") "addon-receipts"

let receipt_path ~masc_dir ~request_id =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* hex = hex_digest_of_request_id request_id in
  Ok (Filename.concat (receipts_dir ~masc_dir) (hex ^ ".json"))

(* --- 3. Exact Lane_addon_runtime wire builders & decoders --- *)

let resolve_live_instances ~run_id ~installation_id inspect_json =
  let* () = validate_ref_owner ~run_id ~installation_id in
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
  | Waiting_for_worker
  | Preparing_dispatch
  | Dispatched_to_worker
  | Settled_pending_emit of terminal_outcome
  | Emitted of terminal_outcome

let equal_chain_phase a b =
  match a, b with
  | Waiting_for_worker, Waiting_for_worker -> true
  | Preparing_dispatch, Preparing_dispatch -> true
  | Dispatched_to_worker, Dispatched_to_worker -> true
  | Settled_pending_emit o1, Settled_pending_emit o2 ->
    equal_terminal_outcome o1 o2
  | Emitted o1, Emitted o2 -> equal_terminal_outcome o1 o2
  | Waiting_for_worker, (Preparing_dispatch | Dispatched_to_worker | Settled_pending_emit _ | Emitted _)
  | (Preparing_dispatch | Dispatched_to_worker | Settled_pending_emit _ | Emitted _), Waiting_for_worker
  | ( Preparing_dispatch
    , (Dispatched_to_worker | Settled_pending_emit _ | Emitted _) )
  | ( Dispatched_to_worker
    , (Preparing_dispatch | Settled_pending_emit _ | Emitted _) )
  | ( Settled_pending_emit _
    , (Preparing_dispatch | Dispatched_to_worker | Emitted _) )
  | ( Emitted _
    , (Preparing_dispatch | Dispatched_to_worker | Settled_pending_emit _) )
    -> false

let chain_phase_to_yojson = function
  | Waiting_for_worker -> `Assoc [ ("state", `String "waiting_for_worker") ]
  | Preparing_dispatch -> `Assoc [ ("state", `String "preparing_dispatch") ]
  | Dispatched_to_worker -> `Assoc [ ("state", `String "dispatched_to_worker") ]
  | Settled_pending_emit outcome ->
    `Assoc
      [ ("state", `String "settled_pending_emit")
      ; ("outcome", terminal_outcome_to_yojson outcome)
      ]
  | Emitted outcome ->
    `Assoc
      [ ("state", `String "emitted")
      ; ("outcome", terminal_outcome_to_yojson outcome)
      ]

let chain_phase_of_yojson json =
  let context = "chain_receipt.phase" in
  let* fields = as_assoc ~context json in
  let* state = req_string ~context fields "state" in
  let bare phase =
    let* () = check_allowed_keys ~context ~allowed_keys:[ "state" ] fields in
    Ok phase
  in
  let with_outcome make =
    let* () =
      check_allowed_keys ~context ~allowed_keys:[ "state"; "outcome" ] fields
    in
    let* outcome_json = req_field ~context fields "outcome" in
    let* outcome = terminal_outcome_of_yojson outcome_json in
    Ok (make outcome)
  in
  match state with
  | "waiting_for_worker" -> bare Waiting_for_worker
  | "preparing_dispatch" -> bare Preparing_dispatch
  | "dispatched_to_worker" -> bare Dispatched_to_worker
  | "settled_pending_emit" ->
    with_outcome (fun outcome -> Settled_pending_emit outcome)
  | "emitted" -> with_outcome (fun outcome -> Emitted outcome)
  | other -> Error (Printf.sprintf "%s: unknown state %S" context other)

type chain_receipt =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; run_id : string
  ; installation_id : string
  ; instance_id : string
  ; action_id : string
  ; subject_key : string
  ; subject_ref : FC.payload_ref option
  ; subject_inputs : Patchbay_frozen_input.t list
  ; input_revision_digest : string
  ; input_causes : Patchbay_causes.causal_root list option
  ; phase : chain_phase
  }

(* The one place a receipt value is built from outside text: a dispatch
   request and a file read both pass through it. *)
let make_receipt
    ~request_id
    ~patch_id
    ~cable_id
    ~run_id
    ~installation_id
    ~instance_id
    ~action_id
    ~subject_key
    ~subject_ref
    ~subject_inputs
    ~input_revision_digest
    ~input_causes
    ~phase
  =
  let* _hex = hex_digest_of_request_id request_id in
  let* () = require_non_blank ~field:"patch_id" patch_id in
  let* () = require_non_blank ~field:"cable_id" cable_id in
  let* () = validate_ref_owner ~run_id ~installation_id in
  let* () = require_non_blank ~field:"instance_id" instance_id in
  let* () = require_non_blank ~field:"action_id" action_id in
  let* () = require_non_blank ~field:"subject_key" subject_key in
  let* () =
    match subject_ref with
    | None -> Ok ()
    | Some (pointer : FC.payload_ref) ->
      let* () = validate_payload_ref pointer in
      if String.equal pointer.id subject_key
      then Ok ()
      else
        Error
          (Printf.sprintf
             "subject_ref names %s, not the subject %s"
             pointer.id
             subject_key)
  in
  let* subject_inputs = Patchbay_frozen_input.merge subject_inputs in
  let* () =
    if List.for_all (fun input ->
        Option.fold ~none:false ~some:(Patchbay_frozen_input.matches_ref input) subject_ref)
        subject_inputs
    then Ok () else Error "an Add-on receipt contains evidence for another subject" in
  let* () =
    require_non_blank ~field:"input_revision_digest" input_revision_digest
  in
  let* input_causes = match input_causes with
    | None -> Ok None
    | Some (_ :: _ as roots) when List.for_all Patchbay_causes.valid_root roots ->
        Ok (Some (Patchbay_causes.merge_causal_roots roots))
    | Some _ -> Error "input_causes must contain valid original input occurrences" in
  Ok
    ({ request_id
     ; patch_id
     ; cable_id
     ; run_id
     ; installation_id
     ; instance_id
     ; action_id
     ; subject_key
     ; subject_ref
     ; subject_inputs
     ; input_revision_digest
     ; input_causes
     ; phase
     }
     : chain_receipt)

let equal_chain_receipt (a : chain_receipt) (b : chain_receipt) =
  String.equal a.request_id b.request_id
  && String.equal a.patch_id b.patch_id
  && String.equal a.cable_id b.cable_id
  && String.equal a.run_id b.run_id
  && String.equal a.installation_id b.installation_id
  && String.equal a.instance_id b.instance_id
  && String.equal a.action_id b.action_id
  && String.equal a.subject_key b.subject_key
  && Option.equal FC.equal_payload_ref a.subject_ref b.subject_ref
  && List.equal Patchbay_frozen_input.equal a.subject_inputs b.subject_inputs
  && String.equal a.input_revision_digest b.input_revision_digest
  && a.input_causes = b.input_causes
  && equal_chain_phase a.phase b.phase

let chain_receipt_to_yojson (r : chain_receipt) =
  `Assoc
    ([ ("schema_version", `Int schema_version)
    ; ("request_id", `String r.request_id)
    ; ("patch_id", `String r.patch_id)
    ; ("cable_id", `String r.cable_id)
    ; ("run_id", `String r.run_id)
    ; ("installation_id", `String r.installation_id)
    ; ("instance_id", `String r.instance_id)
    ; ("action_id", `String r.action_id)
    ; ("subject_key", `String r.subject_key)
    ; ( "subject_ref"
      , match r.subject_ref with
        | None -> `Null
        | Some pointer -> payload_ref_to_yojson pointer )
    ; ("input_revision_digest", `String r.input_revision_digest)
    ; ("phase", chain_phase_to_yojson r.phase)
    ] @ Option.fold ~none:[] ~some:(fun roots -> ["input_causes", Patchbay_causes.roots_to_yojson roots]) r.input_causes
      @ (match r.subject_inputs with
         | [] -> []
         | rows -> ["subject_inputs", `List (List.map Patchbay_frozen_input.to_yojson rows)]))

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
        ; "instance_id"
        ; "action_id"
        ; "subject_key"
        ; "subject_ref"
        ; "subject_inputs"
        ; "input_revision_digest"
        ; "input_causes"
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
  let* patch_id = req_string ~context fields "patch_id" in
  let* cable_id = req_string ~context fields "cable_id" in
  let* run_id = req_string ~context fields "run_id" in
  let* installation_id = req_string ~context fields "installation_id" in
  let* instance_id = req_string ~context fields "instance_id" in
  let* action_id = req_string ~context fields "action_id" in
  let* subject_key = req_string ~context fields "subject_key" in
  let* subject_ref =
    let* json = req_field ~context fields "subject_ref" in
    match json with
    | `Null -> Ok None
    | `Assoc _ as pointer -> Result.map Option.some (payload_ref_of_yojson pointer)
    | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (Printf.sprintf "%s.subject_ref must be null or a payload ref" context)
  in
  let* subject_inputs = match List.assoc_opt "subject_inputs" fields with
    | None -> Ok []
    | Some (`List (_ :: _ as rows)) ->
        List.fold_left (fun prior json ->
            let* inputs = prior in
            let* input = Patchbay_frozen_input.of_yojson json in
            Ok (input :: inputs)) (Ok []) rows
    | Some _ -> Error "subject_inputs must contain the original private evidence" in
  let* input_revision_digest =
    req_string ~context fields "input_revision_digest"
  in
  let* input_causes = match List.assoc_opt "input_causes" fields with
    | None -> Ok None
    | Some json -> Result.map Option.some (Patchbay_causes.roots_of_yojson json) in
  let* phase_json = req_field ~context fields "phase" in
  let* phase = chain_phase_of_yojson phase_json in
  Result.map_error
    (Printf.sprintf "%s: %s" context)
    (make_receipt
       ~request_id
       ~patch_id
       ~cable_id
       ~run_id
       ~installation_id
       ~instance_id
       ~action_id
       ~subject_key
       ~subject_ref
       ~subject_inputs
       ~input_revision_digest
       ~input_causes
       ~phase)

let build_act_request ~(receipt : chain_receipt) ~source_event_id ~refs =
  let* () = require_non_blank ~field:"source_event_id" source_event_id in
  let rec encode_refs acc = function
    | [] -> Ok (List.rev acc)
    | (r : FC.payload_ref) :: rest ->
      let* () = validate_payload_ref r in
      encode_refs (payload_ref_to_yojson r :: acc) rest
  in
  let* encoded_refs = encode_refs [] refs in
  let action_obj =
    `Assoc
      [ ("action_id", `String receipt.action_id)
      ; ("refs", `List encoded_refs)
      ; ("subject_key", `String receipt.subject_key)
      ; ("source_event_id", `String source_event_id)
      ; ("patch_id", `String receipt.patch_id)
      ; ("cable_id", `String receipt.cable_id)
      ]
  in
  Ok
    (`Assoc
       [ ("instance_id", `String receipt.instance_id)
       ; ("expected_incarnation", `String receipt.instance_id)
       ; ("request_id", `String receipt.request_id)
       ; ("action", action_obj)
       ])

let build_action_status_request ~(receipt : chain_receipt) : Yojson.Safe.t =
  `Assoc
    [ ("instance_id", `String receipt.instance_id)
    ; ("request_id", `String receipt.request_id)
    ]

let write_receipt_atomic ~masc_dir (r : chain_receipt) =
  let* path = receipt_path ~masc_dir ~request_id:r.request_id in
  Fs_compat.mkdir_p (receipts_dir ~masc_dir);
  let payload = Yojson.Safe.to_string (chain_receipt_to_yojson r) ^ "\n" in
  Result.map_error
    (Printf.sprintf "failed to persist addon chain receipt %s: %s" r.request_id)
    (Fs_compat.save_file_atomic_strict path payload)

let read_receipt ~masc_dir ~request_id =
  let* path = receipt_path ~masc_dir ~request_id in
  (* [load_file_opt] answers [None] for a missing file and raises [Sys_error]
     for every other open failure, such as a permission refusal. *)
  let* raw_opt =
    try Ok (Fs_compat.load_file_opt path) with
    | Sys_error msg ->
      Error
        (Printf.sprintf
           "failed to read addon chain receipt %s: %s"
           request_id
           msg)
  in
  match raw_opt with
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

(* What one request_id names, apart from the worker it was first sent to. *)
let matches_dispatch (r : chain_receipt) ~request_id ~patch_id ~cable_id
    ~run_id ~installation_id ~action_id ~subject_key ~subject_ref ~input_revision_digest =
  String.equal r.request_id request_id
  && String.equal r.patch_id patch_id
  && String.equal r.cable_id cable_id
  && String.equal r.run_id run_id
  && String.equal r.installation_id installation_id
  && String.equal r.action_id action_id
  && String.equal r.subject_key subject_key
  && Option.equal FC.equal_payload_ref r.subject_ref subject_ref
  && String.equal r.input_revision_digest input_revision_digest

let acquire_dispatch
    ~masc_dir
    ~request_id
    ~patch_id
    ~cable_id
    ~run_id
    ~installation_id
    ~instance_id
    ~action_id
    ~subject_key
    ~subject_ref
    ~subject_inputs
    ~input_revision_digest
    ~input_causes
  =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* (proposed : chain_receipt) =
    make_receipt
      ~request_id
      ~patch_id
      ~cable_id
      ~run_id
      ~installation_id
      ~instance_id
      ~action_id
      ~subject_key
      ~subject_ref
      ~subject_inputs
      ~input_revision_digest
      ~input_causes:(Some input_causes)
      ~phase:Preparing_dispatch
  in
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    let* () = write_receipt_atomic ~masc_dir proposed in
    Ok (Admit_prepare proposed)
  | Some (existing : chain_receipt) ->
    if not (matches_dispatch existing ~request_id ~patch_id ~cable_id
              ~run_id ~installation_id ~action_id ~subject_key ~subject_ref ~input_revision_digest)
    then
      Error
        (Printf.sprintf
           "addon chain receipt identity mismatch for %s"
           request_id)
    else
      (* A later occurrence cannot change the original request's causes.
         The worker stays fixed unless Lane proved it took no custody. *)
      (match existing.phase with
       | Waiting_for_worker ->
         (* Lane rejected the previous selection before custody. The
            engine has revalidated the original executor and input. *)
         let next = {existing with instance_id; phase=Preparing_dispatch} in
         let* () = write_receipt_atomic ~masc_dir next in
         Ok (Admit_prepare next)
       | Preparing_dispatch | Dispatched_to_worker ->
         Ok (Already_in_flight existing)
       | Settled_pending_emit _ -> Ok (Pending_terminal_settlement existing)
       | Emitted _ -> Ok (Skip_already_emitted existing))

let require_existing_receipt ~masc_dir ~request_id =
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | Some r -> Ok r
  | None ->
    Error (Printf.sprintf "addon chain receipt %s not found" request_id)

let require_recorded_instance (r : chain_receipt) ~instance_id =
  if String.equal r.instance_id instance_id
  then Ok ()
  else
    Error
      (Printf.sprintf
         "addon chain receipt %s is fixed to instance %S (got %S)"
         r.request_id
         r.instance_id
         instance_id)

let defer_before_admission ~masc_dir ~request_id ~instance_id =
  let* existing = require_existing_receipt ~masc_dir ~request_id in
  let* () = require_recorded_instance existing ~instance_id in
  match existing.phase with
  | Preparing_dispatch -> write_receipt_atomic ~masc_dir {existing with phase=Waiting_for_worker}
  | Waiting_for_worker -> Ok ()
  | Dispatched_to_worker | Settled_pending_emit _ | Emitted _ ->
      Error "a Lane action that reached its worker cannot return to selection"

let mark_dispatched_to_worker ~masc_dir ~request_id ~instance_id =
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  let* () = require_recorded_instance existing ~instance_id in
  match existing.phase with
  | Preparing_dispatch ->
    let (updated : chain_receipt) =
      { existing with phase = Dispatched_to_worker }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  | Dispatched_to_worker -> Ok existing
  | Waiting_for_worker -> Error "cannot mark an unadmitted action dispatched"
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
  let refused () =
    Error
      (Printf.sprintf
         "cannot abort_before_worker for addon chain receipt %s in current phase"
         request_id)
  in
  match existing.phase with
  | Preparing_dispatch ->
    let (updated : chain_receipt) =
      { existing with phase = Settled_pending_emit outcome }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  | Settled_pending_emit previous ->
    if equal_terminal_outcome previous outcome then Ok existing else refused ()
  | Waiting_for_worker | Dispatched_to_worker | Emitted _ -> refused ()

type settlement_result =
  | Still_in_progress of chain_receipt
  | Settled_ready of chain_receipt

let format_abort_reason ~tag = function
  | None -> tag
  | Some detail -> tag ^ ":" ^ detail

let terminal_outcome_of_worker_state = function
  | Worker_queued | Worker_running -> None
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

let settle_from_worker_state ~masc_dir ~request_id ~instance_id ~worker_state =
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  let* () = require_recorded_instance existing ~instance_id in
  let write phase =
    let (updated : chain_receipt) = { existing with phase } in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  in
  match existing.phase, terminal_outcome_of_worker_state worker_state with
  | Waiting_for_worker, (None | Some _) -> Error "an unadmitted action has no worker result"
  | Preparing_dispatch, None ->
    let* updated = write Dispatched_to_worker in
    Ok (Still_in_progress updated)
  | Dispatched_to_worker, None -> Ok (Still_in_progress existing)
  | (Preparing_dispatch | Dispatched_to_worker), Some outcome ->
    let* updated = write (Settled_pending_emit outcome) in
    Ok (Settled_ready updated)
  | Settled_pending_emit previous, Some outcome ->
    if equal_terminal_outcome previous outcome
    then Ok (Settled_ready existing)
    else
      Error
        (Printf.sprintf
           "conflicting terminal settlement for addon chain receipt %s"
           request_id)
  | Settled_pending_emit _, None ->
    Error
      (Printf.sprintf
         "conflicting terminal settlement for addon chain receipt %s"
         request_id)
  | Emitted _, (Some _ | None) ->
    Error
      (Printf.sprintf "addon chain receipt %s already emitted" request_id)

let mark_emitted ~masc_dir ~request_id =
  let* (existing : chain_receipt) =
    require_existing_receipt ~masc_dir ~request_id
  in
  match existing.phase with
  | Waiting_for_worker | Preparing_dispatch | Dispatched_to_worker ->
    Error
      (Printf.sprintf
         "cannot mark addon chain receipt %s emitted before worker settles"
         request_id)
  | Settled_pending_emit outcome ->
    let (updated : chain_receipt) =
      { existing with phase = Emitted outcome }
    in
    let* () = write_receipt_atomic ~masc_dir updated in
    Ok updated
  | Emitted _ -> Ok existing

type recovery_action =
  | Reconcile_preparing of chain_receipt
  | Poll_worker_status of chain_receipt
  | Reemit_action_completed of
      { receipt : chain_receipt
      ; out_jack : FC.out_jack
      ; output_ref : FC.payload_ref
      }
  | Finalize_aborted of chain_receipt
  | Unreadable_receipt of
      { file : string
      ; reason : string
      }

let is_receipt_json_file name =
  (not (String.starts_with ~prefix:"." name))
  && Filename.check_suffix name ".json"
  && not (Filename.check_suffix name ".tmp.json")

let owed_step (receipt : chain_receipt) =
  match receipt.phase with
  | Waiting_for_worker | Emitted _ -> Ok None
  | Preparing_dispatch -> Ok (Some (Reconcile_preparing receipt))
  | Dispatched_to_worker -> Ok (Some (Poll_worker_status receipt))
  | Settled_pending_emit (Action_confirmed { result_revision_digest }) ->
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
  | Settled_pending_emit (Action_aborted _) ->
    Ok (Some (Finalize_aborted receipt))

let request_of_receipt_file file =
  if not (is_receipt_json_file file) then Error "expected an Add-on receipt filename"
  else
    let request_id = request_id_prefix ^ Filename.chop_suffix file ".json" in
    Result.map (fun _ -> request_id) (hex_digest_of_request_id request_id)

let recover_file ~masc_dir file =
  let* request_id = request_of_receipt_file file in
  let* receipt = require_existing_receipt ~masc_dir ~request_id in
  owed_step receipt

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
    (* One receipt that cannot be read is reported and the rest are still
       recovered. *)
    Ok
      (List.filter_map
         (fun file ->
            match recover_file ~masc_dir file with
            | Ok action_opt -> action_opt
            | Error reason -> Some (Unreadable_receipt { file; reason }))
         json_files)
