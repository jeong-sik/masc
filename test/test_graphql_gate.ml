(** Contract, authorization, pagination, and fail-closed tests for
    [Query.keeperAsks] and [Query.scheduledAutomation] ({!Masc.Graphql_gate}). *)

module Graphql_field_permissions = Masc.Graphql_field_permissions
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate
module Keeper_ask = Masc.Keeper_ask
module Keeper_ask_store = Masc.Keeper_ask_store
module Keeper_reaction_ledger = Masc.Keeper_reaction_ledger
module Surface_ref = Masc.Surface_ref
module Schedule_dispatch_receipt = Masc.Schedule_dispatch_receipt

let runner_tick_sec = 1.0

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let store_ok label = function
  | Ok v -> v
  | Error err ->
      Alcotest.failf "%s: %s" label (Schedule_store.store_error_to_string err)

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_gate_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Schedule_runner_status.reset_for_test ();
  Fun.protect
    ~finally:(fun () ->
      Schedule_runner_status.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?reads_keeper ?variables_json query =
  let response =
    Masc_test_graphql.handle_query ~config ~caller ?reads_keeper ?variables_json
      ~query ()
  in
  (match response.status with
  | `OK -> ()
  | `Bad_request ->
      Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s"
        response.body);
  Yojson.Safe.from_string response.body

let error_messages json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errs ->
      errs |> to_list |> List.map (fun e -> e |> member "message" |> to_string)

(* Each error's message with its [extensions.code]. *)
let coded_errors json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errors ->
      errors |> to_list
      |> List.map (fun error ->
             ( error |> member "message" |> to_string
             , match error |> member "extensions" with
               | `Null -> None
               | extensions -> extensions |> member "code" |> to_string_option
             ))

let contains_substring ~sub s =
  let n = String.length s and m = String.length sub in
  if m = 0 then true
  else if m > n then false
  else
    let rec loop i =
      if i > n - m then false
      else if String.sub s i m = sub then true
      else loop (i + 1)
    in
    loop 0

let make_narrowed_worker () : Auth_gate.authenticated =
  let user_id =
    id_or_fail "user_id" (Authz_types.User_id.of_string "user-gate-1")
  in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-gate-1")
  in
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  { principal = Authz_types.Principal.Human user_id
  ; binding = Auth_gate.Session session_id
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Worker
  ; narrowing =
      Auth.Narrowed_by
        { permission_set_id = ps_id
        ; name = "write-only"
        ; permissions =
            Authz_permission_set_event.Permissions.of_list
              [ Masc_domain.CanAddTask ]
        }
  }

let mk_choice ~id ~label ?description () =
  match Keeper_ask.choice ~choice_id:id ~label ?description () with
  | Ok c -> c
  | Error err -> Alcotest.fail (Keeper_ask.invalid_choice_to_string err)

let mk_question ~id ~header ~prompt ~mode ~free_text ~choices =
  match
    Keeper_ask.question ~question_id:id ~header ~prompt ~choices ~mode
      ~free_text
  with
  | Ok q -> q
  | Error err -> Alcotest.fail (Keeper_ask.invalid_question_to_string err)

let mk_ask ~ask_id ~keeper_name ~asked_at ?context ?source_turn_ref ?task_id
    ?goal_id
    ?(continuation =
      ok_or_fail "continuation"
        (Keeper_continuation_channel.dashboard ~thread_id:"thread-gate-1"))
    ?discord_origin ~questions () =
  match
    Keeper_ask.ask ~ask_id ~keeper_name ~questions ?context ?source_turn_ref
      ?task_id ?goal_id ~continuation ?discord_origin ~asked_at ()
  with
  | Ok a -> a
  | Error err -> Alcotest.fail (Keeper_ask.invalid_ask_to_string err)

let human ?display_name id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Human_operator; display_name }

let insert_schedule config ~schedule_id ~due_at ?expires_at ?recurrence
    ~payload () =
  let req =
    ok_or_fail ("create_request:" ^ schedule_id)
      (Schedule_domain.create_request ~schedule_id
         ~requested_by:(human ~display_name:"Op" "op-1")
         ~scheduled_by:(human "op-1") ~requested_at:100.0 ~due_at ?expires_at
         ~payload ~source:Schedule_domain.Operator_request ?recurrence ())
  in
  store_ok ("insert:" ^ schedule_id)
    (Schedule_store.insert_request config ~runner_tick_sec req)

(* ------------------------------------------------------------------------- *)
(* Query.keeperAsks tests                                                     *)
(* ------------------------------------------------------------------------- *)

let test_keeper_asks_authz () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.keeperAsks as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "keeperAsks"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  (* Narrowed worker without CanReadState is denied even with a permissive judge. *)
  let narrowed = make_narrowed_worker () in
  let narrowed_errs =
    exec_ok ~config ~caller:narrowed ~reads_keeper:(Fun.const true)
      "{ keeperAsks { __typename } }"
    |> error_messages
  in
  Alcotest.(check bool) "narrowed worker refused" true (narrowed_errs <> []);
  (* Blank keeper argument fails explicitly. *)
  Alcotest.(check (list string))
    "blank keeper rejected" [ "keeper must be non-empty" ]
    (exec_ok ~config ~reads_keeper:(Fun.const true)
       {|{ keeperAsks(keeper: "   ") { __typename } }|}
    |> error_messages);
  (* Denied keeper returns auth error without leaking existence. *)
  Alcotest.(check (list string))
    "unauthorized keeper denied"
    [ "caller is not authorized for this Keeper" ]
    (exec_ok ~config ~reads_keeper:(Fun.const false)
       {|{ keeperAsks(keeper: "ghost") { __typename } }|}
    |> error_messages);
  (* Authorized unknown keeper with no ask log returns KeeperAsksNotFound. *)
  let nf =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      {|{ keeperAsks(keeper: "ghost") {
            __typename
            ... on KeeperAsksNotFound { keeperName detail }
          } }|}
    |> member "data" |> member "keeperAsks"
  in
  Alcotest.(check string) "not found typename" "KeeperAsksNotFound"
    (nf |> member "__typename" |> to_string);
  Alcotest.(check string) "not found keeperName" "ghost"
    (nf |> member "keeperName" |> to_string);
  Alcotest.(check string) "not found detail"
    "keeper has no recorded questions"
    (nf |> member "detail" |> to_string)

(* The operator reads this before answering, so a channel must not be told as a
   direct message, nor any Slack conversation as the Keeper alone. *)
let test_keeper_asks_name_where_the_answer_returns () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let channel = ok_or_fail "channel" in
  (* A question asked in a Discord conversation carries who may answer there;
     [Keeper_ask.ask] refuses one without it, and one with it elsewhere. *)
  let routes =
    [ ( "KEEPER"
      , channel (Keeper_continuation_channel.keeper ~keeper_name:"alpha")
      , None )
    ; ( "SLACK_DIRECT_MESSAGE"
      , channel
          (Keeper_continuation_channel.slack_direct_message
             ~sender_team_id:(Some "T1") ~direct_messages_team_id:"T1"
             ~team_id:(Some "T1") ~channel_id:"D1" ~thread_ts:None
             ~user_id:"U1")
      , None )
    ; ( "SLACK_CONVERSATION"
      , channel
          (Keeper_continuation_channel.slack ~sender_team_id:(Some "T1")
             ~team_id:(Some "T1") ~channel_id:"C1"
             ~thread_ts:(Some "1765960000.000100") ~user_id:"U1")
      , None )
    ; ( "DISCORD_CONVERSATION"
      , channel
          (Keeper_continuation_channel.discord ~guild_id:(Some "G1")
             ~channel_id:"D1" ~parent_channel_id:None ~thread_id:None
             ~user_id:"U1" ())
      , Some (Masc.Discord_ask_origin.Triggered_by "U1") )
    ; ("ELSEWHERE", Keeper_continuation_channel.unrouted "no origin", None)
    ]
  in
  List.iter
    (fun (expected, continuation, discord_origin) ->
      let question =
        mk_question ~id:"q1" ~header:"Deploy" ~prompt:"Deploy now?"
          ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only
          ~choices:[ mk_choice ~id:"c1" ~label:"Yes" () ]
      in
      ok_or_fail "record_ask"
        (Keeper_ask_store.record_ask ~base_path
           (mk_ask ~ask_id:expected ~keeper_name:"alpha" ~asked_at:1000.0
              ~continuation ?discord_origin ~questions:[ question ] ())))
    routes;
  let rows =
    exec_ok ~config ~reads_keeper:(fun k -> k = "alpha")
      {|{ keeperAsks(keeper: "alpha") {
            ... on KeeperAsksList { asks { askId returnsTo } } } }|}
    |> member "data" |> member "keeperAsks" |> member "asks" |> to_list
  in
  Alcotest.(check (list (pair string string))) "each route is named"
    (List.sort compare (List.map (fun (name, _, _) -> name, name) routes))
    (List.sort compare
       (List.map
          (fun row ->
            ( row |> member "askId" |> to_string
            , row |> member "returnsTo" |> to_string ))
          rows))

let test_keeper_asks_single_and_fleet_lifecycle () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let q_multi =
    mk_question ~id:"q1" ~header:"Plan" ~prompt:"Pick rollout order"
      ~mode:Keeper_ask.Multi
      ~free_text:(Keeper_ask.Free_text_allowed { hint = Some "or describe" })
      ~choices:
        [ mk_choice ~id:"c1" ~label:"Canary" ~description:"5% first" ()
        ; mk_choice ~id:"c2" ~label:"Direct" ()
        ]
  in
  let q_single =
    mk_question ~id:"q2" ~header:"Confirm" ~prompt:"Proceed?"
      ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only
      ~choices:[ mk_choice ~id:"yes" ~label:"Yes" () ]
  in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-42" ~absolute_turn:7 in
  let ask_open =
    mk_ask ~ask_id:"ask-open" ~keeper_name:"alpha" ~asked_at:1000.0
      ~context:"needs rollout choice" ~source_turn_ref:turn_ref
      ~task_id:"task-9" ~goal_id:"goal-3" ~questions:[ q_multi ] ()
  in
  let ask_answered =
    mk_ask ~ask_id:"ask-answered" ~keeper_name:"alpha" ~asked_at:1010.0
      ~questions:[ q_single ] ()
  in
  let ask_withdrawn =
    mk_ask ~ask_id:"ask-withdrawn" ~keeper_name:"alpha" ~asked_at:1020.0
      ~questions:[ q_single ] ()
  in
  let ask_beta =
    mk_ask ~ask_id:"ask-beta" ~keeper_name:"beta" ~asked_at:1030.0
      ~questions:[ q_single ] ()
  in
  List.iter
    (fun a ->
      ok_or_fail "record_ask" (Keeper_ask_store.record_ask ~base_path a))
    [ ask_open; ask_answered; ask_withdrawn; ask_beta ];
  let responder =
    { Keeper_ask.surface = Surface_ref.Dashboard { session_id = Some "s1" }
    ; actor_id = Some "op-1"
    ; display_name = Some "Op"
    }
  in
  (match
     Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path
       ~keeper_name:"alpha" ~ask_id:"ask-answered"
       ~submissions:[ "q2", Keeper_ask.Chose { choice_ids = [ "yes" ] } ]
       ~responder ~now:1015.0
   with
  | Ok _ -> ()
  | Error err ->
      Alcotest.fail (Keeper_ask_store.answer_failure_to_string err));
  (match
     Keeper_ask_store.withdraw ~base_path ~keeper_name:"alpha"
       ~ask_id:"ask-withdrawn" ~reason:"superseded" ~now:1025.0
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.fail (Keeper_ask_store.withdraw_failure_to_string err));
  let single_open =
    exec_ok ~config ~reads_keeper:(fun k -> k = "alpha")
      {|{ keeperAsks(keeper: "alpha") {
            __typename
            ... on KeeperAsksList {
              scope keeper keeperCount openCount returned
              asks {
                askId keeperName askedAt context taskId goalId
                sourceTurnRef { traceId absoluteTurn }
                questions {
                  questionId header prompt mode
                  freeText { allowed hint }
                  choices { choiceId label description }
                }
                resolution {
                  __typename
                  ... on KeeperAskOpen { open }
                }
              }
            }
          } }|}
    |> member "data" |> member "keeperAsks"
  in
  Alcotest.(check string) "single typename" "KeeperAsksList"
    (single_open |> member "__typename" |> to_string);
  Alcotest.(check string) "single scope" "KEEPER"
    (single_open |> member "scope" |> to_string);
  Alcotest.(check string) "single keeper" "alpha"
    (single_open |> member "keeper" |> to_string);
  Alcotest.(check bool) "single keeperCount null" true
    (single_open |> member "keeperCount" = `Null);
  Alcotest.(check int) "single openCount" 1
    (single_open |> member "openCount" |> to_int);
  Alcotest.(check int) "single returned" 1
    (single_open |> member "returned" |> to_int);
  let row = single_open |> member "asks" |> index 0 in
  Alcotest.(check string) "askId" "ask-open"
    (row |> member "askId" |> to_string);
  Alcotest.(check string) "taskId" "task-9"
    (row |> member "taskId" |> to_string);
  Alcotest.(check string) "goalId" "goal-3"
    (row |> member "goalId" |> to_string);
  Alcotest.(check string) "traceId" "trace-42"
    (row |> member "sourceTurnRef" |> member "traceId" |> to_string);
  Alcotest.(check int) "absoluteTurn" 7
    (row |> member "sourceTurnRef" |> member "absoluteTurn" |> to_int);
  let q0 = row |> member "questions" |> index 0 in
  Alcotest.(check string) "mode MULTI" "MULTI"
    (q0 |> member "mode" |> to_string);
  Alcotest.(check bool) "freeText.allowed" true
    (q0 |> member "freeText" |> member "allowed" |> to_bool);
  Alcotest.(check string) "freeText.hint" "or describe"
    (q0 |> member "freeText" |> member "hint" |> to_string);
  Alcotest.(check bool) "resolution open" true
    (row |> member "resolution" |> member "open" |> to_bool);
  (* includeResolved: true surfaces Open, Answered, and Withdrawn resolutions. *)
  let all_alpha =
    exec_ok ~config ~reads_keeper:(fun k -> k = "alpha")
      {|{ keeperAsks(includeResolved: true, keeper: "alpha") {
            ... on KeeperAsksList {
              openCount returned
              asks {
                askId
                resolution {
                  __typename
                  ... on KeeperAskAnswered { answeredAt answeredQuestionIds }
                  ... on KeeperAskWithdrawn { reason withdrawnAt }
                }
              }
            }
          } }|}
    |> member "data" |> member "keeperAsks"
  in
  Alcotest.(check int) "all openCount" 1
    (all_alpha |> member "openCount" |> to_int);
  Alcotest.(check int) "all returned" 3
    (all_alpha |> member "returned" |> to_int);
  let res_types =
    all_alpha |> member "asks" |> to_list
    |> List.map (fun r -> r |> member "resolution" |> member "__typename" |> to_string)
  in
  Alcotest.(check (list string)) "all three resolution branches"
    [ "KeeperAskOpen"; "KeeperAskAnswered"; "KeeperAskWithdrawn" ] res_types;
  let ans = all_alpha |> member "asks" |> index 1 |> member "resolution" in
  Alcotest.(check (list string)) "answeredQuestionIds" [ "q2" ]
    (ans |> member "answeredQuestionIds" |> to_list |> List.map to_string);
  let wd = all_alpha |> member "asks" |> index 2 |> member "resolution" in
  Alcotest.(check string) "withdrawn reason" "superseded"
    (wd |> member "reason" |> to_string);
  (* Fleet discovery filters through reads_keeper and sorts owners. *)
  let fleet_filtered =
    exec_ok ~config ~reads_keeper:(fun k -> k = "alpha")
      {|{ keeperAsks {
            ... on KeeperAsksList {
              scope keeper keeperCount openCount returned
              asks { keeperName askId }
            }
          } }|}
    |> member "data" |> member "keeperAsks"
  in
  Alcotest.(check string) "fleet scope" "FLEET"
    (fleet_filtered |> member "scope" |> to_string);
  Alcotest.(check bool) "fleet keeper null" true
    (fleet_filtered |> member "keeper" = `Null);
  Alcotest.(check int) "filtered keeperCount" 1
    (fleet_filtered |> member "keeperCount" |> to_int);
  Alcotest.(check (list string)) "filtered asks exclude beta" [ "alpha" ]
    (fleet_filtered |> member "asks" |> to_list
    |> List.map (fun r -> r |> member "keeperName" |> to_string));
  let fleet_all =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      {|{ keeperAsks {
            ... on KeeperAsksList {
              keeperCount openCount returned
              asks { keeperName askId }
            }
          } }|}
    |> member "data" |> member "keeperAsks"
  in
  Alcotest.(check int) "fleet keeperCount" 2
    (fleet_all |> member "keeperCount" |> to_int);
  Alcotest.(check (list string)) "fleet sorted owners" [ "alpha"; "beta" ]
    (fleet_all |> member "asks" |> to_list
    |> List.map (fun r -> r |> member "keeperName" |> to_string))

let test_keeper_asks_unreadable_log_sanitizes_host_paths () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let path = Keeper_ask_store.log_path ~base_path ~keeper_name:"corrupt" in
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
  (* A malformed final row is recoverable; damage before it is fatal. *)
  Fs_compat.save_file path "{broken-json\n{broken-final-row\n";
  let check_unavailable label query =
    let res =
      exec_ok ~config ~reads_keeper:(Fun.const true) query
      |> member "data" |> member "keeperAsks"
    in
    Alcotest.(check string) (label ^ " typename") "KeeperAsksUnavailable"
      (res |> member "__typename" |> to_string);
    let detail = res |> member "detail" |> to_string in
    Alcotest.(check bool) (label ^ " non-empty detail") true
      (String.length detail > 0);
    Alcotest.(check bool) (label ^ " hides base_path") false
      (contains_substring ~sub:base_path detail)
  in
  check_unavailable "single"
    {|{ keeperAsks(keeper: "corrupt") { __typename ... on KeeperAsksUnavailable { detail } } }|};
  check_unavailable "fleet"
    {|{ keeperAsks { __typename ... on KeeperAsksUnavailable { detail } } }|}

(* Every field of a KeeperAsk, so the list and the Node are compared whole. *)
let keeper_ask_selection =
  {|__typename id askId keeper { name } keeperName askedAt
    sourceTurnRef { traceId absoluteTurn }
    context returnsTo taskId goalId
    questions {
      questionId header prompt mode
      freeText { allowed hint }
      choices { choiceId label description }
    }
    resolution {
      __typename
      ... on KeeperAskOpen { open }
      ... on KeeperAskAnswered {
        answeredAt answeredQuestionIds
        turn { state at disposition }
        toolResults { succeeded failed unconfirmed latest { tool at } }
      }
      ... on KeeperAskWithdrawn { reason withdrawnAt }
    }
    pushedToOperator|}

let read_keeper_ask_node ~config ?reads_keeper id =
  exec_ok ~config ?reads_keeper
    ~variables_json:(`Assoc [ ("id", `String id) ])
    (Printf.sprintf
       "query Q($id: ID!) { node(id: $id) { ... on KeeperAsk { %s } } }"
       keeper_ask_selection)

let node_of json =
  let open Yojson.Safe.Util in
  json |> member "data" |> member "node"

let check_json label expected actual =
  Alcotest.(check string) label
    (Yojson.Safe.pretty_to_string expected)
    (Yojson.Safe.pretty_to_string actual)

let test_an_answered_question_says_what_followed () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let ask =
    mk_ask ~ask_id:"followed" ~keeper_name:"alpha" ~asked_at:1000.0
      ~questions:
        [ mk_question ~id:"q1" ~header:"Confirm" ~prompt:"Proceed?"
            ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only
            ~choices:[ mk_choice ~id:"yes" ~label:"Yes" () ]
        ]
      ()
  in
  ok_or_fail "record_ask" (Keeper_ask_store.record_ask ~base_path ask);
  let answered_at = 1015.0 in
  (match
     Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path
       ~keeper_name:"alpha" ~ask_id:"followed"
       ~submissions:[ "q1", Keeper_ask.Chose { choice_ids = [ "yes" ] } ]
       ~responder:
         { Keeper_ask.surface = Surface_ref.Dashboard { session_id = None }
         ; actor_id = Some "op-1"
         ; display_name = None
         }
       ~now:answered_at
   with
  | Ok _ -> ()
  | Error err ->
      Alcotest.fail (Keeper_ask_store.answer_failure_to_string err));
  let id =
    Masc.Graphql_node_ref.(
      encode (Keeper_ask { keeper_name = "alpha"; ask_id = "followed" }))
  in
  let resolution () =
    let answer = read_keeper_ask_node ~config ~reads_keeper:(Fun.const true) id in
    Alcotest.(check (list string)) "no error" [] (error_messages answer);
    node_of answer |> member "resolution"
  in
  let before = resolution () in
  check_json "no turn has taken the answer"
    (`Assoc [ "state", `String "NOT_STARTED"; "at", `Null; "disposition", `Null ])
    (before |> member "turn");
  check_json "a tool-call log that is not open is not an empty one" `Null
    (before |> member "toolResults");
  let pointer = Masc.Keeper_ask_answer_wake.answer_pointer ~answered_at ask in
  Keeper_reaction_ledger.record_event_queue_turn_started ~base_path
    ~keeper_name:"alpha" pointer;
  Keeper_reaction_ledger.record_event_queue_turn_finished ~base_path
    ~keeper_name:"alpha"
    ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed pointer;
  let turn = resolution () |> member "turn" in
  Alcotest.(check (pair string string)) "the turn that took it failed"
    ("FINISHED", "FAILED")
    ( turn |> member "state" |> to_string
    , turn |> member "disposition" |> to_string );
  Alcotest.(check bool) "and says when" true (turn |> member "at" <> `Null);
  let ledger = Keeper_reaction_ledger.store_dir ~base_path ~keeper_name:"alpha" in
  Sys.rename ledger (ledger ^ ".aside");
  Out_channel.with_open_bin ledger (fun oc ->
      output_string oc "not a directory");
  Fun.protect ~finally:Masc.Keeper_tool_call_log.reset_for_testing (fun () ->
      Masc.Keeper_tool_call_log.init ~base_path ();
      let unread = resolution () in
      check_json "a ledger that cannot be read is not a turn that never came"
        `Null
        (unread |> member "turn");
      check_json "the tool results are read apart from it"
        (`Assoc
          [ "succeeded", `Int 0; "failed", `Int 0; "unconfirmed", `Int 0
          ; "latest", `Null
          ])
        (unread |> member "toolResults"))

let test_keeper_ask_node_is_the_listed_question () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let question =
    mk_question ~id:"q1" ~header:"Confirm" ~prompt:"Proceed?"
      ~mode:Keeper_ask.Single
      ~free_text:(Keeper_ask.Free_text_allowed { hint = Some "or say why" })
      ~choices:[ mk_choice ~id:"yes" ~label:"Yes" ~description:"now" () ]
  in
  let ask ~ask_id ~keeper_name ~asked_at =
    mk_ask ~ask_id ~keeper_name ~asked_at ~context:("about " ^ ask_id)
      ~source_turn_ref:(Ids.Turn_ref.make ~trace_id:"trace-7" ~absolute_turn:3)
      ~task_id:"task-9" ~goal_id:"goal-3" ~questions:[ question ] ()
  in
  (* Two Keepers use one ask id, and a third id holds the character that
     separates the two columns. *)
  List.iter
    (fun a ->
      ok_or_fail "record_ask" (Keeper_ask_store.record_ask ~base_path a))
    [ ask ~ask_id:"shared" ~keeper_name:"alpha" ~asked_at:1000.0
    ; ask ~ask_id:"a/b%2F" ~keeper_name:"alpha" ~asked_at:1010.0
    ; ask ~ask_id:"withdrawn" ~keeper_name:"alpha" ~asked_at:1020.0
    ; ask ~ask_id:"shared" ~keeper_name:"beta" ~asked_at:1030.0
    ];
  (match
     Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path
       ~keeper_name:"alpha" ~ask_id:"a/b%2F"
       ~submissions:[ "q1", Keeper_ask.Chose { choice_ids = [ "yes" ] } ]
       ~responder:
         { Keeper_ask.surface = Surface_ref.Dashboard { session_id = Some "s1" }
         ; actor_id = Some "op-1"
         ; display_name = Some "Op"
         }
       ~now:1015.0
   with
  | Ok _ -> ()
  | Error err ->
      Alcotest.fail (Keeper_ask_store.answer_failure_to_string err));
  (match
     Keeper_ask_store.withdraw ~base_path ~keeper_name:"alpha"
       ~ask_id:"withdrawn" ~reason:"superseded" ~now:1025.0
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.fail (Keeper_ask_store.withdraw_failure_to_string err));
  let rows =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      (Printf.sprintf
         "{ keeperAsks(includeResolved: true) { ... on KeeperAsksList { asks \
          { %s } } } }"
         keeper_ask_selection)
    |> member "data" |> member "keeperAsks" |> member "asks" |> to_list
  in
  Alcotest.(check (list (triple string string string)))
    "the list holds the four questions"
    [ "alpha", "shared", "KeeperAskOpen"
    ; "alpha", "a/b%2F", "KeeperAskAnswered"
    ; "alpha", "withdrawn", "KeeperAskWithdrawn"
    ; "beta", "shared", "KeeperAskOpen"
    ]
    (List.map
       (fun row ->
         ( row |> member "keeperName" |> to_string
         , row |> member "askId" |> to_string
         , row |> member "resolution" |> member "__typename" |> to_string ))
       rows);
  let ids = List.map (fun row -> row |> member "id" |> to_string) rows in
  Alcotest.(check int) "each question has its own id" (List.length ids)
    (List.length (List.sort_uniq String.compare ids));
  List.iter2
    (fun row id ->
      let answer =
        read_keeper_ask_node ~config ~reads_keeper:(Fun.const true) id
      in
      Alcotest.(check (list string)) "no error" [] (error_messages answer);
      check_json "the Node is the listed question" row (node_of answer))
    rows ids;
  let missing =
    read_keeper_ask_node ~config ~reads_keeper:(Fun.const true)
      Masc.Graphql_node_ref.(
        encode (Keeper_ask { keeper_name = "alpha"; ask_id = "never-asked" }))
  in
  Alcotest.(check (list string)) "a question that was not asked has no error" []
    (error_messages missing);
  check_json "a question that was not asked is null" `Null (node_of missing)

(* The Node answers a caller as [keeperAsks(keeper:)] answers the caller for
   the same Keeper. *)
let test_keeper_ask_node_refuses_as_its_root () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let ask =
    mk_ask ~ask_id:"ask-1" ~keeper_name:"alpha" ~asked_at:1000.0
      ~questions:
        [ mk_question ~id:"q1" ~header:"Confirm" ~prompt:"Proceed?"
            ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only
            ~choices:[ mk_choice ~id:"yes" ~label:"Yes" () ]
        ]
      ()
  in
  ok_or_fail "record_ask" (Keeper_ask_store.record_ask ~base_path ask);
  let id_of ~ask_id =
    Masc.Graphql_node_ref.(
      encode (Keeper_ask { keeper_name = "alpha"; ask_id }))
  in
  let root ~reads_keeper =
    exec_ok ~config ~reads_keeper
      {|{ keeperAsks(keeper: "alpha") {
            __typename ... on KeeperAsksUnavailable { detail }
          } }|}
  in
  let check_same_refusal label ~reads_keeper =
    let refused = coded_errors (root ~reads_keeper) in
    Alcotest.(check bool) (label ^ ": the root refuses") true (refused <> []);
    List.iter
      (fun ask_id ->
        let answer = read_keeper_ask_node ~config ~reads_keeper (id_of ~ask_id) in
        Alcotest.(check (list (pair string (option string))))
          (Printf.sprintf
             "%s: the Node of %s refuses with the root's message and code" label
             ask_id)
          refused (coded_errors answer);
        check_json (label ^ ": a refused Node is null") `Null (node_of answer))
      [ "ask-1"; "never-asked" ]
  in
  let reads_all_but_alpha keeper = keeper <> "alpha" in
  check_same_refusal "an unreadable Keeper" ~reads_keeper:reads_all_but_alpha;
  Fs_compat.save_file
    (Keeper_ask_store.log_path ~base_path ~keeper_name:"alpha")
    "{broken-json\n{broken-final-row\n";
  (* The judge answers before the log is read, so a caller who cannot read the
     Keeper does not learn that its log is damaged. *)
  check_same_refusal "an unreadable Keeper with a damaged log"
    ~reads_keeper:reads_all_but_alpha;
  let detail =
    root ~reads_keeper:(Fun.const true)
    |> member "data" |> member "keeperAsks" |> member "detail" |> to_string
  in
  let answer =
    read_keeper_ask_node ~config ~reads_keeper:(Fun.const true)
      (id_of ~ask_id:"ask-1")
  in
  Alcotest.(check (list string))
    "a damaged log fails the Node with the root's detail" [ detail ]
    (error_messages answer);
  check_json "a Node whose log is damaged is null" `Null (node_of answer)

(* ------------------------------------------------------------------------- *)
(* Query.scheduledAutomation tests                                            *)
(* ------------------------------------------------------------------------- *)

let test_scheduled_automation_empty_and_validation () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.scheduledAutomation as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "scheduledAutomation"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let narrowed = make_narrowed_worker () in
  Alcotest.(check bool) "narrowed worker refused" true
    (exec_ok ~config ~caller:narrowed
       "{ scheduledAutomation { __typename } }"
    |> error_messages <> []);
  let empty_page =
    exec_ok ~config
      {|{ scheduledAutomation {
            __typename
            ... on ScheduledAutomationPage {
              activeOnlySelector payloadTargetSelector runnerStatus
              requestCount requestLimit truncated keeperTargets
              counts { scheduled due running succeeded failed cancelled expired }
              wakeCounts { retained running succeeded failed activeWithFailedNewestWake retentionPerSchedule }
              fsm { state activeCount terminalCount nextDueAt nextDueAtUnix }
              requests { scheduleId }
            }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "empty page typename" "ScheduledAutomationPage"
    (empty_page |> member "__typename" |> to_string);
  Alcotest.(check string) "runner NOT_STARTED" "NOT_STARTED"
    (empty_page |> member "runnerStatus" |> to_string);
  Alcotest.(check int) "requestCount 0" 0
    (empty_page |> member "requestCount" |> to_int);
  Alcotest.(check int) "requestLimit 20" 20
    (empty_page |> member "requestLimit" |> to_int);
  Alcotest.(check string) "fsm IDLE" "IDLE"
    (empty_page |> member "fsm" |> member "state" |> to_string);
  Alcotest.(check int) "retentionPerSchedule"
    Schedule_store.terminal_wakes_retained_per_schedule
    (empty_page |> member "wakeCounts" |> member "retentionPerSchedule"
    |> to_int);
  (* Invalid cursor returns ScheduledAutomationInvalidCursor. *)
  let bad_cursor =
    exec_ok ~config
      {|{ scheduledAutomation(cursor: "%%%") {
            __typename ... on ScheduledAutomationInvalidCursor { detail }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "invalid cursor typename"
    "ScheduledAutomationInvalidCursor"
    (bad_cursor |> member "__typename" |> to_string);
  (* Blank scheduleId returns ScheduledAutomationInvalidId. *)
  let blank_id =
    exec_ok ~config
      {|{ scheduledAutomation(scheduleId: "   ") {
            __typename ... on ScheduledAutomationInvalidId { generatedAt detail }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "invalid id typename" "ScheduledAutomationInvalidId"
    (blank_id |> member "__typename" |> to_string);
  (* Unknown scheduleId returns ScheduledAutomationNotFound. *)
  let nf =
    exec_ok ~config
      {|{ scheduledAutomation(scheduleId: "missing-id") {
            __typename ... on ScheduledAutomationNotFound { scheduleId }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "not found typename" "ScheduledAutomationNotFound"
    (nf |> member "__typename" |> to_string);
  Alcotest.(check string) "not found scheduleId" "missing-id"
    (nf |> member "scheduleId" |> to_string);
  (* Combining scheduleId with page selectors returns a GraphQL error. *)
  Alcotest.(check (list string))
    "conflicting selector rejected"
    [ "scheduleId cannot be combined with activeOnly, payloadTarget, or cursor" ]
    (exec_ok ~config
       {|{ scheduledAutomation(activeOnly: true, scheduleId: "s1") { __typename } }|}
    |> error_messages)

let test_scheduled_automation_page_definitions_filters_pagination_and_detail ()
    =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let _ =
    insert_schedule config ~schedule_id:"sched-keeper-watch" ~due_at:200.0
      ~expires_at:500.0 ~recurrence:Schedule_domain.One_shot
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.keeper_wake
          ; ( "body"
            , `Assoc
                [ "keeper_name", `String "alpha"
                ; "message", `String "check release CI"
                ; "title", `String "CI Watch"
                ; "urgency", `String "immediate"
                ; "delivery", `String "queue"
                ; ( "until_github_run"
                  , `Assoc
                      [ "repo", `String "jeong-sik/masc"
                      ; "run_id", `Int 12345678901
                      ; "run_attempt", `Int 2
                      ] )
                ] )
          ])
      ()
  in
  let lane_req =
    insert_schedule config ~schedule_id:"sched-lane" ~due_at:150.0
      ~recurrence:(Schedule_domain.Interval { interval_sec = 300 })
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.lane_act
          ; ( "body"
            , `Assoc
                [ "installation_id", `String "quiz"
                ; "action", `Assoc [ "op", `String "tick" ]
                ] )
          ])
      ()
  in
  let _ =
    insert_schedule config ~schedule_id:"sched-daily-cancelled" ~due_at:250.0
      ~recurrence:
        (Schedule_domain.Daily
           { hour = 9; minute = 30; second = 0; timezone = "UTC+09:00" })
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.keeper_wake
          ; ( "body"
            , `Assoc
                [ "keeper_name", `String "beta"
                ; "message", `String "morning check"
                ] )
          ])
      ()
  in
  let _ =
    insert_schedule config ~schedule_id:"sched-cron-opaque" ~due_at:300.0
      ~recurrence:
        (Schedule_domain.Cron
           { expression = "*/15 * * * *"; timezone = "UTC" })
      ~payload:
        (`Assoc
          [ "kind", `String "legacy.opaque"
          ; "body", `Assoc [ "note", `String "raw" ]
          ])
      ()
  in
  (* Dispatch sched-lane once with a typed Lane_act_handed_over receipt. *)
  let _ =
    store_ok "refresh_due"
      (Schedule_store.refresh_due config ~now:160.0
         ~retention_days:Schedule_store.terminal_schedule_retention_days)
  in
  let state_after_due =
    match Schedule_store.read_state_result config with
    | Ok s -> s
    | Error err -> Alcotest.fail (Schedule_store.read_error_to_string err)
  in
  let due_lane =
    match Schedule_store.find_schedule state_after_due ~schedule_id:"sched-lane"
    with
    | Some r -> r
    | None -> Alcotest.fail "sched-lane missing after refresh_due"
  in
  let started =
    store_ok "start_due"
      (Schedule_store.start_due_candidate config ~now:160.0 ~candidate:due_lane)
  in
  let receipt_json =
    Schedule_dispatch_receipt.dispatch_receipt_to_yojson
      (Schedule_dispatch_receipt.Lane_act_handed_over
         { installation_id = "quiz"
         ; instance_id = "inst-1"
         ; request_id = "req-1"
         ; schedule_instance_id = lane_req.Schedule_domain.schedule_instance_id
         ; schedule_id = "sched-lane"
         })
  in
  let _ =
    store_ok "accept_running"
      (Schedule_store.accept_running config ~now:161.0
         ~attempt:started.Schedule_store.attempt ~detail:receipt_json ())
  in
  (* Cancel sched-daily-cancelled. *)
  let cancellation =
    ok_or_fail "cancellation"
      (Schedule_domain.make_cancellation
         ~cancelled_by:(human ~display_name:"Op" "op-1")
         ~reason:"no longer needed")
  in
  let _ =
    store_ok "cancel_request"
      (Schedule_store.cancel_request config
         ~authority:Schedule_store.Operator_authority
         ~schedule_id:"sched-daily-cancelled" ~cancellation
         ~withdraw_queued_wakes:(fun _ _ -> Ok ()))
  in
  (* Query fleet page. *)
  let page =
    exec_ok ~config
      {|{ scheduledAutomation {
            ... on ScheduledAutomationPage {
              requestCount requestLimit truncated keeperTargets
              counts { scheduled due running succeeded failed cancelled expired }
              wakeCounts { retained running succeeded failed activeWithFailedNewestWake }
              fsm { state activeCount terminalCount nextDueAtUnix }
              requests {
                scheduleId status payloadSupport payloadTarget payloadKeeperName
                cancellation { reason cancelledBy { actorId kind displayName } }
                recurrence {
                  __typename
                  ... on ScheduleRecurrenceOneShot { oneShot }
                  ... on ScheduleRecurrenceInterval { intervalSec }
                  ... on ScheduleRecurrenceDaily { hour minute second timezone }
                  ... on ScheduleRecurrenceCron { expression timezone }
                }
                definition {
                  __typename
                  ... on ScheduleKeeperWakeDefinition {
                    keeperName message title urgency delivery
                    watch {
                      __typename
                      ... on ScheduleGithubRunWatch { repo runId runAttempt url }
                    }
                  }
                  ... on ScheduleLaneActDefinition { installationId actionJson }
                  ... on ScheduleOpaquePayloadDefinition { kind payloadJson }
                }
                lastWake {
                  status settlementKind
                  dispatchReceipt { kind rawKind installationId instanceId requestId }
                }
              }
            }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check int) "requestCount" 4
    (page |> member "requestCount" |> to_int);
  Alcotest.(check (list string)) "keeperTargets" [ "alpha"; "beta" ]
    (page |> member "keeperTargets" |> to_list |> List.map to_string);
  Alcotest.(check int) "counts.scheduled" 3
    (page |> member "counts" |> member "scheduled" |> to_int);
  Alcotest.(check int) "counts.cancelled" 1
    (page |> member "counts" |> member "cancelled" |> to_int);
  Alcotest.(check int) "wakeCounts.succeeded" 1
    (page |> member "wakeCounts" |> member "succeeded" |> to_int);
  Alcotest.(check string) "fsm.state SCHEDULED" "SCHEDULED"
    (page |> member "fsm" |> member "state" |> to_string);
  Alcotest.(check int) "fsm.activeCount" 3
    (page |> member "fsm" |> member "activeCount" |> to_int);
  Alcotest.(check int) "fsm.terminalCount" 1
    (page |> member "fsm" |> member "terminalCount" |> to_int);
  let rows = page |> member "requests" |> to_list in
  let ids = List.map (fun r -> r |> member "scheduleId" |> to_string) rows in
  (* Active schedules sorted by soonest dueAt (200, 300, 450), then terminal (250). *)
  Alcotest.(check (list string)) "sorted schedule order"
    [ "sched-keeper-watch"
    ; "sched-cron-opaque"
    ; "sched-lane"
    ; "sched-daily-cancelled"
    ]
    ids;
  let watch_row = List.nth rows 0 in
  Alcotest.(check string) "keeper wake support SUPPORTED" "SUPPORTED"
    (watch_row |> member "payloadSupport" |> to_string);
  Alcotest.(check string) "the target keeps its keeper: prefix" "keeper:alpha"
    (watch_row |> member "payloadTarget" |> to_string);
  Alcotest.(check string) "the bare Keeper name has its own field" "alpha"
    (watch_row |> member "payloadKeeperName" |> to_string);
  let watch_def = watch_row |> member "definition" in
  Alcotest.(check string) "the message is whole" "check release CI"
    (watch_def |> member "message" |> to_string);
  Alcotest.(check string) "keeper wake definition"
    "ScheduleKeeperWakeDefinition"
    (watch_def |> member "__typename" |> to_string);
  Alcotest.(check string) "urgency IMMEDIATE" "IMMEDIATE"
    (watch_def |> member "urgency" |> to_string);
  Alcotest.(check string) "delivery QUEUE" "QUEUE"
    (watch_def |> member "delivery" |> to_string);
  Alcotest.(check string) "11-digit runId preserved as String" "12345678901"
    (watch_def |> member "watch" |> member "runId" |> to_string);
  Alcotest.(check int) "runAttempt" 2
    (watch_def |> member "watch" |> member "runAttempt" |> to_int);
  let opaque_row = List.nth rows 1 in
  Alcotest.(check string) "opaque support UNSUPPORTED" "UNSUPPORTED"
    (opaque_row |> member "payloadSupport" |> to_string);
  Alcotest.(check string) "opaque definition typename"
    "ScheduleOpaquePayloadDefinition"
    (opaque_row |> member "definition" |> member "__typename" |> to_string);
  Alcotest.(check string) "cron recurrence expression" "*/15 * * * *"
    (opaque_row |> member "recurrence" |> member "expression" |> to_string);
  let lane_row = List.nth rows 2 in
  Alcotest.(check string) "lane definition" "ScheduleLaneActDefinition"
    (lane_row |> member "definition" |> member "__typename" |> to_string);
  Alcotest.(check string) "lane receipt kind" "LANE_ACT_HANDED_OVER"
    (lane_row |> member "lastWake" |> member "dispatchReceipt" |> member "kind"
    |> to_string);
  let cancelled_row = List.nth rows 3 in
  Alcotest.(check string) "cancellation reason" "no longer needed"
    (cancelled_row |> member "cancellation" |> member "reason" |> to_string);
  Alcotest.(check string) "daily timezone" "UTC+09:00"
    (cancelled_row |> member "recurrence" |> member "timezone" |> to_string);
  (* activeOnly: true narrows to 3 active schedules with limit 200. *)
  let active_page =
    exec_ok ~config
      {|{ scheduledAutomation(activeOnly: true) {
            ... on ScheduledAutomationPage {
              activeOnlySelector requestCount requestLimit
              requests { scheduleId }
            }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check bool) "activeOnlySelector true" true
    (active_page |> member "activeOnlySelector" |> to_bool);
  Alcotest.(check int) "active requestCount" 3
    (active_page |> member "requestCount" |> to_int);
  Alcotest.(check int) "narrowed requestLimit" 200
    (active_page |> member "requestLimit" |> to_int);
  (* payloadTarget narrows to keeper:alpha and returns keeperTargets = null. *)
  let target_page =
    exec_ok ~config
      {|{ scheduledAutomation(payloadTarget: "keeper:alpha") {
            ... on ScheduledAutomationPage {
              payloadTargetSelector requestCount keeperTargets
              requests { scheduleId }
            }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "payloadTargetSelector" "keeper:alpha"
    (target_page |> member "payloadTargetSelector" |> to_string);
  Alcotest.(check int) "target requestCount" 1
    (target_page |> member "requestCount" |> to_int);
  Alcotest.(check bool) "scoped keeperTargets null" true
    (target_page |> member "keeperTargets" = `Null);
  (* v2 cursor parity: advance past sched-keeper-watch (active=true, due_at=200.0). *)
  let cursor_after_first =
    `Assoc
      [ "version", `Int 2
      ; "target", `Null
      ; "active_only", `Bool false
      ; "active", `Bool true
      ; "due_at", `Float 200.0
      ; "schedule_id", `String "sched-keeper-watch"
      ]
    |> Yojson.Safe.to_string
    |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
  in
  let second_page =
    exec_ok ~config
      (Printf.sprintf
         {|{ scheduledAutomation(cursor: %S) {
               ... on ScheduledAutomationPage {
                 pageCursor requests { scheduleId }
               }
             } }|}
         cursor_after_first)
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check (list string)) "cursor skips first row"
    [ "sched-cron-opaque"; "sched-lane"; "sched-daily-cancelled" ]
    (second_page |> member "requests" |> to_list
    |> List.map (fun r -> r |> member "scheduleId" |> to_string));
  (* Mismatched activeOnly selector rejects cursor. *)
  let mismatched_cursor =
    exec_ok ~config
      (Printf.sprintf
         {|{ scheduledAutomation(activeOnly: true, cursor: %S) {
               __typename
             } }|}
         cursor_after_first)
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "mismatched selector rejected"
    "ScheduledAutomationInvalidCursor"
    (mismatched_cursor |> member "__typename" |> to_string);
  (* Exact scheduleId lookup returns ScheduledAutomationDetail with wakes. *)
  let detail =
    exec_ok ~config
      {|{ scheduledAutomation(scheduleId: "sched-lane") {
            __typename
            ... on ScheduledAutomationDetail {
              scheduleId wakeCount wakeRetentionPerSchedule
              request { scheduleId status }
              wakes {
                status settlementKind
                dispatchReceipt { kind installationId requestId }
              }
              priorWakes { scheduleId }
            }
          } }|}
    |> member "data" |> member "scheduledAutomation"
  in
  Alcotest.(check string) "detail typename" "ScheduledAutomationDetail"
    (detail |> member "__typename" |> to_string);
  Alcotest.(check int) "detail wakeCount" 1
    (detail |> member "wakeCount" |> to_int);
  Alcotest.(check string) "detail wake settlementKind" "ACCEPTED"
    (detail |> member "wakes" |> index 0 |> member "settlementKind" |> to_string);
  Alcotest.(check string) "detail receipt installationId" "quiz"
    (detail |> member "wakes" |> index 0 |> member "dispatchReceipt"
    |> member "installationId" |> to_string)

(* A schedule of a Keeper its reader may not read changes nothing in their
   answers: not a row, not a count, not where a page ends, not what its id
   says. *)
let test_scheduled_automation_holds_what_its_reader_may_read () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path
  @@ fun (accounts : Masc_test_rbac_fixture.t) ->
  Masc_test_rbac_fixture.register_operator_keeper accounts "fleet";
  Masc_test_rbac_fixture.create_person_keeper accounts
    ~owner:accounts.worker_user_id ~keeper_id:"personal" ~engine_name:"personal";
  let session_of user role =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.principal = Authz_types.Principal.Human user
    ; role
    }
  in
  let person = session_of accounts.worker_user_id Masc_domain.Worker in
  let admin = session_of accounts.admin_user_id Masc_domain.Admin in
  let insert_wake ~schedule_id ~due_at keeper_name message =
    insert_schedule config ~schedule_id ~due_at
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.keeper_wake
          ; ( "body"
            , `Assoc
                [ "keeper_name", `String keeper_name
                ; "message", `String message
                ] )
          ])
      ()
  in
  let page ?cursor caller =
    exec_ok ~config ~caller
      (Printf.sprintf
         {|{ scheduledAutomation%s {
               ... on ScheduledAutomationPage {
                 requestCount requestLimit truncated keeperTargets nextCursor
                 counts { scheduled due running succeeded failed cancelled expired }
                 wakeCounts { retained running succeeded failed activeWithFailedNewestWake }
                 fsm { state activeCount terminalCount nextDueAtUnix }
                 requests {
                   scheduleId
                   definition { ... on ScheduleKeeperWakeDefinition { keeperName message } }
                 }
               }
             } }|}
         (match cursor with
          | None -> ""
          | Some cursor -> Printf.sprintf "(cursor: %S)" cursor))
    |> member "data" |> member "scheduledAutomation"
  in
  let ids answer =
    answer |> member "requests" |> to_list
    |> List.map (fun row -> row |> member "scheduleId" |> to_string)
  in
  let (_ : Schedule_domain.schedule_request) =
    insert_wake ~schedule_id:"sched-personal" ~due_at:900.0 "personal"
      "words for the person"
  in
  let alone = page person in
  Alcotest.(check (list string)) "a member reads their Keeper's schedule"
    [ "sched-personal" ] (ids alone);
  (* The fleet's rows are due earlier and fill a page by themselves. One more
     has already failed, so a wake is on record too. *)
  let failing =
    insert_wake ~schedule_id:"sched-fleet-failed" ~due_at:200.0 "fleet"
      "words for the fleet"
  in
  let waiting =
    List.init (alone |> member "requestLimit" |> to_int) (fun index ->
      insert_wake
        ~schedule_id:(Printf.sprintf "sched-fleet-%d" index)
        ~due_at:(300.0 +. Float.of_int index)
        "fleet" "words for the fleet")
  in
  let (_ : Schedule_store.state * int) =
    store_ok "refresh_due"
      (Schedule_store.refresh_due config ~now:201.0
         ~retention_days:Schedule_store.terminal_schedule_retention_days)
  in
  let (_ : Schedule_domain.schedule_request) =
    store_ok "fail_due_candidate"
      (Schedule_store.fail_due_candidate config ~now:201.0 ~candidate:failing
         ~error:"not delivered")
  in
  check_json "the fleet's schedules change nothing in the member's page" alone
    (page person);
  let rec pages ?cursor caller =
    let answer = page ?cursor caller in
    match answer |> member "nextCursor" |> to_string_option with
    | None -> [ ids answer ]
    | Some cursor -> ids answer :: pages ~cursor caller
  in
  Alcotest.(check (list (list string)))
    "an administrator's pages hold the fleet's schedules alone"
    [ List.map
        (fun (request : Schedule_domain.schedule_request) -> request.schedule_id)
        waiting
    ; [ "sched-fleet-failed" ]
    ]
    (pages admin);
  let by_id caller schedule_id =
    exec_ok ~config ~caller
      (Printf.sprintf
         {|{ scheduledAutomation(scheduleId: %S) {
               __typename
               ... on ScheduledAutomationNotFound { scheduleId }
               ... on ScheduledAutomationDetail {
                 request { definition { ... on ScheduleKeeperWakeDefinition { message } } }
               }
             } }|}
         schedule_id)
    |> member "data" |> member "scheduledAutomation"
  in
  List.iter
    (fun (label, caller, schedule_id) ->
      check_json label
        (`Assoc
          [ "__typename", `String "ScheduledAutomationNotFound"
          ; "scheduleId", `String schedule_id
          ])
        (by_id caller schedule_id))
    [ "an id nobody has", person, "sched-nobody"
    ; "the id of an Operator Keeper's schedule, asked by a member", person
    , "sched-fleet-failed"
    ; "the id of a member's schedule, asked by an administrator", admin
    , "sched-personal"
    ];
  Alcotest.(check string) "a member opens their Keeper's schedule by its id"
    "words for the person"
    (by_id person "sched-personal" |> member "request" |> member "definition"
    |> member "message" |> to_string)

let test_scheduled_automation_corrupt_store_sanitizes_host_paths () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let path =
    Filename.concat (Workspace_utils.masc_dir config)
      Schedule_store.schedules_filename
  in
  Fs_compat.save_file path "{not valid schedule json";
  let check_unavailable label query =
    let res =
      exec_ok ~config query |> member "data" |> member "scheduledAutomation"
    in
    Alcotest.(check string) (label ^ " typename")
      "ScheduledAutomationUnavailable"
      (res |> member "__typename" |> to_string);
    let detail = res |> member "detail" |> to_string in
    Alcotest.(check bool) (label ^ " non-empty detail") true
      (String.length detail > 0);
    Alcotest.(check bool) (label ^ " hides base_path") false
      (contains_substring ~sub:base_path detail)
  in
  check_unavailable "page"
    "{ scheduledAutomation { __typename ... on ScheduledAutomationUnavailable { detail } } }";
  check_unavailable "detail"
    {|{ scheduledAutomation(scheduleId: "sched-1") { __typename ... on ScheduledAutomationUnavailable { detail } } }|}

let () =
  Alcotest.run "graphql_gate"
    [ ( "keeperAsks"
      , [ Alcotest.test_case "RBAC narrowing and not-found"
            `Quick test_keeper_asks_authz
        ; Alcotest.test_case
            "single-keeper, includeResolved, all 3 resolutions, and fleet filtering"
            `Quick test_keeper_asks_single_and_fleet_lifecycle
        ; Alcotest.test_case "keeperAsks names where the answer returns"
            `Quick test_keeper_asks_name_where_the_answer_returns
        ; Alcotest.test_case "unreadable ask log returns sanitized unavailable"
            `Quick test_keeper_asks_unreadable_log_sanitizes_host_paths
        ; Alcotest.test_case "an answered question says what followed" `Quick
            test_an_answered_question_says_what_followed
        ; Alcotest.test_case "a KeeperAsk Node is the listed question" `Quick
            test_keeper_ask_node_is_the_listed_question
        ; Alcotest.test_case "a KeeperAsk Node refuses as its root" `Quick
            test_keeper_ask_node_refuses_as_its_root
        ] )
    ; ( "scheduledAutomation"
      , [ Alcotest.test_case
            "empty workspace, validation, invalid cursor/id, and RBAC narrowing"
            `Quick test_scheduled_automation_empty_and_validation
        ; Alcotest.test_case
            "definitions, recurrences, filters, v2 cursor parity, and exact detail"
            `Quick
            test_scheduled_automation_page_definitions_filters_pagination_and_detail
        ; Alcotest.test_case "a page and an id answer what the reader may read"
            `Quick test_scheduled_automation_holds_what_its_reader_may_read
        ; Alcotest.test_case
            "corrupt schedule store returns sanitized unavailable" `Quick
            test_scheduled_automation_corrupt_store_sanitizes_host_paths
        ] )
    ]
