module AQ = Masc.Keeper_approval_queue
module Rules = Keeper_approval_queue_rules_types
module Result_types = Masc.Keeper_approval_queue_result
module Chat = Masc.Keeper_chat_store

let unwrap format = function
  | Ok value -> value
  | Error error -> Alcotest.fail (format error)
;;

let with_workspace run =
  let base_path = Filename.temp_file "native_continuation_projection" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o755;
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
  in
  Fun.protect
    ~finally:(fun () -> AQ.For_testing.reset_runtime_state (); remove base_path)
    (fun () ->
      ignore (AQ.install_persistence ~base_path |> unwrap Result_types.install_error_to_string);
      run base_path)
;;

let asked_by = "native-receipt-owner"

let add_keeper ~base_path name =
  Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String name; "trace_id", `String (name ^ "-trace")])
  |> unwrap Fun.id
  |> Masc.Keeper_meta_store.replace_snapshot (Masc.Workspace.default_config base_path)
  |> unwrap Fun.id
;;

(* [told]: the Keeper whose turn is told of the approval. An operator can give
   its row to another Keeper than the one that asked. *)
let test_a_turn_closes_the_approval_it_did_not_use told () =
  with_workspace @@ fun base_path ->
  List.iter (add_keeper ~base_path) (List.sort_uniq String.compare [ asked_by; told ]);
  let submit () =
    AQ.submit_pending ~origin:Keeper_approval_origin.unavailable ~base_path ~keeper_name:asked_by
      ~tool_name:"external-effect" ~input:(`Assoc ["target", `String "native-receipt"])
      ~call_summary:None ()
    |> unwrap Result_types.storage_error_to_string
  in
  let approval_id = (submit ()).approval_id in
  ignore (AQ.resolve_with_policy ~base_path ~id:approval_id
    ~decision:Rules.Decision.Approve ~source:Rules.Human_operator ()
    |> unwrap AQ.resolve_error_to_string);
  let resolution =
    Masc.Keeper_registry_event_queue.snapshot_result ~base_path asked_by
    |> unwrap Fun.id
    |> Keeper_event_queue.to_list
    |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Hitl_resolved resolution
        when resolution.approval_id = approval_id -> Some resolution
      | _ -> None)
    |> function
    | Some resolution -> resolution
    | None -> Alcotest.fail "approved wake was not delivered"
  in
  let progress () =
    (AQ.approved_resolution_delivery ~base_path ~id:approval_id
     |> unwrap Result_types.grant_error_to_string).progress
  in
  let settle ~keep_unused =
    AQ.ensure_settled_continuation_chat_projection ~base_path ~keeper_name:told ~keep_unused
      ~resolution
    |> unwrap Fun.id
  in
  let settlements () =
    Chat.load_all ~base_dir:base_path ~keeper_name:told
    |> List.filter (fun (message : Chat.chat_message) ->
      match message.approval_lifecycle with
      | Some { approval_id = id; phase = Approval_continuation_recorded | Approval_continuation_failed; _ } ->
        id = approval_id
      | Some _ -> false
      | None -> false)
    |> List.length
  in
  let audited event =
    Keeper_approval.Audit.read_recent ~base_path ()
    |> unwrap Keeper_approval.Audit.read_error_to_string
    |> List.filter (fun row ->
      let open Yojson.Safe.Util in
      member "id" row = `String approval_id
      && member "event" row = `String (Keeper_approval.Audit.event_to_string event))
    |> List.length
  in
  Alcotest.(check bool) "work that goes on keeps the approval" true
    (settle ~keep_unused:true = AQ.Continuation_projection_left_for_next_turn);
  Alcotest.(check bool) "nobody used it yet" true (progress () = Unspent);
  Alcotest.(check int) "nothing says that the turn is past it" 0 (settlements ());
  Alcotest.(check string) "the same call does not ask again" approval_id (submit ()).approval_id;
  Alcotest.(check bool) "the end of the work settles it" true
    (settle ~keep_unused:false = AQ.Continuation_projection_recorded);
  Alcotest.(check bool) "a second settlement changes nothing" true
    (settle ~keep_unused:false = AQ.Continuation_projection_recorded);
  Alcotest.(check int) "one settlement is written" 1 (settlements ());
  Alcotest.(check bool) "the intake sees it" true
    (AQ.continuation_settled_chat_projection_present ~base_path ~keeper_name:told ~approval_id);
  Alcotest.(check bool) "the approval is closed and claims no result" true
    (progress () = Spent None);
  Alcotest.(check int) "the audit says that nobody used it, once" 1 (audited Grant_closed_unused);
  Alcotest.(check int) "and names no call that took it" 0 (audited Grant_consumed);
  Alcotest.(check bool) "the same call asks again" false
    (String.equal approval_id (submit ()).approval_id)
;;

let () =
  Alcotest.run "Continuation receipt"
    [ ( "a call the Keeper makes"
      , [ Alcotest.test_case "the turn of the Keeper that asked closes the unused approval" `Quick
            (test_a_turn_closes_the_approval_it_did_not_use asked_by)
        ; Alcotest.test_case "the turn of a Keeper that was given the row closes it too" `Quick
            (test_a_turn_closes_the_approval_it_did_not_use "native-receipt-other")
        ] )
    ]
;;
