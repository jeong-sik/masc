let ( let* ) = Result.bind

let schema_version = 1
let request_id_prefix = "patchbay-fusion:"
let request_id_hex_len = 64

let is_lower_hex c =
  (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')

let hex_digest_of_request_id request_id =
  let prefix_len = String.length request_id_prefix in
  let expected_len = prefix_len + request_id_hex_len in
  if not (String.starts_with ~prefix:request_id_prefix request_id)
  then
    Error
      (Printf.sprintf
         "invalid patchbay fusion request_id %S: must start with %S"
         request_id
         request_id_prefix)
  else if String.length request_id <> expected_len
  then
    Error
      (Printf.sprintf
         "invalid patchbay fusion request_id %S: expected %d chars, got %d"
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
             "invalid patchbay fusion request_id %S: non-lowercase-hex char %C \
              at index %d"
             request_id
             request_id.[i]
             i)
    in
    check prefix_len

let is_blank s = String.length (String.trim s) = 0

let require_non_blank ~field s =
  if is_blank s
  then Error (Printf.sprintf "%s must not be empty or whitespace-only" field)
  else Ok ()

let len_prefixed parts =
  let buf = Buffer.create 64 in
  List.iter
    (fun part -> Printf.bprintf buf "%d:%s" (String.length part) part)
    parts;
  Buffer.contents buf

let revision_for_wiring ~graph revision =
  match graph with
  | None -> revision
  | Some wiring ->
      let bytes = Yojson.Safe.to_string (Fusion_seat_graph.to_yojson wiring) in
      Fusion_evidence_store.sha256_hex (len_prefixed ["fusion_seat_graph"; revision; bytes])

let terminal_event_id request_id = request_id ^ ":terminal"

let make_request_id
    ~patch_id
    ~cable_id
    ~preset_slug
    ~subject_key
    ~input_revision_digest
  =
  let* () = require_non_blank ~field:"patch_id" patch_id in
  let* () = require_non_blank ~field:"cable_id" cable_id in
  let* () = require_non_blank ~field:"preset_slug" preset_slug in
  let* () = require_non_blank ~field:"subject_key" subject_key in
  let* () =
    require_non_blank ~field:"input_revision_digest" input_revision_digest
  in
  let framed =
    len_prefixed
      [ patch_id; cable_id; preset_slug; subject_key; input_revision_digest ]
  in
  Ok (request_id_prefix ^ Fusion_evidence_store.sha256_hex framed)

type patchbay_fusion_invocation =
  { run_id : string
  ; target : Fusion_evidence_store.fusion_delivery_target
  ; preset : string
  ; prompt : string
  ; web_tools : bool
  ; roster : Fusion_types.roster
  ; depth : Fusion_types.Fusion_depth.t
  ; trigger : Fusion_types.fusion_trigger
  }

let build_invocation ~request_id ~patch_id ~cable_id ~preset_slug ~prompt =
  let* _hex = hex_digest_of_request_id request_id in
  let* () = require_non_blank ~field:"patch_id" patch_id in
  let* () = require_non_blank ~field:"cable_id" cable_id in
  let* () = require_non_blank ~field:"preset_slug" preset_slug in
  let* () = require_non_blank ~field:"prompt" prompt in
  Ok
    { run_id = request_id
    ; target = Fusion_evidence_store.Patchbay_signal_target { patch_id; cable_id }
    ; preset = preset_slug
    ; prompt
    ; web_tools = false
    ; roster = Fusion_types.preset_roster
    ; depth = Fusion_types.Fusion_depth.Top
    ; trigger = Fusion_types.Operator_requested
    }

let with_configured_preset (invocation : patchbay_fusion_invocation) selected =
  {invocation with preset=(Fusion_policy.Validated_preset.preset selected).name}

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

type emit_port =
  | Emit_settled
  | Emit_degraded

let equal_emit_port a b =
  match a, b with
  | Emit_settled, Emit_settled -> true
  | Emit_degraded, Emit_degraded -> true
  | Emit_settled, Emit_degraded | Emit_degraded, Emit_settled -> false

let emit_port_to_string = function
  | Emit_settled -> "settled"
  | Emit_degraded -> "degraded"

let emit_port_of_string = function
  | "settled" -> Ok Emit_settled
  | "degraded" -> Ok Emit_degraded
  | other -> Error (Printf.sprintf "unknown emit_port %S" other)

let port_of_terminal_body = function
  | Fusion_evidence_store.Settled_evidence _ -> Emit_settled
  | Fusion_evidence_store.Degraded_terminal _ -> Emit_degraded

let equal_input a b =
  Patchbay_engine.envelope_to_yojson a = Patchbay_engine.envelope_to_yojson b

type receipt_phase =
  | Queued of { event:Patchbay_signal.trigger_envelope; inputs:Patchbay_frozen_input.t list }
  | Dispatched
  | Terminal_pending_emit of
      { port : emit_port
      ; evidence_revision_digest : string
      }
  | Emitted of
      { port : emit_port
      ; evidence_revision_digest : string
      }

let equal_receipt_phase a b =
  match a, b with
  | Queued a, Queued b -> equal_input a.event b.event && List.equal Patchbay_frozen_input.equal a.inputs b.inputs
  | Queued _, (Dispatched | Emitted _ | Terminal_pending_emit _)
  | (Dispatched | Emitted _ | Terminal_pending_emit _), Queued _ -> false
  | Dispatched, Dispatched -> true
  | ( Terminal_pending_emit { port = p1; evidence_revision_digest = d1 }
    , Terminal_pending_emit { port = p2; evidence_revision_digest = d2 } ) ->
    equal_emit_port p1 p2 && String.equal d1 d2
  | ( Emitted { port = p1; evidence_revision_digest = d1 }
    , Emitted { port = p2; evidence_revision_digest = d2 } ) ->
    equal_emit_port p1 p2 && String.equal d1 d2
  | Dispatched, (Terminal_pending_emit _ | Emitted _)
  | Terminal_pending_emit _, (Dispatched | Emitted _)
  | Emitted _, (Dispatched | Terminal_pending_emit _) -> false

let receipt_phase_to_yojson = function
  | Queued {event;inputs} ->
      `Assoc ["state", `String "queued"; "event", Patchbay_engine.envelope_to_yojson event;
              "goal_inputs",`List (List.map Patchbay_frozen_input.to_yojson inputs)]
  | Dispatched -> `Assoc [ ("state", `String "dispatched") ]
  | Terminal_pending_emit { port; evidence_revision_digest } ->
    `Assoc
      [ ("state", `String "terminal_pending_emit")
      ; ("port", `String (emit_port_to_string port))
      ; ("evidence_revision_digest", `String evidence_revision_digest)
      ]
  | Emitted { port; evidence_revision_digest } ->
    `Assoc
      [ ("state", `String "emitted")
      ; ("port", `String (emit_port_to_string port))
      ; ("evidence_revision_digest", `String evidence_revision_digest)
      ]

let decode_inputs rows =
  let* inputs = List.fold_left (fun result raw ->
    let* inputs = result in
    let* input = Patchbay_frozen_input.of_yojson raw in
    Ok (input :: inputs)) (Ok []) rows in
  Patchbay_frozen_input.merge inputs

let receipt_phase_of_yojson json =
  let context = "receipt.phase" in
  let* fields = as_assoc ~context json in
  let* state = req_string ~context fields "state" in
  match state with
  | "queued" ->
      let* () = check_allowed_keys ~context ~allowed_keys:["state"; "event"; "goal_inputs"] fields in
      let* json = req_field ~context fields "event" in
      let* event = Patchbay_engine.envelope_of_yojson ~ctx:"queued Fusion input" json in
      let* rows = req_list ~context fields "goal_inputs" in
      let* inputs = decode_inputs rows in
      if List.for_all (Patchbay_engine.input_matches_event event) inputs
      then Ok (Queued {event;inputs}) else Error "queued Fusion input does not match its references"
  | "dispatched" ->
    let* () = check_allowed_keys ~context ~allowed_keys:[ "state" ] fields in
    Ok Dispatched
  | "terminal_pending_emit" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:[ "state"; "port"; "evidence_revision_digest" ]
        fields
    in
    let* port_s = req_string ~context fields "port" in
    let* port = emit_port_of_string port_s in
    let* evidence_revision_digest =
      req_non_blank_string ~context fields "evidence_revision_digest"
    in
    Ok (Terminal_pending_emit { port; evidence_revision_digest })
  | "emitted" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:[ "state"; "port"; "evidence_revision_digest" ]
        fields
    in
    let* port_s = req_string ~context fields "port" in
    let* port = emit_port_of_string port_s in
    let* evidence_revision_digest =
      req_non_blank_string ~context fields "evidence_revision_digest"
    in
    Ok (Emitted { port; evidence_revision_digest })
  | other -> Error (Printf.sprintf "%s: unknown state %S" context other)

type receipt =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; preset_slug : string
  ; subject_key : string
  ; input_revision_digest : string
  ; graph : Fusion_seat_graph.t option
  ; source_event : Patchbay_signal.trigger_envelope option
  ; subject_inputs : Patchbay_frozen_input.t list
  ; phase : receipt_phase
  }

let equal_receipt (a : receipt) (b : receipt) =
  String.equal a.request_id b.request_id
  && String.equal a.patch_id b.patch_id
  && String.equal a.cable_id b.cable_id
  && String.equal a.preset_slug b.preset_slug
  && String.equal a.subject_key b.subject_key
  && String.equal a.input_revision_digest b.input_revision_digest
  && a.graph = b.graph
  && Option.equal equal_input a.source_event b.source_event
  && List.equal Patchbay_frozen_input.equal a.subject_inputs b.subject_inputs
  && equal_receipt_phase a.phase b.phase

let receipt_to_yojson (r : receipt) =
  `Assoc
    ([ ("schema_version", `Int schema_version)
    ; ("request_id", `String r.request_id)
    ; ("patch_id", `String r.patch_id)
    ; ("cable_id", `String r.cable_id)
    ; ("preset_slug", `String r.preset_slug)
    ; ("subject_key", `String r.subject_key)
    ; ("input_revision_digest", `String r.input_revision_digest)
    ; ("phase", receipt_phase_to_yojson r.phase)
    ] @ Option.fold ~none:[] ~some:(fun graph ->
      ["graph", Fusion_seat_graph.to_yojson graph]) r.graph
      @ Option.fold ~none:[] ~some:(fun event ->
        ["source_event", Patchbay_engine.envelope_to_yojson event]) r.source_event
      @ (match r.subject_inputs with
         | [] -> []
         | inputs -> ["subject_inputs", `List (List.map Patchbay_frozen_input.to_yojson inputs)]))

let receipt_of_yojson json =
  let context = "fusion_receipt" in
  let* fields =
    decode_closed_object
      ~context
      ~allowed_keys:
        [ "schema_version"
        ; "request_id"
        ; "patch_id"
        ; "cable_id"
        ; "preset_slug"
        ; "subject_key"
        ; "input_revision_digest"
        ; "graph"
        ; "source_event"
        ; "subject_inputs"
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
  let* preset_slug = req_non_blank_string ~context fields "preset_slug" in
  let* subject_key = req_non_blank_string ~context fields "subject_key" in
  let* input_revision_digest =
    req_non_blank_string ~context fields "input_revision_digest"
  in
  let* expected_request_id =
    make_request_id
      ~patch_id
      ~cable_id
      ~preset_slug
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
  let* graph = match List.assoc_opt "graph" fields with
    | None -> Ok None
    | Some raw -> Result.map Option.some (Fusion_seat_graph.of_yojson raw) in
  let* phase_json = req_field ~context fields "phase" in
  let* phase = receipt_phase_of_yojson phase_json in
  let* source_event = match List.assoc_opt "source_event" fields with
    | None -> Ok (match phase with Queued {event;_} -> Some event
      | Dispatched | Terminal_pending_emit _ | Emitted _ -> None)
    | Some json -> Result.map Option.some (Patchbay_engine.envelope_of_yojson ~ctx:"Fusion source" json) in
  let* () = match graph, source_event with
    | None, _ -> Ok ()
    | Some _, None -> Error "Fusion seat wiring has no retained source"
    | Some _, Some event ->
        let expected = revision_for_wiring ~graph (Patchbay_signal.envelope_revision_digest event) in
        if String.equal expected input_revision_digest then Ok ()
        else Error "Fusion receipt wiring changed at the retained source revision" in
  let* () = match source_event with
    | Some event when not (String.equal event.subject_key subject_key) -> Error "Fusion source has another subject"
    | Some _ | None -> Ok () in
  let* () = match phase with
    | Queued {event;_} when event.subject_key = subject_key && Option.exists (equal_input event) source_event -> Ok ()
    | Queued _ -> Error "queued Fusion envelope disagrees with its receipt"
    | Dispatched | Terminal_pending_emit _ | Emitted _ -> Ok () in
  let* subject_inputs = match List.assoc_opt "subject_inputs" fields with
    | None -> Ok []
    | Some (`List (_ :: _ as raw)) ->
        (match phase, source_event with
         | (Dispatched | Terminal_pending_emit _), Some event ->
             let* inputs = decode_inputs raw in
             if List.for_all (Patchbay_engine.input_matches_subject event) inputs then Ok inputs
             else Error "Fusion terminal inputs disagree with the original subject"
         | (Queued _ | Emitted _), _ | (Dispatched | Terminal_pending_emit _), None ->
             Error "Fusion subject inputs require a live dispatched source")
    | Some _ -> Error "expected a nonempty list of Fusion subject inputs" in
  Ok
    ({ request_id
     ; patch_id
     ; cable_id
     ; preset_slug
     ; subject_key
     ; input_revision_digest
     ; graph
     ; source_event
     ; subject_inputs
     ; phase
     }
     : receipt)

let receipts_dir ~masc_dir =
  Filename.concat (Filename.concat masc_dir "patchbay") "fusion-receipts"

let receipt_path ~masc_dir ~request_id =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* hex = hex_digest_of_request_id request_id in
  Ok (Filename.concat (receipts_dir ~masc_dir) (hex ^ ".json"))

let write_receipt_atomic ~masc_dir (receipt : receipt) =
  let* path = receipt_path ~masc_dir ~request_id:receipt.request_id in
  Fs_compat.mkdir_p (receipts_dir ~masc_dir);
  let payload = Yojson.Safe.to_string (receipt_to_yojson receipt) ^ "\n" in
  Result.map_error
    (Printf.sprintf
       "failed to persist fusion receipt %s: %s"
       receipt.request_id)
    (Fs_compat.save_file_atomic_strict path payload)

let read_receipt ~masc_dir ~request_id =
  let* path = receipt_path ~masc_dir ~request_id in
  let* raw = try Ok (Fs_compat.load_file_opt path) with
    | Sys_error detail -> Error detail
    | Unix.Unix_error (err, fn, arg) -> Error (fn ^ " " ^ arg ^ ": " ^ Unix.error_message err) in
  match raw with
  | None -> Ok None
  | Some raw ->
    let* json =
      try Ok (Yojson.Safe.from_string raw) with
      | Yojson.Json_error msg ->
        Error
          (Printf.sprintf
             "corrupt fusion receipt JSON for %s: %s"
             request_id
             msg)
    in
    let* r = receipt_of_yojson json in
    if not (String.equal r.request_id request_id)
    then
      Error
        (Printf.sprintf
           "fusion receipt request_id mismatch: path %S contains %S"
           request_id
           r.request_id)
    else Ok (Some r)

let verify_receipt_evidence ~masc_dir ~(receipt : receipt) ~port ~expected_digest =
  let* stored =
    Fusion_evidence_store.read_terminal
      ~masc_dir
      ~run_id:receipt.request_id
      ~expected_digest
      ()
  in
  let actual_port = port_of_terminal_body stored.record.body in
  if not (equal_emit_port actual_port port)
  then
    Error
      (Printf.sprintf
         "fusion receipt %s port mismatch: receipt=%s evidence=%s"
         receipt.request_id
         (emit_port_to_string port)
         (emit_port_to_string actual_port))
  else if not (String.equal stored.record.preset receipt.preset_slug)
  then
    Error
      (Printf.sprintf
         "fusion receipt %s preset mismatch: receipt=%S evidence=%S"
         receipt.request_id
         receipt.preset_slug
         stored.record.preset)
  else
    let expected_target =
      Fusion_evidence_store.Patchbay_signal_target
        { patch_id = receipt.patch_id; cable_id = receipt.cable_id }
    in
    if not
         (Fusion_evidence_store.equal_fusion_delivery_target
            stored.record.target
            expected_target)
    then
      Error
        (Printf.sprintf
           "fusion receipt %s target mismatch against stored evidence"
           receipt.request_id)
    else Ok stored

type dispatch_admission =
  | Admit_new_dispatch of receipt
  | Skip_already_emitted of receipt
  | Needs_signal_reemit of
      { receipt : receipt
      ; port : emit_port
      ; evidence_revision_digest : string
      }
  | Interrupted_during_prior_run of receipt

let execution_lock_path ~masc_dir ~request_id =
  let* path = receipt_path ~masc_dir ~request_id in
  let* () = try Fs_compat.mkdir_p (Filename.dirname path); Ok () with
    | Sys_error detail -> Error detail
    | Unix.Unix_error (err, fn, arg) -> Error (fn ^ " " ^ arg ^ ": " ^ Unix.error_message err) in
  Ok (path ^ ".execution")

let with_run_claim ~masc_dir ~request_id f =
  let* lock_path = execution_lock_path ~masc_dir ~request_id in
  match File_lock_eio.try_with_liveness_lock ~lock_path f with
  | Error err -> Error (File_lock_eio.durable_lock_error_to_string err)
  | Ok Held_elsewhere -> Ok None
  | Ok (Claimed result) -> Result.map Option.some result

let enqueue_for_graph ~graph ~masc_dir ~patch_id ~cable_id ~preset_slug ~subject_key ~input_revision_digest
    ~inputs ~(event : Patchbay_signal.trigger_envelope) =
  let* () =
    if event.subject_key = subject_key then Ok () else Error "queued Fusion input has a different subject" in
  let* () = match graph with
    | None -> Ok ()
    | Some _ ->
        let expected = revision_for_wiring ~graph (Patchbay_signal.envelope_revision_digest event) in
        if String.equal expected input_revision_digest then Ok ()
        else Error "the saved Fusion wiring does not match its source revision" in
  let* inputs = Patchbay_frozen_input.merge inputs in
  let* () = if List.for_all (Patchbay_engine.input_matches_event event) inputs
    then Ok () else Error "Fusion input does not match the offered references" in
  let* request_id = make_request_id ~patch_id ~cable_id ~preset_slug ~subject_key ~input_revision_digest in
  with_run_claim ~masc_dir ~request_id (fun () ->
    let* current = read_receipt ~masc_dir ~request_id in
    match current with
    | Some r when r.graph = graph && r.patch_id = patch_id && r.cable_id = cable_id && r.preset_slug = preset_slug
                  && r.subject_key = subject_key && r.input_revision_digest = input_revision_digest ->
        (match r.phase with
         | Queued previous when String.equal previous.event.event_id event.event_id ->
             if not (equal_input previous.event event) then Error "a queued Fusion occurrence changed"
             else
               let* combined = Patchbay_frozen_input.merge (previous.inputs @ inputs) in
               if List.equal Patchbay_frozen_input.equal combined previous.inputs then Ok r
               else
                 let updated = {r with phase=Queued {event;inputs=combined}} in
                 let* () = write_receipt_atomic ~masc_dir updated in Ok updated
         | Queued _ | Dispatched -> Ok r
         | Terminal_pending_emit {port; evidence_revision_digest} | Emitted {port; evidence_revision_digest} ->
             let* _ = verify_receipt_evidence ~masc_dir ~receipt:r ~port ~expected_digest:evidence_revision_digest in Ok r)
    | Some _ -> Error ("Fusion request identity is occupied: " ^ request_id)
    | None ->
        let r = {request_id; patch_id; cable_id; preset_slug; subject_key; input_revision_digest; graph;
                 source_event=Some event; subject_inputs=[]; phase=Queued {event;inputs}} in
        let* () = write_receipt_atomic ~masc_dir r in Ok r)

let enqueue = enqueue_for_graph ~graph:None

let acquire_dispatch
    ~masc_dir
    ~patch_id
    ~cable_id
    ~preset_slug
    ~subject_key
    ~input_revision_digest
  =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* request_id =
    make_request_id
      ~patch_id
      ~cable_id
      ~preset_slug
      ~subject_key
      ~input_revision_digest
  in
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    let (receipt : receipt) =
      { request_id
      ; patch_id
      ; cable_id
      ; preset_slug
      ; subject_key
      ; input_revision_digest
      ; graph = None
      ; source_event = None
      ; subject_inputs = []
      ; phase = Dispatched
      }
    in
    let* () = write_receipt_atomic ~masc_dir receipt in
    Ok (Admit_new_dispatch receipt)
  | Some existing ->
    let identity_matches =
      String.equal existing.patch_id patch_id
      && String.equal existing.cable_id cable_id
      && String.equal existing.preset_slug preset_slug
      && String.equal existing.subject_key subject_key
      && String.equal existing.input_revision_digest input_revision_digest
    in
    if not identity_matches
    then
      Error
        (Printf.sprintf
           "fusion receipt identity mismatch for request_id %s"
           request_id)
    else
      (match existing.phase with
       | Queued {event; inputs} ->
           let subject_inputs = List.filter (Patchbay_engine.input_matches_subject event) inputs in
           let receipt = {existing with subject_inputs; phase = Dispatched} in
           let* () = write_receipt_atomic ~masc_dir receipt in
           Ok (Admit_new_dispatch receipt)
       | Emitted _ -> Ok (Skip_already_emitted existing)
       | Terminal_pending_emit { port; evidence_revision_digest } ->
         Ok
           (Needs_signal_reemit
              { receipt = existing; port; evidence_revision_digest })
       | Dispatched -> Ok (Interrupted_during_prior_run existing))

let record_terminal ~masc_dir ~request_id ~port ~body =
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    Error
      (Printf.sprintf
         "fusion receipt %s not found; acquire_dispatch must run first"
         request_id)
  | Some existing ->
    let record : Fusion_evidence_store.terminal_record =
      { run_id = existing.request_id
      ; preset = existing.preset_slug
      ; target =
          Fusion_evidence_store.Patchbay_signal_target
            { patch_id = existing.patch_id; cable_id = existing.cable_id }
      ; body
      }
    in
    (match existing.phase with
     | Queued _ -> Error ("Fusion request has not begun: " ^ request_id)
     | Emitted _ ->
       Error
         (Printf.sprintf
            "fusion receipt %s already emitted; refusing terminal overwrite"
            request_id)
     | Dispatched ->
       let* stored = Fusion_evidence_store.write_terminal ~masc_dir record in
       let (updated : receipt) =
         { existing with
           phase =
             Terminal_pending_emit
               { port; evidence_revision_digest = stored.revision_digest }
         }
       in
       let* () = write_receipt_atomic ~masc_dir updated in
       Ok (updated, stored)
     | Terminal_pending_emit
         { port = prev_port; evidence_revision_digest = prev_digest } ->
       let* stored = Fusion_evidence_store.write_terminal ~masc_dir record in
       if equal_emit_port prev_port port
          && String.equal prev_digest stored.revision_digest
       then Ok (existing, stored)
       else
         Error
           (Printf.sprintf
              "conflicting terminal_pending_emit transition for fusion receipt \
               %s"
              request_id))

let record_settled ~masc_dir ~request_id ~evidence =
  record_terminal
    ~masc_dir
    ~request_id
    ~port:Emit_settled
    ~body:(Fusion_evidence_store.Settled_evidence evidence)

let record_degraded ~masc_dir ~request_id ~reason =
  record_terminal
    ~masc_dir
    ~request_id
    ~port:Emit_degraded
    ~body:(Fusion_evidence_store.Degraded_terminal reason)

let mark_emitted ~masc_dir ~request_id =
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    Error (Printf.sprintf "fusion receipt %s not found" request_id)
  | Some existing ->
    (match existing.phase with
     | Queued _ | Dispatched ->
       Error
         (Printf.sprintf
            "cannot mark dispatched fusion receipt %s emitted before terminal \
             evidence is recorded"
            request_id)
     | Terminal_pending_emit { port; evidence_revision_digest } ->
       let* _stored =
         verify_receipt_evidence
           ~masc_dir
           ~receipt:existing
           ~port
           ~expected_digest:evidence_revision_digest
       in
       let (updated : receipt) =
         { existing with subject_inputs = []; phase = Emitted { port; evidence_revision_digest } }
       in
       let* () = write_receipt_atomic ~masc_dir updated in
       Ok updated
     | Emitted { port; evidence_revision_digest } ->
       let* _stored =
         verify_receipt_evidence
           ~masc_dir
           ~receipt:existing
           ~port
           ~expected_digest:evidence_revision_digest
       in
       Ok existing)

type pending_emission =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; preset_slug : string
  ; subject_key : string
  ; port : emit_port
  ; fusion_run_id : string
  ; evidence_revision_digest : string
  }

let equal_pending_emission (a : pending_emission) (b : pending_emission) =
  String.equal a.request_id b.request_id
  && String.equal a.patch_id b.patch_id
  && String.equal a.cable_id b.cable_id
  && String.equal a.preset_slug b.preset_slug
  && String.equal a.subject_key b.subject_key
  && equal_emit_port a.port b.port
  && String.equal a.fusion_run_id b.fusion_run_id
  && String.equal a.evidence_revision_digest b.evidence_revision_digest

let pending_of_receipt
    ~(receipt : receipt)
    ~port
    ~evidence_revision_digest
  : pending_emission
  =
  { request_id = receipt.request_id
  ; patch_id = receipt.patch_id
  ; cable_id = receipt.cable_id
  ; preset_slug = receipt.preset_slug
  ; subject_key = receipt.subject_key
  ; port
  ; fusion_run_id = receipt.request_id
  ; evidence_revision_digest
  }

let is_receipt_json_file name =
  (not (String.starts_with ~prefix:"." name))
  && Filename.check_suffix name ".json"
  && not (Filename.check_suffix name ".tmp.json")

let recover_under_claim ~masc_dir ~request_id =
  let* receipt_opt = read_receipt ~masc_dir ~request_id in
  match receipt_opt with
  | None ->
    Error
      (Printf.sprintf
         "fusion receipt %s disappeared during recovery scan"
         request_id)
  | Some receipt ->
    (match receipt.phase with
     | Queued _ | Emitted _ -> Ok None
     | Terminal_pending_emit { port; evidence_revision_digest } ->
       let* _stored =
         verify_receipt_evidence
           ~masc_dir
           ~receipt
           ~port
           ~expected_digest:evidence_revision_digest
       in
       Ok (Some (pending_of_receipt ~receipt ~port ~evidence_revision_digest))
     | Dispatched ->
       let* pre_existing_opt =
         Fusion_evidence_store.read_terminal_opt
           ~masc_dir
           ~run_id:receipt.request_id
           ()
       in
       (match pre_existing_opt with
        | Some stored ->
          let port = port_of_terminal_body stored.record.body in
          let* _verified =
            verify_receipt_evidence
              ~masc_dir
              ~receipt
              ~port
              ~expected_digest:stored.revision_digest
          in
          let (updated : receipt) =
            { receipt with
              phase =
                Terminal_pending_emit
                  { port; evidence_revision_digest = stored.revision_digest }
            }
          in
          let* () = write_receipt_atomic ~masc_dir updated in
          Ok
            (Some
               (pending_of_receipt
                  ~receipt:updated
                  ~port
                  ~evidence_revision_digest:stored.revision_digest))
        | None ->
          let* updated, stored =
            record_degraded
              ~masc_dir
              ~request_id:receipt.request_id
              ~reason:Fusion_evidence_store.Interrupted_unknown_outcome
          in
          Ok
            (Some
               (pending_of_receipt
                  ~receipt:updated
                  ~port:Emit_degraded
                  ~evidence_revision_digest:stored.revision_digest))))

let request_ids ~masc_dir =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let dir = receipts_dir ~masc_dir in
  match Fs_compat.path_kind ~follow:false dir with
  | Fs_compat.Missing -> Ok []
  | Fs_compat.Other ->
    Error
      (Printf.sprintf "fusion receipts path %S exists and is not a directory" dir)
  | Fs_compat.Directory ->
    let* entries =
      try Ok (Sys.readdir dir |> Array.to_list) with
      | Sys_error msg ->
        Error
          (Printf.sprintf "failed to read fusion receipts dir %S: %s" dir msg)
    in
    let json_files =
      entries |> List.filter is_receipt_json_file |> List.sort String.compare
    in
    Ok (List.map (fun name -> request_id_prefix ^ Filename.chop_suffix name ".json") json_files)

let recover_all ~masc_dir =
  let* ids = request_ids ~masc_dir in
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | request_id :: rest ->
        let* observed = with_run_claim ~masc_dir ~request_id (fun () -> recover_under_claim ~masc_dir ~request_id) in
        let next = match observed with Some (Some row) -> row :: acc | Some None | None -> acc in
        loop next rest
  in loop [] ids

type sample_hold_target =
  | Sh_keeper
  | Sh_group
  | Sh_addon
  | Sh_fusion

let sample_hold_target_to_string = function
  | Sh_keeper -> "keeper"
  | Sh_group -> "group"
  | Sh_addon -> "addon"
  | Sh_fusion -> "fusion"

let sample_hold_target_of_string = function
  | "keeper" -> Ok Sh_keeper
  | "group" -> Ok Sh_group
  | "addon" -> Ok Sh_addon
  | "fusion" -> Ok Sh_fusion
  | other -> Error (Printf.sprintf "unknown sample_hold_target %S" other)

let equal_sample_hold_target a b =
  String.equal
    (sample_hold_target_to_string a)
    (sample_hold_target_to_string b)

module Sh_key = struct
  type t =
    { sh_patch_id : string
    ; sh_cable_id : string
    ; sh_subject_key : string
    }

  let compare a b =
    match String.compare a.sh_patch_id b.sh_patch_id with
    | 0 ->
      (match String.compare a.sh_cable_id b.sh_cable_id with
       | 0 -> String.compare a.sh_subject_key b.sh_subject_key
       | c -> c)
    | c -> c
end

module Sh_map = Map.Make (Sh_key)

type sample_hold_entry =
  { sh_target : sample_hold_target
  ; sh_revision_digest : string
  }

type sample_hold_ledger = sample_hold_entry Sh_map.t

let empty_sample_hold = Sh_map.empty
let sample_hold_size ledger = Sh_map.cardinal ledger

let sample_hold_digest_opt ledger ~patch_id ~cable_id ~subject_key =
  let key =
    Sh_key.
      { sh_patch_id = patch_id
      ; sh_cable_id = cable_id
      ; sh_subject_key = subject_key
      }
  in
  match Sh_map.find_opt key ledger with
  | None -> None
  | Some { sh_target; sh_revision_digest } -> Some (sh_target, sh_revision_digest)

type sample_hold_decision =
  | Forward_and_latch of sample_hold_ledger
  | Suppress_duplicate_stalled

let evaluate_sample_hold
    ledger
    ~target
    ~patch_id
    ~cable_id
    ~subject_key
    ~revision_digest
  =
  let* () = require_non_blank ~field:"patch_id" patch_id in
  let* () = require_non_blank ~field:"cable_id" cable_id in
  let* () = require_non_blank ~field:"subject_key" subject_key in
  let* () = require_non_blank ~field:"revision_digest" revision_digest in
  let key =
    Sh_key.
      { sh_patch_id = patch_id
      ; sh_cable_id = cable_id
      ; sh_subject_key = subject_key
      }
  in
  match Sh_map.find_opt key ledger with
  | Some { sh_target; sh_revision_digest }
    when equal_sample_hold_target sh_target target
         && String.equal sh_revision_digest revision_digest ->
    Ok Suppress_duplicate_stalled
  | None | Some _ ->
    let next =
      Sh_map.add
        key
        { sh_target = target; sh_revision_digest = revision_digest }
        ledger
    in
    Ok (Forward_and_latch next)

let sample_hold_to_yojson ledger =
  let entries =
    Sh_map.bindings ledger
    |> List.map
         (fun ( Sh_key.{ sh_patch_id; sh_cable_id; sh_subject_key }
              , { sh_target; sh_revision_digest } ) ->
            `Assoc
              [ ("target", `String (sample_hold_target_to_string sh_target))
              ; ("patch_id", `String sh_patch_id)
              ; ("cable_id", `String sh_cable_id)
              ; ("subject_key", `String sh_subject_key)
              ; ("revision_digest", `String sh_revision_digest)
              ])
  in
  `Assoc
    [ ("schema_version", `Int schema_version); ("entries", `List entries) ]

let sample_hold_of_yojson json =
  let context = "sample_hold_ledger" in
  let* fields =
    decode_closed_object
      ~context
      ~allowed_keys:[ "schema_version"; "entries" ]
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
  let* raw_entries = req_list ~context fields "entries" in
  let rec loop acc idx = function
    | [] -> Ok acc
    | entry_json :: rest ->
      let ectx = Printf.sprintf "%s.entries[%d]" context idx in
      let* efields =
        decode_closed_object
          ~context:ectx
          ~allowed_keys:
            [ "target"; "patch_id"; "cable_id"; "subject_key"; "revision_digest" ]
          entry_json
      in
      let* target_s = req_string ~context:ectx efields "target" in
      let* target = sample_hold_target_of_string target_s in
      let* patch_id = req_non_blank_string ~context:ectx efields "patch_id" in
      let* cable_id = req_non_blank_string ~context:ectx efields "cable_id" in
      let* subject_key =
        req_non_blank_string ~context:ectx efields "subject_key"
      in
      let* revision_digest =
        req_non_blank_string ~context:ectx efields "revision_digest"
      in
      let key =
        Sh_key.
          { sh_patch_id = patch_id
          ; sh_cable_id = cable_id
          ; sh_subject_key = subject_key
          }
      in
      if Sh_map.mem key acc
      then
        Error
          (Printf.sprintf
             "%s: duplicate sample_hold key (%s, %s, %s)"
             ectx
             patch_id
             cable_id
             subject_key)
      else
        let acc =
          Sh_map.add
            key
            { sh_target = target; sh_revision_digest = revision_digest }
            acc
        in
        loop acc (idx + 1) rest
  in
  loop Sh_map.empty 0 raw_entries
