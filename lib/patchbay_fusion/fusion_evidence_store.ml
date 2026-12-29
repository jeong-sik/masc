module Fields = Json_record_fields

open Result.Syntax

let schema_version = 2

let is_run_id_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = ':'
  || c = '.'
  || c = '_'
  || c = '-'

let validate_run_id run_id =
  let len = String.length run_id in
  if len = 0 || len > 160
  then Error (Printf.sprintf "invalid run_id length (%d): expected 1..160" len)
  else if run_id.[0] = '.'
  then Error (Printf.sprintf "invalid run_id %S: must not start with '.'" run_id)
  else
    let rec check i =
      if i >= len
      then Ok ()
      else
        let c = run_id.[i] in
        if not (is_run_id_char c)
        then
          Error
            (Printf.sprintf
               "invalid run_id %S: disallowed character %C at index %d"
               run_id
               c
               i)
        else if c = '.' && i + 1 < len && run_id.[i + 1] = '.'
        then
          Error
            (Printf.sprintf "invalid run_id %S: must not contain '..'" run_id)
        else check (i + 1)
    in
    check 0

type fusion_delivery_target =
  | Patchbay_signal_target of
      { patch_id : string
      ; cable_id : string
      }

let equal_fusion_delivery_target
    (Patchbay_signal_target { patch_id = p1; cable_id = c1 })
    (Patchbay_signal_target { patch_id = p2; cable_id = c2 }) =
  String.equal p1 p2 && String.equal c1 c2

let validate_delivery_target (Patchbay_signal_target { patch_id; cable_id }) =
  let* () = String_util.require_non_blank ~field:"target.patch_id" patch_id in
  String_util.require_non_blank ~field:"target.cable_id" cable_id

let fusion_delivery_target_to_yojson (Patchbay_signal_target { patch_id; cable_id }) =
  `Assoc
    [ ("kind", `String "patchbay_signal_target")
    ; ("patch_id", `String patch_id)
    ; ("cable_id", `String cable_id)
    ]

let fusion_delivery_target_of_yojson json =
  let context = "fusion_delivery_target" in
  let* fields = Fields.members ~context json in
  let* kind = Fields.string ~context fields "kind" in
  match kind with
  | "patchbay_signal_target" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "kind"; "patch_id"; "cable_id" ]
        fields
    in
    let* patch_id = Fields.non_blank_string ~context fields "patch_id" in
    let* cable_id = Fields.non_blank_string ~context fields "cable_id" in
    Ok (Patchbay_signal_target { patch_id; cable_id })
  | other -> Error (Printf.sprintf "%s: unknown kind %S" context other)

type degrade_reason =
  | Panel_quorum_skipped of Fusion_types.skip_reason
  | Judge_failed_terminal of Fusion_types.judge_failure
  | Invalid_seat_graph of string
  | Ref_resolution_failed of
      { ref_kind : string
      ; ref_id : string
      ; detail : string
      }
  | Interrupted_unknown_outcome

let validate_degrade_reason = function
  | Panel_quorum_skipped _
  | Judge_failed_terminal _
  | Interrupted_unknown_outcome -> Ok ()
  | Invalid_seat_graph detail -> String_util.require_non_blank ~field:"degrade_reason.detail" detail
  | Ref_resolution_failed { ref_kind; ref_id; detail } ->
    let* () = String_util.require_non_blank ~field:"degrade_reason.ref_kind" ref_kind in
    let* () = String_util.require_non_blank ~field:"degrade_reason.ref_id" ref_id in
    String_util.require_non_blank ~field:"degrade_reason.detail" detail

let degrade_reason_to_string = function
  | Panel_quorum_skipped r ->
    "panel_quorum_skipped:" ^ Fusion_types.show_skip_reason r
  | Judge_failed_terminal r ->
    "judge_failed_terminal:" ^ Fusion_types.judge_failure_text r
  | Invalid_seat_graph detail -> "invalid_seat_graph: " ^ detail
  | Ref_resolution_failed { ref_kind; ref_id; detail } ->
    Printf.sprintf "ref_resolution_failed:%s:%s:%s" ref_kind ref_id detail
  | Interrupted_unknown_outcome -> "interrupted_unknown_outcome"

let degrade_reason_to_yojson = function
  | Panel_quorum_skipped r ->
    `Assoc
      [ ("kind", `String "panel_quorum_skipped")
      ; ("reason", Fusion_types.skip_reason_to_yojson r)
      ]
  | Judge_failed_terminal r ->
    `Assoc
      [ ("kind", `String "judge_failed_terminal")
      ; ("reason", Fusion_types.judge_failure_to_yojson r)
      ]
  | Invalid_seat_graph detail -> `Assoc ["kind", `String "invalid_seat_graph"; "detail", `String detail]
  | Ref_resolution_failed { ref_kind; ref_id; detail } ->
    `Assoc
      [ ("kind", `String "ref_resolution_failed")
      ; ("ref_kind", `String ref_kind)
      ; ("ref_id", `String ref_id)
      ; ("detail", `String detail)
      ]
  | Interrupted_unknown_outcome ->
    `Assoc [ ("kind", `String "interrupted_unknown_outcome") ]

let degrade_reason_of_yojson json =
  let context = "degrade_reason" in
  let* fields = Fields.members ~context json in
  let* kind = Fields.string ~context fields "kind" in
  match kind with
  | "panel_quorum_skipped" ->
    let* () =
      Json_decode_fields.object_members ~context ~required:[ "kind"; "reason" ] fields
    in
    let* raw = Fields.member ~context fields "reason" in
    let* r =
      Result.map_error
        (Printf.sprintf "%s.reason: %s" context)
        (Fusion_types.skip_reason_of_yojson raw)
    in
    Ok (Panel_quorum_skipped r)
  | "judge_failed_terminal" ->
    let* () =
      Json_decode_fields.object_members ~context ~required:[ "kind"; "reason" ] fields
    in
    let* raw = Fields.member ~context fields "reason" in
    let* r =
      Result.map_error
        (Printf.sprintf "%s.reason: %s" context)
        (Fusion_types.judge_failure_of_yojson raw)
    in
    Ok (Judge_failed_terminal r)
  | "invalid_seat_graph" ->
    let* () = Json_decode_fields.object_members ~context ~required:["kind"; "detail"] fields in
    let* detail = Fields.non_blank_string ~context fields "detail" in
    Ok (Invalid_seat_graph detail)
  | "ref_resolution_failed" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "kind"; "ref_kind"; "ref_id"; "detail" ]
        fields
    in
    let* ref_kind = Fields.non_blank_string ~context fields "ref_kind" in
    let* ref_id = Fields.non_blank_string ~context fields "ref_id" in
    let* detail = Fields.non_blank_string ~context fields "detail" in
    Ok (Ref_resolution_failed { ref_kind; ref_id; detail })
  | "interrupted_unknown_outcome" ->
    let* () = Json_decode_fields.object_members ~context ~required:[ "kind" ] fields in
    Ok Interrupted_unknown_outcome
  | other -> Error (Printf.sprintf "%s: unknown kind %S" context other)

type terminal_body =
  | Settled_evidence of Fusion_types.deliberation_evidence
  | Degraded_terminal of degrade_reason

let validate_terminal_body = function
  | Settled_evidence _ -> Ok ()
  | Degraded_terminal r -> validate_degrade_reason r

let terminal_body_to_yojson = function
  | Settled_evidence ev ->
    `Assoc
      [ ("kind", `String "settled_evidence")
      ; ("evidence", Fusion_types.deliberation_evidence_to_yojson ev)
      ]
  | Degraded_terminal reason ->
    `Assoc
      [ ("kind", `String "degraded_terminal")
      ; ("reason", degrade_reason_to_yojson reason)
      ]

(* A version 1 receipt owns the original bytes until every subscriber has
   consumed its decision. Its integer pairs carry no observation history,
   even when both counts are zero. Decode only the two exact usage slots on
   a seat and on the aggregate. The normal codec still checks every other
   field, including the verdict and the attribution. No file is rewritten. *)
let read_without_attempts raw =
  let module D = Json_decode_fields in
  let check_counts json =
    let* _ = D.object_fields ~context:"usage" ~required:["input_tokens";"output_tokens"] json in
    let* _ = D.required_nonnegative_int_field json "input_tokens" in
    let+ _ = D.required_nonnegative_int_field json "output_tokens" in () in
  let wire = Fusion_types.usage_to_yojson in
  let seat = function
    | `List [tag; `Assoc fields] ->
      let* counts = Fields.member ~context:"seat" fields "usage" in
      let+ () = check_counts counts in
      `List [tag; `Assoc (("usage", wire Fusion_types.unavailable_usage) :: List.remove_assoc "usage" fields)]
    | _ -> Error "Invalid Fusion seat" in
  let* fields = D.object_fields ~context:"evidence"
      ~required:["question"; "panel"; "judge"; "judges"; "judge_usage"; "tool_trace"; "seat_routes"] raw in
  let rows key =
    let* values = D.required_list_field raw key in D.decode_list key seat values in
  let* panel = rows "panel" in
  let* judges = rows "judges" in
  let* counts = Fields.member ~context:"evidence" fields "judge_usage" in
  let+ () = check_counts counts in
  let aggregate seats = wire (match seats with
    | [] -> Fusion_types.empty_usage
    | _ :: _ -> Fusion_types.unavailable_usage) in
  `Assoc (["panel", `List panel; "judges", `List judges;
           "panel_usage", aggregate panel; "judge_usage", aggregate judges] @
          List.filter (fun (name, _) -> not (List.mem name ["panel";"judges";"judge_usage"])) fields)

let terminal_body_of_yojson ~version json =
  let context = "terminal_body" in
  let* fields = Fields.members ~context json in
  let* kind = Fields.string ~context fields "kind" in
  match kind with
  | "settled_evidence" ->
    let* () =
      Json_decode_fields.object_members ~context ~required:[ "kind"; "evidence" ] fields
    in
    let* raw = Fields.member ~context fields "evidence" in
    let* raw = if version = 1 then read_without_attempts raw else Ok raw in
    let* ev =
      Result.map_error
        (Printf.sprintf "%s.evidence: %s" context)
        (Fusion_types.deliberation_evidence_of_yojson raw)
    in
    Ok (Settled_evidence ev)
  | "degraded_terminal" ->
    let* () =
      Json_decode_fields.object_members ~context ~required:[ "kind"; "reason" ] fields
    in
    let* raw = Fields.member ~context fields "reason" in
    let* reason = degrade_reason_of_yojson raw in
    Ok (Degraded_terminal reason)
  | other -> Error (Printf.sprintf "%s: unknown kind %S" context other)

type terminal_record =
  { run_id : string
  ; preset : string
  ; target : fusion_delivery_target
  ; body : terminal_body
  }

let validate_terminal_record (record : terminal_record) =
  let* () = validate_run_id record.run_id in
  let* () = String_util.require_non_blank ~field:"terminal_record.preset" record.preset in
  let* () = validate_delivery_target record.target in
  validate_terminal_body record.body

let terminal_record_to_yojson (record : terminal_record) =
  `Assoc
    [ ("schema_version", `Int schema_version)
    ; ("run_id", `String record.run_id)
    ; ("preset", `String record.preset)
    ; ("target", fusion_delivery_target_to_yojson record.target)
    ; ("body", terminal_body_to_yojson record.body)
    ]

let terminal_record_of_yojson json =
  let context = "terminal_record" in
  let* fields =
    Json_decode_fields.object_fields
      ~context
      ~required:[ "schema_version"; "run_id"; "preset"; "target"; "body" ]
      json
  in
  let* version = Fields.int ~context fields "schema_version" in
  let* () =
    if version = schema_version || version = 1
    then Ok ()
    else
      Error
        (Printf.sprintf
           "%s: unsupported schema_version %d (expected %d)"
           context
           version
           schema_version)
  in
  let* run_id = Fields.string ~context fields "run_id" in
  let* () = validate_run_id run_id in
  let* preset = Fields.non_blank_string ~context fields "preset" in
  let* target_json = Fields.member ~context fields "target" in
  let* target = fusion_delivery_target_of_yojson target_json in
  let* body_json = Fields.member ~context fields "body" in
  let* body = terminal_body_of_yojson ~version body_json in
  Ok ({ run_id; preset; target; body } : terminal_record)

type stored_evidence =
  { record : terminal_record
  ; canonical_json : string
  ; revision_digest : string
  }

let evidence_dir ~masc_dir =
  Filename.concat (Filename.concat masc_dir "fusion") "evidence"

let evidence_path ~masc_dir ~run_id =
  let* () = String_util.require_non_blank ~field:"masc_dir" masc_dir in
  let* () = validate_run_id run_id in
  Ok (Filename.concat (evidence_dir ~masc_dir) (run_id ^ ".json"))

let write_terminal ~masc_dir (record : terminal_record) =
  let* () = String_util.require_non_blank ~field:"masc_dir" masc_dir in
  let* () = validate_terminal_record record in
  let* path = evidence_path ~masc_dir ~run_id:record.run_id in
  let canonical_json =
    Yojson.Safe.to_string (terminal_record_to_yojson record) ^ "\n"
  in
  let revision_digest = Agent_core_sha256.hex canonical_json in
  match Fs_compat.load_file_opt path with
  | Some existing ->
    if String.equal existing canonical_json
    then Ok ({ record; canonical_json; revision_digest } : stored_evidence)
    else
      Error
        (Printf.sprintf
           "immutable fusion evidence conflict for run_id %s (existing digest \
            %s <> requested digest %s)"
           record.run_id
           (Agent_core_sha256.hex existing)
           revision_digest)
  | None ->
    Fs_compat.mkdir_p (evidence_dir ~masc_dir);
    let* () =
      Result.map_error
        (Printf.sprintf
           "failed to persist fusion evidence for run_id %s: %s"
           record.run_id)
        (Fs_compat.save_file_atomic_strict path canonical_json)
    in
    Ok ({ record; canonical_json; revision_digest } : stored_evidence)

let read_terminal_opt ~masc_dir ~run_id ?expected_digest () =
  let* path = evidence_path ~masc_dir ~run_id in
  match Fs_compat.load_file_opt path with
  | None -> Ok None
  | Some raw ->
    let actual_digest = Agent_core_sha256.hex raw in
    let* () =
      match expected_digest with
      | None -> Ok ()
      | Some expected ->
        if String.equal expected actual_digest
        then Ok ()
        else
          Error
            (Printf.sprintf
               "fusion evidence digest mismatch for run_id %s (expected %s, \
                actual %s)"
               run_id
               expected
               actual_digest)
    in
    let* json =
      try Ok (Yojson.Safe.from_string raw) with
      | Yojson.Json_error msg ->
        Error
          (Printf.sprintf
             "corrupt fusion evidence JSON for run_id %s: %s"
             run_id
             msg)
    in
    let* record =
      Result.map_error
        (Printf.sprintf "fusion evidence %s did not decode: %s" path)
        (terminal_record_of_yojson json)
    in
    if not (String.equal record.run_id run_id)
    then
      Error
        (Printf.sprintf
           "fusion evidence run_id mismatch: path %S contains run_id %S"
           run_id
           record.run_id)
    else
      Ok
        (Some
           ({ record; canonical_json = raw; revision_digest = actual_digest }
            : stored_evidence))

let read_terminal ~masc_dir ~run_id ?expected_digest () =
  let* res = read_terminal_opt ~masc_dir ~run_id ?expected_digest () in
  match res with
  | Some stored -> Ok stored
  | None ->
    Error (Printf.sprintf "fusion evidence not found for run_id %s" run_id)

(* A recipient can act on the final decision or the typed cause of a failure.
   The evidence file also contains private prompts, considered answers and
   provider diagnostics. Only the public outcome below is delivered: as JSON
   for a receiver that parses it, and as text for a Keeper that reads it. Both
   are written from the same value, so neither says more than the other. *)
type public_value =
  | Public_text of string
  | Public_count of int

let delivery_reason_fields = function
  | Panel_quorum_skipped (No_panel_answers {total}) ->
      "panel_quorum_skipped", ["cause", Public_text "no_panel_answers"; "total", Public_count total]
  | Panel_quorum_skipped (Quorum_shortfall {answered; required}) ->
      "panel_quorum_skipped",
      ["cause", Public_text "quorum_shortfall"; "answered", Public_count answered;
       "required", Public_count required]
  | Judge_failed_terminal why ->
      "judge_failed_terminal", ["cause", Public_text (Fusion_types.judge_failure_tag why)]
  | Invalid_seat_graph _ -> "invalid_seat_graph", []
  | Ref_resolution_failed {ref_kind; _} -> "ref_resolution_failed", ["ref_kind", Public_text ref_kind]
  | Interrupted_unknown_outcome -> "interrupted_unknown_outcome", []

type delivery =
  | Delivery_settled of
      { decision : Fusion_types.judge_decision
      ; resolved_answer : string
      }
  | Delivery_degraded of degrade_reason

let read_delivery ~masc_dir ~run_id ~expected_digest =
  let* stored = read_terminal ~masc_dir ~run_id ~expected_digest () in
  match stored.record.body with
  | Degraded_terminal reason -> Ok (Delivery_degraded reason)
  | Settled_evidence evidence ->
      match evidence.judge with
      | Error _ -> Error "settled Fusion evidence requires a successful final judge"
      | Ok synthesis ->
          Ok (Delivery_settled
                { decision = synthesis.decision; resolved_answer = synthesis.resolved_answer })

let delivery_to_json = function
  | Delivery_degraded reason ->
      let kind, fields = delivery_reason_fields reason in
      let value = function
        | Public_text text -> `String text
        | Public_count count -> `Int count
      in
      `Assoc ["outcome", `String "degraded";
              "reason",
              `Assoc (("kind", `String kind) :: List.map (fun (key, v) -> key, value v) fields)]
  | Delivery_settled {decision; resolved_answer} ->
      `Assoc ["outcome", `String "settled";
              "decision", Fusion_judge_parse.decision_to_wire decision;
              "resolved_answer", `String resolved_answer]

let delivery_to_text = function
  | Delivery_degraded reason ->
      let kind, fields = delivery_reason_fields reason in
      let value = function
        | Public_text text -> text
        | Public_count count -> string_of_int count
      in
      String.concat " "
        (("Degraded: " ^ kind) :: List.map (fun (key, v) -> key ^ "=" ^ value v) fields)
  | Delivery_settled {decision; resolved_answer} ->
      let detail =
        match decision with
        | Fusion_types.Answer answer -> answer
        | Fusion_types.Recommend {Fusion_types.action; rationale} ->
            "Recommendation: " ^ action ^ "\n" ^ rationale
        | Fusion_types.Insufficient {Fusion_types.missing_for_decision} ->
            "Missing: " ^ String.concat ", " missing_for_decision
      in
      if String.equal resolved_answer "" || String.equal resolved_answer detail then detail
      else resolved_answer ^ "\n" ^ detail

let read_delivery_result ~masc_dir ~run_id ~expected_digest =
  Result.map delivery_to_json (read_delivery ~masc_dir ~run_id ~expected_digest)

let read_delivery_text ~masc_dir ~run_id ~expected_digest =
  Result.map delivery_to_text (read_delivery ~masc_dir ~run_id ~expected_digest)
