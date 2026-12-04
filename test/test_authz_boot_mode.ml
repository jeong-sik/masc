(* The boot judgment of the unified Multi_account mode: every row of the
   decision table, combined refusal reasons, and the two conditions outside the
   table: a config.json that decodes and anonymous mutations off. No files,
   clock, or network. *)

module B = Authz_boot_mode
module H = Authz_high_water

let mode = Alcotest.testable (fun fmt m -> Format.pp_print_string fmt (B.mode_to_string m)) ( = )

let refusals =
  Alcotest.testable
    (fun fmt rs -> Format.pp_print_string fmt (String.concat "; " (List.map B.refusal_to_string rs)))
    ( = )
;;

let some_hash = Option.get (Authz_record.Hash.of_hex (String.make 64 'a'))

let absent = B.Judged H.Absent
let matches = B.Judged H.Matches
let mismatch = B.Judged (H.Mismatch (H.Commit_not_in_log some_hash, []))
let unreadable_store = B.Store_unreadable "install record corrupt"
let store_unreadable = B.External_store_unreadable "install record corrupt"

let off = B.Made_off Authz_state.empty

let input ?(config = B.Decoded) ?(anonymous_mutations = false) log_mode high_water =
  { B.config; log_mode; high_water; anonymous_mutations }
;;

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
  (* Fresh unbootstrapped workspace. *)
  expect_mode "fresh" B.Auto_bootstrap_ready (input B.No_mode_event absent);
  (* Populated external store without log mode event -> rewind refusal. *)
  List.iter
    (fun hw -> expect_refused "rewind" [ B.Rewound_before_bootstrap ] (input B.No_mode_event hw))
    [ matches; mismatch ];
  expect_refused "store unreadable" [ store_unreadable ] (input B.No_mode_event unreadable_store);
  (* Active Multi_account log: matching store boots, otherwise uncertain. *)
  expect_mode "active" B.Multi_account (input B.Made_multi_account matches);
  List.iter
    (fun hw -> expect_mode "uncertain" B.Multi_account_uncertain (input B.Made_multi_account hw))
    [ absent; mismatch; unreadable_store ];
  (* Historical Off event: fail-closed under every high-water state. *)
  List.iter
    (fun hw -> expect_refused "turned off" [ B.Accounts_turned_off ] (input off hw))
    [ absent; matches; mismatch; unreadable_store ]
;;

let test_unreadable_log_refuses () =
  expect_refused
    "unreadable log"
    [ B.Authorization_log_unreadable "line 3" ]
    (input (B.Log_unreadable "line 3") absent)
;;

let test_every_reason_is_returned () =
  expect_refused
    "rewind, a config that does not decode and anonymous mutations"
    [ B.Rewound_before_bootstrap
    ; B.Config_unreadable "unknown field"
    ; B.Anonymous_mutations_in_multi_account
    ]
    (input
       ~config:(B.Not_decoded "unknown field")
       ~anonymous_mutations:true
       B.No_mode_event
       matches);
  expect_refused
    "unreadable log and a config that does not decode"
    [ B.Authorization_log_unreadable "torn"; B.Config_unreadable "unknown field" ]
    (input ~config:(B.Not_decoded "unknown field") (B.Log_unreadable "torn") absent)
;;

let test_conditions_outside_the_table () =
  let ready = input B.Made_multi_account matches in
  expect_refused
    "anonymous mutations"
    [ B.Anonymous_mutations_in_multi_account ]
    { ready with anonymous_mutations = true };
  expect_refused
    "a config that does not decode"
    [ B.Config_unreadable "duplicate field" ]
    { ready with config = B.Not_decoded "duplicate field" };
  (* Fresh auto-bootstrap refuses the same two. *)
  expect_refused
    "fresh with anonymous mutations"
    [ B.Anonymous_mutations_in_multi_account ]
    (input ~anonymous_mutations:true B.No_mode_event absent);
  expect_refused
    "fresh with a config that does not decode"
    [ B.Config_unreadable "unknown field" ]
    (input ~config:(B.Not_decoded "unknown field") B.No_mode_event absent);
  expect_refused
    "uncertain with both"
    [ B.Config_unreadable "unknown field"; B.Anonymous_mutations_in_multi_account ]
    (input
       ~config:(B.Not_decoded "unknown field")
       ~anonymous_mutations:true
       B.Made_multi_account
       mismatch)
;;

let test_mode_events () =
  Alcotest.(check bool) "no bootstrap" true (B.of_state Authz_state.empty = B.No_mode_event)
;;

let test_check_config () =
  Alcotest.(check bool) "a config that decodes" true (B.check_config B.Decoded = Ok ());
  Alcotest.(check bool)
    "a config that does not"
    true
    (B.check_config (B.Not_decoded "x") = Error (B.Config_unreadable "x"))
;;

let decode text = Masc_domain.auth_config_of_yojson (Yojson.Safe.from_string text)

(* config.json holds the login clients and nothing else: a member of the
   account settings it held before is an unknown field. *)
let test_config_holds_login_clients_only () =
  List.iter
    (fun text ->
       match decode text with
       | Ok _ -> Alcotest.failf "accepted %s" text
       | Error _ -> ())
    [ {|{"enabled":true}|}
    ; {|{"require_token":true}|}
    ; {|{"workspace_secret_hash":null}|}
    ; {|{"token_expiry_hours":24}|}
    ; {|{"account_mode":"Multi_account"}|}
    ; {|{"shared_source":{}}|}
    ];
  match decode {|{}|} with
  | Ok cfg -> Alcotest.(check bool) "an empty object" true (cfg = Masc_domain.default_auth_config)
  | Error e -> Alcotest.fail e
;;

let () =
  Alcotest.run
    "authz_boot_mode"
    [ ( "table"
      , [ Alcotest.test_case "unified boot table" `Quick test_rows
        ; Alcotest.test_case "unreadable log" `Quick test_unreadable_log_refuses
        ; Alcotest.test_case "every reason" `Quick test_every_reason_is_returned
        ; Alcotest.test_case "mode events" `Quick test_mode_events
        ] )
    ; ( "outside the table"
      , [ Alcotest.test_case "config and anonymous mutations" `Quick
            test_conditions_outside_the_table
        ; Alcotest.test_case "check_config" `Quick test_check_config
        ] )
    ; ( "config"
      , [ Alcotest.test_case "login clients only" `Quick test_config_holds_login_clients_only ] )
    ]
;;
