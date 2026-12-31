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
(* Each browser numbers its Spaces from the start, so both have a 52. *)
let own=let c=client 7 B.Masc_browser B.Ego_task_space in {c with space=Some {B.id=52;name="Route fixture"}}
let one backend clients={F.serves=backend;clients;exports=true}
let tabs=B.Answered (`Assoc ["ok",`Bool true;"data",`Assoc ["tabs",`List []]])
let run_with ?opened workers check_routes =
  let base=Filename.temp_dir "browser-backend-routes-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      let config=Workspace.default_config base in
      (* Every command any worker received, before it checks its clients. *)
      let received=ref [] in
      let respond ~serves:_ ~route:_ _verb=tabs in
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
  run_with [one Masc [own];one Ego [ego]]
    (fun ~config:_ ~host ~issue ~attached:_ ->
      reaches "an ego client reaches the ego worker" ~issue (live ego) B.Backend.Ego;
      reaches "a client of masc's own browser reaches its worker" ~issue (live own) B.Backend.Masc;
      check (list string) "the choice lists the clients of both workers"
        (ids [ego;own]) (ids (snapshot host).clients);
      List.iter (fun backend -> check bool (B.Backend.to_wire backend ^ " is observed on its own worker") true
        (Result.is_ok (Browser_addon_host.snapshot host ~backend))) B.Backend.all)

(* masc's own browser is chosen while it has a connection. Whatever becomes of
   one browser stays with it. *)
let ego_stands_in_for_mascs_own_browser () =
  run_with [one Ego [ego];one Masc [own]]
    (fun ~config:_ ~host ~issue ~attached ->
      let ego_worker=List.nth attached 0 and own_worker=List.nth attached 1 in
      let unnamed name intended client=
        reaches_instance name attached intended (live client) B.Tabs_list
          (fun () -> Browser_addon_host.issue host ~preference:Browser_selection.Automatic B.Tabs_list) in
      unnamed "masc's own browser is chosen while it has a connection" own_worker own;
      ego_worker.F.set_snapshot F.Snapshot_unavailable;
      unnamed "masc's own browser serves while ego lite cannot be read" own_worker own;
      ego_worker.F.set_snapshot (F.Snapshot_clients [ego]);
      own_worker.F.set_snapshot (F.Snapshot_clients []);
      unnamed "ego lite is chosen when masc's own browser has no connection" ego_worker ego;
      own_worker.F.set_snapshot F.Snapshot_unavailable;
      (* The other worker is still live. Its inventory cannot establish
         that the connection on the unread worker has gone away. *)
      let before = ledger attached in
      (match Browser_addon_view.read host
          (`Assoc ["lane", `String "live"; "clientId", `String (B.client_id_to_string own.client_id)]) with
       | Tool_result.Failed failure as result ->
         check bool "the exact route is unconfirmed before dispatch" true
           (failure.class_ = Tool_result.Dependency_unavailable
            && failure.effect_disposition = Tool_result.Proven_pre_effect);
         let data = Tool_result.data result in
         let open Yojson.Safe.Util in
         check bool "a partial snapshot cannot retire this client" true
           (member "inventoryComplete" data = `Bool false
            && member "clientId" data = `String (B.client_id_to_string own.client_id)
            && Result.is_error (Browser_addon_wire.selection_error_of_json data))
       | Completed _ | Deferred _ -> fail "a missing observation must not authorize a command");
      let observed = ref None in
      let selection_message problem =
        observed := Some problem;
        "selection unavailable"
      in
      refuses_before_dispatch "the caller receives an unconfirmed connection" attached
        Tool_result.Dependency_unavailable (fun () ->
          Browser_addon_host.issue ~selection_message host
            ~preference:(Browser_selection.Exact (live own)) B.Tabs_list);
      check bool "the caller can distinguish the requested client from a disconnect" true
        (!observed = Some (Browser_addon_host.Unconfirmed_client own.client_id));
      check bool "no command reached either service" true (ledger attached = before);
      unnamed "ego lite is chosen when masc's own browser cannot be read" ego_worker ego;
      reaches "and is reached by its name" ~issue (live ego) B.Backend.Ego)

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
  let first={ego with space=Some {B.id=51;name="First Space"}} in
  let second={ego with client_id=(client 5 B.Ego_lite B.Ego_task_space).client_id;
    space=Some {B.id=52;name="Second Space"}} in
  run_with [one Ego [first];one Ego [second]]
    (fun ~config:_ ~host ~issue ~attached ->
      reaches_instance "first Space reaches exactly its publisher" attached (List.nth attached 0) (live first) B.Tabs_list
        (fun () -> fst (issue (live first)));
      reaches_instance "second Space reaches exactly its publisher" attached (List.nth attached 1) (live second) B.Tabs_list
        (fun () -> fst (issue (live second)));
      check (list string) "all distinct live clients remain visible" (ids [first;second]) (ids (snapshot host).clients);
      check bool "automatic browse never guesses among clients" true
        (Result.is_error (Browser_addon_host.issue host ~preference:Browser_selection.Automatic B.Tabs_list)));
  let conflicting={second with space=first.space} in
  run_with [one Ego [first];one Ego [conflicting]]
    (fun ~config:_ ~host ~issue ~attached:_ ->
      refused "first controller of duplicate native Space is refused" ~because:"multiple browser controllers" ~issue (live first);
      refused "second controller of duplicate native Space is refused" ~because:"multiple browser controllers" ~issue (live conflicting);
      check (list string) "duplicate native controllers are excluded from choices" [] (ids (snapshot host).clients))

let unreadable_live_controller_never_authorizes_ego_input () =
  let first={ego with space=Some {B.id=51;name="First Space"}} in
  let second={ego with client_id=(client 5 B.Ego_lite B.Ego_task_space).client_id;
    space=Some {B.id=52;name="Second Space"}} in
  run_with [one Ego [first];one Ego [second]]
    (fun ~config:_ ~host ~issue:_ ~attached ->
      let first_worker=List.nth attached 0 and second_worker=List.nth attached 1 in
      let goto=B.Page_goto {url="https://fixture.invalid/owned";tab_id=Some 1} in
      let exact client verb ()=Browser_addon_host.issue host ~preference:(Browser_selection.Exact (live client)) verb in
      second_worker.set_snapshot (F.Snapshot_clients [{second with space=first.space}]);
      refuses_before_dispatch "known duplicate Space refuses exact Page navigation" attached Tool_result.Workflow_rejection
        (exact first goto);
      second_worker.set_snapshot F.Snapshot_unavailable;
      refuses_before_dispatch "unreadable sibling cannot authorize exact Ego Page navigation" attached Tool_result.Dependency_unavailable
        (exact first goto);
      refuses_before_dispatch "unreadable sibling cannot authorize exact Ego document read" attached Tool_result.Dependency_unavailable
        (exact first (B.Page_document {tab_id=1}));
      second_worker.set_snapshot (F.Snapshot_clients [second]);
      reaches_instance "a readable sibling admits exact Ego input again" attached first_worker (live first) goto
        (exact first goto);
      reaches_instance "second distinct Space reaches its exact instance" attached second_worker (live second) goto
        (exact second goto))

(* RFC-browser-ego-spaces 4.3: a caller opens an ego Space by name, served
   by one more installation of the ego package that already runs. *)
let opened_client n name={(client n B.Ego_lite B.Ego_task_space) with space=Some {B.id=70+n;name}}
let host_actor=Lane_addon_call_context.Host_actor "backend-routes"

let a_stale_client_requires_fresh_discovery () =
  run_with [one Ego [ego]] (fun ~config ~host ~issue:_ ~attached ->
    let worker = List.hd attached in
    let call tool tool_name fields =
      Browser_addon_tools.handle ~config ~access:Lane_addon_sources.Operator_configuration
        ~principal:host_actor ~reserved:[] ~keeper_name:None ~tool ~tool_name
        ~start_time:(Tool_timing.start ()) (`Assoc fields)
      |> fst
    in
    let rejected expected class_ call =
      let before = ledger attached in
      (match call () with
       | Tool_result.Failed failure as result ->
         let refused = require (Browser_addon_wire.selection_error_of_json (Tool_result.data result)) in
         check bool "the refusal identifies the original target" true (refused = expected);
         let reported = failure.class_, failure.effect_disposition in
         check bool "the browser received no command" true
           (reported = (class_, Tool_result.Proven_pre_effect));
         check bool "the worker and host agree" true
           (Browser_addon_tool.failure_of_reply (Browser_addon_wire.Issue_result (Error refused))
            = Some reported)
       | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "expected a selection refusal");
      check bool "no fallback to another client" true (ledger attached = before)
    in
    (* The same named Space reappears with a new connection. *)
    let replacement = { ego with client_id = (client 3 B.Ego_lite B.Ego_task_space).client_id } in
    worker.set_snapshot (F.Snapshot_clients [replacement]);
    rejected (B.Selected_client_disconnected ego.client_id) Tool_result.Dependency_unavailable
      (fun () -> call Browser_capabilities.Act "BrowserAct"
        ["action", `String "space_status"; "clientId", `String (B.client_id_to_string ego.client_id)]);
    let inventory = call Browser_capabilities.Tabs "BrowserTabs" ["mode", `String "connections"] in
    let open Yojson.Safe.Util in
    let observed = match Tool_result.data inventory |> member "clients" |> to_list with
      | [row] -> require (B.client_id_of_string (row |> member "clientId" |> to_string))
      | _ -> fail "the connection inventory must identify the replacement"
    in
    check bool "discovery does not issue a browser command" true (worker.commands () = []);
    reaches_instance "an explicit fresh route reaches the replacement" attached worker
      (live replacement) B.Tabs_list (fun () ->
        Browser_addon_host.issue host
          ~preference:(Browser_selection.Exact (B.Live_route (Some observed))) B.Tabs_list);
    let live_tabs () = call Browser_capabilities.Tabs "BrowserTabs" ["lane", `String "live"] in
    worker.set_snapshot (F.Snapshot_clients []);
    rejected B.No_live_client Tool_result.Dependency_unavailable live_tabs;
    let other = client 4 B.Ego_lite B.Ego_task_space in
    worker.set_snapshot (F.Snapshot_clients [other; replacement]);
    rejected (B.Ambiguous_clients [replacement.client_id;other.client_id])
      Tool_result.Workflow_rejection live_tabs)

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
  let reading=Lane_addon_browser_service.browser_service_reading ~config ~access:Lane_addon_sources.Operator_configuration in
  List.sort compare (List.map (fun (service:Lane_addon_browser_service.browser_service) -> service.instance_id) reading.services
    @ List.map (fun (unready:Lane_addon_unready.t) -> unready.instance_id) reading.unready)
(* The handle a case holds from before an installation attached no longer
   matches the services, so a connection is asked on one acquired now. *)
let host_now ~config=match Browser_addon_host.connect ~config ~access:Lane_addon_sources.Operator_configuration
      ~principal:host_actor ~reserved:[] with
    | Ok host -> host | Error _ -> fail "the browser services must connect"
let issue_on ~config client=
  Browser_addon_host.issue (host_now ~config) ~preference:(Browser_selection.Exact (live client)) B.Tabs_list
let answers ~config client=match issue_on ~config client with
  | Ok _ -> ()
  | Error result -> fail ("the first connection must still answer: " ^ Tool_result.message result)
(* The installations that serve, and whether one failed. *)
let serving ~config=List.map (fun (service:Lane_addon_browser_service.browser_service) -> service.instance_id)
  (Lane_addon_browser_service.browser_services ~config ~access:Lane_addon_sources.Operator_configuration)
let has_failed ~config id=
  let reading=Lane_addon_browser_service.browser_service_reading ~config ~access:Lane_addon_sources.Operator_configuration in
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
        ignore (require (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~caller:"backend-routes"
          ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Detach
          (`Assoc ["instance_id",`String id]) |> Result.map_error Lane_addon_operation.error_to_string)))
        (installations ~config))
      (fun () -> check ~config ~own ~attached))

(* Follow the same public receipt a Keeper sees, with only the browser
   process replaced by the fixture. *)
let check_space_receipt ~config ?profile ~(expected:B.client_info) ~profile_id ~source ~already_open name =
  let fields = ["action",`String "open_space";"name",`String name]
    @ (match profile with None -> [] | Some id -> ["profile",`String id]) in
  let result,_ = Browser_addon_tools.handle ~config
    ~access:(Lane_addon_sources.Keeper "space-opener") ~principal:host_actor ~reserved:[]
    ~keeper_name:(Some "space-opener") ~tool:Browser_capabilities.Act
    ~tool_name:"BrowserAct" ~start_time:(Tool_timing.start ()) (`Assoc fields) in
  if not (Tool_result.is_success result) then fail (Tool_result.message result);
  let data = Tool_result.data result in
  let open Yojson.Safe.Util in
  check string "the returned connection serves the requested Space"
    (B.client_id_to_string expected.client_id) (member "clientId" data |> to_string);
  check string "the browser that has the Space" (B.browser_name expected.browser) (member "browser" data |> to_string);
  check string "the actual Profile" profile_id (member "profile" data |> to_string);
  check string "how this Profile was selected" source (member "profileSource" data |> to_string);
  check bool "the installation was already there" already_open (member "alreadyOpen" data |> to_bool);
  check bool "a Space does not isolate site data" false (member "spaceIsolatesSiteData" data |> to_bool)

let a_caller_opens_its_own_space () =
  let mine=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Profile 1";client=mine}] [one Ego [ego]] (fun ~config ~own ~attached:_ ->
    check_space_receipt ~config ~profile:"Profile 1" ~expected:mine ~profile_id:"Profile 1"
      ~source:"requested" ~already_open:false "Keeper space";
    check int "one installation was attached for the Space" (List.length own+1) (List.length (installations ~config));
    (* This installation has no default Profile to lend. Leaving it out
       must still recover the one the caller used for this name. *)
    check_space_receipt ~config ~expected:mine ~profile_id:"Profile 1"
      ~source:"existing_space" ~already_open:true "Keeper space";
    (match open_space ~config ~name:"Keeper space" ~profile:"Default" with
     | Error (Browser_addon_host.Space_refused _) -> ()
     | Ok _|Error (Browser_addon_host.Space_unavailable _|Space_failed _) -> fail "a Space is not opened in a second Profile");
    check int "neither call attached another" (List.length own+1) (List.length (installations ~config));
    (* The connection it answered takes commands, on its own installation. *)
    answers ~config mine;
    answers ~config ego)

(* A new name opens in masc's own browser while the operator has it here, and
   otherwise in ego lite. *)
let a_space_opens_in_mascs_own_browser_first () =
  let mine={(opened_client 6 "Keeper space") with browser=B.Masc_browser} in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=mine}] [one Ego [ego];one Masc [own]] (fun ~config ~own:_ ~attached:_ ->
    check_space_receipt ~config ~profile:"Default" ~expected:mine ~profile_id:"Default"
      ~source:"requested" ~already_open:false "Keeper space";
    answers ~config mine;
    answers ~config own;
    answers ~config ego);
  let theirs=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Default";client=theirs}] [one Ego [ego]]
    (fun ~config ~own:_ ~attached:_ ->
      let opened=opened_or_fail (open_space ~config ~name:"Keeper space" ~profile:"Default") in
      check bool "ego lite opens it when masc's own browser is not there" true (opened.client.client_id=theirs.client_id);
      let service=List.find (fun (service:Lane_addon_browser_service.browser_service) -> service.caller_opened)
        (Lane_addon_browser_service.browser_services ~config ~access:Lane_addon_sources.Operator_configuration) in
      check bool "on an installation of its own source" true (service.backend=B.Backend.Ego))

(* masc's own browser has one Profile, so another one is a choice among the
   sign-ins of ego lite, also while masc's own browser goes first. *)
let another_profile_opens_in_ego_beside_mascs_own_browser () =
  let theirs=opened_client 6 "Keeper space" in
  run_opening ~opened:[{F.name="Keeper space";profile="Profile 1";client=theirs}] [one Ego [ego];one Masc [own]]
    (fun ~config ~own:_ ~attached:_ ->
      check_space_receipt ~config ~profile:"Profile 1" ~expected:theirs ~profile_id:"Profile 1"
        ~source:"requested" ~already_open:false "Keeper space";
      let service=List.find (fun (service:Lane_addon_browser_service.browser_service) -> service.caller_opened)
        (Lane_addon_browser_service.browser_services ~config ~access:Lane_addon_sources.Operator_configuration) in
      check bool "on an installation of ego lite" true (service.backend=B.Backend.Ego);
      answers ~config theirs;
      answers ~config own);
  run_opening ~opened:[] [one Masc [own]] (fun ~config ~own:_ ~attached:_ ->
    let before=installations ~config in
    refused_saying "ego lite is not there" "masc's own browser has the one Profile \"Default\""
      (open_space ~config ~name:"Keeper space" ~profile:"Profile 1");
    check (list string) "and nothing was started" before (installations ~config))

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

(* A run of a walk opens a Space under a name that nobody asks for again. Left
   to itself each would keep a worker until the server stops. *)
let a_released_space_leaves_no_installation () =
  let named=[6,"first run";7,"second run"] in
  let opened=List.map (fun (id,name) -> {F.name;profile="Default";client=opened_client id name}) named in
  run_opening ~opened [one Ego [ego]] (fun ~config ~own ~attached:_ ->
    List.iter (fun (_,name) ->
      let space=opened_or_fail (open_space ~config ~name ~profile:"Default") in
      check bool "it has an installation of its own" true (installations ~config<>own);
      Browser_addon_host.release_space ~config space;
      eventually "the installation of a released Space is detached" (fun () -> installations ~config=own)) named;
    answers ~config ego)

(* finish_space leaves the installation serving no connection. A Space that
   ego dropped while nobody used it leaves one that its worker still lists. *)
let a_space_that_is_gone_opens_again_on_a_new_installation (lose:F.attached -> string -> unit) () =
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
      lose source "Keeper space";
      let again,second=opened () in
      check bool "the Space is answered on a connection again" true (again.client.client_id=mine.client_id);
      check bool "by a new installation, attached by this call" true (first<>second && not again.already_open);
      answers ~config ego)

(* The worker of a caller's Space that ended reports it until the name is
   asked for again, and the name is its way back. A take_over that names no
   connection never reaches such a worker, be it the only one that reports, and
   finds the operator's one beside them. *)
let a_reclaim_reaches_the_operators_worker_alone () =
  let names=["First space";"Second space"] in
  run_opening ~opened:(List.mapi (fun at name -> {F.name;profile="Default";client=opened_client (6+at) name}) names)
    [one Ego [ego]] (fun ~config ~own:_ ~attached ->
      let source=only_worker attached in
      let verb=B.Page_act (B.Action.Control B.Action.Take_over) in
      let take_over ()=Browser_addon_host.issue (host_now ~config)
        ~preference:(Browser_selection.Exact (B.Live_route None)) verb in
      List.iter (fun name ->
        ignore (opened_or_fail (open_space ~config ~name ~profile:"Default"));
        source.F.close_space name;
        refuses_before_dispatch "a Space that a caller finished is not taken back without its name" attached
          Tool_result.Workflow_rejection take_over) names;
      source.F.set_snapshot (F.Snapshot_ego_refused {space="Operator space";ids=[36]});
      reaches_instance "the operator's worker is asked beside them" attached source (B.Live_route None) verb take_over)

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
      ignore (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~caller:"backend-routes"
        ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Observe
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

(* A Detach that stops a worker before it answers its start leaves the
   worker's directory to two sides: the start, which then fails, and the
   Detach. Here the start comes to the directory while the Detach has recorded
   that it removes it and has not yet read what it holds. [wait_for] is
   bounded because the start never gets that far while the Detach has the
   directory to itself. It runs on a system thread. *)
let a_detach_and_the_start_it_ends_do_not_clean_together () =
  let declared=opened_client 6 "Slow space" in
  run_opening ~opened:[{F.name="Slow space";profile="Default";client=declared}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      source.F.hold_space "Slow space";
      let detach_removes=Atomic.make false and start_ended=Atomic.make false in
      let wait_for flag=
        let rec wait left=if Atomic.get flag || left=0 then () else (Unix.sleepf 0.001;wait (left-1)) in
        wait 2000 in
      let cleanup_of_the_start ~admission ~directory ~kept_root=
        wait_for detach_removes;
        Browser_addon_socket.cleanup ~admission ~directory ~kept_root in
      let cleanup_of_the_detach=Browser_addon_socket.For_testing.cleanup ~save:(fun file text ->
        let saved=Fs_compat.save_file_atomic_strict file text in
        if not (Atomic.exchange detach_removes true) then wait_for start_ended;
        saved) in
      let operate operation id=Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~caller:"backend-routes"
        ~access:Lane_addon_sources.Operator_configuration ~config ~operation (`Assoc ["instance_id",`String id])
        |> Result.map_error Lane_addon_operation.error_to_string in
      let id=Lane_addon_runtime.For_testing.with_browser_cleanup cleanup_of_the_start (fun () ->
        source.F.declare_space ~name:"Slow space" ~profile:"Default") in
      eventually "the held worker has its process" (fun () ->
        let open Yojson.Safe.Util in
        require (operate Lane_addon_operation.Inspect id) |> member "instances" |> to_list
        |> List.exists (fun instance -> member "resource" instance<>`Null));
      Eio.Fiber.both
        (fun () ->
          Lane_addon_runtime.For_testing.await_run_stopped ~config ~instance_id:id;
          Atomic.set start_ended true)
        (fun () -> match Lane_addon_runtime.For_testing.with_browser_cleanup cleanup_of_the_detach (fun () ->
            operate Lane_addon_operation.Detach id) with
          | Ok (_:Yojson.Safe.t) -> ()
          | Error detail -> fail ("the Detach must confirm its cleanup: " ^ detail));
      check (list string) "nothing of it is left installed" own (installations ~config);
      answers ~config ego)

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
      check_space_receipt ~config ~expected:mine ~profile_id:"Default"
        ~source:"operator_declaration" ~already_open:false "Keeper space";
      let operators=opened_or_fail (open_space_in_declared_profile ~config ~name:"Declared space") in
      check bool "the name the operator declared is answered too, with its Profile" true
        (operators.client.client_id=declared.client_id && operators.already_open && operators.profile=Some "Default");
      (* With Spaces declared in two Profiles there is none to choose for the caller. *)
      let elsewhere=source.F.declare_space ~name:"Other space" ~profile:"Profile 1" in
      eventually "the operator's second installation serves" (fun () -> List.mem elsewhere (serving ~config));
      let before=installations ~config in
      (* The ambiguity concerns a new name. An existing one still has a
         single destination, even when another Profile became available. *)
      check_space_receipt ~config ~expected:mine ~profile_id:"Default"
        ~source:"existing_space" ~already_open:true "Keeper space";
      refused_saying "two Profiles are declared" "\"Default\", \"Profile 1\""
        (open_space_in_declared_profile ~config ~name:"Third space");
      check (list string) "and nothing was started for it" before (installations ~config))

(* RFC-a-keeper-keeps-its-browser-space 3.1. A browser tool call as its
   handler receives it, from a Keeper of that name or from a caller that is
   none. *)
let call_browser ~config ~principal ~tool ~tool_name fields=
  let access,keeper_name=match principal with
    | Lane_addon_call_context.Keeper name -> Lane_addon_sources.Keeper name,Some name
    | Authenticated_agent _|Host_actor _|Operator|Anonymous -> Lane_addon_sources.Operator_configuration,None in
  fst (Browser_addon_tools.handle ~config ~access ~principal ~reserved:[] ~keeper_name ~tool ~tool_name
    ~start_time:(Tool_timing.start ()) (`Assoc fields))
let list_tabs ~config ~principal fields=
  call_browser ~config ~principal ~tool:Browser_capabilities.Tabs ~tool_name:"BrowserTabs" fields
let open_tab ~config ~principal=
  call_browser ~config ~principal ~tool:Browser_capabilities.Act ~tool_name:"BrowserAct"
    ["action",`String "open_tab";"url",`String "https://fixture.invalid/page"]
(* The connection a completed call says it went to, and why that one. *)
let went_to result=
  if not (Tool_result.is_success result) then fail (Tool_result.message result);
  let open Yojson.Safe.Util in
  let selection=Tool_result.data result |> member "browserSelection" in
  member "clientId" selection |> to_string,member "reason" selection |> to_string
let goes_to name (client:B.client_info) reason result=
  check (pair string string) name (B.client_id_to_string client.client_id,reason) (went_to result)
let declare_a_space ~config (source:F.attached)=
  let serves=source.declare_space ~name:"Declared space" ~profile:"Default" in
  eventually "the operator's installation serves" (fun () -> List.mem serves (serving ~config))

(* With two connections there already, a call that names none was refused as
   ambiguous. Each Keeper's goes to the Space of its own name instead. *)
let keepers_that_name_no_browser_work_in_their_own_spaces () =
  let reader=opened_client 7 "reader" and writer=opened_client 8 "writer" in
  run_opening ~opened:[{F.name="Declared space";profile="Default";client=opened_client 6 "Declared space"};
      {F.name="reader";profile="Default";client=reader};
      {F.name="writer";profile="Default";client=writer}] [one Ego [ego]]
    (fun ~config ~own:_ ~attached ->
      let source=only_worker attached in
      declare_a_space ~config source;
      let before=List.length (installations ~config) in
      let as_reader=Lane_addon_call_context.Keeper "reader" and as_writer=Lane_addon_call_context.Keeper "writer" in
      goes_to "the first call opens the Keeper's Space and is answered there" reader "own_space"
        (list_tabs ~config ~principal:as_reader []);
      goes_to "a page can be the first thing another Keeper opens" writer "own_space"
        (open_tab ~config ~principal:as_writer);
      goes_to "a page opens in the Space that is already open" reader "own_space"
        (open_tab ~config ~principal:as_reader);
      goes_to "the active tab is read there" reader "own_space"
        (call_browser ~config ~principal:as_reader ~tool:Browser_capabilities.Read ~tool_name:"BrowserRead" []);
      goes_to "the lane alone names no browser" writer "own_space"
        (list_tabs ~config ~principal:as_writer ["lane",`String "live"]);
      check int "each Keeper has one installation" (before+2) (List.length (installations ~config));
      check bool "the operator's connection received none of it" true (source.commands ()=[]))

(* Until an installation that is coming up settles, nobody can say who controls
   which Space, so a command to any Space of that browser is refused. A call
   waits for it instead, also one that names its connection. The other browser
   is not in doubt, and a call to it does not wait. *)
let a_call_waits_while_another_keepers_space_opens () =
  let writer={(opened_client 8 "writer") with browser=B.Masc_browser} in
  run_opening ~opened:[{F.name="Declared space";profile="Default";client={(opened_client 6 "Declared space") with browser=B.Masc_browser}};
      {F.name="writer";profile="Default";client=writer}] [one Ego [ego];one Masc [own]]
    (fun ~config ~own:_ ~attached ->
      let source=List.nth attached 1 in
      declare_a_space ~config source;
      let before=List.length (installations ~config) in
      let ask_as_reader (client:B.client_info)=list_tabs ~config ~principal:(Lane_addon_call_context.Keeper "reader")
        ["clientId",`String (B.client_id_to_string client.client_id)] in
      source.F.hold_space "writer";
      let opened,(answered,())=Eio.Fiber.pair
        (fun () -> list_tabs ~config ~principal:(Lane_addon_call_context.Keeper "writer") [])
        (fun () ->
          eventually "the other Keeper's worker is coming up" (fun () -> List.length (installations ~config)=before+1);
          goes_to "the other browser answers while the Space is still opening" ego "explicit_browser"
            (Eio.Fiber.first (fun () -> ask_as_reader ego)
              (fun () -> eventually "the other browser's answer" (fun () -> false);assert false));
          Eio.Fiber.pair
            (fun () -> ask_as_reader own)
            (fun () -> Eio_unix.sleep 0.05;source.F.release_space "writer")) in
      goes_to "the call that names its connection reaches it" own "explicit_browser" answered;
      goes_to "and the Space that was opening answers its Keeper" writer "own_space" opened;
      check bool "the command was sent once" true (source.commands ()=[live own,B.Tabs_list]))

(* Who controls a Space is in doubt only for the browser whose installation is
   coming up. A Keeper whose Space is open in the other browser is answered
   there though that installation never answers its start. *)
let an_open_space_does_not_wait_for_the_other_browser () =
  let reader={(opened_client 8 "reader") with browser=B.Masc_browser} in
  let slow=opened_client 9 "Slow space" in
  run_opening ~opened:[{F.name="Declared space";profile="Default";client={(opened_client 6 "Declared space") with browser=B.Masc_browser}};
      {F.name="reader";profile="Default";client=reader};
      {F.name="Slow space";profile="Default";client=slow}] [one Ego [ego];one Masc [own]]
    (fun ~config ~own:_ ~attached ->
      let other=List.nth attached 0 and source=List.nth attached 1 in
      let as_reader=Lane_addon_call_context.Keeper "reader" in
      declare_a_space ~config source;
      goes_to "the Keeper's Space is open" reader "own_space" (list_tabs ~config ~principal:as_reader []);
      other.F.hold_space "Slow space";
      let coming_up=Fun.protect ~finally:(fun () -> other.F.release_space "Slow space") (fun () ->
        let coming_up=other.F.declare_space ~name:"Slow space" ~profile:"Default" in
        let at_once name call=goes_to name reader "own_space" (Eio.Fiber.first call
          (fun () -> eventually name (fun () -> false);assert false)) in
        at_once "its tabs are listed while the other browser's worker is coming up"
          (fun () -> list_tabs ~config ~principal:as_reader []);
        at_once "and a page is read"
          (fun () -> call_browser ~config ~principal:as_reader ~tool:Browser_capabilities.Read ~tool_name:"BrowserRead" []);
        check bool "the other browser's worker was coming up all along" true
          (List.mem coming_up (installations ~config) && not (List.mem coming_up (serving ~config)));
        coming_up) in
      eventually "the other browser's worker serves once it answers" (fun () -> List.mem coming_up (serving ~config)))

(* The Space is what a Keeper gets for naming none. It takes no call that
   names a connection, belongs to no other caller, and one that cannot open
   does not send the Keeper to a browser it did not ask for. *)
let a_keepers_own_space_stands_in_for_nothing_else () =
  let as_reader=Lane_addon_call_context.Keeper "reader" in
  run_opening ~opened:[{F.name="Declared space";profile="Default";client=opened_client 6 "Declared space"};
      {F.name="reader";profile="Default";client=opened_client 7 "reader"}] [one Ego [ego]]
    (fun ~config ~own ~attached ->
      let source=only_worker attached in
      (* The operator's one connection is there, and no Profile is declared. *)
      (match list_tabs ~config ~principal:as_reader [] with
       | Tool_result.Failed (failure:Tool_result.failure_payload) ->
           check bool "a Space that has no Profile to open in is a refusal before any effect" true
             (failure.class_=Tool_result.Workflow_rejection
              && failure.effect_disposition=Tool_result.Proven_pre_effect)
       | Completed _|Deferred _ -> fail "the Keeper's Space cannot open, so its call must be refused");
      check bool "no worker received the command" true (source.commands ()=[]);
      check (list string) "and nothing was started" own (installations ~config);
      declare_a_space ~config source;
      let before=installations ~config in
      goes_to "a call that names a connection goes to it" ego "explicit_browser"
        (list_tabs ~config ~principal:as_reader ["clientId",`String (B.client_id_to_string ego.client_id)]);
      check bool "a caller that is no Keeper is asked to choose" true
        (Tool_result.is_failed (list_tabs ~config ~principal:host_actor []));
      check (list string) "neither opened a Space" before (installations ~config))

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
      check (list string) "the installation started for it is gone" own (installations ~config))

(* A service that advertises no browser command still serves its source:
   it is counted, so the source is not given to another, and a command to it
   is refused before any worker. *)
let () = run "browser backend routes" ["one worker per source",[
  test_case "every source reaches its own worker" `Slow every_source_reaches_its_own_worker;
  test_case "ego lite stands in for masc's own browser" `Slow ego_stands_in_for_mascs_own_browser;
  test_case "a stale client requires fresh discovery" `Slow a_stale_client_requires_fresh_discovery;
  test_case "a user-owned refusal routes its reclaim" `Slow a_user_owned_refusal_routes_its_reclaim;
  test_case "independent Ego Spaces route exact clients and reject duplicate controllers" `Slow independent_ego_spaces_route_exact_clients;
  test_case "unknown live controllers refuse Ego input and reads before dispatch" `Slow unreadable_live_controller_never_authorizes_ego_input];
  "a caller opens an ego Space by name",[
  test_case "a Space opens once, is answered again, and stays in its Profile" `Slow a_caller_opens_its_own_space;
  test_case "a Space opens in masc's own browser first" `Slow a_space_opens_in_mascs_own_browser_first;
  test_case "another Profile opens in ego lite beside masc's own browser" `Slow
    another_profile_opens_in_ego_beside_mascs_own_browser;
  test_case "a Space that does not open leaves no installation" `Slow a_space_that_does_not_open_leaves_nothing;
  test_case "a caller with no Keeper opens nothing" `Slow a_caller_with_no_keeper_opens_nothing;
  test_case "another Keeper that asks for the name shares the Space" `Slow
    another_keeper_that_asks_for_the_name_shares_the_space;
  test_case "two callers at once share one installation" `Slow two_callers_at_once_share_one_installation;
  test_case "two Spaces open at once" `Slow two_spaces_open_at_once;
  test_case "a Space whose worker ends is detached" `Slow a_space_whose_worker_ends_is_detached;
  test_case "a released Space leaves no installation" `Slow a_released_space_leaves_no_installation;
  test_case "a finished Space opens again on a new installation" `Slow
    (a_space_that_is_gone_opens_again_on_a_new_installation (fun (worker:F.attached) -> worker.close_space));
  test_case "a Space that ego dropped unnoticed opens again in one call" `Slow
    (a_space_that_is_gone_opens_again_on_a_new_installation (fun (worker:F.attached) -> worker.drop_space));
  test_case "a reclaim reaches the operator's worker alone, beside finished Spaces" `Slow
    a_reclaim_reaches_the_operators_worker_alone;
  test_case "a second controller of a Space is not kept" `Slow a_second_controller_of_a_space_is_not_kept;
  test_case "a Space whose observation fails is detached" `Slow a_space_whose_observation_fails_is_detached;
  test_case "a lost reply does not end the installation" `Slow a_lost_reply_does_not_end_the_installation;
  test_case "a caller that leaves while its worker starts leaves nothing" `Slow
    a_caller_that_leaves_while_its_worker_starts_leaves_nothing;
  test_case "a Detach and the start it ends do not clean together" `Slow
    a_detach_and_the_start_it_ends_do_not_clean_together;
  test_case "a caller that leaves while the host reads leaves nothing" `Slow
    a_caller_that_leaves_while_the_host_reads_leaves_nothing;
  test_case "an operator's installation is left to the operator" `Slow an_operators_installation_is_left_to_the_operator;
  test_case "a Space opens in the operator's Profile when none is named" `Slow
    a_space_opens_in_the_operators_profile_when_none_is_named;
  test_case "Keepers that name no browser work in their own Spaces" `Slow
    keepers_that_name_no_browser_work_in_their_own_spaces;
  test_case "a call waits while another Keeper's Space opens" `Slow
    a_call_waits_while_another_keepers_space_opens;
  test_case "an open Space does not wait for the other browser" `Slow
    an_open_space_does_not_wait_for_the_other_browser;
  test_case "a Keeper's own Space stands in for nothing else" `Slow
    a_keepers_own_space_stands_in_for_nothing_else;
  test_case "a Space declared by number gets no second controller" `Slow
    a_space_declared_by_number_gets_no_second_controller;
  test_case "a Space that gains a second controller is given up" `Slow a_space_that_gains_a_second_controller_is_given_up;
  test_case "a Space that cannot be confirmed is not kept" `Slow a_space_that_cannot_be_confirmed_is_not_kept]]
