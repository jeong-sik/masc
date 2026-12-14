let ( let* ) = Result.bind

let schema_version = 2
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

let finished_event_prefix = "pb-fusion-"

let finished_event_id ~request_id =
  Result.map
    (fun hex -> finished_event_prefix ^ hex)
    (hex_digest_of_request_id request_id)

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

let make_request_id
    ~patch_id
    ~cable_id
    ~preset_slug
    ~subject_key
    ~event_id
  =
  let* () = require_non_blank ~field:"patch_id" patch_id in
  let* () = require_non_blank ~field:"cable_id" cable_id in
  let* () = require_non_blank ~field:"preset_slug" preset_slug in
  let* () = require_non_blank ~field:"subject_key" subject_key in
  let* () =
    require_non_blank ~field:"event_id" event_id
  in
  let framed =
    len_prefixed
      [ patch_id; cable_id; preset_slug; subject_key; event_id ]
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

let req_time ~context fields key =
  let* v = req_field ~context fields key in
  match (v : Yojson.Safe.t) with
  | `Float t when Float.is_finite t -> Ok t
  | `Int n -> Ok (float_of_int n)
  | `Float _ | `Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected Unix seconds" context key)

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

type receipt_phase =
  | Dispatched
  | Terminal_pending_emit of
      { port : emit_port
      ; evidence_revision_digest : string
      ; ended_at : float
      }
  | Emitted of
      { port : emit_port
      ; evidence_revision_digest : string
      }

let equal_receipt_phase a b =
  match a, b with
  | Dispatched, Dispatched -> true
  | ( Terminal_pending_emit
        { port = p1; evidence_revision_digest = d1; ended_at = t1 }
    , Terminal_pending_emit
        { port = p2; evidence_revision_digest = d2; ended_at = t2 } ) ->
    equal_emit_port p1 p2 && String.equal d1 d2 && Float.equal t1 t2
  | ( Emitted { port = p1; evidence_revision_digest = d1 }
    , Emitted { port = p2; evidence_revision_digest = d2 } ) ->
    equal_emit_port p1 p2 && String.equal d1 d2
  | Dispatched, (Terminal_pending_emit _ | Emitted _)
  | Terminal_pending_emit _, (Dispatched | Emitted _)
  | Emitted _, (Dispatched | Terminal_pending_emit _) -> false

let receipt_phase_to_yojson = function
  | Dispatched -> `Assoc [ ("state", `String "dispatched") ]
  | Terminal_pending_emit { port; evidence_revision_digest; ended_at } ->
    `Assoc
      [ ("state", `String "terminal_pending_emit")
      ; ("port", `String (emit_port_to_string port))
      ; ("evidence_revision_digest", `String evidence_revision_digest)
      ; ("ended_at", `Float ended_at)
      ]
  | Emitted { port; evidence_revision_digest } ->
    `Assoc
      [ ("state", `String "emitted")
      ; ("port", `String (emit_port_to_string port))
      ; ("evidence_revision_digest", `String evidence_revision_digest)
      ]

let receipt_phase_of_yojson json =
  let context = "receipt.phase" in
  let* fields = as_assoc ~context json in
  let* state = req_string ~context fields "state" in
  match state with
  | "dispatched" ->
    let* () = check_allowed_keys ~context ~allowed_keys:[ "state" ] fields in
    Ok Dispatched
  | "terminal_pending_emit" ->
    let* () =
      check_allowed_keys
        ~context
        ~allowed_keys:
          [ "state"; "port"; "evidence_revision_digest"; "ended_at" ]
        fields
    in
    let* port_s = req_string ~context fields "port" in
    let* port = emit_port_of_string port_s in
    let* evidence_revision_digest =
      req_non_blank_string ~context fields "evidence_revision_digest"
    in
    let* ended_at = req_time ~context fields "ended_at" in
    Ok (Terminal_pending_emit { port; evidence_revision_digest; ended_at })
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
  ; event_id : string
  ; phase : receipt_phase
  }

let equal_receipt (a : receipt) (b : receipt) =
  String.equal a.request_id b.request_id
  && String.equal a.patch_id b.patch_id
  && String.equal a.cable_id b.cable_id
  && String.equal a.preset_slug b.preset_slug
  && String.equal a.subject_key b.subject_key
  && String.equal a.event_id b.event_id
  && equal_receipt_phase a.phase b.phase

let receipt_to_yojson (r : receipt) =
  `Assoc
    [ ("schema_version", `Int schema_version)
    ; ("request_id", `String r.request_id)
    ; ("patch_id", `String r.patch_id)
    ; ("cable_id", `String r.cable_id)
    ; ("preset_slug", `String r.preset_slug)
    ; ("subject_key", `String r.subject_key)
    ; ("event_id", `String r.event_id)
    ; ("phase", receipt_phase_to_yojson r.phase)
    ]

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
        ; "event_id"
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
  let* event_id =
    req_non_blank_string ~context fields "event_id"
  in
  let* expected_request_id =
    make_request_id
      ~patch_id
      ~cable_id
      ~preset_slug
      ~subject_key
      ~event_id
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
  let* phase = receipt_phase_of_yojson phase_json in
  Ok
    ({ request_id
     ; patch_id
     ; cable_id
     ; preset_slug
     ; subject_key
     ; event_id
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
  match Fs_compat.load_file_opt path with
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
      ; ended_at : float
      }
  | Interrupted_during_prior_run of receipt

let acquire_dispatch
    ~masc_dir
    ~patch_id
    ~cable_id
    ~preset_slug
    ~subject_key
    ~event_id
  =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let* request_id =
    make_request_id
      ~patch_id
      ~cable_id
      ~preset_slug
      ~subject_key
      ~event_id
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
      ; event_id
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
      && String.equal existing.event_id event_id
    in
    if not identity_matches
    then
      Error
        (Printf.sprintf
           "fusion receipt identity mismatch for request_id %s"
           request_id)
    else
      (match existing.phase with
       | Emitted _ -> Ok (Skip_already_emitted existing)
       | Terminal_pending_emit { port; evidence_revision_digest; ended_at } ->
         Ok
           (Needs_signal_reemit
              { receipt = existing; port; evidence_revision_digest; ended_at })
       | Dispatched -> Ok (Interrupted_during_prior_run existing))

let record_terminal ~masc_dir ~now ~request_id ~port ~body =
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
               { port
               ; evidence_revision_digest = stored.revision_digest
               ; ended_at = now
               }
         }
       in
       let* () = write_receipt_atomic ~masc_dir updated in
       Ok (updated, stored)
     | Terminal_pending_emit
         { port = prev_port
         ; evidence_revision_digest = prev_digest
         ; ended_at = _
         } ->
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

let record_settled ~masc_dir ~now ~request_id ~evidence =
  record_terminal
    ~masc_dir
    ~now
    ~request_id
    ~port:Emit_settled
    ~body:(Fusion_evidence_store.Settled_evidence evidence)

let record_degraded ~masc_dir ~now ~request_id ~reason =
  record_terminal
    ~masc_dir
    ~now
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
     | Dispatched ->
       Error
         (Printf.sprintf
            "cannot mark dispatched fusion receipt %s emitted before terminal \
             evidence is recorded"
            request_id)
     | Terminal_pending_emit { port; evidence_revision_digest; ended_at = _ } ->
       let* _stored =
         verify_receipt_evidence
           ~masc_dir
           ~receipt:existing
           ~port
           ~expected_digest:evidence_revision_digest
       in
       let (updated : receipt) =
         { existing with phase = Emitted { port; evidence_revision_digest } }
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
  ; ended_at : float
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
  && Float.equal a.ended_at b.ended_at

let pending_of_receipt
    ~(receipt : receipt)
    ~port
    ~evidence_revision_digest
    ~ended_at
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
  ; ended_at
  }

let is_receipt_json_file name =
  (not (String.starts_with ~prefix:"." name))
  && Filename.check_suffix name ".json"
  && not (Filename.check_suffix name ".tmp.json")

let recover_one ~masc_dir ~now ~request_id =
  let* receipt_opt = read_receipt ~masc_dir ~request_id in
  match receipt_opt with
  | None ->
    Error
      (Printf.sprintf
         "fusion receipt %s disappeared during recovery scan"
         request_id)
  | Some receipt ->
    (match receipt.phase with
     | Emitted _ -> Ok None
     | Terminal_pending_emit { port; evidence_revision_digest; ended_at } ->
       let* _stored =
         verify_receipt_evidence
           ~masc_dir
           ~receipt
           ~port
           ~expected_digest:evidence_revision_digest
       in
       Ok
         (Some
            (pending_of_receipt ~receipt ~port ~evidence_revision_digest
               ~ended_at))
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
                  { port
                  ; evidence_revision_digest = stored.revision_digest
                  ; ended_at = now
                  }
            }
          in
          let* () = write_receipt_atomic ~masc_dir updated in
          Ok
            (Some
               (pending_of_receipt
                  ~receipt:updated
                  ~port
                  ~evidence_revision_digest:stored.revision_digest
                  ~ended_at:now))
        | None ->
          let* updated, stored =
            record_degraded
              ~masc_dir
              ~now
              ~request_id:receipt.request_id
              ~reason:Fusion_evidence_store.Interrupted_unknown_outcome
          in
          Ok
            (Some
               (pending_of_receipt
                  ~receipt:updated
                  ~port:Emit_degraded
                  ~evidence_revision_digest:stored.revision_digest
                  ~ended_at:now))))

type recovered =
  { owed : pending_emission list
  ; unread : (string * string) list
  }

let recover_all ~masc_dir ~now =
  let* () = require_non_blank ~field:"masc_dir" masc_dir in
  let dir = receipts_dir ~masc_dir in
  match Fs_compat.path_kind ~follow:false dir with
  | Fs_compat.Missing -> Ok { owed = []; unread = [] }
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
    let rec loop owed unread = function
      | [] -> { owed = List.rev owed; unread = List.rev unread }
      | name :: rest ->
        let stem = Filename.chop_suffix name ".json" in
        let request_id = request_id_prefix ^ stem in
        (* A file that cannot be opened raises where one that does not parse
           answers [Error]. Either way the receipt is left as it is. *)
        let recovered =
          try recover_one ~masc_dir ~now ~request_id with
          | Sys_error detail -> Error detail
          | Unix.Unix_error (error, call, path) ->
            Error (Printf.sprintf "%s %s: %s" call path (Unix.error_message error))
        in
        (match recovered with
         | Ok None -> loop owed unread rest
         | Ok (Some pending) -> loop (pending :: owed) unread rest
         | Error detail -> loop owed ((request_id, detail) :: unread) rest)
    in
    Ok (loop [] [] json_files)
