(* The way in for a Slack guest's message (RFC
   a-slack-guest-turn-passes-through-patchbay-jacks §3.3). The messages go
   through a Keeper's real chat queue and the server's own turn runner, on a
   real zone where the writer is the Keeper's guest: a turn opens only where
   an enabled patch carries the message. The Keeper has no Slack app, and what
   the host would post is caught before Slack. No network. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module Op = Keeper_chat_operation
module Path = Server_slack_guest_path
module Reactions = Server_slack_turn_reactions

let keeper_name = "luna"
let team = "T0TEAM1"
let guest = "U0GUEST1"
let direct_message = "D0GUEST"
let thread = "1710000000.000100"

let get = function
  | Ok value -> value
  | Error _ -> fail "a fixture value was refused"
;;

let require to_string = function
  | Ok value -> value
  | Error error -> fail (to_string error)
;;

type keeper =
  { config : Workspace.config
  ; fx : F.t
  ; told : string list ref  (* What the host posted, newest first. *)
  ; ready : bool ref  (* Whether the Owner may start a turn. *)
  ; real_clock : float Eio.Time.clock_ty Eio.Resource.t
  }

let grant_guest (fx : F.t) =
  let subject =
    Authz_slack_guest_event.Person
      { team_id = get (Authz_types.Slack_team_id.of_string team)
      ; slack_user_id = get (Authz_types.Slack_user_id.of_string guest)
      }
  in
  let (_ : Authz_types.Slack_guest_grant_id.t) =
    Authz_slack_guest.grant fx.zone ~author:fx.admin_user_id
      ~engine_name:(get (Authz_types.Engine_name.of_string keeper_name))
      ~subject ~draw:(fun () -> "grant-guest")
    |> require Authz_slack_guest.error_to_string
  in
  ()
;;

(* One Operator Keeper with one guest, whose Owner runs the server's runner.
   A turn that opens finds no runtime to run on and fails there. *)
let with_keeper f =
  let base_path = Filename.temp_dir "slack-guest-path" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      F.with_fixture ~base_path ~operator_keepers:[ keeper_name ]
      @@ fun fx ->
      grant_guest fx;
      Eio.Switch.run
      @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      let config = Mcp_server.workspace_config state in
      let (_ : string) = Workspace.init config ~agent_name:None in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "guest-path-trace" ])
        |> require Fun.id
      in
      Keeper_meta_store.replace_snapshot config meta |> require Fun.id;
      let clock = (Eio_mock.Clock.make () :> float Eio.Time.clock_ty Eio.Resource.t) in
      let told = ref [] and ready = ref false in
      let post ~keeper_name { Reactions.channel_id; thread_ts } ~text =
        told :=
          String.concat " | "
            [ keeper_name; channel_id; Option.value thread_ts ~default:"no thread"; text ]
          :: !told;
        Ok ()
      in
      let runner =
        Server_routes_http_keeper_stream.operation_runner ~state ~clock
          ~turn_reactions:(Reactions.start_with ~post ~sw ~clock)
      in
      let (_ : int) =
        Keeper_owner_registry.install_from_store ~sw
          ~operation_runner:(Some { runner with ready = (fun ~keeper_name:_ -> !ready) })
          config
        |> require Keeper_owner_registry.install_error_to_string
      in
      f
        { config
        ; fx
        ; told
        ; ready
        ; real_clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t)
        })
;;

let start_turns keeper =
  keeper.ready := true;
  Keeper_owner_registry.wake_operation_drain ~base_path:keeper.config.base_path ~keeper_name
  |> require Keeper_owner_registry.command_error_to_string
;;

(* A message of the guest, queued as the Slack gateway queues it. Its id is
   its Slack [ts], so the same [ts] again is Slack sending it a second time.
   True when the queue had it already. *)
let write keeper ts text =
  let continuation_channel =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
      ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:direct_message
      ~thread_ts:(Some thread) ~user_id:guest
    |> require Fun.id
  in
  let source =
    Keeper_chat_operation_payload.source_to_json ~submitted_by:guest ~thread_id:keeper_name
      ~continuation_channel
      ~surface:
        (Surface_ref.Slack
           { team_id = Some team; channel_id = direct_message; channel_name = None
           ; thread_ts = Some thread })
      ~channel:"slack" ~channel_user_id:guest ~channel_user_name:guest ~channel_workspace_id:team
      ~conversation_id:(Some direct_message) ~external_message_id:(Some ts)
      ~workspace_id:(Some team) ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> require Fun.id
  in
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:text ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
  in
  let ({ existing; _ } : Keeper_owner.operation_acceptance) =
    Keeper_owner_registry.submit_operation ~base_path:keeper.config.base_path ~keeper_name
      ~operation_id:(get (Op.Operation_id.of_string ts)) ~source ~input
    |> require Keeper_owner_registry.command_error_to_string
  in
  existing
;;

let send keeper ts text = check bool "a new message" false (write keeper ts text)

(* How the turn of one message ended, once it has. *)
let ending keeper ts =
  let operation_id = get (Op.Operation_id.of_string ts) in
  let rec settled () =
    match
      Keeper_owner_registry.exact_operation ~base_path:keeper.config.base_path ~keeper_name
        operation_id
      |> require Keeper_owner_registry.command_error_to_string
    with
    | None -> failf "message %s is not in the queue" ts
    | Some { state = Op.Queued | Op.Running _; _ } ->
      Eio.Time.sleep keeper.real_clock 0.01;
      settled ()
    | Some { state = Op.Succeeded _; _ } -> "answered"
    | Some { state = Op.Cancelled _; _ } -> "cancelled"
    | Some { state = Op.Failed { failure = { kind; detail; _ }; _ }; _ } ->
      Op.failure_kind_to_string kind ^ ": " ^ detail
  in
  match Eio.Time.with_timeout keeper.real_clock 20.0 (fun () -> Ok (settled ())) with
  | Ok ended -> ended
  | Error `Timeout -> failf "the turn of message %s did not end" ts
;;

let refused = Op.failure_kind_to_string Op.Invalid_input ^ ": " ^ Path.no_guest_path_detail

(* What the guest was told, oldest first. The fiber that posts it is not the
   one that ends the turn, so it gets a turn to run first. *)
let told keeper =
  Eio.Fiber.yield ();
  List.rev !(keeper.told)
;;

let the_notice =
  String.concat " | " [ keeper_name; direct_message; thread; Path.no_guest_path_notice ]
;;

(* What the guest wrote, as the Keeper's conversation holds it. *)
let written keeper =
  Keeper_chat_store.load_all ~base_dir:keeper.config.base_path ~keeper_name
  |> List.filter_map (fun (row : Keeper_chat_store.chat_message) ->
    if Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.User then Some row.content
    else None)
;;

let save_patch keeper ~name ?(enabled = true) ?(of_keeper = keeper_name) () =
  let dir =
    Filename.concat
      (Config_dir_resolver.config_root_path_for_base_path ~base_path:keeper.config.base_path)
      "patches"
  in
  Fs_compat.mkdir_p dir;
  Out_channel.with_open_bin
    (Filename.concat dir (name ^ ".toml"))
    (fun channel ->
      Printf.fprintf channel
        {|[patch]
name = "Slack guests"
enabled = %b
operator_authority = true

[[cables]]
id = "message-to-turn"
from = "keeper:%s.out.guest_message"
to = "keeper:%s.in.guest_turn"

[[cables]]
id = "answer-to-reply"
from = "keeper:%s.out.guest_answer"
to = "keeper:%s.in.guest_reply"
review = ""
|}
        enabled of_keeper of_keeper of_keeper of_keeper)
;;

(* The lines of the passage record under the message cable of [patch]. *)
let passages keeper patch_id =
  let ({ newest; total } : Patchbay_passage_store.cable_lines) =
    Patchbay_passage_store.cable_lines
      ~masc_root:(Workspace.masc_dir keeper.config)
      ~now:(Unix.gettimeofday ()) ~patch_id ~cable_id:"message-to-turn" ~limit:10
    |> require Fun.id
  in
  check int "every line is read" total (List.length newest);
  List.rev_map
    (fun (line : Patchbay_passage.t) ->
      let receiver =
        match line.receiver with
        | Patchbay_passage.Guest_turn { keeper } -> "guest turn of " ^ keeper
        | _ -> "another receiver"
      in
      let row =
        match line.outcome with
        | Patchbay_passage.Delivered { row_id = Some row_id } -> row_id
        | _ -> "no row"
      in
      String.concat " "
        [ Patchbay_signal.trigger_fact_to_string line.envelope.fact; line.envelope.event_id
        ; "->"; receiver; row ])
    newest
;;

(* ---- through the queue ---- *)

let without_a_path_the_guest_is_told_once () =
  with_keeper (fun keeper ->
    start_turns keeper;
    let ts = "1710000000.000101" in
    send keeper ts "hello";
    check string "the turn does not run" refused (ending keeper ts);
    check (list string) "the guest is told" [ the_notice ] (told keeper);
    check (list string) "the conversation does not have the message" [] (written keeper);
    check bool "Slack sends it again: the queue has it" true (write keeper ts "hello");
    check string "it stays as it ended" refused (ending keeper ts);
    check (list string) "the guest is not told again" [ the_notice ] (told keeper))
;;

let messages_that_share_a_turn_share_the_notice () =
  with_keeper (fun keeper ->
    let first = "1710000000.000101" and second = "1710000000.000102" in
    send keeper first "hello";
    send keeper second "are you there?";
    start_turns keeper;
    check (pair string string) "neither runs" (refused, refused)
      (let ended = ending keeper first in
       ended, ending keeper second);
    check (list string) "one notice" [ the_notice ] (told keeper))
;;

let with_a_path_the_messages_reach_the_turn () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ();
    let first = "1710000000.000101" and second = "1710000000.000102" in
    send keeper first "hello";
    send keeper second "are you there?";
    start_turns keeper;
    let ended = ending keeper first in
    check bool ("the turn opened, and ended for another reason: " ^ ended) false
      (String.equal refused ended);
    check (list string) "the guest is told nothing of a path" [] (told keeper);
    check (list string) "the conversation has both messages" [ "hello"; "are you there?" ]
      (written keeper);
    check (list string) "each message left one line on the cable"
      [ "guest_message " ^ first ^ " -> guest turn of luna " ^ first
      ; "guest_message " ^ second ^ " -> guest turn of luna " ^ second
      ]
      (passages keeper "guests"))
;;

(* ---- the decision alone ---- *)

let arrives keeper =
  match
    Patchbay_runtime.follow_guest_message ~config:keeper.config ~keeper_name ~arrived:[ "message-1" ]
  with
  | Patchbay_runtime.Into_guest_turn -> "into the turn"
  | Patchbay_runtime.No_guest_path -> "no path"
;;

let only_an_enabled_patch_of_the_keeper_is_a_path () =
  with_keeper (fun keeper ->
    check string "no patch" "no path" (arrives keeper);
    save_patch keeper ~name:"off" ~enabled:false ();
    check string "a patch that is off" "no path" (arrives keeper);
    save_patch keeper ~name:"another" ~of_keeper:"nova" ();
    check string "another Keeper's patch" "no path" (arrives keeper);
    save_patch keeper ~name:"guests" ();
    check string "its own, turned on" "into the turn" (arrives keeper);
    check (list string) "one line, on its own cable"
      [ "guest_message message-1 -> guest turn of luna message-1" ]
      (passages keeper "guests");
    check (list string) "none on the others" [] (passages keeper "another" @ passages keeper "off");
    save_patch keeper ~name:"guests" ~enabled:false ();
    check string "turned off again" "no path" (arrives keeper))
;;

let a_turn_that_goes_on_is_asked_again_and_leaves_no_line () =
  with_keeper (fun keeper ->
    let goes_on () =
      match
        Path.open_turn ~config:keeper.config ~keeper_name
          ~chat_writer:Slack_turn_admission_laws.Guest
          ~pending_continuation:(fun () ->
            Ok (Some Keeper_direct_gate_continuation.Checkpoint_reconciliation))
          []
      with
      | Ok () -> "opens"
      | Error Path.No_guest_path -> "no path"
      | Error (Path.Continuation_unread detail) -> detail
    in
    save_patch keeper ~name:"guests" ();
    check string "the path stands" "opens" (goes_on ());
    check (list string) "its message went through before" [] (passages keeper "guests");
    save_patch keeper ~name:"guests" ~enabled:false ();
    check string "the path was cut while it waited" "no path" (goes_on ()))
;;

let another_writer_s_turn_is_asked_nothing () =
  with_keeper (fun keeper ->
    List.iter
      (fun (who, chat_writer) ->
        check bool who true
          (Result.is_ok
             (Path.open_turn ~config:keeper.config ~keeper_name ~chat_writer
                ~pending_continuation:(fun () -> fail "the turn's wait was read")
                [])))
      [ "a person the Keeper allows", Slack_turn_admission_laws.Allowed keeper.fx.admin_user_id
      ; "one it refuses", Slack_turn_admission_laws.Refused
      ; "one it cannot place", Slack_turn_admission_laws.Zone_unreadable
      ; "links off", Slack_turn_admission_laws.Links_off
      ; "no environment", Slack_turn_admission_laws.No_environment
      ; "a turn from elsewhere", Slack_turn_admission_laws.Not_slack
      ];
    let unread =
      Path.open_turn ~config:keeper.config ~keeper_name
        ~chat_writer:Slack_turn_admission_laws.Guest
        ~pending_continuation:(fun () -> Error "the wait's record is unreadable")
        []
    in
    check bool "a guest whose turn's wait cannot be read" true
      (match unread with
       | Error (Path.Continuation_unread detail) ->
         String.equal detail "the wait's record is unreadable"
       | Ok () | Error Path.No_guest_path -> false))
;;

let () =
  run "slack_guest_path"
    [ ( "queue"
      , [ test_case "without a path the guest is told once" `Quick
            without_a_path_the_guest_is_told_once
        ; test_case "messages that share a turn share the notice" `Quick
            messages_that_share_a_turn_share_the_notice
        ; test_case "with a path the messages reach the turn" `Quick
            with_a_path_the_messages_reach_the_turn
        ] )
    ; ( "path"
      , [ test_case "only an enabled patch of the Keeper is a path" `Quick
            only_an_enabled_patch_of_the_keeper_is_a_path
        ; test_case "a turn that goes on is asked again and leaves no line" `Quick
            a_turn_that_goes_on_is_asked_again_and_leaves_no_line
        ; test_case "another writer's turn is asked nothing" `Quick
            another_writer_s_turn_is_asked_nothing
        ] )
    ]
;;
