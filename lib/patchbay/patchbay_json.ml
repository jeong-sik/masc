(* Strict JSON reading: no [Yojson.Safe.Util], every reader returns the path
   of the value it could not take, and a field nobody named is an error. *)

open Result.Syntax

let expect_json_assoc ~ctx :
    Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result = function
  | `Assoc fields -> Ok fields
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as v
    ->
      Error (Printf.sprintf "%s: expected object, got %s" ctx (Shared_types.Json_kind.name v))

let expect_json_list ~ctx : Yojson.Safe.t -> (Yojson.Safe.t list, string) result
    = function
  | `List items -> Ok items
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) as
    v ->
      Error (Printf.sprintf "%s: expected array, got %s" ctx (Shared_types.Json_kind.name v))

let expect_json_string ~ctx : Yojson.Safe.t -> (string, string) result =
  function
  | `String s -> Ok s
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as v
    ->
      Error (Printf.sprintf "%s: expected string, got %s" ctx (Shared_types.Json_kind.name v))

let expect_json_string_opt ~ctx :
    Yojson.Safe.t -> (string option, string) result = function
  | `Null -> Ok None
  | `String s -> Ok (Some s)
  | (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as v ->
      Error
        (Printf.sprintf "%s: expected string or null, got %s" ctx (Shared_types.Json_kind.name v))

let expect_json_float_opt ~ctx :
    Yojson.Safe.t -> (float option, string) result = function
  | `Null -> Ok None
  | `Float f ->
      if Float.is_finite f then
        Ok (Some f)
      else
        Error (Printf.sprintf "%s: float must be finite" ctx)
  | `Int n -> Ok (Some (float_of_int n))
  | (`Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _) as v ->
      Error
        (Printf.sprintf "%s: expected number or null, got %s" ctx (Shared_types.Json_kind.name v))

let check_allowed_fields ~ctx ~allowed fields =
  let rec loop seen = function
    | [] -> Ok ()
    | (k, _) :: rest ->
        if List.exists (String.equal k) seen then
          Error (Printf.sprintf "%s: duplicate field '%s'" ctx k)
        else if not (List.exists (String.equal k) allowed) then
          Error (Printf.sprintf "%s: unknown field '%s'" ctx k)
        else
          loop (k :: seen) rest
  in
  loop [] fields

let require_field ~ctx fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "%s: missing required field '%s'" ctx key)

let require_string ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_string ~ctx:(ctx ^ "." ^ key) v

let require_non_blank_string ~ctx fields key =
  let* s = require_string ~ctx fields key in
  if String_util.is_blank s then
    Error (Printf.sprintf "%s.%s: must not be blank" ctx key)
  else
    Ok s

let require_non_blank_string_opt ~ctx fields key =
  let* v = require_field ~ctx fields key in
  let* opt = expect_json_string_opt ~ctx:(ctx ^ "." ^ key) v in
  match opt with
  | None -> Ok None
  | Some s ->
      if String_util.is_blank s then
        Error (Printf.sprintf "%s.%s: must not be blank when non-null" ctx key)
      else
        Ok (Some s)

let require_patch_id ~ctx fields key =
  let* raw = require_string ~ctx fields key in
  match Patchbay_toml.validate_patch_id raw with
  | Ok id -> Ok id
  | Error msg -> Error (Printf.sprintf "%s.%s: %s" ctx key msg)

let require_float_opt ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_float_opt ~ctx:(ctx ^ "." ^ key) v

let require_list ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_list ~ctx:(ctx ^ "." ^ key) v

let map_result_indexed fn items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | x :: xs ->
        let* v = fn idx x in
        loop (idx + 1) (v :: acc) xs
  in
  loop 0 [] items

let payload_ref_to_yojson (r : Patchbay_first_class.payload_ref) : Yojson.Safe.t =
  `Assoc
    [
      ("kind", `String (Patchbay_first_class.payload_ref_kind_to_string r.kind));
      ("id", `String r.id);
      ("revision_digest", `String r.revision_digest);
    ]

let payload_ref_of_yojson ~ctx j =
  let* fields = expect_json_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx ~allowed:[ "kind"; "id"; "revision_digest" ]
      fields
  in
  let* kind_raw = require_string ~ctx fields "kind" in
  let* kind =
    match Patchbay_first_class.payload_ref_kind_of_string kind_raw with
    | Some k -> Ok k
    | None -> Error (Printf.sprintf "%s.kind: unknown kind '%s'" ctx kind_raw)
  in
  let* id = require_non_blank_string ~ctx fields "id" in
  let+ revision_digest =
    require_non_blank_string ~ctx fields "revision_digest"
  in
  { Patchbay_first_class.kind; id; revision_digest }

let module_addr_to_yojson (a : Patchbay_first_class.module_addr) : Yojson.Safe.t =
  `String (Patchbay_first_class.module_addr_to_string a)

let module_addr_of_yojson ~ctx j =
  let* raw = expect_json_string ~ctx j in
  match Patchbay_first_class.parse_module_addr raw with
  | Ok addr -> Ok addr
  | Error msg -> Error (Printf.sprintf "%s: %s" ctx msg)

let trigger_fact_to_yojson (f : Patchbay_signal.trigger_fact) : Yojson.Safe.t =
  match f with
  | Patchbay_signal.Tool_called { tool_name } ->
      `Assoc
        [ ("kind", `String "tool_called"); ("tool_name", `String tool_name) ]
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      `Assoc
        [ ("kind", `String "tool_succeeded"); ("tool_name", `String tool_name) ]
  | Patchbay_signal.Tool_failed { tool_name } ->
      `Assoc
        [ ("kind", `String "tool_failed"); ("tool_name", `String tool_name) ]
  | Patchbay_signal.Turn_closed -> `Assoc [ ("kind", `String "turn_closed") ]
  | Patchbay_signal.Approval { moment; tool_name } ->
      `Assoc
        [
          ("kind", `String "approval");
          ( "moment",
            `String (Patchbay_signal.approval_moment_to_string moment) );
          ("tool_name", `String tool_name);
        ]
  | Patchbay_signal.Task_submitted ->
      `Assoc [ ("kind", `String "task_submitted") ]
  | Patchbay_signal.Task_created ->
      `Assoc [ ("kind", `String "task_created") ]
  | Patchbay_signal.Task_transitioned transition ->
      `Assoc
        [
          ("kind", `String "task_transitioned");
          ( "to_status",
            `String (Patchbay_signal.task_transition_to_string transition) );
        ]
  | Patchbay_signal.Goal_phase_changed phase ->
      `Assoc
        [
          ("kind", `String "goal_phase_changed");
          ("to_phase", `String (Patchbay_signal.goal_phase_to_string phase));
        ]
  | Patchbay_signal.Goal_measured -> `Assoc [ ("kind", `String "goal_measured") ]
  | Patchbay_signal.Goal_criterion_reviewed ->
      `Assoc [ ("kind", `String "goal_criterion_reviewed") ]
  | Patchbay_signal.Verification_verdict { verdict; producer; flaw_progress } ->
      let base =
        [
          ("kind", `String "verification_verdict");
          ("verdict", `String (Patchbay_signal.verdict_to_string verdict));
        ]
      in
      let producer_field =
        match producer with None -> [] | Some p -> [ ("producer", `String p) ]
      in
      let progress_field =
        match flaw_progress with
        | None -> []
        | Some progress ->
            [
              ( "flaw_progress",
                `String (Patchbay_signal.Flaw_progress.to_string progress) );
            ]
      in
      `Assoc (base @ producer_field @ progress_field)
  | Patchbay_signal.Addon_output_committed { output_id } ->
      `Assoc
        [
          ("kind", `String "addon_output_committed");
          ("output_id", `String output_id);
        ]
  | Patchbay_signal.Addon_exact_requested { output_id } ->
      `Assoc
        [
          ("kind", `String "addon_exact_requested");
          ("output_id", `String output_id);
        ]
  | Patchbay_signal.Addon_action_completed { action_id } ->
      `Assoc
        [
          ("kind", `String "addon_action_completed");
          ("action_id", `String action_id);
        ]
  | Patchbay_signal.Schedule_tick { keeper_name; message } ->
      `Assoc
        [
          ("kind", `String "schedule_tick");
          ("keeper_name", `String keeper_name);
          ("message", `String message);
        ]
  | Patchbay_signal.Group_all_idle ->
      `Assoc [ ("kind", `String "group_all_idle") ]
  | Patchbay_signal.Board_post_published ->
      `Assoc [ ("kind", `String "board_post_published") ]
  | Patchbay_signal.Board_comment_published ->
      `Assoc [ ("kind", `String "board_comment_published") ]
  | Patchbay_signal.Board_upvoted ->
      `Assoc [ ("kind", `String "board_upvoted") ]
  | Patchbay_signal.Panel_settled ->
      `Assoc [ ("kind", `String "panel_settled") ]
  | Patchbay_signal.Panel_degraded ->
      `Assoc [ ("kind", `String "panel_degraded") ]
  | Patchbay_signal.Walk_ended Patchbay_signal.Walk_answered ->
      `Assoc [ ("kind", `String "walk_ended"); ("ending", `String "answered") ]
  | Patchbay_signal.Walk_ended (Patchbay_signal.Walk_blocked reason) ->
      `Assoc
        [
          ("kind", `String "walk_ended");
          ("ending", `String "blocked");
          ("reason", `String (Patch_walk_names.block_reason_name reason));
        ]
  | Patchbay_signal.Walk_ended (Patchbay_signal.Walk_failed failure) ->
      let carried =
        match failure with
        | Patch_walk_laws.Runtime_refused | Walk_error | Review_runtime_refused
        | Review_error | Review_no_verdict | Review_many_verdicts
        | Provider_held () ->
            []
        | Input_too_large size ->
            [ ("size", `String (Patch_walk_names.size_refusal_name size)) ]
        | Model_stopped stop ->
            [ ("stop", `String (Patch_walk_names.model_stop_name stop)) ]
      in
      `Assoc
        (("kind", `String "walk_ended")
        :: ("ending", `String "failed")
        :: ("failure", `String (Patch_walk_names.failure_name failure))
        :: carried)
  | Patchbay_signal.Check_ended { check; ending } ->
      `Assoc
        [
          ("kind", `String "check_ended");
          ("check", `String (Patchbay_first_class.slug_to_string check));
          ("ending", Keeper_check_ending.Event.to_yojson ending);
        ]
  | Patchbay_signal.Connector_message writer ->
      `Assoc [ ("kind", `String "connector_message");
               ("writer", `String (Outside_text_vocabulary.standing writer)) ]
  | Patchbay_signal.Connector_answer writer ->
      `Assoc [ ("kind", `String "connector_answer");
               ("writer", `String (Outside_text_vocabulary.standing writer)) ]
  | Patchbay_signal.Owner_mentioned { channel_id } ->
      `Assoc [ ("kind", `String "owner_mentioned"); ("channel_id", `String channel_id) ]
  | Patchbay_signal.Tool_input { tool_name; does } ->
      `Assoc
        [
          ("kind", `String "tool_input");
          ("tool_name", `String tool_name);
          ("does", `String (Outside_text_vocabulary.effect_name does));
        ]

let trigger_fact_of_yojson ~ctx j =
  let connector fields make =
    let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "writer" ] fields in
    let* raw = require_string ~ctx fields "writer" in
    match Outside_text_vocabulary.channel_writer_named raw with
    | Some writer -> Ok (make writer)
    | None -> Error (Printf.sprintf "%s.writer: unknown channel writer %S" ctx raw)
  in
  let only_kind fields value =
    let+ () = check_allowed_fields ~ctx ~allowed:[ "kind" ] fields in
    value
  in
  let* fields = expect_json_assoc ~ctx j in
  let* kind = require_string ~ctx fields "kind" in
  match kind with
  | "tool_called" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name" ] fields
      in
      let+ tool_name = require_non_blank_string ~ctx fields "tool_name" in
      Patchbay_signal.Tool_called { tool_name }
  | "tool_succeeded" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name" ] fields
      in
      let+ tool_name = require_non_blank_string ~ctx fields "tool_name" in
      Patchbay_signal.Tool_succeeded { tool_name }
  | "tool_failed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name" ] fields
      in
      let+ tool_name = require_non_blank_string ~ctx fields "tool_name" in
      Patchbay_signal.Tool_failed { tool_name }
  | "turn_closed" -> only_kind fields Patchbay_signal.Turn_closed
  | "approval" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "moment"; "tool_name" ]
          fields
      in
      let* raw = require_string ~ctx fields "moment" in
      let* tool_name = require_non_blank_string ~ctx fields "tool_name" in
      (match Patchbay_signal.approval_moment_of_string raw with
      | Some moment -> Ok (Patchbay_signal.Approval { moment; tool_name })
      | None -> Error (Printf.sprintf "%s.moment: unknown moment '%s'" ctx raw))
  | "task_submitted" -> only_kind fields Patchbay_signal.Task_submitted
  | "task_created" -> only_kind fields Patchbay_signal.Task_created
  | "task_transitioned" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "to_status" ] fields
      in
      let* raw = require_string ~ctx fields "to_status" in
      (match Patchbay_signal.task_transition_of_string raw with
      | Some transition -> Ok (Patchbay_signal.Task_transitioned transition)
      | None ->
          Error (Printf.sprintf "%s.to_status: unknown status '%s'" ctx raw))
  | "goal_phase_changed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "to_phase" ] fields
      in
      let* raw = require_string ~ctx fields "to_phase" in
      (match Patchbay_signal.goal_phase_of_string raw with
      | Some phase -> Ok (Patchbay_signal.Goal_phase_changed phase)
      | None -> Error (Printf.sprintf "%s.to_phase: unknown phase '%s'" ctx raw))
  | "verification_verdict" ->
      let* () =
        check_allowed_fields ~ctx
          ~allowed:[ "kind"; "verdict"; "producer"; "flaw_progress" ] fields
      in
      let* raw = require_string ~ctx fields "verdict" in
      let* producer =
        match List.assoc_opt "producer" fields with
        | None -> Ok None
        | Some v -> (
            let* opt = expect_json_string_opt ~ctx:(ctx ^ ".producer") v in
            match opt with
            | None -> Ok None
            | Some s ->
                if String_util.is_blank s then
                  Error
                    (Printf.sprintf
                       "%s.producer: must not be blank when non-null" ctx)
                else
                  Ok (Some s))
      in
      let* flaw_progress =
        match List.assoc_opt "flaw_progress" fields with
        | None -> Ok None
        | Some v -> (
            let* raw = expect_json_string ~ctx:(ctx ^ ".flaw_progress") v in
            match Patchbay_signal.Flaw_progress.of_string raw with
            | Some progress -> Ok (Some progress)
            | None ->
                Error
                  (Printf.sprintf "%s.flaw_progress: unknown progress '%s'"
                     ctx raw))
      in
      (match Patchbay_signal.verdict_of_string raw with
      | Some Patchbay_signal.Verdict_rejected ->
          Ok
            (Patchbay_signal.Verification_verdict
               { verdict = Patchbay_signal.Verdict_rejected; producer; flaw_progress })
      (* Only a rejection names its flaws' progress. *)
      | Some Patchbay_signal.Verdict_approved -> (
          match flaw_progress with
          | None ->
              Ok
                (Patchbay_signal.Verification_verdict
                   {
                     verdict = Patchbay_signal.Verdict_approved;
                     producer;
                     flaw_progress = None;
                   })
          | Some (_ : Patchbay_signal.Flaw_progress.t) ->
              Error
                (Printf.sprintf "%s.flaw_progress: an approval has none" ctx))
      | None ->
          Error (Printf.sprintf "%s.verdict: unknown verdict '%s'" ctx raw))
  | "addon_output_committed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "output_id" ] fields
      in
      let+ output_id = require_non_blank_string ~ctx fields "output_id" in
      Patchbay_signal.Addon_output_committed { output_id }
  | "addon_exact_requested" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "output_id" ] fields
      in
      let+ output_id = require_non_blank_string ~ctx fields "output_id" in
      Patchbay_signal.Addon_exact_requested { output_id }
  | "addon_action_completed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "action_id" ] fields
      in
      let+ action_id = require_non_blank_string ~ctx fields "action_id" in
      Patchbay_signal.Addon_action_completed { action_id }
  | "schedule_tick" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "keeper_name"; "message" ]
          fields
      in
      let* keeper_name = require_non_blank_string ~ctx fields "keeper_name" in
      let+ message = require_string ~ctx fields "message" in
      Patchbay_signal.Schedule_tick { keeper_name; message }
  | "goal_measured" -> only_kind fields Patchbay_signal.Goal_measured
  | "goal_criterion_reviewed" ->
      only_kind fields Patchbay_signal.Goal_criterion_reviewed
  | "group_all_idle" -> only_kind fields Patchbay_signal.Group_all_idle
  | "board_post_published" ->
      only_kind fields Patchbay_signal.Board_post_published
  | "board_comment_published" ->
      only_kind fields Patchbay_signal.Board_comment_published
  | "board_upvoted" -> only_kind fields Patchbay_signal.Board_upvoted
  | "panel_settled" -> only_kind fields Patchbay_signal.Panel_settled
  | "panel_degraded" -> only_kind fields Patchbay_signal.Panel_degraded
  | "walk_ended" -> (
      let* ending = require_string ~ctx fields "ending" in
      let only names =
        check_allowed_fields ~ctx ~allowed:("kind" :: "ending" :: names) fields
      in
      let named field of_name =
        let* raw = require_string ~ctx fields field in
        Option.to_result (of_name raw)
          ~none:(Printf.sprintf "%s.%s: unknown %s '%s'" ctx field field raw)
      in
      match ending with
      | "answered" ->
          let+ () = only [] in
          Patchbay_signal.Walk_ended Patchbay_signal.Walk_answered
      | "blocked" ->
          let* () = only [ "reason" ] in
          let+ reason = named "reason" Patch_walk_names.block_reason_of_name in
          Patchbay_signal.Walk_ended (Patchbay_signal.Walk_blocked reason)
      | "failed" ->
          let* read = named "failure" Patch_walk_names.failure_of_name in
          let+ failure =
            match read with
            | Patch_walk_names.Complete failure ->
                let+ () = only [ "failure" ] in
                failure
            | Needs_time with_time ->
                let+ () = only [ "failure" ] in
                with_time ()
            | Needs_size with_size ->
                let* () = only [ "failure"; "size" ] in
                let+ size = named "size" Patch_walk_names.size_refusal_of_name in
                with_size size
            | Needs_stop with_stop ->
                let* () = only [ "failure"; "stop" ] in
                let+ stop = named "stop" Patch_walk_names.model_stop_of_name in
                with_stop stop
          in
          Patchbay_signal.Walk_ended (Patchbay_signal.Walk_failed failure)
      | other ->
          Error (Printf.sprintf "%s.ending: unknown walk ending '%s'" ctx other))
  | "check_ended" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "check"; "ending" ] fields
      in
      let within field = Result.map_error (Printf.sprintf "%s.%s: %s" ctx field) in
      let* raw = require_string ~ctx fields "check" in
      let* check = within "check" (Patchbay_first_class.validate_slug raw) in
      let* ending_json = require_field ~ctx fields "ending" in
      let+ ending =
        within "ending" (Keeper_check_ending.Event.of_yojson ending_json)
      in
      Patchbay_signal.Check_ended { check; ending }
  | "connector_message" -> connector fields (fun writer -> Patchbay_signal.Connector_message writer)
  | "connector_answer" -> connector fields (fun writer -> Patchbay_signal.Connector_answer writer)
  | "owner_mentioned" ->
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "channel_id" ] fields in
      let+ channel_id = require_non_blank_string ~ctx fields "channel_id" in
      Patchbay_signal.Owner_mentioned { channel_id }
  | "tool_input" ->
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name"; "does" ] fields in
      let* tool_name = require_non_blank_string ~ctx fields "tool_name" in
      let* raw = require_string ~ctx fields "does" in
      let+ does =
        Option.to_result (Outside_text_vocabulary.effect_named raw)
          ~none:(Printf.sprintf "%s.does: unknown effect %S" ctx raw)
      in
      Patchbay_signal.Tool_input { tool_name; does }
  | other ->
      Error (Printf.sprintf "%s.kind: unknown trigger_fact '%s'" ctx other)

let envelope_to_yojson (env : Patchbay_signal.trigger_envelope) : Yojson.Safe.t
    =
  `Assoc
    [
      ("event_id", `String env.event_id);
      ("source", module_addr_to_yojson env.source);
      ("subject_key", `String env.subject_key);
      ("fact", trigger_fact_to_yojson env.fact);
      ("refs", `List (List.map payload_ref_to_yojson env.refs));
      ( "actor",
        match env.actor with
        | None -> `Null
        | Some a -> `String a );
    ]

let envelope_of_yojson ~ctx j =
  let* fields = expect_json_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:[ "event_id"; "source"; "subject_key"; "fact"; "refs"; "actor" ]
      fields
  in
  let* event_id = require_non_blank_string ~ctx fields "event_id" in
  let* source_v = require_field ~ctx fields "source" in
  let* source = module_addr_of_yojson ~ctx:(ctx ^ ".source") source_v in
  let* subject_key = require_non_blank_string ~ctx fields "subject_key" in
  let* fact_v = require_field ~ctx fields "fact" in
  let* fact = trigger_fact_of_yojson ~ctx:(ctx ^ ".fact") fact_v in
  let* ref_items = require_list ~ctx fields "refs" in
  let* refs =
    map_result_indexed
      (fun i rj ->
        payload_ref_of_yojson ~ctx:(Printf.sprintf "%s.refs[%d]" ctx i) rj)
      ref_items
  in
  let+ actor = require_non_blank_string_opt ~ctx fields "actor" in
  { Patchbay_signal.event_id; source; subject_key; fact; refs; actor }
