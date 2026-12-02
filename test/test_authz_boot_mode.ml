(* The boot judgment of the unified Multi_account mode: every row of the
   decision table, combined refusal reasons, required auth settings, and the
   account_mode member of config.json. No files, clock, or network. *)

module B = Authz_boot_mode
module H = Authz_high_water

let mode = Alcotest.testable (fun fmt m -> Format.pp_print_string fmt (B.mode_to_string m)) ( = )

let refusals =
  Alcotest.testable
    (fun fmt rs -> Format.pp_print_string fmt (String.concat "; " (List.map B.refusal_to_string rs)))
    ( = )
;;

let secure = B.Settings_read { enabled = true; require_token = true }
let some_hash = Option.get (Authz_record.Hash.of_hex (String.make 64 'a'))

let absent = B.Judged H.Absent
let matches = B.Judged H.Matches
let mismatch = B.Judged (H.Mismatch (H.Commit_not_in_log some_hash, []))
let unreadable_store = B.Store_unreadable "install record corrupt"
let store_unreadable = B.External_store_unreadable "install record corrupt"

let off = B.Made_off Authz_state.empty

let input ?(settings = secure) ?(anonymous_mutations = false) requested log_mode high_water =
  { B.requested; log_mode; high_water; settings; anonymous_mutations }
;;

let ma = B.Requested Masc_domain.Multi_account

let expect_mode name expected i =
  match B.judge i with
  | Ok got -> Alcotest.check mode name expected got
  | Error (r, rs) ->
    Alcotest.failf "%s: refused: %s" name (String.concat "; " (List.map B.refusal_to_string (r :: rs)))
;;

let expect_refused name expected i =
  match B.judge i with
  | Ok got -> Alcotest.failf "%s: booted as %s" name (B.mode_to_string got)
  | Error (r, rs) -> Alcotest.check refusals name expected (r :: rs)
;;

let test_rows () =
  (* Fresh unbootstrapped workspace -> Auto_bootstrap_ready regardless of Not_set or Multi_account. *)
  expect_mode "fresh, no member" B.Auto_bootstrap_ready (input B.Not_set B.No_mode_event absent);
  expect_mode "fresh, Multi_account" B.Auto_bootstrap_ready (input ma B.No_mode_event absent);
  (* Populated external store without log mode event -> rewind refusal. *)
  List.iter
    (fun requested ->
       List.iter
         (fun hw -> expect_refused "rewind" [ B.Rewound_before_bootstrap ] (input requested B.No_mode_event hw))
         [ matches; mismatch ];
       expect_refused "store unreadable" [ store_unreadable ] (input requested B.No_mode_event unreadable_store))
    [ B.Not_set; ma ];
  (* Active Multi_account log: matching store boots, otherwise uncertain. *)
  List.iter
    (fun requested ->
       expect_mode "active" B.Multi_account (input requested B.Made_multi_account matches);
       List.iter
         (fun hw -> expect_mode "uncertain" B.Multi_account_uncertain (input requested B.Made_multi_account hw))
         [ absent; mismatch; unreadable_store ])
    [ B.Not_set; ma ];
  (* Historical Off event: fail-closed under all configs and high-water states. *)
  List.iter
    (fun requested ->
       List.iter
         (fun hw -> expect_refused "turned off" [ B.Accounts_turned_off ] (input requested off hw))
         [ absent; matches; mismatch; unreadable_store ])
    [ B.Not_set; ma ];
  (* Unknown or legacy Single_user value refused on every log/store state. *)
  List.iter
    (fun (log, hw) ->
       expect_refused "unknown null" [ B.Unknown_account_mode "null" ] (input (B.Unknown_value "null") log hw);
       expect_refused
         "legacy Single_user"
         [ B.Unknown_account_mode {|"Single_user"|} ]
         (input (B.Unknown_value {|"Single_user"|}) log hw))
    [ B.No_mode_event, absent; B.Made_multi_account, matches ];
  expect_refused
    "unknown value over a rewind"
    [ B.Unknown_account_mode "null"; B.Rewound_before_bootstrap ]
    (input (B.Unknown_value "null") B.No_mode_event matches);
  expect_refused
    "unknown value over Off"
    [ B.Unknown_account_mode "null"; B.Accounts_turned_off ]
    (input (B.Unknown_value "null") off matches)
;;

let test_unreadable_log_refuses_every_config () =
  List.iter
    (fun requested ->
       expect_refused
         "unreadable log"
         [ B.Authorization_log_unreadable "line 3" ]
         (input requested (B.Log_unreadable "line 3") absent))
    [ B.Not_set; ma ]
;;

let test_every_reason_is_returned () =
  expect_refused
    "unknown value and unreadable log"
    [ B.Unknown_account_mode "1"; B.Authorization_log_unreadable "torn" ]
    (input (B.Unknown_value "1") (B.Log_unreadable "torn") absent);
  expect_refused
    "unknown value and Off"
    [ B.Unknown_account_mode "\"multi_account\""; B.Accounts_turned_off ]
    (input (B.Unknown_value "\"multi_account\"") off mismatch);
  expect_refused
    "rewind and every insecure setting"
    [ B.Rewound_before_bootstrap
    ; B.Auth_disabled_in_multi_account
    ; B.Token_not_required_in_multi_account
    ; B.Anonymous_mutations_in_multi_account
    ]
    (input
       ~settings:(B.Settings_read { enabled = false; require_token = false })
       ~anonymous_mutations:true
       ma
       B.No_mode_event
       matches)
;;

let test_multi_account_refuses_insecure_settings () =
  let ready = input ma B.Made_multi_account matches in
  expect_refused
    "auth disabled"
    [ B.Auth_disabled_in_multi_account ]
    { ready with settings = B.Settings_read { enabled = false; require_token = true } };
  expect_refused
    "token not required"
    [ B.Token_not_required_in_multi_account ]
    { ready with settings = B.Settings_read { enabled = true; require_token = false } };
  expect_refused
    "anonymous mutations"
    [ B.Anonymous_mutations_in_multi_account ]
    { ready with anonymous_mutations = true };
  expect_refused
    "settings that do not decode"
    [ B.Auth_settings_unreadable_in_multi_account "duplicate field" ]
    { ready with settings = B.Settings_unreadable "duplicate field" };
  (* Fresh auto-bootstrap refuses the same insecure settings too. *)
  expect_refused
    "fresh with auth disabled"
    [ B.Auth_disabled_in_multi_account ]
    (input ~settings:(B.Settings_read { enabled = false; require_token = true }) B.Not_set B.No_mode_event absent);
  expect_refused
    "fresh with token not required"
    [ B.Token_not_required_in_multi_account ]
    (input ~settings:(B.Settings_read { enabled = true; require_token = false }) B.Not_set B.No_mode_event absent);
  expect_refused
    "fresh with anonymous mutations"
    [ B.Anonymous_mutations_in_multi_account ]
    (input ~anonymous_mutations:true B.Not_set B.No_mode_event absent);
  expect_refused
    "uncertain with auth disabled"
    [ B.Auth_disabled_in_multi_account; B.Anonymous_mutations_in_multi_account ]
    (input
       ~settings:(B.Settings_read { enabled = false; require_token = true })
       ~anonymous_mutations:true
       ma
       B.Made_multi_account
       mismatch)
;;

let test_mode_events () =
  Alcotest.(check bool) "no bootstrap" true (B.of_state Authz_state.empty = B.No_mode_event)
;;

let decode text = Masc_domain.auth_config_of_yojson (Yojson.Safe.from_string text)

let test_config_member_is_optional () =
  match decode {|{"enabled":true,"require_token":true}|} with
  | Error e -> Alcotest.fail e
  | Ok cfg ->
    Alcotest.(check bool) "absent member" true (cfg.account_mode = None);
    let json = Masc_domain.auth_config_to_yojson cfg in
    Alcotest.(check bool)
      "no member written back"
      false
      (match json with
       | `Assoc fields -> List.mem_assoc "account_mode" fields
       | _ -> true)
;;

let test_config_member_survives_a_rewrite () =
  match decode {|{"enabled":true,"require_token":true,"account_mode":"Multi_account"}|} with
  | Error e -> Alcotest.fail e
  | Ok cfg ->
    let rewritten = { cfg with Masc_domain.enabled = false; require_token = true } in
    (match Masc_domain.auth_config_of_yojson (Masc_domain.auth_config_to_yojson rewritten) with
     | Error e -> Alcotest.fail e
     | Ok back ->
       Alcotest.(check bool) "Multi_account kept" true (back.account_mode = Some Masc_domain.Multi_account))
;;

let test_config_member_shapes () =
  List.iter
    (fun text ->
       match decode text with
       | Ok _ -> Alcotest.failf "accepted %s" text
       | Error _ -> ())
    [ {|{"account_mode":null}|}
    ; {|{"account_mode":1}|}
    ; {|{"account_mode":{"mode":"Multi_account"}}|}
    ; {|{"account_mode":"multi_account"}|}
    ; {|{"account_mode":"Single_user"}|}
    ; {|{"account_mode":"Single_user","account_mode":"Multi_account"}|}
    ];
  match decode {|{"account_mode":"Multi_account"}|} with
  | Ok cfg -> Alcotest.(check bool) "Multi_account" true (cfg.account_mode = Some Masc_domain.Multi_account)
  | Error e -> Alcotest.fail e
;;

let () =
  Alcotest.run
    "authz_boot_mode"
    [ ( "table"
      , [ Alcotest.test_case "unified boot table" `Quick test_rows
        ; Alcotest.test_case "unreadable log" `Quick test_unreadable_log_refuses_every_config
        ; Alcotest.test_case "every reason" `Quick test_every_reason_is_returned
        ; Alcotest.test_case "mode events" `Quick test_mode_events
        ] )
    ; ( "settings"
      , [ Alcotest.test_case "multi-account refuses" `Quick test_multi_account_refuses_insecure_settings ] )
    ; ( "config member"
      , [ Alcotest.test_case "optional" `Quick test_config_member_is_optional
        ; Alcotest.test_case "survives a rewrite" `Quick test_config_member_survives_a_rewrite
        ; Alcotest.test_case "shapes" `Quick test_config_member_shapes
        ] )
    ]
;;
