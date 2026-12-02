module Types = Masc_domain

open Masc
open Test_operator_control_support

let test_digest_workspace_prefers_fresh_operator_judgment () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      ignore (Workspace.bind_session config ~agent_name:"operator" ~capabilities:[] ());
      record_operator_judgment config ~surface:Operator_judgment.Command_namespace
        ~target_type:Operator_judgment.Workspace ~target_id:None
        ~summary:"Pause the namespace before taking any destructive action."
        ~recommended_action:
          (`Assoc
            [
              ("action_kind", `String "pause_workspace");
              ("resolved_tool", `String "masc_operator_confirm");
              ( "target_type"
              , `String Operator_action_constants.workspace_target_type );
              ("target_id", `Null);
              ("reason", `String "operator judge requires manual gate");
              ("payload_preview", `Assoc [ ("reason", `String "manual review") ]);
            ])
        ~fresh_for_sec:90.0 ();
      Alcotest.(check int) "stored judgments" 1
        (List.length (Operator_judgment.load_all config));
      (match
         Operator_judgment.latest_active config ~surface:Operator_judgment.Command_namespace
           ~target_type:Operator_judgment.Workspace ~target_id:None
       with
      | Some _ -> ()
      | None ->
          Alcotest.failf "expected workspace judgment in %s"
            (Operator_judgment.judgments_path config));
      let broken = Keeper_types_profile.keeper_meta_path config "unread-metadata" in
      (match Fs_compat.save_file_atomic broken "{" with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      let ctx = operator_ctx env sw config "operator" in
      let read () =
        match Operator_control.observe ~actor:"operator" ctx with
        | Ok observation -> observation
        | Error err -> Alcotest.fail err
      in
      let observation = read () in
      (match observation.completeness with
       | Dashboard_projection_read.Partial _ -> ()
       | Complete -> Alcotest.fail "Digest settled its actual failed metadata read");
      let digest = observation.json in
      Alcotest.(check string) "judgment owner" "operator_keeper"
        Yojson.Safe.Util.(digest |> member "judgment_owner" |> to_string);
      Alcotest.(check bool) "authoritative judgment available" true
        Yojson.Safe.Util.
          (digest |> member "authoritative_judgment_available" |> to_bool);
      Alcotest.(check string) "active guidance layer" "judgment"
        Yojson.Safe.Util.(digest |> member "active_guidance_layer" |> to_string);
      Alcotest.(check string) "active summary from judgment"
        "Pause the namespace before taking any destructive action."
        Yojson.Safe.Util.
          (digest |> member "active_summary" |> member "summary" |> to_string);
      let recommended_actions =
        Yojson.Safe.Util.(digest |> member "recommended_actions" |> to_list)
      in
      Alcotest.(check int) "authoritative action reaches top-level projection" 1
        (List.length recommended_actions);
      (match recommended_actions with
       | action :: _ ->
         Alcotest.(check string) "top-level action comes from judgment"
           "pause_workspace"
           Yojson.Safe.Util.(action |> member "action_kind" |> to_string)
       | [] -> Alcotest.fail "expected one authoritative recommendation");
      Alcotest.(check bool) "top-level recommendation summary is authoritative"
        true
        Yojson.Safe.Util.
          (digest |> member "recommendation_summary" |> member "authoritative"
          |> to_bool);
      Alcotest.(check bool) "judgment present" true
        (Yojson.Safe.Util.member "judgment" digest <> `Null);
      Sys.remove broken;
      match (read ()).completeness with
      | Dashboard_projection_read.Complete -> ()
      | Partial detail -> Alcotest.fail ("Digest stayed partial after raw repair: " ^ detail))

let test_digest_workspace_ignores_stale_operator_judgment () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      ignore (Workspace.bind_session config ~agent_name:"operator" ~capabilities:[] ());
      record_operator_judgment config ~surface:Operator_judgment.Command_namespace
        ~target_type:Operator_judgment.Workspace ~target_id:None
        ~summary:"This judgment is stale." ~fresh_for_sec:(-5.0) ();
      let ctx = operator_ctx env sw config "operator" in
      let digest =
        match Operator_control.digest_json ~actor:"operator" ctx with
        | Ok json -> json
        | Error err -> Alcotest.fail err
      in
      Alcotest.(check string) "judgment owner fallback" "fallback_read_model"
        Yojson.Safe.Util.(digest |> member "judgment_owner" |> to_string);
      Alcotest.(check bool) "authoritative judgment unavailable" false
        Yojson.Safe.Util.
          (digest |> member "authoritative_judgment_available" |> to_bool);
      Alcotest.(check string) "active guidance layer fallback" "fallback"
        Yojson.Safe.Util.(digest |> member "active_guidance_layer" |> to_string);
      Alcotest.(check bool) "judgment missing" true
        (Yojson.Safe.Util.member "judgment" digest = `Null);
      Alcotest.(check int) "stale judgment cannot leave fallback actions" 0
        Yojson.Safe.Util.(digest |> member "recommended_actions" |> to_list |> List.length);
      Alcotest.(check int) "stale judgment recommendation summary is empty" 0
        Yojson.Safe.Util.
          (digest |> member "recommendation_summary" |> member "count" |> to_int))

let test_guidance_ignores_unsupported_target_type () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      record_operator_judgment config ~surface:Operator_judgment.Command_namespace
        ~target_type:Operator_judgment.Workspace ~target_id:None
        ~summary:"Root guidance must not leak to keeper targets."
        ~fresh_for_sec:90.0 ();
      let fields =
        Operator_digest_guidance.active_guidance ~now:(Time_compat.now ()) ~config
          ~target_type:"keeper" ~target_id:None
          ~fallback_observation_summary:(`Assoc [ ("count", `Int 0) ])
          ~empty_recommendation_summary:(`Assoc [ ("count", `Int 0) ])
      in
      let guidance = `Assoc fields.fields in
      Alcotest.(check string) "judgment owner fallback" "fallback_read_model"
        Yojson.Safe.Util.(guidance |> member "judgment_owner" |> to_string);
      Alcotest.(check bool) "authoritative judgment unavailable" false
        Yojson.Safe.Util.
          (guidance |> member "authoritative_judgment_available" |> to_bool);
      Alcotest.(check string) "active guidance layer fallback" "fallback"
        Yojson.Safe.Util.(guidance |> member "active_guidance_layer" |> to_string);
      Alcotest.(check bool) "judgment missing" true
        (Yojson.Safe.Util.member "judgment" guidance = `Null);
      Alcotest.(check int) "fallback cannot synthesize actions" 0
        (List.length fields.recommended_actions))

(* Each surface carries its own freshness default: a namespace judgment goes
   stale in 60s, an intervention in 300s. Nothing else pins the two values,
   so collapsing or swapping them would be invisible. A window the caller
   sets to zero or less is refused. *)
let test_judgment_freshness_default_is_per_surface () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator-judge"));
      let ctx = operator_ctx env sw config "operator-judge" in
      let ttl_for surface =
        match
          Operator_control.judgment_write_json ctx
            (`Assoc
              [ ("surface", `String surface)
              ; ("target_type", `String "workspace")
              ; ("summary", `String "default freshness probe")
              ; ("confidence", `Float 0.5)
              ; ("evidence_refs", `List [])
              ])
        with
        | Error err -> Alcotest.fail err
        | Ok json ->
          let open Yojson.Safe.Util in
          let judgment = json |> member "judgment" in
          let generated = judgment |> member "generated_at_unix" |> to_float in
          let fresh_until = judgment |> member "fresh_until_unix" |> to_float in
          Float.round (fresh_until -. generated)
      in
      Alcotest.(check (float 0.5))
        "command.namespace default ttl" 60.0 (ttl_for "command.namespace");
      Alcotest.(check (float 0.5))
        "intervene default ttl" 300.0 (ttl_for "intervene");
      match
        Operator_control.judgment_write_json ctx
          (`Assoc
            [ ("surface", `String "intervene")
            ; ("target_type", `String "workspace")
            ; ("summary", `String "zero freshness probe")
            ; ("confidence", `Float 0.5)
            ; ("fresh_ttl_sec", `Int 0)
            ])
      with
      | Error err ->
        Alcotest.(check string) "zero ttl is refused"
          "fresh_ttl_sec must be at least 1" err
      | Ok _ -> Alcotest.fail "a zero freshness window was recorded")

let test_operator_judgment_write_and_latest_roundtrip () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator-judge"));
      let ctx = operator_ctx env sw config "operator-judge" in
      let written =
        match
          Operator_control.judgment_write_json ctx
            (`Assoc
              [
                ("surface", `String "command.namespace");
                ("target_type", `String "workspace");
                ("summary", `String "Operator judge requests a human checkpoint.");
                ("confidence", `Float 0.88);
                ("fresh_ttl_sec", `Int 90);
                ("evidence_refs", `List [ `String "trace:opsd-1" ]);
              ])
        with
        | Ok json -> json
        | Error err -> Alcotest.fail err
      in
      Alcotest.(check string) "write ok" "ok"
        Yojson.Safe.Util.(written |> member "status" |> to_string);
      let latest =
        match
          Operator_control.judgment_latest_json ctx
            (`Assoc
              [ ("surface", `String "command.namespace"); ("target_type", `String "workspace") ])
        with
        | Ok json -> json
        | Error err -> Alcotest.fail err
      in
      Alcotest.(check string) "latest ok" "ok"
        Yojson.Safe.Util.(latest |> member "status" |> to_string);
      Alcotest.(check string) "latest summary"
        "Operator judge requests a human checkpoint."
        Yojson.Safe.Util.(latest |> member "judgment" |> member "summary" |> to_string))

(* A body [keeper_name] used to become the judgment's writer, so any caller
   could record a judgment as another keeper. The writer is the caller's
   authenticated name whatever the body says. *)
let test_operator_judgment_writer_is_the_caller () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator-judge"));
      let ctx = operator_ctx env sw config "operator-judge" in
      match
        Operator_control.judgment_write_json ctx
          (`Assoc
            [ ("surface", `String "command.namespace")
            ; ("target_type", `String "workspace")
            ; ("summary", `String "Writer comes from the credential.")
            ; ("confidence", `Float 0.7)
            ; ("keeper_name", `String "someone-else")
            ])
      with
      | Error err -> Alcotest.fail err
      | Ok json ->
        Alcotest.(check string) "writer is the authenticated caller"
          "operator-judge"
          Yojson.Safe.Util.(json |> member "judgment" |> member "keeper_name" |> to_string))

let test_operator_judgment_rejects_retired_target_type_aliases () =
  Alcotest.(check bool)
    "namespace no longer parses"
    true
    (Option.is_none (Operator_judgment.target_type_of_string "namespace"));
  Alcotest.(check (result string string))
    "digest rejects namespace"
    (Error Operator_action_constants.workspace_target_type_error)
    (Operator_digest_types.normalize_digest_target_type (Some "namespace"));
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator-judge"));
      let ctx = operator_ctx env sw config "operator-judge" in
      match
        Operator_control.judgment_write_json ctx
          (`Assoc
            [
              ("surface", `String "command.namespace");
              ("target_type", `String "namespace");
              ("summary", `String "Retired alias must be rejected.");
            ])
      with
      | Ok _ -> Alcotest.fail "namespace target_type should be rejected"
      | Error err ->
          Alcotest.(check string)
            "write rejects namespace"
            Operator_action_constants.workspace_target_type_error err)

let test_operator_judgment_requires_numeric_timestamps () =
  let base_fields =
    [ ("target_type", `String "workspace")
    ; ("generated_at_unix", `Float 1.0)
    ; ("fresh_until_unix", `Float 2.0)
    ]
  in
  let without key = `Assoc (List.remove_assoc key base_fields) in
  Alcotest.(check (result reject string))
    "missing generated timestamp is rejected"
    (Error "missing generated_at_unix")
    (Operator_judgment.of_yojson (without "generated_at_unix"));
  Alcotest.(check (result reject string))
    "missing freshness timestamp is rejected"
    (Error "missing fresh_until_unix")
    (Operator_judgment.of_yojson (without "fresh_until_unix"));
  let invalid =
    `Assoc
      (("generated_at_unix", `String "1970-01-01T00:00:01Z")
       :: List.remove_assoc "generated_at_unix" base_fields)
  in
  Alcotest.(check (result reject string))
    "display timestamp is not silently reparsed"
    (Error "invalid generated_at_unix")
    (Operator_judgment.of_yojson invalid)

(* Every member [record] writes is required on read. A missing [surface] used
   to read as [""], a key no lookup matches, and a non-string evidence ref was
   dropped without a word. *)
let test_operator_judgment_requires_every_written_member () =
  let complete =
    [ ("judgment_id", `String "judg-1")
    ; ("surface", `String "command.namespace")
    ; ("target_type", `String "workspace")
    ; ("target_id", `Null)
    ; ("summary", `String "summary")
    ; ("confidence", `Float 0.5)
    ; ("generated_at", `String "1970-01-01T00:00:01Z")
    ; ("generated_at_unix", `Float 1.0)
    ; ("fresh_until", `String "1970-01-01T00:00:02Z")
    ; ("fresh_until_unix", `Float 2.0)
    ; ("keeper_name", `String "operator-judge")
    ; ("model_name", `Null)
    ; ("runtime_name", `Null)
    ; ("evidence_refs", `List [])
    ; ("recommended_action", `Null)
    ; ("supersedes", `List [])
    ; ("fallback_used", `Bool false)
    ; ("disagreement_with_truth", `Bool false)
    ]
  in
  Alcotest.(check bool) "a complete record reads" true
    (Result.is_ok (Operator_judgment.of_yojson (`Assoc complete)));
  Alcotest.(check (result reject string))
    "missing surface is rejected"
    (Error "missing surface")
    (Operator_judgment.of_yojson (`Assoc (List.remove_assoc "surface" complete)));
  Alcotest.(check (result reject string))
    "a non-string evidence ref is rejected"
    (Error "invalid evidence_refs")
    (Operator_judgment.of_yojson
       (`Assoc
         (("evidence_refs", `List [ `Int 1 ])
          :: List.remove_assoc "evidence_refs" complete)))

(* [confidence] used to default to 0.5 when omitted and was clamped into range
   on the way to disk. Both spellings put a number the judge never stated into
   the operator digest, next to ["authoritative": true]. No code compares the
   value, so a fabricated one is indistinguishable from a stated one — the
   operator is the only reader, and they cannot tell. *)
let test_operator_judgment_requires_stated_confidence () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator-judge"));
      let ctx = operator_ctx env sw config "operator-judge" in
      let write confidence_fields =
        Operator_control.judgment_write_json ctx
          (`Assoc
            ([ ("surface", `String "command.namespace");
               ("target_type", `String "workspace");
               ("summary", `String "Judgment without a stated confidence.") ]
             @ confidence_fields))
      in
      List.iter
        (fun (label, fields) ->
          match write fields with
          | Error message ->
            Alcotest.(check bool)
              (label ^ " names the field") true
              (Astring.String.is_infix ~affix:"confidence" message)
          | Ok _ -> Alcotest.failf "%s must be rejected, got Ok" label)
        [ ("omitted confidence", []);
          ("string confidence", [ ("confidence", `String "0.9") ]);
          ("null confidence", [ ("confidence", `Null) ]);
          ("negative confidence", [ ("confidence", `Float (-0.1)) ]);
          ("confidence above one", [ ("confidence", `Float 1.1) ]) ];
      (* An integer 1 is a number a JSON encoder may emit for 1.0. *)
      match write [ ("confidence", `Int 1) ] with
      | Ok _ -> ()
      | Error message -> Alcotest.failf "integer confidence must be accepted: %s" message)


let test_guidance_retains_the_observed_authority_deadline () =
  Eio_main.run (fun env ->
    ensure_fs env;
    let base_dir = temp_dir () in
    Fun.protect ~finally:(fun () -> cleanup_dir base_dir) (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:None);
      let confidence = match Operator_judgment.Confidence.of_float 0.91 with
        | Some confidence -> confidence | None -> Alcotest.fail "invalid fixture confidence" in
      ignore (Operator_judgment.record config ~surface:Operator_judgment.Command_namespace
        ~target_type:Operator_judgment.Workspace ~target_id:None ~summary:"Exact authority expiry"
        ~confidence ~generated_at:"1970-01-01T00:01:40Z" ~generated_at_unix:100.0
        ~fresh_until:"1970-01-01T00:01:50Z" ~fresh_until_unix:110.0
        ~keeper_name:"source-judge" ~recommended_action:(`Assoc ["action_kind", `String "recorded-action"]) ());
      let observe now = Operator_digest_guidance.active_guidance ~now ~config
          ~target_type:"workspace" ~target_id:None
          ~fallback_observation_summary:(`Assoc []) ~empty_recommendation_summary:(`Assoc []) in
      let before = observe 109.0 in
      Alcotest.(check int) "fresh authority supplies its actual action" 1 (List.length before.recommended_actions);
      Alcotest.(check (option (float 0.0))) "deadline is the numeric source authority" (Some 110.0) before.next_deadline_unix;
      let after = observe 110.0 in
      Alcotest.(check int) "at exact strict expiry no recorded action remains" 0 (List.length after.recommended_actions);
      Alcotest.(check (option (float 0.0))) "settled fallback has no display timer" None after.next_deadline_unix))

let test_selected_tool_host_attention_keeps_its_strict_deadline () =
  let failure = Failure_envelope.tool_host_failure ~agent_name:"source-agent"
      ~client_name:"source-client" ~tool_name:"source-tool" ~transport:"test"
      ~cause:Failure_envelope.Tool_host_timeout ~message:"isolated source failure" () in
  let row seq at : Log.Ring.entry = {seq; ts = Masc_domain.iso8601_of_unix_seconds at;
    level = Log.Error; source = Log.Structured; module_name = Failure_envelope.tool_host_log_module_name;
    keeper_name = None; turn_id = None; message = "isolated source failure";
    details = Failure_envelope.attach_to_details (`Assoc []) failure;
    category = None; diagnostic_kind = None; diagnostic_recorded = true} in
  let latest = row 2 101.0 and duplicate = row 1 100.0 in
  let observe now rows = Operator_digest.For_testing.tool_host_attention_observation ~now rows in
  let items, deadline = observe 1001.0 [latest; duplicate] in
  Alcotest.(check int) "the selected newest fingerprint is still inside its inclusive window" 1 (List.length items);
  let at = match deadline with
    | Some at -> at | None -> Alcotest.fail "selected attention lost its expiry" in
  Alcotest.(check bool) "strict age transition is just beyond 900" true (at > 1001.0);
  let settled, next = observe at [latest; duplicate] in
  Alcotest.(check int) "the actual deadline removes the selected attention" 0 (List.length settled);
  Alcotest.(check (option (float 0.0))) "expired rows cannot schedule endless reads" None next;
  let unrelated = {latest with module_name = "Dashboard"} in
  let ignored, next = observe 105.0 [unrelated; {latest with ts = "unread timestamp"}] in
  Alcotest.(check int) "unrelated and unread log rows carry no attention" 0 (List.length ignored);
  Alcotest.(check (option (float 0.0))) "unselected log rows carry no deadline" None next

let tests =
  [
    Alcotest.test_case "digest prefers fresh operator judgment" `Quick
      test_digest_workspace_prefers_fresh_operator_judgment;
    Alcotest.test_case "digest ignores stale operator judgment" `Quick
      test_digest_workspace_ignores_stale_operator_judgment;
    Alcotest.test_case "guidance ignores unsupported target type" `Quick
      test_guidance_ignores_unsupported_target_type;
    Alcotest.test_case "freshness default is per surface" `Quick
      test_judgment_freshness_default_is_per_surface;
    Alcotest.test_case "operator judgment write/latest roundtrip" `Quick
      test_operator_judgment_write_and_latest_roundtrip;
    Alcotest.test_case "judgment writer is the caller" `Quick
      test_operator_judgment_writer_is_the_caller;
    Alcotest.test_case "rejects retired target type aliases" `Quick
      test_operator_judgment_rejects_retired_target_type_aliases;
    Alcotest.test_case "requires numeric timestamps" `Quick
      test_operator_judgment_requires_numeric_timestamps;
    Alcotest.test_case "requires every written member" `Quick
      test_operator_judgment_requires_every_written_member;
    Alcotest.test_case "requires a stated confidence" `Quick
      test_operator_judgment_requires_stated_confidence;
    Alcotest.test_case "guidance retains exact source authority expiry" `Quick
      test_guidance_retains_the_observed_authority_deadline;
    Alcotest.test_case "selected tool-host attention retains strict policy expiry" `Quick
      test_selected_tool_host_attention_keeps_its_strict_deadline;
  ]

let () = Alcotest.run "operator_control_judgment" [ ("operator_control_judgment", tests) ]
