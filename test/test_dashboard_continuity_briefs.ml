open Alcotest
open Dashboard_execution_builders

let yojson = testable Yojson.Safe.pp Yojson.Safe.equal

(* [tool_audit_at] dates the last action now: it comes from the tool call log
   rather than from a keeper-meta mirror of it. *)
(* Liveness is read from two fields now, not from one status word: [paused] is
   a person's decision and [diagnostic.health_state] is an observation. A
   single word cannot carry both. *)
let keeper ?(health = "offline") ?(status = "offline") ?(tool_audit_at = "")
    ?(updated_at = "") ?(keepalive_running = false) ?(turn_count = 0)
    ?(paused = `Bool false) ?(context_ratio = `Null) () =
  `Assoc
    [
      ("name", `String "omega");
      ("keeper_id", `String "k-executor");
      ("diagnostic", `Assoc [ ("health_state", `String health) ]);
      (* Still on the wire and still passed through to the row, but no longer
         read for any decision here. *)
      ("status", `String status);
      ("paused", paused);
      ("keepalive_running", `Bool keepalive_running);
      ("turn_count", `Int turn_count);
      ("updated_at", `String updated_at);
      ("tool_audit_at", `String tool_audit_at);
      ("recent_input_preview", `Null);
      ("recent_output_preview", `Null);
      ("recent_tool_names", `List []);
      ("latest_tool_names", `List []);
      ("latest_action_source", `Null);
      ("context_ratio", context_ratio);
    ]

let state_of row =
  Yojson.Safe.Util.(row.json |> member "state" |> to_string)

let lifecycle_of row =
  Yojson.Safe.Util.(row.json |> member "lifecycle" |> to_string)

let status_of row =
  Yojson.Safe.Util.(row.json |> member "status" |> to_string)

let note_of row =
  Yojson.Safe.Util.(row.json |> member "note" |> to_string)

let build_one k =
  List.hd (build_continuity_briefs ~now_ts:1_000_000_000.0 [ k ])

let test_offline_without_signal_is_critical () =
  let row = build_one (keeper ()) in
  check string "lifecycle" "offline" (lifecycle_of row);
  check string "state" "critical" (state_of row)

let test_offline_with_persisted_action_stays_critical () =
  let row =
    build_one
      (keeper ~tool_audit_at:"2001-09-09T01:46:40Z"
         ~turn_count:1  ())
  in
  check string "lifecycle" "offline" (lifecycle_of row);
  check string "state" "critical" (state_of row)

let test_running_flag_does_not_override_offline_status () =
  let row =
    build_one
      (keeper ~keepalive_running:true
         ~tool_audit_at:"2001-09-09T01:46:40Z" ~turn_count:1
          ())
  in
  check string "status" "offline" (status_of row);
  check string "lifecycle" "offline" (lifecycle_of row);
  check string "state" "critical" (state_of row)

let test_reconciled_active_status_is_healthy_active () =
  let row =
    build_one
      (keeper
         ~health:"healthy"
         ~status:"active"
         ~keepalive_running:true
         ~tool_audit_at:"2001-09-09T01:46:40Z"
         ~turn_count:1
         ())
  in
  (* [status] is passed through untouched; the verdicts below come from
     health. Setting the two independently is what shows they are separate. *)
  check string "status" "active" (status_of row);
  check string "lifecycle" "active" (lifecycle_of row);
  check string "state" "healthy" (state_of row)

(* Health, not the status word, decides whether a keeper is stopped: an
   offline reading is critical even when the row's other signals look fresh. *)
let test_offline_health_is_stopped () =
  let row =
    build_one
      (keeper ~health:"offline" ~status:"offline" ~keepalive_running:true
         ~tool_audit_at:"2001-09-09T01:46:40Z" ~turn_count:1 ())
  in
  check string "lifecycle" "offline" (lifecycle_of row);
  check string "state" "critical" (state_of row)

(* A failing keeper carries every activity signal a working one does, so read
   as live it would land in the healthy branch and say "정상 동작 중" beside a
   failure the keeper still carries. It is not offline either: its keepalive
   runs, so its lifecycle still follows its own activity. *)
let test_failing_health_is_not_healthy () =
  let row =
    build_one
      (keeper ~health:"failing" ~status:"active" ~keepalive_running:true
         ~tool_audit_at:"2001-09-09T01:46:40Z" ~turn_count:4 ())
  in
  check string "state" "critical" (state_of row);
  check string "note" "오류 발생" (note_of row);
  check string "lifecycle" "active" (lifecycle_of row)

(* The operator pauses a keeper that was running a moment ago. Every activity
   signal still looks fresh, so the healthy branch is the one this row falls
   into unless the pause is classified on its own. Reporting a stopped keeper as
   "정상 동작 중" is a worse signal than the offline misread this PR removed. *)
let test_paused_keeper_with_fresh_activity_is_not_healthy () =
  let row =
    build_one
      (keeper
         ~health:"healthy"
         ~status:"paused"
         ~paused:(`Bool true)
         ~tool_audit_at:"2001-09-09T01:46:40Z"
         ~updated_at:"2001-09-09T01:46:40Z"
         ~turn_count:4
         ())
  in
  check string "status" "paused" (status_of row);
  check string "lifecycle" "idle" (lifecycle_of row);
  check string "state" "warning" (state_of row);
  check string "note" "운영자 일시정지" (note_of row)

(* How full the context is stays a number on the row. It does not turn a live
   keeper warning or critical: the continuity row maps no ratio to a state. *)
let test_context_ratio_does_not_change_the_state () =
  let live ratio =
    build_one
      (keeper ~health:"healthy" ~status:"active"
         ~tool_audit_at:"2001-09-09T01:46:40Z" ~context_ratio:ratio ())
  in
  let empty = live `Null in
  List.iter
    (fun ratio ->
      let full = live (`Float ratio) in
      let what = Printf.sprintf "ratio %g" ratio in
      check string (what ^ ": state") (state_of empty) (state_of full);
      check string (what ^ ": note") (note_of empty) (note_of full);
      check string (what ^ ": lifecycle") (lifecycle_of empty) (lifecycle_of full);
      check string (what ^ ": a full context is not a warning") "healthy"
        (state_of full);
      check yojson (what ^ ": the ratio itself is kept") (`Float ratio)
        Yojson.Safe.Util.(full.json |> member "context_ratio"))
    [ 0.5; 0.7; 0.85; 0.95; 1.0 ]

(* A pause is not a liveness failure, so it must not inherit the offline
   verdict either. *)
let test_paused_keeper_is_not_critical () =
  let row = build_one (keeper ~paused:(`Bool true) ()) in
  check string "state" "warning" (state_of row);
  check string "note" "운영자 일시정지" (note_of row)

(* A row this build cannot read is not read as a default. It stays in the list
   as a critical row that names the Keeper and says why. *)
let contains haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec at i = i + n <= h && (String.sub haystack i n = needle || at (i + 1)) in
  at 0

let check_unreadable what row ~reason_mentions =
  check string (what ^ ": the Keeper is named") "omega"
    Yojson.Safe.Util.(row.json |> member "name" |> to_string);
  check string (what ^ ": it is critical") "critical" (state_of row);
  check string (what ^ ": it is a bad tone") "bad"
    Yojson.Safe.Util.(row.json |> member "tone" |> to_string);
  check bool (what ^ ": the reason is given") true
    (contains (note_of row) reason_mentions)

(* Pause is read before health, so a paused keeper never reaches the health
   parse. It must still refuse a health this build cannot read: accepting
   producer drift for free on paused keepers would reopen the permissive
   fallback one field over. *)
let test_unknown_status_is_unreadable_even_when_paused () =
  check_unreadable "unknown health"
    (build_one (keeper ~health:"suspended" ~paused:(`Bool true) ()))
    ~reason_mentions:"suspended"

let test_non_boolean_paused_is_unreadable () =
  check_unreadable "non-boolean paused"
    (build_one
       (keeper ~health:"healthy" ~status:"active" ~paused:(`String "true") ()))
    ~reason_mentions:"paused"

(* The operator snapshot lists a Keeper declared in config that has never
   booted as a declaration row: no diagnostic, so no health. Its presence must
   not take down the briefs of the keepers that do run. Seen live 2026-09-19:
   [imp] had such a row and every execution render raised on its health "". *)
let declared_row =
  Masc.Keeper_declared_roster.to_json
    { Masc.Keeper_declared_roster.name =
        Result.get_ok (Keeper_id.Keeper_name.of_string "imp")
    ; group = Masc.Keeper_declared_roster.Group_unread
    ; requirements = [ Masc.Keeper_declared_roster.Runtime_check_required ]
    }

let names_of rows =
  List.map
    (fun (row : continuity_context) ->
      Yojson.Safe.Util.(row.json |> member "name" |> to_string))
    rows

let test_declaration_row_has_no_brief () =
  let rows =
    build_continuity_briefs ~now_ts:1_000_000_000.0
      [ declared_row; keeper ~health:"healthy" ~status:"active" () ]
  in
  check (list string) "only the running keeper gets a brief" [ "omega" ]
    (names_of rows)

let test_declaration_row_alone_gives_no_briefs () =
  check (list string) "a declared-only fleet has no continuity" []
    (names_of (build_continuity_briefs ~now_ts:1_000_000_000.0 [ declared_row ]))

let test_non_boolean_declaration_only_is_unreadable () =
  let row =
    match keeper ~health:"healthy" () with
    | `Assoc fields -> `Assoc (("declaration_only", `String "yes") :: fields)
    | other -> other
  in
  check_unreadable "non-boolean declaration_only" (build_one row)
    ~reason_mentions:"declaration_only"

(* One unreadable row must not fail the list or change the rows beside it.
   Seen as a failure mode 2026-09-19: a single row that raised took the whole
   execution render down with it. *)
let named name = function
  | `Assoc fields -> `Assoc (("name", `String name) :: List.remove_assoc "name" fields)
  | other -> other

let test_unreadable_row_does_not_change_the_others () =
  let alpha = named "alpha" (keeper ~health:"healthy" ~status:"active" ()) in
  let gamma = named "gamma" (keeper ~health:"failing" ~status:"active" ()) in
  let rows =
    build_continuity_briefs ~now_ts:1_000_000_000.0
      [ alpha; named "beta" (keeper ~health:"suspended" ()); gamma ]
  in
  check (list string) "every Keeper keeps a row" [ "alpha"; "beta"; "gamma" ]
    (List.sort String.compare (names_of rows));
  let row_of name =
    List.find
      (fun (row : continuity_context) ->
        Yojson.Safe.Util.(row.json |> member "name" |> to_string) = name)
      rows
  in
  check yojson "a readable row is the one it is alone" (build_one alpha).json
    (row_of "alpha").json;
  check yojson "another readable row is the one it is alone" (build_one gamma).json
    (row_of "gamma").json;
  check string "the unreadable row is critical" "critical" (state_of (row_of "beta"))

(* RFC keeper-events-reach-their-readers D5. A Member reads the execution route
   ([Ready_read_signed_in]), and only an Admin session reads an Operator Keeper's private
   fields. The operator view row this row is built from carries them for an
   Operator Keeper, so the row leaves them out whatever it is given. *)
let test_row_carries_no_private_field () =
  let private_values =
    [ ("latest_tool_names", `List [ `String "secret-tool" ]);
      ("recent_tool_names", `List [ `String "secret-tool" ]);
      ("last_proactive_reason", `String "unified:tools=[secret-tool]");
      ("last_proactive_preview", `String "secret preview");
      ("recent_activity", `List [ `Assoc [ ("tools_used", `List [ `String "secret-tool" ]) ] ]);
      ("recent_input_preview", `String "secret input");
      ("recent_output_preview", `String "secret output") ]
  in
  let given =
    match keeper ~health:"healthy" ~status:"active" () with
    | `Assoc fields ->
      `Assoc (List.filter (fun (key, _) -> not (List.mem_assoc key private_values)) fields
              @ private_values)
    | other -> other
  in
  let row = build_one given in
  let fields = Yojson.Safe.Util.to_assoc row.json in
  List.iter
    (fun (field, _) ->
      check bool (Printf.sprintf "the row leaves out %s" field) false (List.mem_assoc field fields))
    private_values;
  check bool "no part of the row carries what the Keeper did or said" false
    (contains (Yojson.Safe.to_string row.json) "secret")

let () =
  run "dashboard_continuity_briefs"
    [
      ( "liveness from paused and health",
        [
          test_case "no signal -> critical" `Quick
            test_offline_without_signal_is_critical;
          test_case "persisted action without runtime -> critical" `Quick
            test_offline_with_persisted_action_stays_critical;
          test_case "running flag cannot override offline status" `Quick
            test_running_flag_does_not_override_offline_status;
          test_case "reconciled active status -> healthy active" `Quick
            test_reconciled_active_status_is_healthy_active;
          test_case "offline health is stopped" `Quick
            test_offline_health_is_stopped;
          test_case "failing health is not healthy" `Quick
            test_failing_health_is_not_healthy;
          test_case "paused keeper with fresh activity is not healthy" `Quick
            test_paused_keeper_with_fresh_activity_is_not_healthy;
          test_case "paused keeper is not critical" `Quick
            test_paused_keeper_is_not_critical;
          test_case "context ratio does not change the state" `Quick
            test_context_ratio_does_not_change_the_state;
          test_case "unknown status is unreadable even when paused" `Quick
            test_unknown_status_is_unreadable_even_when_paused;
          test_case "non-boolean paused is unreadable" `Quick
            test_non_boolean_paused_is_unreadable;
        ] );
      ( "declaration rows",
        [
          test_case "declared keeper gets no brief beside a running one" `Quick
            test_declaration_row_has_no_brief;
          test_case "declared-only fleet has no continuity" `Quick
            test_declaration_row_alone_gives_no_briefs;
          test_case "non-boolean declaration_only is unreadable" `Quick
            test_non_boolean_declaration_only_is_unreadable;
        ] );
      ( "unreadable rows",
        [
          test_case "an unreadable row leaves the others as they are" `Quick
            test_unreadable_row_does_not_change_the_others;
        ] );
      ( "private fields",
        [
          test_case "the row carries no private field of the Keeper" `Quick
            test_row_carries_no_private_field;
        ] );
    ]
