open Alcotest
open Masc
open Test_schedule_tool_wiring_fixture

let test_get_recurring_schedule_after_accept_advance () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-recurring-get-after-accept" in
  let request : Schedule_domain.schedule_request =
    create_service_exn
      config
      ~schedule_id
      ~due_at:200.0
      ~payload:(keeper_wake_payload "run every minute")
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      ()
  in
  (match Schedule_store.refresh_due config ~now:200.0
    ~retention_days:Schedule_store.terminal_schedule_retention_days with
   | Ok _ -> ()
   | Error err -> fail (Schedule_store.store_error_to_string err));
  let started =
    match Schedule_store.start_due_candidate config ~now:201.0 ~candidate:request with
    | Ok started -> started
    | Error err -> fail (Schedule_store.store_error_to_string err)
  in
  let advanced : Schedule_domain.schedule_request =
    match Schedule_store.accept_running config ~now:202.0 ~attempt:started.attempt () with
    | Ok stored -> stored
    | Error err -> fail (Schedule_store.store_error_to_string err)
  in
  check bool "recurring request advanced past the fired occurrence" true
    (advanced.due_at > request.due_at);
  let get_result =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String schedule_id ])
  in
  check bool "advanced recurring request remains readable" true
    (Tool_result.is_success get_result);
  let open Yojson.Safe.Util in
  check (float 0.001) "get returns the current next occurrence" advanced.due_at
    (Tool_result.data get_result |> member "due_at" |> to_float)
;;

let keeper_wake_payload_for keeper_name message =
  `Assoc
    [ "kind", `String Schedule_supported_kinds.keeper_wake
    ; ( "body"
      , `Assoc [ "keeper_name", `String keeper_name; "message", `String message ] )
    ]
;;

let listed_ids result =
  let open Yojson.Safe.Util in
  Tool_result.data result
  |> member "schedules"
  |> to_list
  |> List.map (fun row -> row |> member "schedule_id" |> to_string)
;;

(* Three schedules, one per relation to the caller ([schedule_ctx] calls as
   scheduler-agent): one it created, one that wakes it, one that is neither.
   A caller that could not tell its own rows from 1,232 others read a 144 KB
   listing and still did not find them. *)
let test_list_reads_the_owner_it_is_asked_for () =
  with_config
  @@ fun config ->
  let create schedule_id ~scheduled_by ~wakes =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id
        ~requested_by:(human "operator")
        ~scheduled_by:(automated scheduled_by)
        ~due_at:200.0
        ~payload:(keeper_wake_payload_for wakes ("wake " ^ schedule_id))
        ~source:Schedule_domain.Operator_request ()
    with
    | Ok _ -> ()
    | Error err -> fail (Schedule_service.service_error_to_string err)
  in
  create "sched-a" ~scheduled_by:"scheduler-agent" ~wakes:"schedule-keeper";
  create "sched-b" ~scheduled_by:"other-actor" ~wakes:"scheduler-agent";
  create "sched-c" ~scheduled_by:"other-actor" ~wakes:"schedule-keeper";
  let list_with args =
    dispatch_exn config Tool_schemas_schedule.List_requests (`Assoc args)
  in
  check (list string) "self is either side of the caller" [ "sched-a"; "sched-b" ]
    (listed_ids (list_with [ "owner", `String "self" ]));
  check (list string) "wake_target reads the woken keeper" [ "sched-a"; "sched-c" ]
    (listed_ids
       (list_with
          [ "owner", `String "wake_target"; "owner_name", `String "schedule-keeper" ]));
  check (list string) "scheduled_by reads the creator" [ "sched-b"; "sched-c" ]
    (listed_ids
       (list_with
          [ "owner", `String "scheduled_by"; "owner_name", `String "other-actor" ]));
  check (list string) "all is every row" [ "sched-a"; "sched-b"; "sched-c" ]
    (listed_ids (list_with [ "owner", `String "all" ]));
  let open Yojson.Safe.Util in
  check string "self echoes whom it resolved to" "scheduler-agent"
    (Tool_result.data (list_with [ "owner", `String "self" ])
     |> member "owner_name"
     |> to_string);
  List.iter
    (fun (label, args, fragment) ->
       let refused = list_with args in
       check bool label false (Tool_result.is_success refused);
       check bool (label ^ " says why") true
         (String_util.contains_substring (Tool_result.message refused) fragment))
    [ "owner is required", [], "owner is required"
    ; ( "a name next to self is refused"
      , [ "owner", `String "self"; "owner_name", `String "someone" ]
      , "owner_name is not accepted with owner=self" )
    ; ( "wake_target needs a name"
      , [ "owner", `String "wake_target" ]
      , "owner_name is required with owner=wake_target" )
    ; "an unknown owner is refused", [ "owner", `String "mine" ], "unknown owner: mine"
    ];
  let row =
    match
      Tool_result.data (list_with [ "owner", `String "all"; "limit", `Int 1 ])
      |> member "schedules"
      |> to_list
    with
    | [ row ] -> row
    | rows -> failf "expected one row, got %d" (List.length rows)
  in
  check (list string) "a row is a summary"
    [ "schedule_id"
    ; "status"
    ; "due_at_iso"
    ; "recurrence_summary"
    ; "wake_target"
    ; "scheduled_by"
    ; "summary"
    ; "last_wake_status"
    ]
    (row |> to_assoc |> List.map fst);
  check string "wake target is the bare keeper name" "schedule-keeper"
    (row |> member "wake_target" |> to_string)
;;

(* Pages follow schedule_id: the next page is every matching row after the
   last id a page showed. The last page has no cursor. *)
let test_list_pages_by_schedule_id () =
  with_config
  @@ fun config ->
  List.iter
    (fun schedule_id ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:200.0
            ~payload:(keeper_wake_payload schedule_id) ()
          : Schedule_domain.schedule_request))
    [ "sched-3"; "sched-1"; "sched-2" ];
  let list_with args =
    dispatch_exn config Tool_schemas_schedule.List_requests (`Assoc args)
  in
  let open Yojson.Safe.Util in
  let first = list_with [ "owner", `String "all"; "limit", `Int 2 ] in
  check (list string) "first page in id order" [ "sched-1"; "sched-2" ] (listed_ids first);
  let cursor = Tool_result.data first |> member "next_cursor" |> to_string in
  let second =
    list_with [ "owner", `String "all"; "limit", `Int 2; "cursor", `String cursor ]
  in
  check (list string) "second page continues after it" [ "sched-3" ] (listed_ids second);
  check bool "the last page has no cursor" true
    (Tool_result.data second |> member "next_cursor" = `Null)
;;

(* [run] gets a member, who owns the Keeper "personal", and an administrator.
   "fleet" is an Operator Keeper. *)
let with_two_readers config run =
  Masc_test_rbac_fixture.with_fixture ~base_path:config.Workspace.base_path
  @@ fun (accounts : Masc_test_rbac_fixture.t) ->
  Masc_test_rbac_fixture.register_operator_keeper accounts "fleet";
  Masc_test_rbac_fixture.create_person_keeper accounts
    ~owner:accounts.worker_user_id ~keeper_id:"personal" ~engine_name:"personal";
  let session_of user role =
    Keeper_access.Caller
      { (Masc_test_deps.operator_caller ()) with
        Auth_gate.principal = Authz_types.Principal.Human user
      ; role
      }
  in
  run
    ~member:(session_of accounts.worker_user_id Masc_domain.Worker)
    ~admin:(session_of accounts.admin_user_id Masc_domain.Admin)
;;

let store_keeper_wakes config rows =
  List.iter
    (fun (schedule_id, keeper_name, message) ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload_for keeper_name message) ()
          : Schedule_domain.schedule_request))
    rows
;;

(* Every second row wakes a Keeper the caller may not read. Such a row is left
   out before the page is cut: a full page holds [limit] rows the caller reads,
   and a cursor promises one more of those. *)
let test_list_pages_hold_the_rows_the_caller_may_read () =
  with_config
  @@ fun config ->
  with_two_readers config
  @@ fun ~member ~admin ->
  store_keeper_wakes config
    [ "sched-1", "personal", "words for the person"
    ; "sched-2", "fleet", "words for the fleet"
    ; "sched-3", "personal", "words for the person"
    ; "sched-4", "fleet", "words for the fleet"
    ];
  let rec pages ?cursor ~hidden keeper_caller limit =
    let from_cursor =
      match cursor with
      | None -> []
      | Some cursor -> [ "cursor", `String cursor ]
    in
    let result =
      dispatch_exn ~keeper_caller config Tool_schemas_schedule.List_requests
        (`Assoc ([ "owner", `String "all"; "limit", `Int limit ] @ from_cursor))
    in
    let page = Tool_result.data result in
    check bool ("a page does not quote: " ^ hidden) false
      (String_util.contains_substring (Yojson.Safe.to_string page) hidden);
    let ids = listed_ids result in
    match Yojson.Safe.Util.(page |> member "next_cursor" |> to_string_option) with
    | None -> [ ids ]
    | Some cursor -> ids :: pages ~cursor ~hidden keeper_caller limit
  in
  check (list (list string)) "a member's rows fill one page" [ [ "sched-1"; "sched-3" ] ]
    (pages ~hidden:"words for the fleet" member 2);
  check (list (list string)) "one row a page" [ [ "sched-1" ]; [ "sched-3" ] ]
    (pages ~hidden:"words for the fleet" member 1);
  check (list (list string)) "an administrator is not shown a member's Keeper"
    [ [ "sched-2"; "sched-4" ] ]
    (pages ~hidden:"words for the person" admin 2)
;;

(* An administrator may make a schedule for a Keeper nobody registered yet.
   That Keeper has no owner, so only an administrator can find the row again. *)
let test_an_administrator_finds_the_schedule_of_an_unregistered_keeper () =
  with_config
  @@ fun config ->
  with_two_readers config
  @@ fun ~member ~admin ->
  store_keeper_wakes config [ "sched-later", "not-registered", "words for a later Keeper" ];
  let lists_and_gets keeper_caller =
    ( listed_ids
        (dispatch_exn ~keeper_caller config Tool_schemas_schedule.List_requests
           (`Assoc [ "owner", `String "all" ]))
    , Tool_result.is_success
        (dispatch_exn ~keeper_caller config Tool_schemas_schedule.Get_request
           (`Assoc [ "schedule_id", `String "sched-later" ])) )
  in
  check (pair (list string) bool) "an administrator" ([ "sched-later" ], true)
    (lists_and_gets admin);
  check (pair (list string) bool) "a member" ([], false) (lists_and_gets member)
;;

let test_lane_schedules_follow_installation_visibility () =
  with_config
  @@ fun config ->
  with_two_readers config
  @@ fun ~member ~admin ->
  let store = Lane_addon_store.of_config config in
  let schedule ?(records = []) installation_id visibility =
    let instance_id = installation_id ^ "-instance" in
    let max_reply_bytes = 4096 in
    let resources = `Assoc [ "max_reply_bytes", `Int max_reply_bytes ] in
    let grants = match records with [] -> [] | _ -> [ "records", `List records ] in
    let binding =
      `Assoc
        [ "instance_id", `String instance_id
        ; "run_id", `String (installation_id ^ "-run")
        ; "observation_seq", `Int 0
        ; "binding", `Assoc (("sources", `List []) :: grants)
        ; "package", `Assoc
            [ "state_storage", `String "ephemeral"
            ; "resources", resources
            ]
        ; ( "configuration"
          , Lane_addon_retained_binding.configuration_owner_json
              { id = installation_id; source_path = installation_id ^ ".toml"; revision = "1" } )
        ; "visibility", Lane_addon_visibility.visibility_to_json visibility
        ; "source_access", Lane_addon_sources.access_to_json Lane_addon_sources.Operator_configuration
        ; "lifecycle", Lane_addon_lifecycle.state_to_json Lane_addon_lifecycle.Attached
        ; "execution_authority", `Null
        ; "resource", `Null
        ]
    in
    (match Lane_addon_retained_binding.check_retained_binding binding with
     | Ok () -> ()
     | Error detail -> fail detail);
    (match Lane_addon_store.save_binding store ~instance_id binding with
     | Ok () -> ()
     | Error detail -> fail detail);
    let body =
      `Assoc
        [ "installation_id", `String installation_id
        ; "action", `Assoc [ "kind", `String "compose" ]
        ]
    in
    ignore
      (create_service_exn config ~schedule_id:("sched-" ^ installation_id) ~due_at:future_due_at
         ~payload:(`Assoc [ "kind", `String Schedule_supported_kinds.lane_act; "body", body ])
         ()
       : Schedule_domain.schedule_request)
  in
  schedule "personal" (Lane_addon_visibility.Keeper_only "personal");
  schedule "operator" Lane_addon_visibility.Operator_only;
  schedule "shared" Lane_addon_visibility.Shared;
  (* A saved installation with a wider recorded audience still contains
     operator material when its worker could read workspace records. *)
  schedule ~records:[ `Assoc [ "source_id", `String "course"; "kind", `String "tasks" ] ]
    "quiz" Lane_addon_visibility.Shared;
  let check_reads keeper_caller expected =
    let listed =
      dispatch_exn ~keeper_caller config Tool_schemas_schedule.List_requests
        (`Assoc [ "owner", `String "all" ])
    in
    check (list string) "visible schedules" expected (listed_ids listed);
    List.iter
      (fun schedule_id ->
        let result =
          dispatch_exn ~keeper_caller config Tool_schemas_schedule.Get_request
            (`Assoc [ "schedule_id", `String schedule_id ])
        in
        check bool schedule_id (List.mem schedule_id expected) (Tool_result.is_success result))
      [ "sched-operator"; "sched-personal"; "sched-quiz"; "sched-shared" ]
  in
  check_reads member [ "sched-personal"; "sched-shared" ];
  check_reads admin [ "sched-operator"; "sched-quiz"; "sched-shared" ];
  check_reads Keeper_access.Operator_keeper_turn [ "sched-shared" ]
;;

(* An MCP caller that gave no name has only a name the endpoint minted for
   its session, which nobody owns across sessions. Where the tool would stand
   on the caller's name -- owner=self, the scheduler, the canceller, a note's
   author -- such a caller is refused, and naming the actor in the arguments
   does not help. *)
let test_an_unnamed_caller_names_the_actor_itself () =
  with_config
  @@ fun config ->
  let caller = Tool_schedule.Unnamed_caller in
  check_refusal "owner=self"
    Schedule_contract_values.Refusal_caller_unidentified
    (dispatch_exn ~caller config Tool_schemas_schedule.List_requests
       (`Assoc [ "owner", `String "self" ]));
  check bool "a named owner still lists" true
    (Tool_result.is_success
       (dispatch_exn ~caller config Tool_schemas_schedule.List_requests
          (`Assoc
            [ "owner", `String "scheduled_by"; "owner_name", `String "scheduler-agent" ])));
  check_refusal "create"
    Schedule_contract_values.Refusal_caller_unidentified
    (dispatch_exn ~caller config Tool_schemas_schedule.Create_request
       (wake_args ~extra:[ "due_in_sec", `Int 60 ] ()));
  check_refusal "create naming a scheduler in the arguments"
    Schedule_contract_values.Refusal_caller_unidentified
    (dispatch_exn ~caller config Tool_schemas_schedule.Create_request
       (wake_args
          ~extra:[ "due_in_sec", `Int 60; "scheduled_by_id", `String "named-scheduler" ]
          ()));
  check int "nothing stored for the unnamed create" 0
    (List.length (Schedule_store.read_state config).schedules);
  let schedule_id = "sched-unnamed-target" in
  ignore
    (create_service_exn config ~schedule_id ~due_at:future_due_at
       ~payload:(keeper_wake_payload "wake") ()
     : Schedule_domain.schedule_request);
  check_refusal "cancel"
    Schedule_contract_values.Refusal_caller_unidentified
    (dispatch_exn ~caller config Tool_schemas_schedule.Cancel_request
       (`Assoc [ "schedule_id", `String schedule_id; "reason", `String "why" ]));
  check_refusal "note without author_id"
    Schedule_contract_values.Refusal_caller_unidentified
    (dispatch_exn ~caller config Tool_schemas_schedule.Add_note
       (`Assoc [ "schedule_id", `String schedule_id; "body", `String "why" ]))
;;

(* A Keeper is recorded as itself, kind included: a Keeper recorded as
   human_operator would pass for the operator. *)
let test_the_recorded_actor_is_the_caller_not_an_argument () =
  with_config
  @@ fun config ->
  let caller = Tool_schedule.Named_caller "keeper-a" in
  let schedule_id = "sched-caller-actor" in
  let created =
    dispatch_exn ~caller config Tool_schemas_schedule.Create_request
      (wake_args
         ~extra:[ "due_in_sec", `Int 60; "schedule_id", `String schedule_id ]
         ())
  in
  check bool "create succeeds" true (Tool_result.is_success created);
  let stored = stored_schedule config schedule_id in
  check string "scheduler is the caller" "keeper-a"
    stored.Schedule_domain.scheduled_by.Schedule_domain.id;
  check string "requester is the caller" "keeper-a"
    stored.Schedule_domain.requested_by.Schedule_domain.id;
  check bool "requester is not recorded as the operator" true
    (stored.Schedule_domain.requested_by.Schedule_domain.kind
     = Schedule_domain.Automated_actor);
  let cancelled =
    dispatch_exn ~caller config Tool_schemas_schedule.Cancel_request
      (`Assoc [ "schedule_id", `String schedule_id; "reason", `String "superseded" ])
  in
  check bool "the caller cancels its own schedule" true
    (Tool_result.is_success cancelled);
  let open Yojson.Safe.Util in
  let canceller = Tool_result.data cancelled |> member "cancelled_by" in
  check string "canceller is the caller" "keeper-a"
    (canceller |> member "id" |> to_string);
  check string "canceller kind is automated" "automated_actor"
    (canceller |> member "kind" |> to_string)
;;

(* The tools that take a schedule_id on a row: Get, Cancel, Add_note, Update,
   Update_lane_act and List_notes, each called with [id]. *)
let each_schedule_id_tool config ?caller id =
  let module T = Tool_schemas_schedule in
  let dispatch action args = dispatch_exn ?caller config action args in
  [ "get", dispatch T.Get_request (`Assoc [ "schedule_id", `String id ])
  ; ( "cancel"
    , dispatch T.Cancel_request
        (`Assoc [ "schedule_id", `String id; "reason", `String "why" ]) )
  ; ( "add_note"
    , dispatch T.Add_note
        (`Assoc [ "schedule_id", `String id; "body", `String "why" ]) )
  ; ( "update"
    , dispatch T.Update_request
        (wake_args
           ~extra:
             [ "due_in_sec", `Int 120
             ; "schedule_id", `String id
             ; "recurrence_kind", `String "one_shot"
             ]
           ()) )
  ; ( "lane_act_update"
    , dispatch T.Update_lane_act_request
        (`Assoc
          [ "schedule_id", `String id
          ; "installation_id", `String "operator-quiz"
          ; "action", `Assoc [ "kind", `String "compose" ]
          ]) )
  ; "list_notes", dispatch T.List_notes (`Assoc [ "schedule_id", `String id ])
  ]
;;

let check_row_untouched config schedule_id =
  let stored = stored_schedule config schedule_id in
  check bool (schedule_id ^ " is still scheduled") true
    (stored.Schedule_domain.status = Schedule_domain.Scheduled);
  let notes =
    dispatch_exn config Tool_schemas_schedule.List_notes
      (`Assoc [ "schedule_id", `String schedule_id ])
  in
  check int (schedule_id ^ " has no notes") 0
    (Tool_result.data notes |> Yojson.Safe.Util.member "total_count"
     |> Yojson.Safe.Util.to_int)
;;

(* No schedule has the given id and exactly one id in the ledger begins with
   it. Every tool refuses and says which id that is; none acts on it. *)
let test_an_id_that_begins_one_schedule_id_is_refused_with_that_id () =
  with_config
  @@ fun config ->
  let whole = "sched-0f061d3a9c11aaaa" in
  let given = "sched-0f061d3a" in
  ignore
    (create_service_exn config ~schedule_id:whole ~due_at:future_due_at
       ~payload:(keeper_wake_payload "wake") ()
     : Schedule_domain.schedule_request);
  let open Yojson.Safe.Util in
  List.iter
    (fun (tool, result) ->
       check_refusal tool Schedule_contract_values.Refusal_schedule_id_begins_another result;
       let data = Tool_result.data result in
       check string (tool ^ ": the id that begins with it") whole
         (data |> member "schedule_id" |> to_string);
       check string (tool ^ ": the id given") given (data |> member "given" |> to_string);
       check string (tool ^ ": the listing row is that schedule") whole
         (data |> member "schedule" |> member "schedule_id" |> to_string);
       check bool (tool ^ ": the sentence carries that id") true
         (String_util.contains_substring (Tool_result.message result) whole))
    (each_schedule_id_tool config given);
  check_row_untouched config whole;
  let read =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String whole ])
  in
  check bool "the whole id reads" true (Tool_result.is_success read);
  check string "the whole id reads its own row" whole
    (Tool_result.data read |> member "schedule_id" |> to_string)
;;

let test_the_beginning_of_several_schedule_ids_names_none_of_them () =
  with_config
  @@ fun config ->
  let first = "sched-aaaa1111-x" in
  let second = "sched-aaaa1111-y" in
  List.iter
    (fun schedule_id ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ()
          : Schedule_domain.schedule_request))
    [ first; second ];
  let open Yojson.Safe.Util in
  List.iter
    (fun (tool, result) ->
       check bool (tool ^ ": refused") false (Tool_result.is_success result);
       check bool (tool ^ ": no error_kind") true (refusal_kind result = None);
       check bool (tool ^ ": names no candidate in the data") true
         (Tool_result.data result |> member "schedule_id" = `Null);
       List.iter
         (fun whole ->
            check bool (tool ^ ": the sentence does not name " ^ whole) false
              (String_util.contains_substring (Tool_result.message result) whole))
         [ first; second ])
    (each_schedule_id_tool config "sched-aaaa1111");
  check_row_untouched config first;
  check_row_untouched config second
;;

let test_an_id_nothing_begins_with_is_refused_without_a_candidate () =
  with_config
  @@ fun config ->
  List.iter
    (fun schedule_id ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ()
          : Schedule_domain.schedule_request))
    [ "sched-0f061d3a9c11aaaa"; "sched-qqqq" ];
  (* Before the first id, between the two, and after both: each has an id at
     or above it that does not begin with it, and none may name that id. *)
  List.iter
    (fun id ->
       List.iter
         (fun (tool, result) ->
            check bool (id ^ " " ^ tool ^ ": refused") false (Tool_result.is_success result);
            check bool (id ^ " " ^ tool ^ ": no error_kind") true (refusal_kind result = None);
            check bool (id ^ " " ^ tool ^ ": a workflow rejection") true
              (Tool_result.failure_class result = Some Tool_result.Workflow_rejection))
         (each_schedule_id_tool config id))
    [ "sched-00"; "sched-m"; "sched-zzzz" ];
  check_row_untouched config "sched-0f061d3a9c11aaaa";
  check_row_untouched config "sched-qqqq"
;;

(* While the authorization log cannot be trusted, nobody may read the schedule
   whose id begins with the given one. The answer is that, not that there is no
   such schedule. *)
let test_an_access_nobody_can_judge_hides_no_schedule () =
  with_config
  @@ fun config ->
  ignore
    (create_service_exn config ~schedule_id:"sched-0f061d3a9c11aaaa" ~due_at:future_due_at
       ~payload:(keeper_wake_payload "wake") ()
     : Schedule_domain.schedule_request);
  Masc_test_rbac_fixture.with_unreadable_zone (fun () ->
    List.iter
      (fun (what, action, args) ->
        check bool (what ^ " is refused as a fault of the server") true
          (Tool_result.failure_class (dispatch_exn config action (`Assoc args))
           = Some Tool_result.Runtime_failure))
      [ "the read", Tool_schemas_schedule.Get_request, [ "schedule_id", `String "sched-0f061d3a" ]
      ; "the list", Tool_schemas_schedule.List_requests, [ "owner", `String "all" ]
      ])
;;

let test_a_whole_id_that_begins_another_id_reads_its_own_row () =
  with_config
  @@ fun config ->
  List.iter
    (fun schedule_id ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ()
          : Schedule_domain.schedule_request))
    [ "sched-a"; "sched-a-longer" ];
  let read =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String "sched-a" ])
  in
  check bool "the shorter whole id reads" true (Tool_result.is_success read);
  check string "and reads its own row" "sched-a"
    (Tool_result.data read |> Yojson.Safe.Util.member "schedule_id"
     |> Yojson.Safe.Util.to_string);
  let noted =
    dispatch_exn config Tool_schemas_schedule.Add_note
      (`Assoc [ "schedule_id", `String "sched-a"; "body", `String "for the short id" ])
  in
  check bool "a note to the shorter whole id is added" true (Tool_result.is_success noted);
  let note_count id =
    Tool_result.data
      (dispatch_exn config Tool_schemas_schedule.List_notes
         (`Assoc [ "schedule_id", `String id ]))
    |> Yojson.Safe.Util.member "total_count" |> Yojson.Safe.Util.to_int
  in
  check int "the note is the shorter id's" 1 (note_count "sched-a");
  check int "and not the longer id's" 0 (note_count "sched-a-longer")
;;

(* A caller-chosen id can begin another whole id. With only the longer one in
   the ledger, the shorter id names no schedule: every tool says so, tells
   which id begins with it, and leaves that schedule alone. *)
let test_an_absent_id_that_begins_another_id_never_reaches_that_row () =
  with_config
  @@ fun config ->
  ignore
    (create_service_exn config ~schedule_id:"sched-a-longer" ~due_at:future_due_at
       ~payload:(keeper_wake_payload "wake") ()
     : Schedule_domain.schedule_request);
  List.iter
    (fun (tool, result) ->
       check_refusal tool Schedule_contract_values.Refusal_schedule_id_begins_another result;
       check string (tool ^ ": the id that begins with it") "sched-a-longer"
         (Tool_result.data result |> Yojson.Safe.Util.member "schedule_id"
          |> Yojson.Safe.Util.to_string))
    (each_schedule_id_tool config "sched-a");
  check_row_untouched config "sched-a-longer"
;;

(* A schedule's row leaves the ledger when it is finished and pruned; notes do
   not record the wake target, so masc_schedule_notes_list refuses once the row
   is gone (RFC keeper-events-reach-their-readers D7). *)
let test_an_id_with_notes_and_no_row_refuses_notes_list () =
  with_config
  @@ fun config ->
  List.iter
    (fun schedule_id ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ()
          : Schedule_domain.schedule_request))
    [ "sched-b"; "sched-b-longer" ];
  let noted =
    dispatch_exn config Tool_schemas_schedule.Add_note
      (`Assoc [ "schedule_id", `String "sched-b"; "body", `String "kept" ])
  in
  check bool "the note is added while the row is there" true (Tool_result.is_success noted);
  check bool "the schedule is cancelled" true
    (Tool_result.is_success
       (dispatch_exn config Tool_schemas_schedule.Cancel_request
          (`Assoc [ "schedule_id", `String "sched-b"; "reason", `String "done" ])));
  (match Schedule_store.prune_completed ~scope:All_terminal config with
   | Ok (_, receipt) -> check int "pruned schedules" 1 receipt.pruned_count
   | Error err -> fail (Schedule_store.store_error_to_string err));
  check bool "the row has left the ledger" true
    (Option.is_none
       (Schedule_store.find_schedule (Schedule_store.read_state config)
          ~schedule_id:"sched-b"));
  let listed =
    dispatch_exn config Tool_schemas_schedule.List_notes
      (`Assoc [ "schedule_id", `String "sched-b" ])
  in
  check_refusal "notes_list refuses a pruned row and names the longer id"
    Schedule_contract_values.Refusal_schedule_id_begins_another listed;
  check string "notes_list names sched-b-longer" "sched-b-longer"
    (Tool_result.data listed |> Yojson.Safe.Util.member "schedule_id"
     |> Yojson.Safe.Util.to_string);
  check_refusal "get names the id that begins with it"
    Schedule_contract_values.Refusal_schedule_id_begins_another
    (dispatch_exn config Tool_schemas_schedule.Get_request
       (`Assoc [ "schedule_id", `String "sched-b" ]))
;;

(* The refusal reaches any caller that can read the row, as a Get already
   does. Changing the row is still the owner's: the id it names meets the
   owner check as before. *)
let test_the_whole_id_reaches_any_caller_that_can_read_the_row () =
  with_config
  @@ fun config ->
  let whole = "sched-owned-by-a-0123456789" in
  let created =
    dispatch_exn ~caller:(Tool_schedule.Named_caller "keeper-a") config
      Tool_schemas_schedule.Create_request
      (wake_args
         ~extra:[ "due_in_sec", `Int 60; "schedule_id", `String whole ]
         ())
  in
  check bool "keeper-a creates" true (Tool_result.is_success created);
  let other = Tool_schedule.Named_caller "keeper-b" in
  let refused =
    dispatch_exn ~caller:other config Tool_schemas_schedule.Cancel_request
      (`Assoc [ "schedule_id", `String "sched-owned-by-a"; "reason", `String "mine now" ])
  in
  check_refusal "keeper-b cancels with the id that begins another"
    Schedule_contract_values.Refusal_schedule_id_begins_another refused;
  check string "the row says who scheduled it" "keeper-a"
    (Tool_result.data refused |> Yojson.Safe.Util.member "schedule"
     |> Yojson.Safe.Util.member "scheduled_by" |> Yojson.Safe.Util.to_string);
  check bool "keeper-b reads the whole id" true
    (Tool_result.is_success
       (dispatch_exn ~caller:other config Tool_schemas_schedule.Get_request
          (`Assoc [ "schedule_id", `String whole ])));
  check_refusal "keeper-b cancels with the whole id"
    Schedule_contract_values.Refusal_not_schedule_owner
    (dispatch_exn ~caller:other config Tool_schemas_schedule.Cancel_request
       (`Assoc [ "schedule_id", `String whole; "reason", `String "mine now" ]));
  check bool "the row is still scheduled" true
    ((stored_schedule config whole).Schedule_domain.status = Schedule_domain.Scheduled)
;;

let test_a_named_caller_is_the_actor_not_the_argument () =
  with_config
  @@ fun config ->
  let caller = Tool_schedule.Named_caller "real-caller" in
  let created =
    dispatch_exn ~caller config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-actor-binding"
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "actor binding"
        ])
  in
  check bool "create succeeds" true (Tool_result.is_success created);
  let open Yojson.Safe.Util in
  check string "requested_by is the caller" "real-caller"
    (Tool_result.data created |> member "requested_by" |> member "id" |> to_string);
  check string "scheduled_by is the caller" "real-caller"
    (Tool_result.data created |> member "scheduled_by" |> member "id" |> to_string);
  check string "a Keeper's own schedule is an automated request" "automated_request"
    (Tool_result.data created |> member "source" |> to_string);
  let operator_created =
    dispatch_exn ~caller:(Tool_schedule.Operator_caller "dashboard-operator") config
      Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-operator-source"
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "operator source"
        ])
  in
  check bool "an operator create succeeds" true (Tool_result.is_success operator_created);
  check string "an operator's schedule is an operator request" "operator_request"
    (Tool_result.data operator_created |> member "source" |> to_string);
  let updated =
    dispatch_exn ~caller config Tool_schemas_schedule.Update_request
      (`Assoc
        [ "schedule_id", `String "sched-actor-binding"
        ; "due_at_unix", `Float (future_due_at +. 300.0)
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "actor binding, updated"
        ; "recurrence_kind", `String "one_shot"
        ])
  in
  check bool "the creator's update succeeds" true (Tool_result.is_success updated);
  check string "an update keeps the creator's source" "automated_request"
    (Tool_result.data updated |> member "source" |> to_string);
  let cancelled =
    dispatch_exn ~caller config Tool_schemas_schedule.Cancel_request
      (`Assoc
        [ "schedule_id", `String "sched-actor-binding"
        ; "reason", `String "done"
        ])
  in
  check bool "cancel without an id succeeds" true (Tool_result.is_success cancelled);
  check string "cancelled_by is the caller" "real-caller"
    (Tool_result.data cancelled |> member "cancelled_by" |> member "id" |> to_string)
;;

(* A limit outside 1..200 is refused with the range, so the page a caller
   gets is always the size it asked for. *)
let test_a_limit_outside_its_range_is_refused () =
  with_config
  @@ fun config ->
  let list_with limit =
    dispatch_exn config Tool_schemas_schedule.List_requests
      (`Assoc [ "owner", `String "all"; "limit", limit ])
  in
  let zero = list_with (`Int 0) in
  check_refusal "limit 0" Schedule_contract_values.Refusal_argument_out_of_range zero;
  let open Yojson.Safe.Util in
  check int "the refusal names the maximum" Tool_schedule.max_list_limit
    (Tool_result.data zero |> member "maximum" |> to_int);
  check_refusal "limit above the maximum"
    Schedule_contract_values.Refusal_argument_out_of_range
    (list_with (`Int (Tool_schedule.max_list_limit + 1)));
  check bool "the maximum itself is accepted" true
    (Tool_result.is_success (list_with (`Int Tool_schedule.max_list_limit)));
  check_refusal "notes limit 0"
    Schedule_contract_values.Refusal_argument_out_of_range
    (dispatch_exn config Tool_schemas_schedule.List_notes
       (`Assoc [ "schedule_id", `String "sched-any"; "limit", `Int 0 ]))
;;

(* A cursor carries the filters of the listing that issued it. Under other
   filters it would skip rows those filters never compared against its id, so
   it is refused, as are an empty cursor and one no listing issued. *)
let test_a_cursor_belongs_to_the_filters_that_issued_it () =
  with_config
  @@ fun config ->
  List.iter
    (fun schedule_id ->
       ignore
         (create_service_exn config ~schedule_id ~due_at:200.0
            ~payload:(keeper_wake_payload schedule_id) ()
          : Schedule_domain.schedule_request))
    [ "sched-1"; "sched-2"; "sched-3" ];
  let list_with args =
    dispatch_exn config Tool_schemas_schedule.List_requests (`Assoc args)
  in
  let open Yojson.Safe.Util in
  let first = list_with [ "owner", `String "all"; "limit", `Int 1 ] in
  let cursor = Tool_result.data first |> member "next_cursor" |> to_string in
  let mismatch =
    list_with
      [ "owner", `String "all"
      ; "status", `String "scheduled"
      ; "limit", `Int 1
      ; "cursor", `String cursor
      ]
  in
  check_refusal "the cursor under another status"
    Schedule_contract_values.Refusal_cursor_mismatch mismatch;
  check string "the refusal names the cursor's owner" "all"
    (Tool_result.data mismatch |> member "cursor_owner" |> to_string);
  check_refusal "the cursor under another owner"
    Schedule_contract_values.Refusal_cursor_mismatch
    (list_with
       [ "owner", `String "scheduled_by"
       ; "owner_name", `String "scheduler-agent"
       ; "cursor", `String cursor
       ]);
  List.iter
    (fun (label, raw, fragment) ->
       let refused = list_with [ "owner", `String "all"; "cursor", `String raw ] in
       check bool label false (Tool_result.is_success refused);
       check bool (label ^ " says why") true
         (String_util.contains_substring (Tool_result.message refused) fragment))
    [ "an empty cursor", "", "cursor is empty"
    ; "a cursor no listing issued", "not-a-cursor", "cursor is not one a listing issued"
    ; "a bare schedule id", "sched-1", "cursor is not one a listing issued"
    ];
  check (list string) "the same filters continue" [ "sched-2" ]
    (listed_ids
       (list_with
          [ "owner", `String "all"; "limit", `Int 1; "cursor", `String cursor ]))
;;

(* status=active reads a Keeper's live schedules in one call. Which statuses
   it covers is the domain's [is_terminal], not a list the caller keeps. *)
let test_status_active_lists_every_status_that_is_not_terminal () =
  with_config
  @@ fun config ->
  let create schedule_id ~due_at =
    ignore
      (create_service_exn config ~schedule_id ~due_at
         ~payload:(keeper_wake_payload schedule_id) ()
       : Schedule_domain.schedule_request)
  in
  create "sched-live" ~due_at:future_due_at;
  create "sched-due" ~due_at:200.0;
  create "sched-gone" ~due_at:future_due_at;
  (match Schedule_store.refresh_due config ~now:201.0
    ~retention_days:Schedule_store.terminal_schedule_retention_days with
   | Ok _ -> ()
   | Error err -> fail (Schedule_store.store_error_to_string err));
  (match
     Schedule_service.cancel
       config
       ~authority:Schedule_store.Operator_authority
       ~schedule_id:"sched-gone"
       ~cancelled_by:(human "operator")
       ~reason:"list fixture"
       ~withdraw_queued_wakes:(Keeper_schedule_cancel_withdrawal.run config)
   with
   | Ok _ -> ()
   | Error err -> fail (Schedule_service.service_error_to_string err));
  let list_with args =
    dispatch_exn config Tool_schemas_schedule.List_requests (`Assoc args)
  in
  check (list string) "active is every status that is not terminal"
    [ "sched-due"; "sched-live" ]
    (listed_ids (list_with [ "owner", `String "all"; "status", `String "active" ]));
  check (list string) "one status still selects that status" [ "sched-gone" ]
    (listed_ids (list_with [ "owner", `String "all"; "status", `String "cancelled" ]));
  let open Yojson.Safe.Util in
  let cursor =
    Tool_result.data
      (list_with [ "owner", `String "all"; "status", `String "active"; "limit", `Int 1 ])
    |> member "next_cursor"
    |> to_string
  in
  check_refusal "an active cursor under one status"
    Schedule_contract_values.Refusal_cursor_mismatch
    (list_with
       [ "owner", `String "all"; "status", `String "due"; "cursor", `String cursor ]);
  check (list string) "the active cursor continues under active" [ "sched-live" ]
    (listed_ids
       (list_with
          [ "owner", `String "all"
          ; "status", `String "active"
          ; "cursor", `String cursor
          ]))
;;

let test_conflict_rechecks_private_read () =
  with_config @@ fun config ->
  with_two_readers config @@ fun ~member:reader ~admin ->
  let schedule_id = "private-retry" in
  let payload = keeper_wake_payload_for "personal" "wake" in
  let caller = human "operator" in
  let row =
    match Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id
        ~requested_at:100.0 ~requested_by:caller ~scheduled_by:caller ~due_at:future_due_at
        ~payload ~source:Schedule_domain.Operator_request () with
    | Ok row -> row
    | Error err -> fail (Schedule_service.service_error_to_string err)
  in
  let observation keeper_caller =
    let refusal = Tool_schedule.duplicate_schedule ~config ~keeper_caller ~caller ~schedule_id ~payload in
    Tool_schedule.refusal_result ~tool_name:"masc_schedule_create"
      ~start_time:(Tool_timing.start ()) refusal |> Tool_result.data
  in
  let visible = observation reader and hidden = observation admin in
  let open Yojson.Safe.Util in
  check string "a reader sees the stored definition" row.schedule_instance_id
    (visible |> member "existing" |> member "schedule_instance_id" |> to_string);
  check bool "an identical request by a non-reader cannot recover a private row" true
    (member "existing" hidden = `Null && member "existing_instance_id" hidden = `Null)
;;

let test_notes_check_readers_before_the_definition () =
  with_config @@ fun config ->
  with_two_readers config @@ fun ~member ~admin ->
  let schedule_id = "personal-with-notes" in
  store_keeper_wakes config [ schedule_id, "personal", "wake" ];
  let current = (stored_schedule config schedule_id).schedule_instance_id in
  let read keeper_caller expected =
    dispatch_exn ~keeper_caller config Tool_schemas_schedule.List_notes
      (`Assoc
        [ "schedule_id", `String schedule_id
        ; "expected_schedule_instance_id", `String expected
        ])
  in
  let previous = "previous" in
  check bool "the owner can read the observed definition" true
    (Tool_result.is_success (read member current));
  check bool "the owner must refresh a stale definition" true
    (Tool_result.failure_class (read member previous) = Some Tool_result.Workflow_rejection);
  List.iter
    (fun expected ->
      check bool "a non-reader cannot distinguish the two definitions" true
        (Tool_result.failure_class (read admin expected) = Some Tool_result.Policy_rejection))
    [ current; previous ]
;;

let test_notes_match_the_requested_definition () =
  with_config @@ fun config ->
  let schedule_id = "observed-definition" in
  let row = create_service_exn config ~schedule_id ~due_at:future_due_at
    ~payload:(keeper_wake_payload "wake") () in
  let expected = "expected_schedule_instance_id", `String row.schedule_instance_id in
  let add fields =
    dispatch_exn config Tool_schemas_schedule.Add_note
      (`Assoc (("schedule_id", `String schedule_id) :: ("body", `String "recorded") :: fields))
  in
  let read fields =
    dispatch_exn config Tool_schemas_schedule.List_notes
      (`Assoc (("schedule_id", `String schedule_id) :: fields))
  in
  check bool "matched write" true (Tool_result.is_success (add [expected]));
  List.iter
    (fun fields ->
       check bool "refuses a mismatched read" false (Tool_result.is_success (read fields));
       check bool "refuses a mismatched write" false (Tool_result.is_success (add fields)))
    [ [ "expected_schedule_instance_id", `String "previous" ]
    ; [ "expected_schedule_instance_id", `Null ]
    ; [ "expected_schedule_instance_id", `String "" ]
    ; [ expected; expected ]
    ];
  let listed = read [expected] in
  check bool "matched read" true (Tool_result.is_success listed);
  check int "the refused writes appended nothing" 1
    Yojson.Safe.Util.(Tool_result.data listed |> member "total_count" |> to_int)
;;

let test_repeated_note_submission () =
  with_config ~strict_executor:true @@ fun config ->
  let create schedule_id =
    create_service_exn config ~schedule_id ~due_at:future_due_at
      ~payload:(keeper_wake_payload "wake") ()
  in
  let first = create "send-once" and other = create "another-schedule" in
  let add ?caller (row : Schedule_domain.schedule_request) body fields =
    dispatch_exn ?caller config Tool_schemas_schedule.Add_note
      (`Assoc
        (("schedule_id", `String row.schedule_id)
         :: ("expected_schedule_instance_id", `String row.schedule_instance_id)
         :: ("body", `String body) :: fields))
  in
  let body = "Check the packing list" in
  let sent = "submission_id", `String (Random_id.uuid_v7 ()) in
  let retry () = add first body [ sent ] in
  let note answer =
    check bool "note accepted" true (Tool_result.is_success answer);
    Yojson.Safe.Util.member "note" (Tool_result.data answer)
  in
  let count () =
    let result = dispatch_exn config Tool_schemas_schedule.List_notes
        (`Assoc [ "schedule_id", `String first.schedule_id ]) in
    check bool "list readable" true (Tool_result.is_success result);
    Yojson.Safe.Util.(Tool_result.data result |> member "total_count" |> to_int)
  in
  let path = Filename.concat (Workspace_utils.masc_dir config) Schedule_store.schedule_notes_filename in
  let log () = Fs_compat.load_file path in
  (* The list index keeps one entry per note id. Decode every physical
     record before that index can hide a second append of the same id. *)
  let check_log label expected bytes =
    let decode json =
      match Schedule_domain.schedule_note_of_yojson json with
      | Ok row -> row
      | Error detail -> fail detail
    in
    let records =
      String.split_on_char '\n' bytes
      |> List.filter_map String_util.trim_nonempty
      |> List.map (fun line -> decode (Yojson.Safe.from_string line))
    in
    let note_row = testable
      (fun fmt (row : Schedule_domain.schedule_note) -> Format.pp_print_string fmt row.note_id)
      ( = ) in
    check (list note_row) label (List.map decode expected) records
  in
  let a, b = Eio.Fiber.pair retry retry in
  let original = note a and concurrent = note b in
  check int "two copies of one request append once" 1 (count ());
  check bool "the same note, including its time and author" true (original = concurrent);
  let before = log () in
  check_log "one stored record for the two concurrent calls" [ original ] before;
  (* Replace the file with the same bytes at a fresh inode. The next lookup
     has to reconstruct the id index from the durable row. *)
  (match Fs_compat.save_file_atomic path before with
   | Ok () -> ()
   | Error reason -> fail reason);
  check bool "retry returns the stored note" true (original = note (retry ()));
  let refused call = check bool "refused before another append" false (Tool_result.is_success call) in
  refused (add first "Another body" [ sent ]);
  refused (add other body [ sent ]);
  List.iter (fun fields -> refused (add first body fields))
    [ [ sent; sent ]; [ "submission_id", `Null ]; [ "submission_id", `String "wrong" ] ];
  check string "no extra physical append" before (log ());
  let again = note (add first body [ "submission_id", `String (Random_id.uuid_v7 ()) ]) in
  let by_operator = note (add ~caller:(Tool_schedule.Operator_caller "scheduler-agent")
    first body [ sent ]) in
  let by_other = note (add ~caller:(Tool_schedule.Named_caller "other-writer")
    first body [ sent ]) in
  let id value = Yojson.Safe.Util.(value |> member "note_id" |> to_string) in
  check int "independent sends, author kinds and authors have distinct ids" 4
    (List.length (List.sort_uniq String.compare (List.map id [ original; again; by_operator; by_other ])));
  let plain = note (add first body []) in
  let next = note (add first body []) in
  check bool "two unkeyed sends remain independent" false (String.equal (id plain) (id next));
  check int "six independent sends" 6 (count ());
  let replayed = retry () in
  check bool "a retry after other appends still finds the original" true (original = note replayed);
  check int "receipt has the latest count" 6
    Yojson.Safe.Util.(Tool_result.data replayed |> member "note_count" |> to_int);
  check int "no extra row" 6 (count ());
  check_log "all and only the independent receipts in append order"
    [ original; again; by_operator; by_other; plain; next ] (log ())
;;

let test_note_pages_keep_older_history_when_new_notes_arrive () =
  with_config @@ fun config ->
  let schedule_id = "note-pages" in
  let other_schedule = "other-note-pages" in
  List.iter
    (fun id ->
       ignore (create_service_exn config ~schedule_id:id ~due_at:future_due_at
                 ~payload:(keeper_wake_payload "wake") ()))
    [ schedule_id; other_schedule ];
  let append id body now =
    match Schedule_store.append_note config ~schedule_id:id ~author_id:"operator"
            ~author_kind:Schedule_domain.Human_operator ~body ~now with
    | Ok (note, _) -> note.Schedule_domain.note_id
    | Error err -> fail (Schedule_store.store_error_to_string err)
  in
  let first_id = append schedule_id "one" 101.0 in
  let second_id = append schedule_id "two" 102.0 in
  ignore (append schedule_id "three" 103.0);
  let fourth_id = append schedule_id "four" 104.0 in
  ignore (append schedule_id "five" 105.0);
  let foreign_id = append other_schedule "other" 106.0 in
  let list_notes id extra =
    dispatch_exn config Tool_schemas_schedule.List_notes
      (`Assoc ([ "schedule_id", `String id; "limit", `Int 2 ] @ extra))
  in
  let open Yojson.Safe.Util in
  let bodies result =
    Tool_result.data result |> member "notes" |> to_list
    |> List.map (fun note -> note |> member "body" |> to_string)
  in
  let newest = list_notes schedule_id [] in
  check bool "newest page succeeds" true (Tool_result.is_success newest);
  check (list string) "newest window is oldest first" [ "four"; "five" ] (bodies newest);
  check int "count includes all notes for this schedule" 5
    (Tool_result.data newest |> member "total_count" |> to_int);
  check bool "older notes are reported" true
    (Tool_result.data newest |> member "has_more_older" |> to_bool);
  check string "cursor is the oldest returned note" fourth_id
    (Tool_result.data newest |> member "next_before_note_id" |> to_string);
  ignore (append schedule_id "six" 107.0);
  let middle = list_notes schedule_id [ "before_note_id", `String fourth_id ] in
  check (list string) "a later append does not shift the preceding page"
    [ "two"; "three" ] (bodies middle);
  check int "each response counts the state it read" 6
    (Tool_result.data middle |> member "total_count" |> to_int);
  check string "the next anchor advances toward older notes" second_id
    (Tool_result.data middle |> member "next_before_note_id" |> to_string);
  let oldest = list_notes schedule_id [ "before_note_id", `String second_id ] in
  check (list string) "oldest page is reachable" [ "one" ] (bodies oldest);
  check bool "oldest page reports completion" false
    (Tool_result.data oldest |> member "has_more_older" |> to_bool);
  check bool "complete history has no next anchor" true
    (Tool_result.data oldest |> member "next_before_note_id" = `Null);
  check (list string) "refresh reads the new note" [ "five"; "six" ]
    (bodies (list_notes schedule_id []));
  check (list string) "a cursor at the first note yields an empty page" []
    (bodies (list_notes schedule_id [ "before_note_id", `String first_id ]));
  ignore (append schedule_id "backdated" 100.5);
  let refreshed = list_notes schedule_id [] in
  check (list string) "an earlier timestamp can leave the newest window unchanged"
    [ "five"; "six" ] (bodies refreshed);
  check int "the changed count signals that the history must be rescanned" 7
    (Tool_result.data refreshed |> member "total_count" |> to_int);
  let rec scan before accumulated =
    let extra = match before with None -> [] | Some id -> [ "before_note_id", `String id ] in
    let page = list_notes schedule_id extra in
    let accumulated = bodies page @ accumulated in
    match Tool_result.data page |> member "next_before_note_id" with
    | `Null -> accumulated
    | `String id -> scan (Some id) accumulated
    | _ -> fail "the next note anchor must be a string or null"
  in
  check (list string) "a fresh scan includes a later backdated append"
    [ "backdated"; "one"; "two"; "three"; "four"; "five"; "six" ]
    (scan None []);
  List.iter
    (fun (label, cursor) ->
       check bool label false
         (Tool_result.is_success (list_notes schedule_id [ "before_note_id", cursor ])))
    [ "foreign note id is refused", `String foreign_id
    ; "unknown note id is refused", `String "unknown"
    ; "blank note id is refused", `String ""
    ; "non-string note id is refused", `Int 1
    ]
;;

let append_note_exn config ~schedule_id ~body ~now =
  match
    Schedule_store.append_note config ~schedule_id ~author_id:"operator"
      ~author_kind:Schedule_domain.Human_operator ~body ~now
  with
  | Ok (note, _) -> note.Schedule_domain.note_id
  | Error err -> fail (Schedule_store.store_error_to_string err)
;;

let list_notes_with ?result_boundary config schedule_id extra =
  let name = schedule_tool_name Tool_schemas_schedule.List_notes in
  match
    Tool_schedule.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      (schedule_ctx ?result_boundary config)
      ~name
      ~args:(`Assoc (("schedule_id", `String schedule_id) :: extra))
  with
  | Some result -> result
  | None -> fail ("schedule dispatch returned None: " ^ name)
;;

let next_anchor_of result =
  match Tool_result.data result |> Yojson.Safe.Util.member "next_before_note_id" with
  | `Null -> None
  | `String id -> Some id
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    fail "the next note anchor must be a string or null"
;;

(* A page as the reader sees it: its notes oldest first as (id, body), whether
   older ones remain, and the cursor toward them. *)
let note_page_of result =
  let open Yojson.Safe.Util in
  let data = Tool_result.data result in
  let notes =
    data |> member "notes" |> to_list
    |> List.map (fun note ->
      note |> member "note_id" |> to_string, note |> member "body" |> to_string)
  in
  notes, data |> member "has_more_older" |> to_bool, next_anchor_of result
;;

let note_bodies_of result =
  let notes, _, _ = note_page_of result in
  List.map snd notes
;;

let test_note_text_is_readable_before_appending () =
  with_config @@ fun config ->
  let schedule_id = "note-body" in
  let row =
    create_service_exn config ~schedule_id ~due_at:future_due_at
      ~payload:(keeper_wake_payload "wake") ()
  in
  let target = "expected_schedule_instance_id", `String row.schedule_instance_id in
  let add body =
    dispatch_exn config Tool_schemas_schedule.Add_note
      (`Assoc [ "schedule_id", `String schedule_id; target; "body", `String body ])
  in
  let page fields =
    list_notes_with config schedule_id (target :: ("limit", `Int 1) :: fields)
  in
  let multiline = "첫 줄\n\t둘째 줄　끝" in
  check bool "original note" true (Tool_result.is_success (add "first"));
  check bool "multiline note" true (Tool_result.is_success (add ("  " ^ multiline ^ "\n")));
  let first_page = page [] in
  let cursor =
    match next_anchor_of first_page with
    | Some id -> id
    | None -> fail "one older note must be reachable"
  in
  List.iter
    (fun body ->
       let result = add body in
       check bool "rejected before writing" true
         (Tool_result.failure_class result = Some Tool_result.Workflow_rejection))
    [ "　"; "\u{00a0}\u{2028}\u{feff}"; "\x01"; "　\x7f"; "changed\x01text" ];
  let after = page [] in
  check int "same count" 2
    Yojson.Safe.Util.(Tool_result.data after |> member "total_count" |> to_int);
  check (option string) "same cursor" (Some cursor) (next_anchor_of after);
  check (list string) "unchanged lines" [ multiline ] (note_bodies_of after);
  check (list string) "original note still reachable" [ "first" ]
    (note_bodies_of (page [ "before_note_id", `String cursor ]))
;;

(* Every page from the newest to the oldest, following the cursor, newest page
   first. A page that did not move the cursor would never end, so the walk
   stops the test after more pages than the schedule has notes. *)
let scan_note_pages ?result_boundary ?(extra = []) config schedule_id ~note_count =
  let rec walk before pages =
    if List.length pages > note_count then fail "the note cursor did not advance";
    let anchor =
      match before with
      | None -> []
      | Some id -> [ "before_note_id", `String id ]
    in
    let page = list_notes_with ?result_boundary config schedule_id (extra @ anchor) in
    let pages = page :: pages in
    match next_anchor_of page with
    | None -> List.rev pages
    | Some id -> walk (Some id) pages
  in
  walk None []
;;

let test_note_filter_returns_matching_notes_and_pages_over_them () =
  with_config @@ fun config ->
  let schedule_id = "note-filter" in
  ignore (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ());
  let bodies =
    [ "deploy blocked: queue full"; "ok"; "deploy done"; "retro"
    ; "deploy blocked again"; "ok"; "deploy retried" ]
  in
  let ids =
    List.mapi
      (fun index body ->
         append_note_exn config ~schedule_id ~body ~now:(101.0 +. float_of_int index))
      bodies
  in
  let id_at = List.nth ids in
  let open Yojson.Safe.Util in
  let list_notes extra = list_notes_with config schedule_id extra in
  let filtered extra = list_notes (("contains", `String "deploy") :: extra) in
  let int_field result name = Tool_result.data result |> member name |> to_int in
  let newest = filtered [ "limit", `Int 2 ] in
  check (list string) "the newest window holds matching notes only, oldest first"
    [ "deploy blocked again"; "deploy retried" ] (note_bodies_of newest);
  check int "the match count covers the whole schedule" 4 (int_field newest "matched_count");
  check int "the total count is still every note" 7 (int_field newest "total_count");
  check (option string) "the cursor is the oldest returned match" (Some (id_at 4))
    (next_anchor_of newest);
  let older = filtered [ "limit", `Int 2; "before_note_id", `String (id_at 4) ] in
  check (list string) "the cursor continues over matches only"
    [ "deploy blocked: queue full"; "deploy done" ] (note_bodies_of older);
  check int "the match count does not depend on the anchor" 4 (int_field older "matched_count");
  check (option string) "the last page of matches has no cursor" None (next_anchor_of older);
  check (list string) "an anchor may be a note that does not match"
    [ "deploy blocked: queue full"; "deploy done" ]
    (note_bodies_of (filtered [ "before_note_id", `String (id_at 3) ]));
  let unmatched = list_notes [ "contains", `String "Deploy" ] in
  check (list string) "the match is case sensitive" [] (note_bodies_of unmatched);
  check int "no match is a count of zero" 0 (int_field unmatched "matched_count");
  check (option string) "no match leaves no cursor" None (next_anchor_of unmatched);
  check bool "a read without a filter has no match count" true
    (Tool_result.data (list_notes []) |> member "matched_count" = `Null);
  check int "a null filter reads every note" 7
    (List.length (note_bodies_of (list_notes [ "contains", `Null ])));
  let contains_text haystack needle =
    let needle_length = String.length needle in
    let rec at index =
      index + needle_length <= String.length haystack
      && (String.equal (String.sub haystack index needle_length) needle || at (index + 1))
    in
    at 0
  in
  let expected = List.filter (fun body -> contains_text body "deploy") bodies in
  let pages =
    scan_note_pages config schedule_id ~note_count:7
      ~extra:[ "contains", `String "deploy"; "limit", `Int 1 ]
  in
  check (list string) "one-note pages return every match once, newest page first"
    (List.rev expected) (List.concat_map note_bodies_of pages);
  List.iter
    (fun (label, contains) ->
       check bool label false (Tool_result.is_success (list_notes [ "contains", contains ])))
    [ "an empty filter is refused", `String ""
    ; "a non-string filter is refused", `Int 1
    ]
;;

let test_note_page_follows_the_result_ceiling () =
  with_config @@ fun config ->
  let schedule_id = "note-ceiling" in
  ignore (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ());
  let note_count = 30 in
  let bodies =
    List.init note_count (fun index -> Printf.sprintf "note %02d %s" index (String.make 1_000 'x'))
  in
  List.iteri
    (fun index body ->
       ignore (append_note_exn config ~schedule_id ~body ~now:(101.0 +. float_of_int index)))
    bodies;
  let lane threshold_bytes =
    Tool_output.Projected_for_model (Tool_output.Store_above { threshold_bytes })
  in
  let read ?result_boundary extra = list_notes_with ?result_boundary config schedule_id extra in
  (* The size the lane measures: the text of the result. *)
  let size result = String.length (Tool_result.message result) in
  let held result = List.length (note_bodies_of result) in
  let ceiling = 6_000 in
  let first = read ~result_boundary:(lane ceiling) [] in
  check bool "the page fits the ceiling" true (size first <= ceiling);
  check bool "the page holds several notes, not all" true
    (held first > 1 && held first < note_count);
  let notes, has_more_older, cursor = note_page_of first in
  check bool "older notes remain" true has_more_older;
  (match notes with
   | (oldest_id, _) :: _ ->
     check (option string) "the cursor is the oldest returned note" (Some oldest_id) cursor
   | [] -> fail "a cut page still holds a note");
  check int "a page exactly at the ceiling is not cut" (held first)
    (held (read ~result_boundary:(lane (size first)) []));
  check int "one byte less drops exactly one note" (held first - 1)
    (held (read ~result_boundary:(lane (size first - 1)) []));
  let pages = scan_note_pages ~result_boundary:(lane ceiling) config schedule_id ~note_count in
  List.iter (fun page -> check bool "every page fits the ceiling" true (size page <= ceiling)) pages;
  check (list string) "the pages together hold every note once"
    bodies (List.concat_map note_bodies_of (List.rev pages));
  let default_page = read [] in
  check bool "a caller without a lane gets the smallest lane ceiling" true
    (size default_page <= Common.max_tool_result_wire_bytes);
  check bool "a larger ceiling returns more notes" true (held default_page > held first);
  let wide = read ~result_boundary:(lane 65_536) [] in
  check int "a lane that holds the whole schedule gets it in one page" note_count (held wide);
  let over_schedule = "note-over-ceiling" in
  ignore (create_service_exn config ~schedule_id:over_schedule ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ());
  let small_id = append_note_exn config ~schedule_id:over_schedule ~body:"small" ~now:101.0 in
  let big_id =
    append_note_exn config ~schedule_id:over_schedule ~body:(String.make 20_000 'y') ~now:102.0
  in
  let big_notes, big_has_more, big_cursor =
    note_page_of (list_notes_with config over_schedule [])
  in
  check (list string) "a note above the ceiling is returned alone" [ big_id ] (List.map fst big_notes);
  check bool "the notes before it remain" true big_has_more;
  check (option string) "the cursor names the lone note" (Some big_id) big_cursor;
  check (list string) "the cursor moves past it" [ small_id ]
    (let notes, _, _ =
       note_page_of (list_notes_with config over_schedule [ "before_note_id", `String big_id ])
     in
     List.map fst notes)
;;

let test_note_tool_distinguishes_missing_schedule_from_unreadable_ledger () =
  with_config @@ fun config ->
  let schedule_id = "note-tool-corruption" in
  ignore (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ());
  let primary = Filename.concat (Workspace_utils.masc_dir config) "schedules.json" in
  let mirror = primary ^ ".last-good" in
  let note schedule_id =
    dispatch_exn config Tool_schemas_schedule.Add_note
      (`Assoc [ "schedule_id", `String schedule_id; "body", `String "reviewed" ])
  in
  let primary_before = Workspace_core.read_text config primary in
  let mirror_before = Workspace_core.read_text config mirror in
  (match Tool_result.failure_class (note "missing-schedule") with
   | Some Tool_result.Workflow_rejection -> ()
   | Some _ | None -> fail "a readable missing schedule must be a workflow refusal");
  check string "absence does not change primary" primary_before (Workspace_core.read_text config primary);
  check string "absence does not change mirror" mirror_before (Workspace_core.read_text config mirror);
  Workspace_core.write_text config primary "{not json";
  Workspace_core.write_text config mirror "}also not json";
  let corrupt_primary = Workspace_core.read_text config primary in
  let corrupt_mirror = Workspace_core.read_text config mirror in
  (match Tool_result.failure_class (note schedule_id) with
   | Some Tool_result.Runtime_failure -> ()
   | Some _ | None -> fail "an unreadable note ledger must be a runtime failure");
  check string "corrupt primary is preserved" corrupt_primary (Workspace_core.read_text config primary);
  check string "corrupt mirror is preserved" corrupt_mirror (Workspace_core.read_text config mirror)
;;

let test_note_tool_reports_actual_log_append_failure () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_config @@ fun config ->
  let schedule_id = "note-tool-write-failure" in
  ignore (create_service_exn config ~schedule_id ~due_at:future_due_at
            ~payload:(keeper_wake_payload "wake") ());
  let existing_note = append_note_exn config ~schedule_id ~body:"existing" ~now:101.0 in
  let primary = Filename.concat (Workspace_utils.masc_dir config) "schedules.json" in
  let mirror = primary ^ ".last-good" in
  let notes =
    Filename.concat (Workspace_utils.masc_dir config) Schedule_store.schedule_notes_filename
  in
  let primary_before = Workspace_core.read_text config primary in
  let mirror_before = Workspace_core.read_text config mirror in
  let notes_before = Workspace_core.read_text config notes in
  (* The existing note log can still be read, but its append open must fail. *)
  let notes_mode = (Unix.stat notes).st_perm in
  Unix.chmod notes 0o400;
  Fun.protect ~finally:(fun () -> Unix.chmod notes notes_mode) @@ fun () ->
  check (list string) "the note log is readable before the append" [ existing_note ]
    (Schedule_store.read_notes_for_schedule config ~schedule_id
     |> List.map (fun (note : Schedule_domain.schedule_note) -> note.note_id));
  let result =
    dispatch_exn config Tool_schemas_schedule.Add_note
      (`Assoc [ "schedule_id", `String schedule_id; "body", `String "reviewed" ])
  in
  (match Tool_result.failure_class result with
   | Some Tool_result.Runtime_failure -> ()
   | Some _ | None -> fail "note persistence failure must be a runtime failure");
  check string "failed append preserves note log bytes" notes_before (Workspace_core.read_text config notes);
  check string "failed append preserves primary" primary_before (Workspace_core.read_text config primary);
  check string "failed append preserves mirror" mirror_before (Workspace_core.read_text config mirror)
;;

let suites =
  [ ( "lists, notes and actors"
    , [ test_case "note pages retain older history across appends" `Quick
            test_note_pages_keep_older_history_when_new_notes_arrive
      ; test_case "a note request can pin the definition it observed" `Quick
            test_notes_match_the_requested_definition
      ; test_case "a note submission survives concurrent and later retries" `Quick
            test_repeated_note_submission
      ; test_case "unreadable notes leave the previous page and its cursor intact" `Quick
            test_note_text_is_readable_before_appending
      ; test_case "schedule creation conflicts recheck private read" `Quick
            test_conflict_rechecks_private_read
      ; test_case "note reads check permissions before matching a definition" `Quick
            test_notes_check_readers_before_the_definition
      ; test_case "note filter returns matching notes and pages over them" `Quick
            test_note_filter_returns_matching_notes_and_pages_over_them
      ; test_case "note page follows the result ceiling" `Quick
            test_note_page_follows_the_result_ceiling
      ; test_case "note distinguishes absent schedule from unreadable ledger" `Quick
            test_note_tool_distinguishes_missing_schedule_from_unreadable_ledger
      ; test_case "note reports actual log append failure" `Quick
            test_note_tool_reports_actual_log_append_failure
      ; test_case "get recurring schedule after accept advance" `Quick
            test_get_recurring_schedule_after_accept_advance
      ; test_case "list reads the owner it is asked for" `Quick
            test_list_reads_the_owner_it_is_asked_for
      ; test_case "list pages by schedule_id" `Quick
            test_list_pages_by_schedule_id
      ; test_case "list pages hold the rows the caller may read" `Quick
            test_list_pages_hold_the_rows_the_caller_may_read
      ; test_case "an administrator finds the schedule of an unregistered Keeper" `Quick
            test_an_administrator_finds_the_schedule_of_an_unregistered_keeper
      ; test_case "lane schedules follow installation visibility on list and get" `Quick
            test_lane_schedules_follow_installation_visibility
      ; test_case "an unnamed caller names the actor itself" `Quick
            test_an_unnamed_caller_names_the_actor_itself
      ; test_case "the recorded actor is the caller, not an argument" `Quick
            test_the_recorded_actor_is_the_caller_not_an_argument
      ; test_case "an id that begins one schedule id is refused with that id" `Quick
            test_an_id_that_begins_one_schedule_id_is_refused_with_that_id
      ; test_case "the beginning of several schedule ids names none of them" `Quick
            test_the_beginning_of_several_schedule_ids_names_none_of_them
      ; test_case "an id nothing begins with is refused without a candidate" `Quick
            test_an_id_nothing_begins_with_is_refused_without_a_candidate
      ; test_case "an access nobody can judge hides no schedule" `Quick
            test_an_access_nobody_can_judge_hides_no_schedule
      ; test_case "a whole id that begins another id reads its own row" `Quick
            test_a_whole_id_that_begins_another_id_reads_its_own_row
      ; test_case "an absent id that begins another id never reaches that row" `Quick
            test_an_absent_id_that_begins_another_id_never_reaches_that_row
      ; test_case "an id with notes and no row refuses notes list" `Quick
            test_an_id_with_notes_and_no_row_refuses_notes_list
      ; test_case "the whole id reaches any caller that can read the row" `Quick
            test_the_whole_id_reaches_any_caller_that_can_read_the_row
      ; test_case "a named caller is the actor, not the argument" `Quick
            test_a_named_caller_is_the_actor_not_the_argument
      ; test_case "a limit outside its range is refused" `Quick
            test_a_limit_outside_its_range_is_refused
      ; test_case "a cursor belongs to the filters that issued it" `Quick
            test_a_cursor_belongs_to_the_filters_that_issued_it
      ; test_case "status active lists every status that is not terminal" `Quick
            test_status_active_lists_every_status_that_is_not_terminal
      ] )
  ]
