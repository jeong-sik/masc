(* Each browser source is served by the
   one worker whose package names it. Real native installations, one
   scripted worker per package; no browser is opened. *)
open Alcotest
open Masc
module B = Browser_lane
module F = Browser_addon_fixture
let require = function Ok value -> value | Error detail -> fail detail
let client n browser transport = {B.client_id=require (B.client_id_of_string
    (Printf.sprintf "0c000000-0000-4000-8000-%012d" n));browser;version="1";engine_version="1";transport;
    space=(match transport with B.Ego_task_space -> Some {B.id=50+n;name="Route fixture"})}
let ego=client 2 B.Ego_lite B.Ego_task_space
let one backend clients={F.serves=backend;clients;exports=true}
let tabs=B.Answered (`Assoc ["ok",`Bool true;"data",`Assoc ["tabs",`List []]])
let run_with ?opened ?(respond=fun ~serves:_ ~route:_ _verb -> tabs) workers check_routes =
  let base=Filename.temp_dir "browser-backend-routes-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      let config=Workspace.default_config base in
      (* Every command any worker received, before it checks its clients. *)
      let received=ref [] in
      F.with_workers ?opened ~env ~config ~workers ~received:(fun ~serves ~route -> received:=(serves,route) :: !received)
        ~respond (fun attached ->
        let host=match Browser_addon_host.connect ~config ~access:Lane_addon_sources.Operator_configuration
            ~principal:(Lane_addon_call_context.Host_actor "backend-routes") ~reserved:[] with
          | Ok host -> host | Error _ -> fail "the browser services must connect" in
        (* Which workers the one command reached. *)
        let issue route=received:=[];
          let result=Browser_addon_host.issue host ~preference:(Browser_selection.Exact route) B.Tabs_list in
          result,!received in
        check_routes ~config ~host ~issue ~attached)))
let reaches name ~issue route serves=match issue route with
  | Ok _,[reached] -> check bool name true (reached=(serves,route))
  | Ok _,([]|_::_::_) -> fail (name ^ ": the command must reach exactly one worker")
  | Error result,_ -> fail (name ^ ": " ^ Tool_result.message result)
let refused ?because name ~issue route=match issue route with
  | Error result,[] -> check bool name true (Tool_result.is_failed result
      && match because with None -> true | Some reason -> String_util.string_contains_substring ~needle:reason (Tool_result.message result))
  | Ok _,_ -> fail (name ^ ": the command must be refused")
  | Error _,_::_ -> fail (name ^ ": a refused command reached a worker")
let ids clients=List.sort compare (List.map (fun (c:B.client_info) -> B.client_id_to_string c.client_id) clients)
let snapshot host=match Browser_addon_host.selection_snapshot host with
  | Ok (published,_) -> published
  | Error (Browser_addon_host.Snapshot_unavailable detail|Snapshot_unreadable detail) -> fail detail
let live client=B.Live_route (Some client.B.client_id)
let ledger attached = List.map (fun (worker:F.attached) -> worker.instance_id,worker.commands ()) attached
let reaches_instance name attached (intended:F.attached) route verb call =
  let before=ledger attached in
  (match call () with Ok _ -> () | Error result -> fail (name ^ ": " ^ Tool_result.message result));
  List.iter (fun (worker:F.attached) ->
    let earlier=List.assoc worker.instance_id before in
    let expected=if worker.instance_id=intended.instance_id then earlier @ [route,verb] else earlier in
    check bool (name ^ ": exact per-instance command ledger") true (worker.commands ()=expected)) attached
let refuses_before_dispatch name attached class_ call =
  let before=ledger attached in
  (match call () with
   | Error (Tool_result.Failed (failure:Tool_result.failure_payload)) ->
       check bool (name ^ ": typed refusal") true
         (failure.class_=class_ && failure.effect_disposition=Tool_result.Proven_pre_effect)
   | Ok _|Error (Tool_result.Completed _|Deferred _) -> fail (name ^ ": expected a pre-effect refusal"));
  check bool (name ^ ": no worker received a command") true (ledger attached=before)

let every_source_reaches_its_own_worker () =
  run_with [one Ego [ego]]
    (fun ~config:_ ~host ~issue ~attached:_ ->
      reaches "an ego client reaches the ego worker" ~issue (live ego) B.Backend.Ego;
      check (list string) "the choice lists the clients of the worker"
        (ids [ego]) (ids (snapshot host).clients);
      List.iter (fun backend -> check bool (B.Backend.to_wire backend ^ " is observed on its own worker") true
        (Result.is_ok (Browser_addon_host.snapshot host ~backend))) B.Backend.all)

let a_user_owned_refusal_routes_its_reclaim () =
  run_with [one Ego []]
    (fun ~config:_ ~host ~issue:_ ~attached ->
      let worker=match attached with [worker] -> worker | _ -> fail "expected the one ego worker" in
      let verb=B.Page_act (B.Action.Control B.Action.Take_over) in
      let call ()=Browser_addon_host.issue host ~preference:(Browser_selection.Exact (B.Live_route None)) verb in
      refuses_before_dispatch "a live lane that refused no Space is not reclaimed" attached
        Tool_result.Workflow_rejection call;
      worker.F.set_snapshot (F.Snapshot_ego_refused {space="masc-keepers";ids=[36]});
      reaches_instance "a user-owned refusal routes its reclaim to the refusing worker"
        attached worker (B.Live_route None) verb call)

let independent_ego_spaces_route_exact_clients () =
  let first={ego with space=Some {B.id=51;name="First Goal"}} in
  let second={ego with client_id=(client 5 B.Ego_lite B.Ego_task_space).client_id;
    space=Some {B.id=52;name="Second Goal"}} in
  run_with [one Ego [first];one Ego [second]]
    (fun ~config ~host ~issue ~attached ->
      reaches_instance "first Space reaches exactly its publisher" attached (List.nth attached 0) (live first) B.Tabs_list
        (fun () -> fst (issue (live first)));
      reaches_instance "second Space reaches exactly its publisher" attached (List.nth attached 1) (live second) B.Tabs_list
        (fun () -> fst (issue (live second)));
      check (list string) "all distinct live clients remain visible" (ids [first;second]) (ids (snapshot host).clients);
      let goal=match Goal_store.upsert_goal_with_events ~actor:"test" config ~title:"Second Space routing" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"verified" () with
        | Ok (goal, _, _) -> goal.id | Error error -> fail (Goal_store.write_error_to_string error) in
      let bound=match Browser_addon_host.bind_goal_space host ~goal_id:goal ~client_id:second.client_id with
        | Ok commit -> commit.binding | Error error -> fail (Browser_goal_space.error_message error) in
      let second_instance=(List.nth attached 1).F.instance_id in
      check bool "Goal pin records the actual manual publisher" true
        (bound.installation=Lane_addon_tool_request_owner.Manual second_instance);
      reaches_instance "a bound initial browse dispatches on that exact Space" attached (List.nth attached 1)
        (live second) B.Tabs_list
        (fun () -> Browser_addon_host.issue ~goal_space:bound host ~preference:Browser_selection.Automatic B.Tabs_list);
      check bool "unbound automatic browse never guesses among clients" true
        (Result.is_error (Browser_addon_host.issue host ~preference:Browser_selection.Automatic B.Tabs_list)));
  let conflicting={second with space=first.space} in
  run_with [one Ego [first];one Ego [conflicting]]
    (fun ~config:_ ~host ~issue ~attached:_ ->
      refused "first controller of duplicate native Space is refused" ~because:"multiple browser controllers" ~issue (live first);
      refused "second controller of duplicate native Space is refused" ~because:"multiple browser controllers" ~issue (live conflicting);
      check (list string) "duplicate native controllers are excluded from choices" [] (ids (snapshot host).clients))

let unreadable_live_controller_never_authorizes_ego_input () =
  let first={ego with space=Some {B.id=51;name="First Goal"}} in
  let second={ego with client_id=(client 5 B.Ego_lite B.Ego_task_space).client_id;
    space=Some {B.id=52;name="Second Goal"}} in
  run_with [one Ego [first];one Ego [second]]
    (fun ~config ~host ~issue:_ ~attached ->
      let first_worker=List.nth attached 0 and second_worker=List.nth attached 1 in
      let bind title client =
        let goal=match Goal_store.upsert_goal_with_events ~actor:"test" config ~title ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"verified" () with
          | Ok (goal, _, _) -> goal.id | Error error -> fail (Goal_store.write_error_to_string error) in
        match Browser_addon_host.bind_goal_space host ~goal_id:goal ~client_id:client.B.client_id with
        | Ok commit -> commit.binding | Error error -> fail (Browser_goal_space.error_message error) in
      let first_goal=bind "First owned Space" first and second_goal=bind "Second owned Space" second in
      let goto=B.Page_goto {url="https://fixture.invalid/owned";tab_id=Some 1}
      and discover=B.Tabs_list in
      let exact client verb ()=Browser_addon_host.issue host ~preference:(Browser_selection.Exact (live client)) verb in
      let goal binding verb ()=Browser_addon_host.issue ~goal_space:binding host ~preference:Browser_selection.Automatic verb in
      second_worker.set_snapshot (F.Snapshot_clients [{second with space=first.space}]);
      refuses_before_dispatch "known duplicate Space refuses exact Page navigation" attached Tool_result.Workflow_rejection
        (exact first goto);
      refuses_before_dispatch "known duplicate Space refuses stored Goal discovery" attached Tool_result.Workflow_rejection
        (goal first_goal discover);
      second_worker.set_snapshot F.Snapshot_unavailable;
      refuses_before_dispatch "unreadable sibling cannot authorize exact Ego Page navigation" attached Tool_result.Dependency_unavailable
        (exact first goto);
      refuses_before_dispatch "unreadable sibling cannot authorize stored Goal discovery" attached Tool_result.Dependency_unavailable
        (goal first_goal discover);
      refuses_before_dispatch "unreadable sibling cannot authorize exact Ego document read" attached Tool_result.Dependency_unavailable
        (exact first (B.Page_document {tab_id=1}));
      let unbound_goal=match Goal_store.upsert_goal_with_events ~actor:"test" config ~title:"Unknown controller pin" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"verified" () with
        | Ok (goal, _, _) -> goal.id | Error error -> fail (Goal_store.write_error_to_string error) in
      check bool "unknown controller prevents a new Goal pin" true
        (match Browser_addon_host.bind_goal_space host ~goal_id:unbound_goal ~client_id:first.client_id with
         | Error (Browser_goal_space.Unavailable _) -> true
         | Ok _
         | Error
             ( Invalid _
             | Doc_error _
             | Lock_failed _
             | Conflict _
             | Goal_reference _ ) -> false);
      check bool "refused Goal pin wrote no binding" true (Browser_goal_space.find config ~goal_id:unbound_goal=Ok None);
      second_worker.set_snapshot (F.Snapshot_clients [second]);
      reaches_instance "a readable sibling admits exact Ego input again" attached first_worker (live first) goto
        (exact first goto);
      reaches_instance "and a stored Goal again" attached first_worker (live first) discover
        (goal first_goal discover);
      reaches_instance "second distinct Space reaches its exact instance" attached second_worker (live second) goto
        (exact second goto);
      let reconnected={second with client_id=(client 6 B.Ego_lite B.Ego_task_space).client_id} in
      second_worker.set_snapshot (F.Snapshot_clients [reconnected]);
      reaches_instance "Goal re-resolves its own Space after client reconnect" attached second_worker (live reconnected) B.Tabs_list
        (goal second_goal B.Tabs_list))

(* RFC-browser-ego-spaces 4.4: a Keeper reads the browser's Profiles and
   Spaces before it opens a Space of its own. One ego connection is asked,
   once, and each Space carries the connection that serves it here. *)
let the_listing_is_read_once_and_names_the_serving_connections () =
  let first={ego with space=Some {B.id=51;name="First"}} in
  let second={ego with client_id=(client 5 B.Ego_lite B.Ego_task_space).client_id;
    space=Some {B.id=52;name="Second"}} in
  let space id name profile ownership=
    `Assoc ["id",`Int id;"name",`String name;"profileId",`String profile;"ownership",`String ownership] in
  let profiles=`List [`Assoc ["id",`String "Default";"name",`String "Work";"isDefault",`Bool true];
    `Assoc ["id",`String "Profile 9";"name",`String "Personal";"isDefault",`Bool false]] in
  let set_aside=`Assoc ["id",`Int 33;"name",`Null;"profileId",`String "Default";"ownership",`Null] in
  let answered data=B.Answered (`Assoc ["ok",`Bool true;"data",data]) in
  let whole=answered (`Assoc ["action",`String "list_spaces";
    "profiles",profiles;
    "spaces",`List [space 31 "operator own" "Profile 9" "user";space 51 "First" "Default" "agent";
      space 52 "Second" "Default" "agent"];
    "unreadableProfiles",`List [];"unreadableSpaces",`List [set_aside];"issues",`List []]) in
  (* What the worker answers next; a test below changes it. *)
  let listing=ref whole in
  let respond ~serves:_ ~route:_ = function
    | B.Page_act (B.Action.Control B.Action.List_spaces) -> !listing
    | _ -> tabs in
  run_with ~respond [one Ego [first];one Ego [second]]
    (fun ~config:_ ~host ~issue:_ ~attached ->
      let before=ledger attached in
      let read ()=match Browser_addon_host.list_spaces host with
        | Ok listed -> listed | Error result -> fail (Tool_result.message result) in
      let through listed=match Yojson.Safe.Util.member "readThrough" listed with
        | `Assoc fields -> (match List.assoc_opt "clientId" fields with
            | Some (`String id) -> id | Some _|None -> fail "the listing does not name the connection it was read through")
        | _ -> fail "the listing does not name the connection it was read through" in
      let listed=read () in
      let asked=List.concat_map (fun (worker:F.attached) ->
        let earlier=List.length (List.assoc worker.instance_id before) in
        List.filteri (fun index _ -> index >= earlier) (worker.commands ())) attached in
      let read_through=through listed in
      check bool "it was read through one of the ego connections" true
        (List.mem read_through (ids [first;second]));
      check bool "one worker was asked, once, on that exact connection" true (match asked with
        | [B.Live_route (Some asked_client),B.Page_act (B.Action.Control B.Action.List_spaces)] ->
            B.client_id_to_string asked_client=read_through
        | [] | _::_ -> false);
      check string "the Profiles are the worker's rows" (Yojson.Safe.to_string profiles)
        (Yojson.Safe.to_string (Yojson.Safe.Util.member "profiles" listed));
      let served (client:B.client_info)=`String (B.client_id_to_string client.client_id) in
      let with_client row client=match row with
        | `Assoc fields -> `Assoc (fields @ ["clientId",client]) | value -> value in
      check string "each Space carries the connection that serves it here; the operator's own carries none"
        (Yojson.Safe.to_string (`List [with_client (space 31 "operator own" "Profile 9" "user") `Null;
          with_client (space 51 "First" "Default" "agent") (served first);
          with_client (space 52 "Second" "Default" "agent") (served second)]))
        (Yojson.Safe.to_string (Yojson.Safe.Util.member "spaces" listed));
      (* A connection answers one command at a time, so the listing goes to
         one that has none in flight. *)
      let first_worker=List.nth attached 0 and second_worker=List.nth attached 1 in
      let id (client:B.client_info)=B.client_id_to_string client.client_id in
      first_worker.set_snapshot (F.Snapshot_working [first]);
      check string "a connection with a command in flight is passed over" (id second) (through (read ()));
      first_worker.set_snapshot (F.Snapshot_clients [first]);
      second_worker.set_snapshot (F.Snapshot_working [second]);
      check string "whichever connection that is" (id first) (through (read ()));
      first_worker.set_snapshot (F.Snapshot_working [first]);
      let before_all_working=ledger attached in
      (match Browser_addon_host.list_spaces host with
       | Ok _ -> fail "a listing was sent while every connection was answering another command"
       | Error result -> check bool "when every connection is working the listing is refused, and says why" true
           (String_util.string_contains_substring ~needle:"answering another command" (Tool_result.message result)));
      check bool "and nothing was sent to wait behind them" true (ledger attached=before_all_working);
      first_worker.set_snapshot (F.Snapshot_clients [first]);
      second_worker.set_snapshot (F.Snapshot_clients [second]);
      check string "a row the worker set aside is passed on as it came" (Yojson.Safe.to_string (`List [set_aside]))
        (Yojson.Safe.to_string (Yojson.Safe.Util.member "unreadableSpaces" listed));
      (* A list the browser did not give is null and says why. *)
      listing:=answered (`Assoc ["action",`String "list_spaces";"profiles",`Null;
        "spaces",`List [space 51 "First" "Default" "agent"];
        "unreadableProfiles",`List [];"unreadableSpaces",`List [];
        "issues",`List [`String "browser Profiles: the listing is not an array"]]);
      let partial=read () in
      check string "a list the browser did not give stays null, with its reason"
        {|null ["browser Profiles: the listing is not an array"]|}
        (Yojson.Safe.to_string (Yojson.Safe.Util.member "profiles" partial) ^ " "
         ^ Yojson.Safe.to_string (Yojson.Safe.Util.member "issues" partial));
      check bool "and the other list is answered" true
        (match Yojson.Safe.Util.member "spaces" partial with `List [_] -> true | _ -> false);
      (* A reply that is not a listing is an error, not an empty listing. *)
      List.iter (fun (name,data) ->
        listing:=answered data;
        match Browser_addon_host.list_spaces host with
        | Ok _ -> fail (name ^ " was answered as a listing")
        | Error result -> check bool name true
            (String_util.string_contains_substring ~needle:"in a shape this server cannot read" (Tool_result.message result)
             && Tool_result.failure_class result = Some Tool_result.Runtime_failure))
        [ "a reply without its lists", `Assoc ["action",`String "list_spaces"];
          "a Space row without a number", `Assoc ["profiles",`List [];"spaces",`List [`Assoc ["name",`String "x"]];
            "unreadableProfiles",`List [];"unreadableSpaces",`List [];"issues",`List []];
          "a reply without what was set aside", `Assoc ["profiles",`List [];"spaces",`List []] ];
      listing:=whole;
      (* A worker that cannot be observed may be a second controller of a
         Space. That stops a command that acts in the Space, and not the
         listing, which acts in none. *)
      second_worker.set_snapshot F.Snapshot_unavailable;
      check bool "a command on the Space is refused while a worker cannot be observed" true
        (Result.is_error (Browser_addon_host.issue host ~preference:(Browser_selection.Exact (live first)) B.Tabs_list));
      check string "the listing is read through the worker that can be" (id first) (through (read ()));
      (* The listing names its connection through the host, never through the caller. *)
      let listing_action=B.Action.Control B.Action.List_spaces in
      check bool "the listing is a control: it needs an exact connection" true
        (Result.is_error (Browser_addon_host.act_route Browser_selection.Automatic listing_action)
         && Result.is_error (Browser_addon_host.act_route (Browser_selection.Exact (B.Live_route None)) listing_action)
         && Result.is_ok (Browser_addon_host.act_route (Browser_selection.Exact (live first)) listing_action)))
let the_listing_needs_an_ego_connection () =
  run_with [one Ego []]
    (fun ~config:_ ~host ~issue:_ ~attached ->
      let before=ledger attached in
      (match Browser_addon_host.list_spaces host with
       | Ok _ -> fail "a listing was answered with no ego connection"
       | Error result -> check bool "the refusal says no ego connection is observed" true
           (String_util.string_contains_substring ~needle:"no ego browser connection is observed"
              (Tool_result.message result)));
      check bool "no worker was asked" true (ledger attached=before))

(* RFC-browser-ego-spaces 4.3: a caller opens an ego Space by name, served
   by one more installation of the ego package that already runs. *)
let opened_client n name={(client n B.Ego_lite B.Ego_task_space) with space=Some {B.id=70+n;name}}
let host_actor=Lane_addon_call_context.Host_actor "backend-routes"
let open_space ~config ~name ~profile=Browser_addon_host.open_space ~config
  ~access:(Lane_addon_sources.Keeper "space-opener") ~principal:host_actor ~reserved:[] ~name ~profile:(Some profile)
(* As a Keeper that names no Profile asks. *)
let open_space_in_declared_profile ~config ~name=Browser_addon_host.open_space ~config
  ~access:(Lane_addon_sources.Keeper "space-opener") ~principal:host_actor ~reserved:[] ~name ~profile:None
let opened_or_fail=function
  | Ok (opened:Browser_addon_host.opened_space) -> opened
  | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail|Space_failed detail) -> fail detail
(* Every browser installation, serving or not. *)
let installations ~config=
  let reading=Lane_addon_runtime.browser_service_reading ~config ~access:Lane_addon_sources.Operator_configuration in
  List.sort compare (List.map (fun (service:Lane_addon_runtime.browser_service) -> service.instance_id) reading.services
    @ List.map (fun (unready:Lane_addon_unready.t) -> unready.instance_id) reading.unready)
(* The handle a case holds from before an installation attached no longer
   matches the services, so a connection is asked on one acquired now. *)
let issue_on ~config client=
  let host=match Browser_addon_host.connect ~config ~access:Lane_addon_sources.Operator_configuration
      ~principal:host_actor ~reserved:[] with
    | Ok host -> host | Error _ -> fail "the browser services must connect" in
  Browser_addon_host.issue host ~preference:(Browser_selection.Exact (live client)) B.Tabs_list
let answers ~config client=match issue_on ~config client with
  | Ok _ -> ()
  | Error result -> fail ("the first connection must still answer: " ^ Tool_result.message result)
(* The installations that serve, and whether one failed. *)
let serving ~config=List.map (fun (service:Lane_addon_runtime.browser_service) -> service.instance_id)
  (Lane_addon_runtime.browser_services ~config ~access:Lane_addon_sources.Operator_configuration)
let has_failed ~config id=
  let reading=Lane_addon_runtime.browser_service_reading ~config ~access:Lane_addon_sources.Operator_configuration in
  List.exists (fun (unready:Lane_addon_unready.t) -> unready.instance_id=id && match unready.reason with
    | Lane_addon_unready.Failed _ -> true
    | Lane_addon_unready.Starting|Stopping|Detaching -> false) reading.unready
let only_worker=function [(worker:F.attached)] -> worker | []|_::_::_ -> fail "one ego worker is the fixture"
let refused_saying name needle=function
  | Error (Browser_addon_host.Space_refused detail) when String_util.string_contains_substring ~needle detail -> ()
  | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail|Space_failed detail) -> fail (name ^ ": " ^ detail)
  | Ok (_:Browser_addon_host.opened_space) -> fail (name ^ ": the Space must not open")
(* An installation ends some time after its worker's process does. *)
let eventually name holds=
  let rec wait left=if holds () then () else if left=0 then fail (name ^ ": not within five seconds")
    else (Eio_unix.sleep 0.001;wait (left-1)) in
  wait 5000
(* What a case opened is detached before the fixture settles its own workers. *)
let run_opening ~opened workers check=
  run_with ~opened workers (fun ~config ~host:_ ~issue:_ ~attached ->
    let own=List.sort compare (List.map (fun (worker:F.attached) -> worker.instance_id) attached) in
    Fun.protect ~finally:(fun () -> List.iter (fun id -> if not (List.mem id own) then
        ignore (require (Lane_addon_runtime.dispatch ~caller:"backend-routes"
          ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_runtime.Detach
          (`Assoc ["instance_id",`String id]) |> Result.map_error Lane_addon_runtime.error_to_string)))
        (installations ~config))
      (fun () -> check ~config ~own ~attached))

let a_caller_opens_its_own_space () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Profile 1";client=mine}] [one Ego [ego]] (fun ~config ~own ~attached:_ ->
    let first=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Profile 1") in
    check bool "the answer is the connection of the installation it attached" true
      (first.client.client_id=mine.client_id && not first.already_open);
    check int "one installation was attached for the Space" (List.length own+1) (List.length (installations ~config));
    let second=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Profile 1") in
    check bool "a second call answers the same connection as already open" true
      (second.client.client_id=mine.client_id && second.already_open);
    (match open_space ~config ~name:"Keeper space" ~profile:"Default" with
     | Error (Browser_addon_host.Space_refused _) -> ()
     | Ok _|Error (Browser_addon_host.Space_unavailable _|Space_failed _) -> fail "a Space is not opened in a second Profile");
    check int "neither call attached another" (List.length own+1) (List.length (installations ~config));
    (* The connection it answered takes commands, on its own installation. *)
    answers ~config mine;
    answers ~config ego)

(* A name is not one Keeper's: the runtime records that a caller opened an
   installation, not which one. *)
let another_keeper_that_asks_for_the_name_shares_the_space () =
  let shared=opened_client 6 "Shared space" in
  run_opening ~opened:[{F.name="Shared space";profile="Default";client=shared}] [one Ego [ego]]
    (fun ~config ~own ~attached:_ ->
      let open_as keeper=opened_or_fail (Browser_addon_host.open_space ~config
        ~access:(Lane_addon_sources.Keeper keeper) ~principal:host_actor ~reserved:[]
        ~name:"Shared space" ~profile:(Some "Default")) in
      let first=open_as "first-keeper" in
      let second=open_as "second-keeper" in
      check bool "the second Keeper is answered the connection the first one opened" true
        (first.client.client_id=shared.client_id && not first.already_open
         && second.client.client_id=shared.client_id && second.already_open);
      check int "on the one installation" (List.length own+1) (List.length (installations ~config)))

let a_caller_with_no_keeper_opens_nothing () =
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=opened_client 6 "Keeper space"}] [one Ego [ego]]
    (fun ~config ~own ~attached:_ ->
      (match Browser_addon_host.open_space ~config ~access:Lane_addon_sources.Unauthenticated
          ~principal:host_actor ~reserved:[] ~name:"Keeper space" ~profile:(Some "Default") with
       | Error (Browser_addon_host.Space_refused _) -> ()
       | Ok _|Error (Browser_addon_host.Space_unavailable _|Space_failed _) ->
           fail "a host process is not started for a caller with no Keeper behind it");
      check (list string) "nothing was attached" own (installations ~config))

let a_space_that_does_not_open_leaves_nothing () =
  run_opening ~opened:[{F.name="Elsewhere";profile="Profile 1";client=opened_client 6 "Elsewhere"}] [one Ego [ego]]
    (fun ~config ~own ~attached:_ ->
      List.iter (fun (label,name,profile) ->
        (match open_space ~config ~name ~profile with
         | Error (Browser_addon_host.Space_failed _) -> ()
         | Ok _ -> fail (label ^ ": the Space must not open")
         | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail) ->
             fail (label ^ ": its worker's start must be what fails: " ^ detail));
        check (list string) (label ^ ": the installation started for it is gone") own (installations ~config);
        (* A failed installation left behind would refuse every ego command. *)
        answers ~config ego)
        ["a name ego does not open","Unknown","Profile 1";
         "a Space that lives in another Profile","Elsewhere","Default"])

let two_callers_at_once_share_one_installation () =
  let mine=opened_client 6 "Shared space" in
  run_opening ~opened:[{F.name="Shared space";profile="Default";client=mine}] [one Ego [ego]] (fun ~config ~own ~attached:_ ->
    let opened ()=opened_or_fail (open_space ~config ~name:"Shared space" ~profile:"Default") in
    let first,second=Eio.Fiber.pair opened opened in
    check bool "both callers hold the one connection" true
      (first.client.client_id=mine.client_id && second.client.client_id=mine.client_id);
    check bool "one of them attached it" true (first.already_open<>second.already_open);
    check int "one installation serves the Space" (List.length own+1) (List.length (installations ~config)))

(* Each call reads the connections while the other's worker comes up. *)
let two_spaces_open_at_once () =
  let first=opened_client 6 "First space" and second=opened_client 7 "Second space" in
  run_opening ~opened:[{F.name="First space";profile="Default";client=first};
      {F.name="Second space";profile="Profile 1";client=second}] [one Ego [ego]] (fun ~config ~own ~attached:_ ->
    let one,other=Eio.Fiber.pair
      (fun () -> open_space ~config ~name:"First space" ~profile:"Default")
      (fun () -> open_space ~config ~name:"Second space" ~profile:"Profile 1") in
    let one=opened_or_fail one and other=opened_or_fail other in
    check bool "each caller holds the connection of the Space it asked for" true
      (one.client.client_id=first.client_id && other.client.client_id=second.client_id);
    check bool "and attached it" true (not one.already_open && not other.already_open);
    check int "two installations serve the two Spaces" (List.length own+2) (List.length (installations ~config));
    List.iter (answers ~config) [first;second;ego])

(* Nothing declares an installation a caller opened, so nothing else would
   detach one whose worker died, and it would refuse every ego command. *)
let a_space_whose_worker_ends_is_detached () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=match attached with [worker] -> worker | []|_::_::_ -> fail "one ego worker is the fixture" in
      let opened ()=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Default") in
      ignore (opened ());
      source.F.end_space "Keeper space";
      eventually "the installation whose worker ended is detached" (fun () -> installations ~config=own);
      answers ~config ego;
      let again=opened () in
      check bool "the Space opens again, on a new installation" true
        (again.client.client_id=mine.client_id && not again.already_open);
      answers ~config mine)

(* finish_space leaves the installation serving no connection. *)
let a_finished_space_opens_again_on_a_new_installation () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Profile 1";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=match attached with [worker] -> worker | []|_::_::_ -> fail "one ego worker is the fixture" in
      let opened ()=
        let space=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Profile 1") in
        match List.filter (fun id -> not (List.mem id own)) (installations ~config) with
        | [installation] -> space,installation
        | []|_::_::_ -> fail "one installation serves the Space" in
      let _,first=opened () in
      source.F.close_space "Keeper space";
      let again,second=opened () in
      check bool "the Space is answered on a connection again" true (again.client.client_id=mine.client_id);
      check bool "by a new installation, attached by this call" true (first<>second && not again.already_open);
      answers ~config ego)

(* An installation that names its Space by number is not known by name, so a
   name that opens the same Space is found only once both list it. *)
let a_second_controller_of_a_space_is_not_kept () =
  let held={ego with space=Some {B.id=51;name="Numbered"}} in
  let again={(client 6 B.Ego_lite B.Ego_task_space) with space=held.space} in
  run_opening ~opened:[{F.name="Numbered";profile="Default";client=again}] [one Ego [held]] (fun ~config ~own ~attached:_ ->
    (match open_space ~config ~name:"Numbered" ~profile:"Default" with
     | Error (Browser_addon_host.Space_failed _) -> ()
     | Ok _ -> fail "a Space another installation serves must not get a second controller"
     | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail) -> fail detail);
    check (list string) "the installation started for it is gone" own (installations ~config);
    answers ~config held)

(* The run loop's own observation that fails is followed by nothing: the
   installation would stay failed and refuse every ego command. *)
let a_space_whose_observation_fails_is_detached () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      let opened ()=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Default") in
      ignore (opened ());
      let opened_id=match List.filter (fun id -> not (List.mem id own)) (installations ~config) with
        | [id] -> id
        | []|_::_::_ -> fail "one installation serves the opened Space" in
      source.F.fail_observation "Keeper space";
      (* Whoever reads an installation may ask it to observe; here the
         operator does. The answer is not read: an observation that was
         already under way may have failed and ended the installation. *)
      ignore (Lane_addon_runtime.dispatch ~caller:"backend-routes"
        ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_runtime.Observe
        (`Assoc ["instance_id",`String opened_id]));
      eventually "the installation whose observation failed is detached" (fun () -> installations ~config=own);
      answers ~config ego;
      let again=opened () in
      check bool "the Space opens again, on a new installation" true
        (again.client.client_id=mine.client_id && not again.already_open))

(* A reply that is lost leaves the installation failed until its next
   observation, which the runtime asks for at once. It is not detached. *)
let a_lost_reply_does_not_end_the_installation () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=mine}] [one Ego [ego]]
    (fun ~config ~own:_ ~attached ->
      let source=only_worker attached in
      let opened ()=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Default") in
      ignore (opened ());
      let before=installations ~config in
      source.F.lose_reply "Keeper space";
      (* The worker received the command, so its effect is unknown. That
         failure marks the installation failed and owes it one observation;
         were none owed, it would not serve again below. *)
      (match issue_on ~config mine with
       | Error (Tool_result.Failed (failure:Tool_result.failure_payload)) ->
           check bool "a lost reply is a failure whose effect is unknown" true
             (failure.effect_disposition=Tool_result.Effect_outcome_unknown)
       | Error (Tool_result.Completed _|Deferred _)|Ok _ ->
           fail "a command whose reply the worker lost must fail");
      (* Asked for while it is failed and owes its observation, the name is
         waited for and answered by the installation that was there. Read as
         ended here, a caller-opened installation would be replaced. *)
      check bool "its Space, asked for meanwhile, is answered as already open" true (opened ()).already_open;
      check (list string) "it is the installation that was there" before (installations ~config);
      eventually "the installation serves again" (fun () -> Result.is_ok (issue_on ~config mine)))

(* A caller cancelled while its worker comes up would leave an installation
   nobody waits for, and a worker that never answers its start would stand as
   a controller nobody can observe. *)
let a_caller_that_leaves_while_its_worker_starts_leaves_nothing () =
  let mine=opened_client 6 "Slow space" in
  run_opening ~opened:[{F.name="Slow space";profile="Default";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      source.F.hold_space "Slow space";
      (match Eio.Fiber.first
         (fun () -> Some (open_space ~config ~name:"Slow space" ~profile:"Default"))
         (fun () -> eventually "its worker is coming up" (fun () ->
            List.length (installations ~config)=List.length own+1);None) with
       | None -> ()
       | Some _ -> fail "a Space whose worker is held must not be answered");
      eventually "the installation it attached is detached" (fun () -> installations ~config=own);
      answers ~config ego;
      source.F.release_space "Slow space";
      let again=opened_or_fail (open_space ~config ~name:"Slow space" ~profile:"Default") in
      check bool "the next caller opens the Space" true
        (again.client.client_id=mine.client_id && not again.already_open))

(* The host waits while another installation comes up before it reads the
   connections. A caller cancelled in that wait leaves nothing it attached. *)
let a_caller_that_leaves_while_the_host_reads_leaves_nothing () =
  let slow=opened_client 6 "Slow space" and mine=opened_client 7 "Keeper space" in
  run_opening ~opened:[{F.name="Slow space";profile="Default";client=slow};
      {F.name="Keeper space";profile="Profile 1";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      source.F.hold_space "Slow space";
      Eio.Switch.run (fun sw ->
        let held_open=Eio.Fiber.fork_promise ~sw (fun () ->
          open_space ~config ~name:"Slow space" ~profile:"Default") in
        eventually "the held worker is coming up" (fun () ->
          List.length (installations ~config)=List.length own+1);
        let held=installations ~config in
        (match Eio.Fiber.first
           (fun () -> Some (open_space ~config ~name:"Keeper space" ~profile:"Profile 1"))
           (fun () -> eventually "its own worker serves" (fun () ->
              List.length (serving ~config)=List.length own+1);None) with
         | None -> ()
         | Some _ -> fail "a Space is not answered while another installation is coming up");
        eventually "what the caller that left attached is detached" (fun () -> installations ~config=held);
        source.F.release_space "Slow space";
        let held_open=opened_or_fail (Eio.Promise.await_exn held_open) in
        check bool "the held Space opens once it is released" true (held_open.client.client_id=slow.client_id);
        let again=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Profile 1") in
        check bool "and the Space the caller left opens for the next one" true
          (again.client.client_id=mine.client_id && not again.already_open)))

(* An installation the operator attached for a name is the operator's: its
   Space is answered, and one that failed is not replaced. While it stays
   failed no worker is started for any name, because no ego command would be
   served. *)
let an_operators_installation_is_left_to_the_operator () =
  let declared=opened_client 6 "Declared space" in
  run_opening ~opened:[{F.name="Declared space";profile="Default";client=declared}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      let serves=source.F.declare_space ~name:"Declared space" ~profile:"Default" in
      eventually "the operator's installation serves" (fun () -> List.mem serves (serving ~config));
      let opened=opened_or_fail (open_space ~config ~name:"Declared space" ~profile:"Default") in
      check bool "its Space is answered as already open" true
        (opened.client.client_id=declared.client_id && opened.already_open);
      (* The scripted ego does not open this name, so this worker's start fails. *)
      let failed=source.F.declare_space ~name:"Unknown" ~profile:"Default" in
      eventually "the operator's second installation failed" (fun () -> has_failed ~config failed);
      refused_saying "the name the failed installation declares" "the operator attached"
        (open_space ~config ~name:"Unknown" ~profile:"Default");
      refused_saying "another name" "while an ego installation the operator attached is failed"
        (open_space ~config ~name:"Another" ~profile:"Default");
      check (list string) "no worker was started for either"
        (List.sort compare (serves :: failed :: own)) (installations ~config))

(* A Keeper does not know the ids of the browser Profiles. Naming none, it
   gets the Profile the operator's ego Space is declared in; where the
   operator declared none by name, it is asked for one. *)
let a_space_opens_in_the_operators_profile_when_none_is_named () =
  let declared=opened_client 6 "Declared space" and mine=opened_client 7 "Keeper space" in
  run_opening ~opened:[{F.name="Declared space";profile="Default";client=declared};
      {F.name="Keeper space";profile="Default";client=mine};
      {F.name="Other space";profile="Profile 1";client=opened_client 8 "Other space"}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      (* The fixture's own ego installation serves a Space by its number. *)
      refused_saying "no Profile is declared to open it in" "needs a profile"
        (open_space_in_declared_profile ~config ~name:"Keeper space");
      check (list string) "and nothing was started" own (installations ~config);
      let source=only_worker attached in
      let serves=source.F.declare_space ~name:"Declared space" ~profile:"Default" in
      eventually "the operator's installation serves" (fun () -> List.mem serves (serving ~config));
      let opened=opened_or_fail (open_space_in_declared_profile ~config ~name:"Keeper space") in
      check bool "the Space opens in the Profile the operator declared, and the answer names it" true
        (opened.client.client_id=mine.client_id && not opened.already_open && opened.profile=Some "Default");
      let again=opened_or_fail (open_space_in_declared_profile ~config ~name:"Keeper space") in
      check bool "asked for again with no Profile, it is answered as already open" true
        (again.client.client_id=mine.client_id && again.already_open && again.profile=Some "Default");
      let operators=opened_or_fail (open_space_in_declared_profile ~config ~name:"Declared space") in
      check bool "the name the operator declared is answered too, with its Profile" true
        (operators.client.client_id=declared.client_id && operators.already_open && operators.profile=Some "Default");
      (* With Spaces declared in two Profiles there is none to choose for the caller. *)
      let elsewhere=source.F.declare_space ~name:"Other space" ~profile:"Profile 1" in
      eventually "the operator's second installation serves" (fun () -> List.mem elsewhere (serving ~config));
      let before=installations ~config in
      refused_saying "two Profiles are declared" "\"Default\", \"Profile 1\""
        (open_space_in_declared_profile ~config ~name:"Third space");
      check (list string) "and nothing was started for it" before (installations ~config))

(* An installation told to serve a Space by its number is not known by the
   Space's name, and a caller that does not read it sees no second
   connection. Its declaration says the Space is taken. *)
let a_space_declared_by_number_gets_no_second_controller () =
  (* The fixture's runtime.toml tells its ego worker to serve Space 0. *)
  let numbered={(client 6 B.Ego_lite B.Ego_task_space) with space=Some {B.id=0;name="By number"}} in
  run_opening ~opened:[{F.name="By number";profile="Default";client=numbered}] [one Ego [ego]]
    (fun ~config ~own ~attached:_ ->
      (match open_space ~config ~name:"By number" ~profile:"Default" with
       | Error (Browser_addon_host.Space_failed detail)
         when String_util.string_contains_substring ~needle:"declared by its number" detail -> ()
       | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail|Space_failed detail) -> fail detail
       | Ok _ -> fail "a Space an installation declares by number must not get a second controller");
      check (list string) "the installation started for it is gone" own (installations ~config);
      answers ~config ego)

(* An installation a caller opened that turns out to be a second controller
   is removed even when an earlier call attached it. *)
let a_space_that_gains_a_second_controller_is_given_up () =
  let mine=opened_client 6 "Keeper space" in
  let theirs={ego with space=mine.space} in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      ignore (opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Default"));
      source.F.set_snapshot (F.Snapshot_clients [theirs]);
      (match open_space ~config ~name:"Keeper space" ~profile:"Default" with
       | Error (Browser_addon_host.Space_failed _) -> ()
       | Ok _ -> fail "a Space two installations control must not be answered"
       | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail) -> fail detail);
      check (list string) "the installation a caller opened for it is gone" own (installations ~config);
      answers ~config theirs)

(* The Space is confirmed on a reading of every connection. One that cannot
   be taken, with the installations as they were, says nothing for it. *)
let a_space_that_cannot_be_confirmed_is_not_kept () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=mine}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      source.F.set_snapshot F.Snapshot_unavailable;
      (match open_space ~config ~name:"Keeper space" ~profile:"Default" with
       | Error (Browser_addon_host.Space_failed _) -> ()
       | Ok _ -> fail "a Space is not answered while another installation's connections are unknown"
       | Error (Browser_addon_host.Space_refused detail|Space_unavailable detail) -> fail detail);
      check (list string) "the installation started for it is gone" own (installations ~config);
      source.F.set_snapshot (F.Snapshot_clients [ego]);
      let opened=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Default") in
      check bool "once they are known the Space opens" true
        (opened.client.client_id=mine.client_id && not opened.already_open);
      answers ~config mine)

(* A service that advertises no browser command still serves its source:
   it is counted, so the source is not given to another, and a command to it
   is refused before any worker. *)
let () = run "browser backend routes" ["one worker per source",[
  test_case "every source reaches its own worker" `Slow every_source_reaches_its_own_worker;
  test_case "a user-owned refusal routes its reclaim" `Slow a_user_owned_refusal_routes_its_reclaim;
  test_case "independent Ego Spaces route exact clients and reject duplicate controllers" `Slow independent_ego_spaces_route_exact_clients;
  test_case "unknown live controllers refuse Ego input and reads before dispatch" `Slow unreadable_live_controller_never_authorizes_ego_input];
  "a caller opens an ego Space by name",[
  test_case "a Space opens once, is answered again, and stays in its Profile" `Slow a_caller_opens_its_own_space;
  test_case "a Space that does not open leaves no installation" `Slow a_space_that_does_not_open_leaves_nothing;
  test_case "a caller with no Keeper opens nothing" `Slow a_caller_with_no_keeper_opens_nothing;
  test_case "another Keeper that asks for the name shares the Space" `Slow
    another_keeper_that_asks_for_the_name_shares_the_space;
  test_case "two callers at once share one installation" `Slow two_callers_at_once_share_one_installation;
  test_case "two Spaces open at once" `Slow two_spaces_open_at_once;
  test_case "a Space whose worker ends is detached" `Slow a_space_whose_worker_ends_is_detached;
  test_case "a finished Space opens again on a new installation" `Slow a_finished_space_opens_again_on_a_new_installation;
  test_case "a second controller of a Space is not kept" `Slow a_second_controller_of_a_space_is_not_kept;
  test_case "a Space whose observation fails is detached" `Slow a_space_whose_observation_fails_is_detached;
  test_case "a lost reply does not end the installation" `Slow a_lost_reply_does_not_end_the_installation;
  test_case "the Profile and Space listing is read once and names the serving connections" `Slow
    the_listing_is_read_once_and_names_the_serving_connections;
  test_case "the Profile and Space listing needs an ego connection" `Slow the_listing_needs_an_ego_connection;
  test_case "a caller that leaves while its worker starts leaves nothing" `Slow
    a_caller_that_leaves_while_its_worker_starts_leaves_nothing;
  test_case "a caller that leaves while the host reads leaves nothing" `Slow
    a_caller_that_leaves_while_the_host_reads_leaves_nothing;
  test_case "an operator's installation is left to the operator" `Slow an_operators_installation_is_left_to_the_operator;
  test_case "a Space opens in the operator's Profile when none is named" `Slow
    a_space_opens_in_the_operators_profile_when_none_is_named;
  test_case "a Space declared by number gets no second controller" `Slow
    a_space_declared_by_number_gets_no_second_controller;
  test_case "a Space that gains a second controller is given up" `Slow a_space_that_gains_a_second_controller_is_given_up;
  test_case "a Space that cannot be confirmed is not kept" `Slow a_space_that_cannot_be_confirmed_is_not_kept]]
