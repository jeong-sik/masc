open Masc
open Alcotest

let test_routes () =
  let module C = Keeper_continuation_channel in
  let channel user_id thread =
    Some (C.slack ~user_id ~team_id:(Some "T") ~sender_team_id:(Some "T")
      ~channel_id:"C" ~thread_ts:(Some thread) |> Result.get_ok) in
  let a = channel "A" "1" and b = channel "B" "1" and c = channel "A" "2" in
  let allows = Keeper_fork_access.one_destination in
  check bool "private only" true (allows [None; None]);
  check bool "one sender on one thread" true (allows [a; a]);
  List.iter (fun sources -> check bool "ambiguous origin" false (allows sources))
    [[a; b]; [a; c]; [None; a]; [a; None]; [Some (C.unrouted "unknown")]]
;;

module D = Keeper_fork_dialogue

let conversation ?(workspace="team") ?(channel="news") ?(speaker="host")
    ?(message="9") ?(receiver="bot") route =
  D.address ~workspace ~channel ~speaker ~receiver ~message ~route |> Result.get_ok
;;

let slack = D.Slack {root="1";sender_team=Some "team";app=Shared}
let discord = D.Discord {parent=None;binding=Exact}

let test_operation_keys () =
  let a = conversation slack in
  check bool "distinct Slack channels may share a timestamp" false
    (String.equal (D.operation a) (D.operation (conversation ~channel:"other" slack)));
  check bool "a delivery copy shares the event" true
    (String.equal (D.operation a) (D.operation (conversation slack)))
;;

let test_memory () =
  let request a =
    D.make a ~uid:"keeper" ~digest:"d" ~source:(`Assoc ["speaker",`String a.speaker])
    |> Result.get_ok in
  let a = conversation slack in
  let b = conversation ~message:"10" slack in
  let x = request a in
  let address_siblings =
    [ conversation ~speaker:"narrator" slack; conversation ~receiver:"other-bot" slack
    ; conversation (Slack {root="1";sender_team=Some "foreign";app=Shared})
    ; conversation (Slack {root="1";sender_team=Some "team";app=Dedicated}) ] in
  List.iter (fun peer ->
    check bool "one queue for all participants" true (D.same_queue a peer)) address_siblings;
  let separate =
    [ conversation discord; conversation ~channel:"sports" slack; conversation ~workspace:"other" slack
    ; conversation (Slack {root="2";sender_team=Some "team";app=Shared}) ] in
  List.iter (fun peer ->
    check bool "independent room" false (D.same_queue a peer)) separate;
  let answer = "prepared reply" in
  let proof = D.receipt x ~answer ~posted:"11" |> Result.get_ok in
  check bool "one confirmed answer" true (D.verified x ~answer proof);
  check bool "no substituted answer" false (D.verified x ~answer:"changed" proof);
  List.iter (fun peer ->
    let d = request peer in
    check bool "lossless restart" true (D.of_json (D.to_json d) = Ok d);
    check bool "no borrowed receipt" false (D.verified d ~answer proof))
    (b :: address_siblings @ separate)
;;

let test_operation () =
  let module L = Keeper_fork_laws in
  let states = L.[Unseen;Matching;Conflict;Unavailable_record] in
  List.iter (fun turn -> List.iter (fun fork -> List.iter (fun enabled ->
    let expected = match turn,fork with
      | L.Unseen,L.Unseen -> if enabled then L.Start_dialogue else L.Queue_turn
      | L.Matching,L.Unseen -> L.Reuse_turn
      | L.Unseen,L.Matching -> L.Reuse_dialogue
      | _ -> L.Refuse_operation in
    check bool "only one admission, even on a configuration change" true
      (L.route_operation turn fork enabled = expected)) [true;false]) states) states
;;

let test_release () =
  let module L = Keeper_lifecycle_reservation in
  let base_path = Filename.temp_dir "keeper-fork-release" ".base" and keeper_name = "host" in
  let seen = ref [] in
  Fun.protect ~finally:(fun () ->
      L.install_reopen_observer (fun ~base_path:_ -> ());
      Unix.rmdir base_path) (fun () ->
    let token = match L.acquire ~base_path ~keeper_name ~purpose:Keepalive_launch with
      | Ok token -> token
      | Error _ -> fail "unexpected previous owner" in
    let resolved = L.base_path token in
    let available () = Result.is_ok (L.authorize_for_base_path ~base_path:resolved ~keeper_name ()) in
    L.install_reopen_observer (fun ~base_path -> seen := (base_path,available ()) :: !seen);
    check bool "running can be published before release" false (available ());
    check bool "released" true (L.release token = Released);
    check bool "duplicate" true (L.release token = Release_missing);
    check (list (pair string bool)) "one hint after actual release"
      [Keeper_registry_types.Registry_base_path.to_string resolved,true] !seen)
;;

let () =
  run "keeper fork routing"
    [ "routing",
      [ test_case "mixed input provenance" `Quick test_routes
      ; test_case "channel operation keys" `Quick test_operation_keys
      ; test_case "conversation queue and receipts" `Quick test_memory
      ; test_case "unique replay decision" `Quick test_operation
      ; test_case "release after resume" `Quick test_release
      ] ]
;;
