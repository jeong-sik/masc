module Fields = Json_record_fields

open Result.Syntax

let schema_version = 2
let request_id_prefix = "patchbay-panel:"

include Patchbay_receipt_files.Make (struct
    let noun = "panel"
    let request_id_prefix = request_id_prefix
  end)

let finished_event_prefix = "pb-panel-"

let finished_event_id ~request_id =
  Result.map
    (fun hex -> finished_event_prefix ^ hex)
    (hex_digest_of_request_id request_id)

let make_request_id
    ~patch_id
    ~cable_id
    ~preset_slug
    ~subject_key
    ~event_id
  =
  let* () = String_util.require_non_blank ~field:"patch_id" patch_id in
  let* () = String_util.require_non_blank ~field:"cable_id" cable_id in
  let* () = String_util.require_non_blank ~field:"preset_slug" preset_slug in
  let* () = String_util.require_non_blank ~field:"subject_key" subject_key in
  let* () =
    String_util.require_non_blank ~field:"event_id" event_id
  in
  let framed =
    String_util.length_prefixed
      [ patch_id; cable_id; preset_slug; subject_key; event_id ]
  in
  Ok (request_id_prefix ^ Agent_core_sha256.hex framed)

type patchbay_panel_invocation =
  { run_id : string
  ; preset : string
  ; prompt : string
  }

let build_invocation ~request_id ~preset_slug ~prompt =
  let* _hex = hex_digest_of_request_id request_id in
  let* () = String_util.require_non_blank ~field:"preset_slug" preset_slug in
  let* () = String_util.require_non_blank ~field:"prompt" prompt in
  Ok { run_id = request_id; preset = preset_slug; prompt }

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
  | Panel_evidence_store.Run_evidence {output = (Returned _ | Collected _); _} -> Emit_settled
  | Panel_evidence_store.Run_evidence {output = Blocked _; _}
  | Panel_evidence_store.Degraded_terminal _ -> Emit_degraded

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
  let* fields = Fields.members ~context json in
  let* state = Fields.string ~context fields "state" in
  match state with
  | "dispatched" ->
    let* () = Json_decode_fields.object_members ~context ~required:[ "state" ] fields in
    Ok Dispatched
  | "terminal_pending_emit" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:
          [ "state"; "port"; "evidence_revision_digest"; "ended_at" ]
        fields
    in
    let* port_s = Fields.string ~context fields "port" in
    let* port = emit_port_of_string port_s in
    let* evidence_revision_digest =
      Fields.non_blank_string ~context fields "evidence_revision_digest"
    in
    let* ended_at = Fields.unix_time ~context fields "ended_at" in
    Ok (Terminal_pending_emit { port; evidence_revision_digest; ended_at })
  | "emitted" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "state"; "port"; "evidence_revision_digest" ]
        fields
    in
    let* port_s = Fields.string ~context fields "port" in
    let* port = emit_port_of_string port_s in
    let* evidence_revision_digest =
      Fields.non_blank_string ~context fields "evidence_revision_digest"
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
  let context = "panel_receipt" in
  let* fields =
    Json_decode_fields.object_fields
      ~context
      ~required:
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
  let* version = Fields.int ~context fields "schema_version" in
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
  let* request_id = Fields.string ~context fields "request_id" in
  let* _hex = hex_digest_of_request_id request_id in
  let* patch_id = Fields.non_blank_string ~context fields "patch_id" in
  let* cable_id = Fields.non_blank_string ~context fields "cable_id" in
  let* preset_slug = Fields.non_blank_string ~context fields "preset_slug" in
  let* subject_key = Fields.non_blank_string ~context fields "subject_key" in
  let* event_id =
    Fields.non_blank_string ~context fields "event_id"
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
  let* phase_json = Fields.member ~context fields "phase" in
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

let write_receipt_atomic ~masc_dir (receipt : receipt) =
  let* path = receipt_path ~masc_dir ~request_id:receipt.request_id in
  Fs_compat.mkdir_p (receipts_dir ~masc_dir);
  let payload = Yojson.Safe.to_string (receipt_to_yojson receipt) ^ "\n" in
  Result.map_error
    (Printf.sprintf
       "failed to persist panel receipt %s: %s"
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
             "corrupt panel receipt JSON for %s: %s"
             request_id
             msg)
    in
    let* r = receipt_of_yojson json in
    if not (String.equal r.request_id request_id)
    then
      Error
        (Printf.sprintf
           "panel receipt request_id mismatch: path %S contains %S"
           request_id
           r.request_id)
    else Ok (Some r)

let verify_receipt_evidence ~masc_dir ~(receipt : receipt) ~port ~expected_digest =
  let* stored =
    Panel_evidence_store.read_terminal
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
         "panel receipt %s port mismatch: receipt=%s evidence=%s"
         receipt.request_id
         (emit_port_to_string port)
         (emit_port_to_string actual_port))
  else if not (String.equal stored.record.preset receipt.preset_slug)
  then
    Error
      (Printf.sprintf
         "panel receipt %s preset mismatch: receipt=%S evidence=%S"
         receipt.request_id
         receipt.preset_slug
         stored.record.preset)
  else
    let expected_target =
      Panel_evidence_store.Patchbay_signal_target
        { patch_id = receipt.patch_id; cable_id = receipt.cable_id }
    in
    if not
         (Panel_evidence_store.equal_panel_delivery_target
            stored.record.target
            expected_target)
    then
      Error
        (Printf.sprintf
           "panel receipt %s target mismatch against stored evidence"
           receipt.request_id)
    else Ok stored

(* Check the receipt, signal and immutable run before any recipient reads
   the selected value. A retry may legitimately find either terminal phase. *)
let delivery_body ~masc_dir ~(receipt:receipt) ~event_id ~preset_slug ~subject_key
    ~port ~expected_digest =
  let* expected_id = finished_event_id ~request_id:receipt.request_id in
  if not (String.equal expected_id event_id
          && String.equal receipt.preset_slug preset_slug
          && String.equal receipt.subject_key subject_key)
  then Error "the producing panel receipt names a different event or subject"
  else match receipt.phase with
    | Dispatched -> Error "the producing panel run has no terminal result"
    | Terminal_pending_emit {port=recorded; evidence_revision_digest; ended_at=_}
    | Emitted {port=recorded; evidence_revision_digest} ->
        if not (equal_emit_port recorded port && String.equal expected_digest evidence_revision_digest)
        then Error "the producing panel receipt names a different result"
        else
          let+ stored = verify_receipt_evidence ~masc_dir ~receipt ~port ~expected_digest in
          stored.record.body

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
  let* () = String_util.require_non_blank ~field:"masc_dir" masc_dir in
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
           "panel receipt identity mismatch for request_id %s"
           request_id)
    else
      (match existing.phase with
       | Emitted _ -> Ok (Skip_already_emitted existing)
       | Terminal_pending_emit { port; evidence_revision_digest; ended_at } ->
         Ok
           (Needs_signal_reemit
              { receipt = existing; port; evidence_revision_digest; ended_at })
       | Dispatched -> Ok (Interrupted_during_prior_run existing))

let record_terminal ~masc_dir ~now ~request_id ~body =
  let port = port_of_terminal_body body in
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    Error
      (Printf.sprintf
         "panel receipt %s not found; acquire_dispatch must run first"
         request_id)
  | Some existing ->
    let record : Panel_evidence_store.terminal_record =
      { run_id = existing.request_id
      ; preset = existing.preset_slug
      ; target =
          Panel_evidence_store.Patchbay_signal_target
            { patch_id = existing.patch_id; cable_id = existing.cable_id }
      ; body
      }
    in
    (match existing.phase with
     | Emitted _ ->
       Error
         (Printf.sprintf
            "panel receipt %s already emitted; refusing terminal overwrite"
            request_id)
     | Dispatched ->
       let* stored = Panel_evidence_store.write_terminal ~masc_dir record in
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
       let* stored = Panel_evidence_store.write_terminal ~masc_dir record in
       if equal_emit_port prev_port port
          && String.equal prev_digest stored.revision_digest
       then Ok (existing, stored)
       else
         Error
           (Printf.sprintf
              "conflicting terminal_pending_emit transition for panel receipt \
               %s"
              request_id))

let mark_emitted ~masc_dir ~request_id =
  let* existing_opt = read_receipt ~masc_dir ~request_id in
  match existing_opt with
  | None ->
    Error (Printf.sprintf "panel receipt %s not found" request_id)
  | Some existing ->
    (match existing.phase with
     | Dispatched ->
       Error
         (Printf.sprintf
            "cannot mark dispatched panel receipt %s emitted before terminal \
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
  ; panel_run_id : string
  ; evidence_revision_digest : string
  ; ended_at : float
  }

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
  ; panel_run_id = receipt.request_id
  ; evidence_revision_digest
  ; ended_at
  }

let recover_one ~masc_dir ~now ~request_id =
  let* receipt_opt = read_receipt ~masc_dir ~request_id in
  match receipt_opt with
  | None ->
    Error
      (Printf.sprintf
         "panel receipt %s disappeared during recovery scan"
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
         Panel_evidence_store.read_terminal_opt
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
            record_terminal
              ~masc_dir
              ~now
              ~request_id:receipt.request_id
              ~body:(Panel_evidence_store.Degraded_terminal Interrupted_unknown_outcome)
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
  let* files = receipt_files ~masc_dir in
  let rec loop owed unread = function
    | [] -> { owed = List.rev owed; unread = List.rev unread }
    | ((_ : string), request_id) :: rest ->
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
  Ok (loop [] [] files)
