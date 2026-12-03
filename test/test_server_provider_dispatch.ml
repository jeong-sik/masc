open Alcotest
module S = Server_provider_dispatch_store

let parsed = function Ok value -> value | Error _ -> fail "invalid fixture input"
let ok = function Ok value -> value | Error _ -> fail "dispatch store refused fixture"
let new_id () = parsed (S.id_of_string (Random_id.uuid_v7 ()))
let account name = parsed (S.Account.of_string name)
let operator = S.Operator (parsed (Authz_types.User_id.of_string "operator"))
let service_id = parsed (Authz_types.Service_id.of_string "sender")
let service = S.Service service_id
let key () = parsed (S.settlement_key_of_string (Random_id.hex ~bytes:32))
let digest = S.Digest.digest_string
let binding account key : S.binding =
  { call_id = new_id (); account; request_sha256 = digest "one physical POST"; key_sha256 = S.key_commitment key }

let workspace f =
  let root = Filename.temp_dir "provider-dispatch-" "" in
  Fun.protect ~finally:(fun () ->
    Array.iter (fun file -> Unix.unlink (Filename.concat root file)) (Sys.readdir root);
    Unix.rmdir root) (fun () -> f root)

let fresh = function S.Send_once r -> r | Existing _ | At_capacity -> fail "expected a fresh send"
let existing = function S.Existing r -> r | Send_once _ | At_capacity -> fail "expected a recorded call"
let saturated = function S.At_capacity -> () | Send_once _ | Existing _ -> fail "expected a full account"
let outstanding (receipt : S.receipt) =
  match receipt.state with S.Outstanding -> () | Confirmed _ -> fail "expected an outstanding call"

let storage_failure = function
  | Error (S.Store_unavailable _) -> ()
  | Ok _ | Error (Wrong_authority | Unknown_account | Not_delegated | Binding_conflict
                | Call_not_found | Invalid_settlement_key | Conflicting_terminal) ->
      fail "expected the authority to refuse access to the store"

(* Each child opens its own SQLite connection after the start signal and exits
   while any accepted provider call is still outstanding. No model is needed. *)
let child root authority call_id name request commitment =
  let hex value = match S.Digest.consistent_of_hex_opt value with
    | Some value -> value | None -> fail "invalid child digest" in
  let authority = parsed (S.id_of_string authority) in
  let binding : S.binding = { call_id = parsed (S.id_of_string call_id); account = account name;
                              request_sha256 = hex request; key_sha256 = hex commitment } in
  output_char stdout 'R';
  flush stdout;
  let byte = Bytes.create 1 in
  if Unix.read Unix.stdin byte 0 1 <> 1 then exit 2;
  let result = S.claim ~root ~authority ~sender:operator ~capacity:(fun _ -> Some 1) binding in
  let outcome = match result with
    | Ok (S.Send_once _) -> "S" | Ok (Existing _) -> "E"
    | Ok At_capacity -> "F" | Error _ -> "!" in
  output_string stdout outcome;
  flush stdout

let race ~root ~authority left right =
  let start_read, start_write = Unix.pipe ~cloexec:true () in
  let results_read, results_write = Unix.pipe ~cloexec:true () in
  let launch (binding : S.binding) =
    let program = Sys.executable_name in
    let argv = [|program; "--claim-child"; root; S.id_to_string authority;
                 S.id_to_string binding.call_id; S.Account.to_string binding.account;
                 S.Digest.to_hex binding.request_sha256; S.Digest.to_hex binding.key_sha256|] in
    Unix.create_process program argv start_read results_write Unix.stderr in
  let one = launch left in
  let two = launch right in
  Unix.close start_read;
  Unix.close results_write;
  let input = Unix.in_channel_of_descr results_read in
  check string "both independent workers reached the barrier" "RR" (really_input_string input 2);
  let out = Unix.out_channel_of_descr start_write in
  output_string out "++";
  close_out out;
  let results = In_channel.input_all input in
  close_in input;
  List.iter (fun pid ->
    check bool "child exits after submitting its claim" true
      (snd (Unix.waitpid [] pid) = Unix.WEXITED 0)) [one; two];
  String.to_seq results |> List.of_seq |> List.sort Char.compare

let concurrent_claims () = workspace @@ fun root ->
  let authority = ok (S.provision ~root) in
  let call a = binding (account a) (key ()) in
  let first = call "one" and second = call "one" in
  let submit binding () = S.claim ~root ~authority ~sender:operator ~capacity:(fun _ -> Some 1) binding in
  check (list char) "independent IDs share one slot" ['F'; 'S'] (race ~root ~authority first second);
  let duplicate = call "two" in
  check (list char) "the same ID has a single sending winner" ['E'; 'S']
    (race ~root ~authority duplicate duplicate);
  check string "restart reopens the same authority" (S.id_to_string authority)
    (S.id_to_string (ok (S.provision ~root)));
  outstanding (ok (S.inspect ~root ~authority ~sender:operator ~call_id:duplicate.call_id));
  saturated (ok (submit (call "two") ()))

let retirement_and_recovery () = workspace @@ fun root ->
  let authority = ok (S.provision ~root) and a = account "shared" and b = account "other" in
  let limit = ref (Some 2) in
  let capacity _ = !limit in
  let permit account permitted =
    ok (S.set_delegation ~root ~authority ~capacity ~account ~service:service_id ~permitted) in
  let claim sender binding = S.claim ~root ~authority ~sender ~capacity binding in
  let k = key () in
  let first = binding a k and second = binding a k and third = binding a k in
  let settle sender (c : S.binding) key terminal =
    S.settle ~root ~authority ~sender ~call_id:c.call_id ~key ~terminal in
  let cancelled = binding a k in
  let exception Cancelled in
  (match S.claim ~root ~authority ~sender:operator ~capacity:(fun _ -> raise Cancelled) cancelled with
   | exception Cancelled -> () | Ok _ | Error _ -> fail "cancelled acquisition returned");
  check bool "cancellation before intent leaves no receipt" true
    (S.inspect ~root ~authority ~sender:operator ~call_id:cancelled.call_id = Error S.Call_not_found);
  check bool "service starts without access" true (claim service first = Error S.Not_delegated);
  permit a true;
  outstanding (fresh (ok (claim service first)));
  outstanding (fresh (ok (claim service second)));
  check bool "delegation is scoped to the named account" true
    (claim service (binding b k) = Error S.Not_delegated);
  ignore (fresh (ok (claim operator (binding b k))) : S.receipt);
  limit := Some 1;
  saturated (ok (claim service third));
  check bool "different input under the same ID conflicts" true
    (claim service { first with request_sha256 = digest "different" } = Error S.Binding_conflict);
  check bool "receipt belongs to its authenticated sender" true
    (S.inspect ~root ~authority ~sender:operator ~call_id:first.call_id = Error S.Call_not_found);
  check bool "another key cannot release the outstanding slot" true
    (settle service first (key ()) (digest "done") = Error S.Invalid_settlement_key);
  permit a false;
  check bool "revocation blocks new grants" true (claim service third = Error S.Not_delegated);
  limit := None;
  outstanding (existing (ok (claim service first)));
  let held () = ok (S.outstanding ~root ~authority ~account:a) in
  check (list string) "operator can recover both calls after quota removal"
    (List.sort String.compare [S.id_to_string first.call_id; S.id_to_string second.call_id])
    (List.map (fun (r : S.held) -> S.id_to_string r.id) (held ()));
  let terminal = digest "provider terminal result for this call" in
  let confirmed (r : S.receipt) = match r.state with
    | S.Confirmed evidence -> check bool "matching terminal evidence" true (S.Digest.equal evidence terminal)
    | Outstanding -> fail "missing confirmed result" in
  confirmed (ok (settle service first k terminal));
  confirmed (ok (settle service first k terminal));
  check bool "conflicting evidence cannot replace the result" true
    (settle service first k (digest "other result") = Error S.Conflicting_terminal);
  confirmed (existing (ok (claim service first)));
  limit := Some 1;
  permit a true;
  saturated (ok (claim service third));
  confirmed (ok (settle service second k terminal));
  check int "settlement releases exactly the recorded calls" 0 (List.length (held ()));
  outstanding (fresh (ok (claim service third)))

let ledger_identity () = workspace @@ fun root ->
  let capacity _ = Some 1 and c = binding (account "account") (key ()) in
  let submit authority = S.claim ~root ~authority ~sender:operator ~capacity c in
  storage_failure (submit (new_id ()));
  check int "claim does not create a missing ledger" 0 (Array.length (Sys.readdir root));
  let authority = ok (S.provision ~root) in
  outstanding (fresh (ok (submit authority)));
  check bool "different authority cannot claim" true (submit (new_id ()) = Error S.Wrong_authority);
  let ledger = Filename.concat root "provider-dispatch.sqlite3" in
  let witness = Filename.concat root "provider-dispatch-witness.sqlite3" in
  Sys.rename ledger (ledger ^ ".saved");
  storage_failure (submit authority);
  storage_failure (S.provision ~root);
  Sys.rename witness (witness ^ ".saved");
  let replacement = ok (S.provision ~root) in
  check bool "explicit replacement gets another identity" false
    (String.equal (S.id_to_string authority) (S.id_to_string replacement));
  check bool "old clients cannot dispatch against replacement" true (submit authority = Error S.Wrong_authority)

let restore_same_authority () = workspace @@ fun root ->
  let authority = ok (S.provision ~root) in
  let ledger = Filename.concat root "provider-dispatch.sqlite3" in
  let witness = Filename.concat root "provider-dispatch-witness.sqlite3" in
  (* All store connections are closed between operations and file snapshots. *)
  let read path = In_channel.with_open_bin path In_channel.input_all in
  let restore path body = Out_channel.with_open_bin path (fun ch -> output_string ch body) in
  let a = account "account" and k = key () and capacity _ = Some 1 in
  let first = binding a k and second = binding a k in
  let claim sender = S.claim ~root ~authority ~sender ~capacity in
  let initial_ledger = read ledger and initial_witness = read witness in
  outstanding (fresh (ok (claim operator first)));
  let held_ledger = read ledger and held_witness = read witness in
  restore ledger initial_ledger;
  storage_failure (claim operator second);
  storage_failure (S.provision ~root);
  storage_failure (S.outstanding ~root ~authority ~account:a);
  restore ledger held_ledger;
  outstanding (existing (ok (claim operator first)));
  saturated (ok (claim operator second));
  restore witness initial_witness;
  storage_failure (claim operator first);
  restore witness held_witness;
  let terminal = digest "ended" in
  ignore (ok (S.settle ~root ~authority ~sender:operator ~call_id:first.call_id ~key:k ~terminal) : S.receipt);
  let settled_ledger = read ledger in
  restore ledger held_ledger;
  storage_failure (claim operator second);
  restore ledger settled_ledger;
  check bool "current restore keeps the committed settlement" true
    ((existing (ok (claim operator first))).state = S.Confirmed terminal);
  let delegate permitted = ok (S.set_delegation ~root ~authority ~capacity ~account:a ~service:service_id ~permitted) in
  delegate true;
  let delegated_ledger = read ledger in
  delegate false;
  let revoked_ledger = read ledger in
  restore ledger delegated_ledger;
  storage_failure (claim service second);
  restore ledger revoked_ledger;
  check bool "current restore keeps the revoked delegation" true
    (claim service second = Error S.Not_delegated);
  outstanding (fresh (ok (claim operator second)))

let refused_witness_write () = workspace @@ fun root ->
  let authority = ok (S.provision ~root) in
  let witness = Filename.concat root "provider-dispatch-witness.sqlite3" in
  let sql statement =
    let db = Sqlite3.db_open ~mode:`NO_CREATE witness in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
      check bool "install or remove the write fault" true (Sqlite3.exec db statement = Sqlite3.Rc.OK))
  in
  let c = binding (account "account") (key ()) in
  let claim () = S.claim ~root ~authority ~sender:operator ~capacity:(fun _ -> Some 1) c in
  sql {|CREATE TRIGGER reject_revision BEFORE UPDATE ON head
        BEGIN SELECT RAISE(ABORT,'injected witness error'); END|};
  storage_failure (claim ());
  sql "DROP TRIGGER reject_revision";
  check bool "failed witness update rolled back the physical grant" true
    (S.inspect ~root ~authority ~sender:operator ~call_id:c.call_id = Error S.Call_not_found);
  outstanding (fresh (ok (claim ())))

let () =
  match Array.to_list Sys.argv with
  | [_; "--claim-child"; root; authority; call_id; name; request; commitment] ->
      child root authority call_id name request commitment
  | _ -> run "provider dispatch" ["authority",
    [test_case "competing processes and duplicate dispatch" `Quick concurrent_claims;
     test_case "lost responses, delegated settlement and cap shrink" `Quick retirement_and_recovery;
     test_case "missing and replaced ledger" `Quick ledger_identity;
     test_case "same authority stale grant, settlement or delegation" `Quick restore_same_authority;
     test_case "witness failure rolls back the grant" `Quick refused_witness_write]]
