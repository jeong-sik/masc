open Alcotest
open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_audit_log_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let assoc_key_count key = function
  | `Assoc fields ->
      List.length (List.filter (fun (field, _) -> String.equal field key) fields)
  | _ -> 0

let test_non_public_details_deduplicate_canonical_keys () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      Audit_log.log_non_public_tool_call config ~agent_id:"codex"
        ~tool_name:"masc_status" ~disposition:Tool_measurement.Deferred ~error_msg:None
        ~details:
          (`Assoc
             [
               ("surface", `String "overridden");
               ("tool_name", `String "wrong_name");
               ("source", `String "unit_test");
             ])
        ();
      let entry =
        match Masc_test_deps.Audit_rows.read config with
        | [ entry ] -> entry
        | _ -> fail "expected one audit entry"
      in
      check bool "private audit distinguishes deferral" true
        (entry.outcome = Audit_log.Deferred);
      check string "canonical surface wins" "non_public"
        Yojson.Safe.Util.(entry.details |> member "surface" |> to_string);
      check string "canonical tool name wins" "masc_status"
        Yojson.Safe.Util.(entry.details |> member "tool_name" |> to_string);
      check int "surface appears once" 1 (assoc_key_count "surface" entry.details);
      check int "tool_name appears once" 1
        (assoc_key_count "tool_name" entry.details);
      check string "keeps non-canonical fields" "unit_test"
        Yojson.Safe.Util.(entry.details |> member "source" |> to_string))

(** Logs [action] with [details] and returns the fields of the event
    published for it. *)
let published_event ~action ~agent_id details =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      Masc_test_deps.Audit_rows.with_events (fun audit_events ->
        Audit_log.log_action
          (Workspace.default_config base_dir)
          ~agent_id ~action ~details:(`Assoc details)
          ~outcome:Audit_log.Success ();
        match audit_events () with
        | [ event ] ->
          fun key -> Yojson.Safe.Util.(event |> member key |> to_string)
        | events -> failf "expected one audit event, got %d" (List.length events)))

(* The dashboard runtime.toml write logs a RuntimeConfigWrite
   action. Lock the operator-facing event projection: kind/summary/target must
   surface the config path (not the body, which can carry provider secrets).
   Severity must be "warn" even on success: a runtime.toml write rewrites global
   keeper routing (highest-risk surface), so it must rank above routine info
   events in a severity-filtered audit scan. Without this assertion a wildcard
   refactor in [audit_severity] could silently demote it to "info". *)
let test_runtime_config_write_event_projection () =
  let field =
    published_event ~action:Audit_log.RuntimeConfigWrite ~agent_id:"operator"
      [
        ("path", `String "/x/config/runtime.toml");
        ("bytes", `Int 100);
        ("lines", `Int 5);
      ]
  in
  check string "kind" "runtime_config_write" (field "kind");
  check string "summary" "runtime.toml updated: /x/config/runtime.toml"
    (field "summary");
  check string "target" "/x/config/runtime.toml" (field "target");
  check string "severity" "warn" (field "severity")

(* Nothing on disk says that a deleted patch was there, so a scan of the
   warnings has to find the deletion and the patch it names. *)
let test_patch_change_event_projection () =
  let projected action =
    let field =
      published_event ~action:(Audit_log.Patch action) ~agent_id:"operator"
        [ ("patch_id", `String "guests") ]
    in
    List.map field [ "kind"; "target"; "severity" ]
  in
  check (list string) "a deletion" [ "patch_delete"; "guests"; "warn" ]
    (projected Audit_log.Delete_patch);
  check (list string) "a save" [ "patch_save"; "guests"; "info" ]
    (projected Audit_log.Save_patch)

let () =
  run "Audit_log"
    [
      ( "audit_log",
        [
          test_case "non-public details deduplicate canonical keys" `Quick
            test_non_public_details_deduplicate_canonical_keys;
        ] );
      ( "published_event",
        [
          test_case "runtime_config_write event projection" `Quick
            test_runtime_config_write_event_projection;
          test_case "patch change event projection" `Quick
            test_patch_change_event_projection;
        ] );
    ]
