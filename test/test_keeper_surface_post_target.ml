open Alcotest
open Test_keeper_surface_post_fixture

module SP = Masc.Keeper_surface_post

let own_app = Channel_gate_slack_state.Through_own_app { team_id = "T1" }

let resolve_slack ~slack_reach = SP.resolve_target ~surface:"slack" ~slack_reach

(* ── resolve_target ─────────────────────────────────────────────── *)

let test_dashboard_always_resolves () =
  check (result target string) "no bindings needed" (Ok SP.To_dashboard)
    (resolve ~surface:"dashboard" ~channel_id:None ~bound_discord_channels:[] ())

let test_discord_unbound_is_error () =
  match resolve ~surface:"discord" ~channel_id:None ~bound_discord_channels:[] () with
  | Error message ->
      check bool "names the unbound condition" true
        (Astring.String.is_infix ~affix:"no Discord channel binding" message)
  | Ok _ -> fail "unbound discord must not resolve"

let test_discord_single_binding_resolves_implicitly () =
  check (result target string) "single binding"
    (Ok (SP.To_discord { channel_id = "98791450001" }))
    (resolve ~surface:"discord" ~channel_id:None
       ~bound_discord_channels:[ "98791450001" ] ())

let test_discord_multiple_bindings_require_channel_id () =
  (match
     resolve ~surface:"discord" ~channel_id:None
       ~bound_discord_channels:[ "111"; "222" ] ()
   with
  | Error message ->
      check bool "lists bound channels" true
        (Astring.String.is_infix ~affix:"111, 222" message)
  | Ok _ -> fail "ambiguous binding must not resolve");
  check (result target string) "explicit channel_id picks one"
    (Ok (SP.To_discord { channel_id = "222" }))
    (resolve ~surface:"discord" ~channel_id:(Some "222")
       ~bound_discord_channels:[ "111"; "222" ] ())

let test_discord_continuation_selects_exact_bound_channel () =
  let continuation_channel =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild")
        ~channel_id:"222"
        ~parent_channel_id:None
        ~thread_id:None
        ~user_id:"user"
        ()
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "typed continuation channel"
    (Ok (SP.To_discord { channel_id = "222" }))
    (resolve ~surface:"discord" ~channel_id:None ~continuation_channel
       ~bound_discord_channels:[ "111"; "222" ] ())

let test_discord_thread_continuation_stays_in_thread () =
  let continuation_channel =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild")
        ~channel_id:"thread-1"
        ~parent_channel_id:(Some "parent-1")
        ~thread_id:(Some "thread-1")
        ~user_id:"user"
        ()
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "thread continuation selects thread channel"
    (Ok (SP.To_discord { channel_id = "thread-1" }))
    (resolve ~surface:"discord" ~channel_id:None ~continuation_channel
       ~bound_discord_channels:[ "parent-1" ] ());
  check (result target string) "explicit thread channel remains in thread"
    (Ok (SP.To_discord { channel_id = "thread-1" }))
    (resolve ~surface:"discord" ~channel_id:(Some "thread-1")
       ~continuation_channel ~bound_discord_channels:[ "parent-1" ] ())

(* A server row covers the channels [covers] names, names no default target,
   and leaves a channel row exactly as it was. *)
let test_discord_server_binding_covers_its_channels () =
  let covers id = String.equal id "in-server" || String.equal id "server-parent" in
  check (result target string) "a channel of the bound server"
    (Ok (SP.To_discord { channel_id = "in-server" }))
    (resolve ~surface:"discord" ~channel_id:(Some "in-server")
       ~discord_server_covers:covers ~bound_discord_channels:[] ());
  check (result target string) "a thread whose parent is in the server"
    (Ok (SP.To_discord { channel_id = "thread-9" }))
    (resolve ~surface:"discord" ~channel_id:(Some "thread-9")
       ~discord_thread_parent:(function "thread-9" -> Some "server-parent" | _ -> None)
       ~discord_server_covers:covers ~bound_discord_channels:[] ());
  (match
     resolve ~surface:"discord" ~channel_id:(Some "elsewhere")
       ~discord_server_covers:covers ~bound_discord_channels:[ "111" ] ()
   with
   | Error message ->
     check bool "the refusal says a server covers a channel once its guild is named"
       true (Astring.String.is_infix ~affix:"nor in a bound server" message);
     check bool "and still lists the bound channels" true
       (Astring.String.is_infix ~affix:"111" message)
   | Ok _ -> fail "a channel outside every bound target must not resolve");
  (match
     resolve ~surface:"discord" ~channel_id:None ~discord_server_covers:covers
       ~bound_discord_channels:[] ()
   with
   | Error message ->
     check bool "a server names no default channel" true
       (Astring.String.is_infix ~affix:"bound to a Discord server" message)
   | Ok _ -> fail "a server binding alone must not pick a channel");
  (match
     resolve ~surface:"discord" ~channel_id:None ~discord_server_covers:covers
       ~bound_discord_channels:[ "111" ] ()
   with
   | Error _ -> ()
   | Ok _ -> fail "one channel row beside a server row is no longer the only target");
  check (result target string) "without a server row nothing changes"
    (Ok (SP.To_discord { channel_id = "111" }))
    (resolve ~surface:"discord" ~channel_id:None ~bound_discord_channels:[ "111" ] ())

let test_discord_thread_foreign_explicit_channel_is_error () =
  let continuation_channel =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild")
        ~channel_id:"thread-1"
        ~parent_channel_id:(Some "parent-1")
        ~thread_id:(Some "thread-1")
        ~user_id:"user"
        ()
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  match
    resolve ~surface:"discord" ~channel_id:(Some "thread-2")
      ~continuation_channel ~bound_discord_channels:[ "parent-1" ] ()
  with
  | Error message ->
      check bool "names the rejected channel" true
        (Astring.String.is_infix ~affix:"thread-2" message)
  | Ok _ -> fail "foreign explicit thread must not resolve"

let test_mismatched_continuation_does_not_select_channel () =
  let continuation_channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team")
        ~channel_id:"222"
        ~thread_ts:None
        ~user_id:"user"
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  match
    resolve ~surface:"discord" ~channel_id:None ~continuation_channel
      ~bound_discord_channels:[ "111"; "222" ] ()
  with
  | Error _ -> ()
  | Ok _ -> fail "a Slack continuation selected a Discord channel"

let test_discord_foreign_channel_id_is_error () =
  match
    resolve ~surface:"discord" ~channel_id:(Some "999")
      ~bound_discord_channels:[ "111" ] ()
  with
  | Error message ->
      check bool "names the rejected id" true
        (Astring.String.is_infix ~affix:"999" message)
  | Ok _ -> fail "foreign channel_id must not resolve"

let test_slack_without_an_open_own_app_is_error () =
  let refused label ~affix slack_reach =
    match resolve_slack ~slack_reach ~channel_id:(Some "C0AAA") () with
    | Error message ->
        check bool label true (Astring.String.is_infix ~affix message)
    | Ok _ -> fail (label ^ ": the post resolved")
  in
  refused "no app file" ~affix:"no Slack app of its own"
    (Channel_gate_slack_state.Unreachable Slack_app.No_app_file);
  refused "an app file that did not start" ~affix:"did not start"
    (Channel_gate_slack_state.Unreachable
       (Slack_app.App_not_started (Slack_app.Missing_token Slack_app.Bot_token)))

let test_slack_own_app_takes_a_channel_id () =
  (match resolve_slack ~slack_reach:own_app ~channel_id:None () with
   | Error message ->
       check bool "asks for channel_id" true
         (Astring.String.is_infix ~affix:"pass channel_id" message)
   | Ok _ -> fail "a post with no channel and no conversation resolved");
  check (result target string) "a channel id"
    (Ok (SP.To_slack { channel_id = "C0AAA"; thread_ts = None; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some " C0AAA ") ());
  match resolve_slack ~slack_reach:own_app ~channel_id:(Some "#general") () with
  | Error message ->
      check bool "a name is no id" true
        (Astring.String.is_infix ~affix:"not a Slack channel or DM id" message)
  | Ok _ -> fail "a channel name resolved"

let test_slack_continuation_selects_its_channel () =
  let continuation_channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team")
        ~channel_id:"C0BBB"
        ~thread_ts:(Some "thread")
        ~user_id:"user"
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "typed Slack continuation channel keeps its thread"
    (Ok
       (SP.To_slack
          { channel_id = "C0BBB"; thread_ts = Some "thread"; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:None ~continuation_channel ());
  check (result target string)
    "explicit continuation channel also keeps its thread"
    (Ok
       (SP.To_slack
          { channel_id = "C0BBB"; thread_ts = Some "thread"; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some "C0BBB") ~continuation_channel ());
  check (result target string)
    "explicit different channel posts to its root, not a foreign thread"
    (Ok (SP.To_slack { channel_id = "C0AAA"; thread_ts = None; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some "C0AAA") ~continuation_channel ())

let test_missing_native_origin_and_unknown_surface_are_errors () =
  List.iter
    (fun surface ->
      check bool (surface ^ " has no authorized destination") true
        (Result.is_error (resolve ~surface ~channel_id:None ~bound_discord_channels:[] ())))
    [ "telegram"; "imessage"; "openclaw" ]

(* ── delivery_target codec ──────────────────────────────────────── *)

let delivery_target_pp fmt = function
  | SP.Delivered_to_native route -> Format.fprintf fmt "native{%s}" (Yojson.Safe.to_string (Masc.Keeper_native_origin_reply.to_yojson route))
  | SP.Delivered_to_dashboard -> Format.fprintf fmt "dashboard"
  | SP.Delivered_to_discord { channel_id } ->
      Format.fprintf fmt "discord{%s}" channel_id
  | SP.Delivered_to_slack { channel_id; thread_ts } ->
      Format.fprintf fmt "slack{%s,%s}" channel_id
        (Option.value thread_ts ~default:"root")

let delivery_target : SP.delivery_target testable =
  testable delivery_target_pp ( = )

let test_delivery_target_json_round_trip () =
  List.iter
    (fun target ->
      match SP.delivery_target_of_yojson (SP.delivery_target_to_yojson target) with
      | Ok decoded -> check delivery_target "round trip" target decoded
      | Error message -> fail message)
    [ SP.Delivered_to_dashboard
    ; SP.Delivered_to_discord { channel_id = "D1" }
    ; SP.Delivered_to_slack { channel_id = "C1"; thread_ts = None }
    ; SP.Delivered_to_slack
        { channel_id = "C1"; thread_ts = Some "1700000000.000100" }
    ]

let test_delivery_target_decode_rejects_widened_input () =
  List.iter
    (fun json ->
      match SP.delivery_target_of_yojson json with
      | Error _ -> ()
      | Ok _ -> fail "widened delivery target must not decode")
    [ `Assoc [ ("kind", `String "telegram") ]
    ; `Assoc [ ("kind", `String "slack") ]
    ; `Assoc [ ("kind", `String "slack"); ("channel_id", `String " ") ]
    ; `Assoc
        [ ("kind", `String "slack")
        ; ("channel_id", `String "C1")
        ; ("thread_ts", `Int 1700000000)
        ]
    ; `Assoc [ ("channel_id", `String "C1") ]
    ; `String "dashboard"
    ]

let test_delivery_target_of_post_target_drops_payload_only () =
  check delivery_target "dashboard maps" SP.Delivered_to_dashboard
    (SP.delivery_target_of_post_target SP.To_dashboard);
  check delivery_target "slack keeps destination coordinates"
    (SP.Delivered_to_slack
       { channel_id = "C1"; thread_ts = Some "1700000000.000100" })
    (SP.delivery_target_of_post_target
       (SP.To_slack
          { channel_id = "C1"
          ; thread_ts = Some "1700000000.000100"
          ; blocks = Some [ `Assoc [ ("type", `String "section") ] ]
          }))

let test_resolve_explicit_thread_ts_wins_over_continuation () =
  let continuation_channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team")
        ~channel_id:"C0BBB"
        ~thread_ts:(Some "continuation-thread")
        ~user_id:"user"
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "explicit thread_ts wins"
    (Ok
       (SP.To_slack
          { channel_id = "C0BBB"
          ; thread_ts = Some "explicit-thread"
          ; blocks = None
          }))
    (resolve_slack ~slack_reach:own_app ~channel_id:None ~continuation_channel
       ~requested_thread_ts:"explicit-thread" ())

let test_resolve_explicit_thread_ts_without_continuation () =
  check (result target string) "explicit thread_ts travels alone"
    (Ok
       (SP.To_slack
          { channel_id = "C0AAA"
          ; thread_ts = Some "explicit-thread"
          ; blocks = None
          }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some "C0AAA")
       ~requested_thread_ts:"explicit-thread" ())

(* ── resolve_bound_channel_reference ─────────────────────────────── *)

let test_channel_reference_resolution () =
  let resolve_ref names bound requested =
    SP.resolve_bound_channel_reference ~names ~bound requested
  in
  let names = [ ("C1", "dev-team"); ("C2", "release-deployment") ] in
  let bound = [ "C1"; "C2" ] in
  check (option string) "plain id passes through"
    (Some "C1") (resolve_ref names bound "C1");
  check (option string) "whitespace is trimmed around an id"
    (Some "C1") (resolve_ref names bound " C1 ");
  check (option string) "bare name resolves to the bound id"
    (Some "C2") (resolve_ref names bound "release-deployment");
  check (option string) "hash-prefixed name resolves to the bound id"
    (Some "C1") (resolve_ref names bound "#dev-team");
  check (option string) "name case must match exactly"
    None (resolve_ref names bound "#Dev-Team");
  check (option string) "unknown name does not resolve"
    None (resolve_ref names bound "#unknown");
  (* A name matching an id of a channel that is NOT bound must not resolve:
     the binding contract, not the store, decides where a post may land. *)
  let wider_names = names @ [ ("C3", "ops") ] in
  check (option string) "unbound channel's name never resolves"
    None (resolve_ref wider_names bound "ops");
  check (option string) "unbound channel's id returns None (caller passes it through)"
    None (resolve_ref wider_names bound "C3");
  (* Ambiguity resolves to nothing: two bound channels sharing a name must
     not pick one silently. *)
  let ambiguous_names = names @ [ ("C2", "dev-team") ] in
  check (option string) "a name held by two bound channels resolves to none"
    None (resolve_ref ambiguous_names bound "#dev-team");
  check (option string) "space after the hash is trimmed away"
    (Some "C1") (resolve_ref names bound "# dev-team")
;;

let suites =
  [ ( "resolve_target"
    , [ test_case "channel reference resolution" `Quick
            test_channel_reference_resolution
      ; test_case "dashboard always resolves" `Quick
            test_dashboard_always_resolves
      ; test_case "discord unbound is an error" `Quick
            test_discord_unbound_is_error
      ; test_case "single binding resolves implicitly" `Quick
            test_discord_single_binding_resolves_implicitly
      ; test_case "multiple bindings require channel_id" `Quick
            test_discord_multiple_bindings_require_channel_id
      ; test_case "Discord continuation selects exact bound channel" `Quick
            test_discord_continuation_selects_exact_bound_channel
      ; test_case "Discord thread continuation stays in thread" `Quick
            test_discord_thread_continuation_stays_in_thread
      ; test_case "a server binding covers its channels" `Quick
            test_discord_server_binding_covers_its_channels
      ; test_case "foreign explicit thread is an error" `Quick
            test_discord_thread_foreign_explicit_channel_is_error
      ; test_case "mismatched continuation stays ambiguous" `Quick
            test_mismatched_continuation_does_not_select_channel
      ; test_case "foreign channel_id is an error" `Quick
            test_discord_foreign_channel_id_is_error
      ; test_case "slack without an open own app is an error" `Quick
            test_slack_without_an_open_own_app_is_error
      ; test_case "slack own app takes a channel id" `Quick
            test_slack_own_app_takes_a_channel_id
      ; test_case "Slack continuation selects its channel" `Quick
            test_slack_continuation_selects_its_channel
      ; test_case "missing native origin and unknown surface are errors" `Quick
            test_missing_native_origin_and_unknown_surface_are_errors
      ; test_case "explicit thread_ts wins over continuation" `Quick
            test_resolve_explicit_thread_ts_wins_over_continuation
      ; test_case "explicit thread_ts travels without continuation" `Quick
            test_resolve_explicit_thread_ts_without_continuation
      ] )
  ; ( "delivery target"
    , [ test_case "json round trip" `Quick
            test_delivery_target_json_round_trip
      ; test_case "decode rejects widened input" `Quick
            test_delivery_target_decode_rejects_widened_input
      ; test_case "post target maps to destination coordinates" `Quick
            test_delivery_target_of_post_target_drops_payload_only
      ] )
  ]
