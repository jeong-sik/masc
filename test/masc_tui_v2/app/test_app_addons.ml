open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_addon_mutation

let exercise test =
  Test_app_writes.with_writes @@ fun post ->
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let check request answer expected level =
    let reply, after, cmds = post m request answer in
    Alcotest.(check bool) "result and notice distinguish the operation and its effects" true
      (match reply, after.toast with
       | Msg.Reply_lane_addon_mutation { result; _ }, Some notice ->
           Result.to_option result = expected && notice.level = level
       | _ -> false);
    Alcotest.(check bool) "no repeated write" false
      (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
  in
  test check

let instance = "worker"
let digest = String.make 64 'a'

let workers () =
  exercise @@ fun check ->
  let manifest_path = "addons/component/manifest.toml" and run_id = "job" in
  let binding = `Assoc [ "sources", `List [] ] in
  let attach = Cmd.Post_lane_addon_attach { manifest_path; run_id; binding;
      expected_execution_revision = Some digest; submission_id = None } in
  let entry ?(id = instance) kind fields =
    `Assoc [ "instance_id", `String id; "incarnation", `String id;
             "phase", `Assoc [ "kind", `String kind ];
             "lifecycle", `Assoc (("kind", `String kind) :: fields) ]
    |> Yojson.Safe.Util.to_assoc
  in
  let attached ?(revision = digest) ?(path = manifest_path) ?(run = run_id) value =
    `Assoc (entry "attached" [] @
            [ "manifest_path", `String path; "run_id", `String run; "binding", value;
              "execution_revision", `String revision ])
  in
  check attach (attached binding) (Some (Attached instance)) Model.Toast_success;
  List.iter (fun answer -> check attach answer None Toast_warning)
    [ attached ~revision:(String.make 64 'b') binding; attached ~path:"other" binding;
      attached ~run:"previous" binding; attached (`Assoc []); `Null ];
  let observe = Cmd.Post_lane_addon_observe { instance_id = instance } in
  let observed id pending =
    `Assoc (entry ~id "observing" [] @
            [ "observation_seq", `Int 7; "observation_pending", `Bool pending ])
  in
  List.iter (fun pending ->
      check observe (observed instance pending) (Some (Observation_requested instance)) Toast_info)
    [true; false];
  check observe (observed "other" true) None Toast_warning;
  let retain = Cmd.Post_lane_addon_retain { instance_id = instance } in
  let outcome kind id =
    `Assoc (entry "detached" [ "release",
          `Assoc [ "kind", `String kind; "installation_id", `String "install"; "instance_id", `String id ] ])
  in
  check retain (outcome "native_retained" instance) (Some (Resources_retained instance)) Toast_success;
  check retain (outcome "native_released" instance) (Some (Already_released instance)) Toast_info;
  check retain (outcome "native_retained" "other") None Toast_warning

let detach () =
  let request = Cmd.Post_lane_addon_detach (Nav.Detach_worker instance) in
  let declaration = "declaration", `Assoc [ "outcome", `String "removed"; "path", `String "one.toml" ] in
  let native worker =
    `Assoc [ "kind", `String "native_released"; "installation_id", `String "app"; "instance_id", `String worker ] in
  let container engine =
    `Assoc [ "kind", `String "released"; "engine", `Assoc engine; "container_id", `Null ] in
  let answer ?(incarnation = instance) ?(phase = "detached") ?(state = "detached") release =
    `Assoc [ "instance_id", `String instance; "incarnation", `String incarnation;
             "phase", `Assoc [ "kind", `String phase ];
             "lifecycle", `Assoc [ "kind", `String state; "release", release ]; declaration ] in
  let exercise ~status cases =
    Test_app_writes.with_writes ~status @@ fun post ->
    let m = Model.initial ~auth_session:Rbac.admin_session () in
    List.iter (fun (body, expected) ->
        let reply, _, commands = post m request body in
        (match reply with
         | Msg.Reply_action_ack { result; _ } ->
             Alcotest.(check bool) "only confirmed cleanup acknowledges Detach" expected (Result.is_ok result)
         | _ -> Alcotest.fail "expected a Detach acknowledgement");
        Alcotest.(check bool) "no automatic second POST" false
          (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands)) cases in
  let valid = answer (native instance) in
  exercise ~status:200
    [ valid, true;
      answer (container [ "kind", `String "docker"; "id", `String "docker-id" ]), true;
      answer (container [ "kind", `String "apple_container"; "app_root", `String "/apps" ]), true;
      `Assoc [ "instance_id", `String instance; declaration ], false;
      `Assoc (("ok", `Bool false) :: Yojson.Safe.Util.to_assoc valid), false;
      answer ~incarnation:"other" (native instance), false;
      answer ~phase:"detaching" (native instance), false;
      answer ~state:"failed" (native instance), false;
      answer (native "other"), false;
      answer (container [ "kind", `String "docker" ]), false;
      answer `Null, false ];
  exercise ~status:202 [ valid, false ]

let evidence () =
  exercise @@ fun check ->
  let preserve ?keeper_name ?(broadcast=false) ?request_id () =
    Cmd.Post_lane_addon_evidence
      { instance_id = instance; row_ids = [ "a"; "b" ]; keeper_name; broadcast; request_id }
  in
  let bundle ?(ids = [ "b"; "a" ]) ?(hash = digest) ?(count = 2) extra =
    `Assoc ([ "instance_id", `String instance; "row_ids", `List (List.map (fun id -> `String id) ids);
              "row_count", `Int count;
              "evidence", `Assoc [ "sha256", `String hash; "uri", `String ("lane-evidence:" ^ digest);
                                   "path", `String "/bundle" ] ] @ extra)
  in
  let saved delivery = Some (Evidence_stored { count = 2; delivery }) in
  let local = preserve () in
  check local (bundle []) (saved Preserve_only) Model.Toast_success;
  List.iter (fun answer -> check local answer None Toast_warning)
    [ bundle ~ids:[ "a"; "a" ] []; bundle ~ids:[ "c"; "b" ] []; bundle ~count:1 [];
      bundle ~hash:(String.make 64 'c') []; `Assoc [ "ok", `Bool true ] ];
  let published =
    "keeper_artifact", `Assoc [ "_blob", `Assoc [ "sha256", `String digest;
          "bytes", `Int 12; "mime", `String "application/json"; "preview", `String "" ] ]
  in
  let delivered destination status fields =
    bundle [ published; "delivery", `Assoc ([ "destination", `String destination;
                                              "status", `String status ] @ fields) ]
  in
  let keeper = preserve ~keeper_name:"alpha" () in
  let accepted name disposition =
    delivered "keeper" "accepted" [ "keeper_name", `String name;
       "receipt", `Assoc [ "disposition", `String disposition; "tool_name", `String "masc_keeper_msg";
                            "data", `Assoc [] ] ] in
  check keeper (accepted "alpha" "completed") (saved (Keeper_accepted "alpha")) Toast_info;
  check keeper (accepted "alpha" "deferred") (saved (Keeper_deferred "alpha")) Toast_info;
  List.iter (fun reply -> check keeper reply (saved Delivery_unconfirmed) Toast_warning)
    [ accepted "beta" "completed"; accepted "alpha" "failed"; bundle [];
      delivered "keeper" "accepted" [ "keeper_name", `String "alpha" ] ];
  check keeper (delivered "keeper" "failed" [ "keeper_name", `String "alpha"; "error", `String "offline" ])
    (saved Delivery_failed) Toast_warning;
  let broadcast = preserve ~broadcast:true ~request_id:"attempt" () in
  let sent ?(id="attempt") status extra =
    delivered "broadcast" status (("request_id", `String id) :: extra) in
  let committed ok =
    [ "receipt", `Assoc [ "ok", `Bool ok; "seq", `Int 5; "request_id", `String "workspace-message";
                            "fanout_state", `String "durable_admitted" ] ] in
  check broadcast (sent "committed" (committed true)) (saved Broadcast_committed) Toast_info;
  check broadcast (sent "committed" (committed false)) (saved Delivery_unconfirmed) Toast_warning;
  check broadcast (sent ~id:"previous" "committed" (committed true)) (saved Delivery_unconfirmed) Toast_warning;
  check broadcast (sent "pending_commit" [ "detail", `String "waiting" ])
    (saved Delivery_pending_commit) Toast_warning;
  check broadcast (sent "outcome_unknown" [ "error", `String "lost" ])
    (saved Delivery_outcome_unknown) Toast_warning

let suites =
  [ "addon_mutation_receipts",
    [ Alcotest.test_case "worker attachment, wake and native release" `Quick workers;
      Alcotest.test_case "only terminal release evidence acknowledges Detach" `Quick detach;
      Alcotest.test_case "evidence is independent of Keeper and Broadcast delivery" `Quick evidence ] ]
