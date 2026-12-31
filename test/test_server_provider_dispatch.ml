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
  let hex value = parsed (S.Digest.of_hex value) in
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

(* The cleanup of old tool results deletes nothing while a name directly below
   [.masc] is unknown to it. *)
let results_are_cleaned_up_beside_the_ledger () =
  Eio_main.run @@ fun _ ->
  let base_path = Filename.temp_dir "provider-dispatch-base-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let root = Filename.concat base_path ".masc" in
  Unix.mkdir root 0o700;
  let (_ : S.id) = ok (S.provision ~root) in
  let (_ : Tool_output.artifact_ref) =
    Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
      ~bytes:"a result no record names" ~mime:"text/plain" in
  let _, deletion = Tool_result_sweep.sweep_ok ~base_path ~scope:Server_tool_blob_scope.scope in
  check int "the unused result is deleted" 1 deletion.Tool_blob_sweep.deleted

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

module Worker = Runtime_generation_dispatch
module Gate = Llm_provider.Generation_dispatch

(* The only substituted boundary is HTTPS. Each worker and the authority open
   separate durable stores and exchange the public claim/settlement JSON. *)
let workers f =
  workspace @@ fun coordinator -> workspace @@ fun left -> workspace @@ fun right ->
  let authority = ok (S.provision ~root:coordinator) and account = account "shared" in
  let capacity _ = Some 1 in
  ok (S.set_delegation ~root:coordinator ~authority ~capacity ~account ~service:service_id ~permitted:true);
  let read json name = Yojson.Safe.Util.(json |> member name |> to_string) in
  let hex s = parsed (S.Digest.of_hex s) in
  let json (r:S.receipt) =
    let phase = match r.state with S.Outstanding -> ["state",`String "outstanding"]
      | Confirmed d -> ["state",`String "confirmed"; "terminal_sha256",`String (S.Digest.to_hex d)] in
    `Assoc (["authority_id",`String (S.id_to_string authority); "call_id",`String (S.id_to_string r.call_id);
             "account",`String (S.Account.to_string r.account); "request_sha256",`String (S.Digest.to_hex r.request_sha256)] @ phase) in
  let post op body =
    check string "pinned authority on every operation" (S.id_to_string authority) (read body "authority_id");
    let call_id = parsed (S.id_of_string (read body "call_id")) in
    match op with
    | Worker.Claim ->
      let binding:S.binding = {call_id;account=parsed (S.Account.of_string (read body "account"));
        request_sha256=hex (read body "request_sha256"); key_sha256=hex (read body "key_sha256")} in
      (match ok (S.claim ~root:coordinator ~authority ~sender:service ~capacity binding) with
       | S.Send_once r -> Ok (201,`Assoc ["disposition",`String "send_once";"receipt",json r])
       | Existing r -> Ok (200,`Assoc ["disposition",`String "existing";"receipt",json r])
       | At_capacity -> Ok (429,`Assoc ["error",`String "at_capacity"]))
    | Worker.Settle ->
      let key = parsed (S.settlement_key_of_string (read body "settlement_key")) in
      let r = ok (S.settle ~root:coordinator ~authority ~sender:service ~call_id ~key
        ~terminal:(hex (read body "terminal_sha256"))) in
      Ok (200,json r)
  in
  let attempt dir ~post =
    let config = parsed (Worker.config ~origin:"https://coordinator.invalid" ~authority_id:(S.id_to_string authority)
      ~token_file:(Filename.concat dir "test-token") ~state_dir:dir ~timeout_s:2.) in
    let gate = Worker.For_testing.bind ~post config ~account in
    Option.get (Gate.prepare (Some gate) ~url:"https://provider.invalid/api/chat"
      ~headers:["content-type","application/json"] ~body_sha256:(digest "{}"))
  in
  let outstanding () = List.length (ok (S.outstanding ~root:coordinator ~authority ~account)) in
  let left_rows () =
    let db = Sqlite3.db_open ~mode:`READONLY (Filename.concat left "generation-dispatch.sqlite3") in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) @@ fun () ->
    let count = Sqlite3.prepare db "SELECT count(*) FROM dispatch_calls" in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize count : Sqlite3.Rc.t)) @@ fun () ->
    check bool "read worker journal" true (Sqlite3.step count = Sqlite3.Rc.ROW);
    Sqlite3.column_int count 0
  in
  f ~left:(attempt left) ~right:(attempt right) ~post ~outstanding ~left_rows

let worker_recovery () = workers @@ fun ~left ~right ~post ~outstanding ~left_rows ->
  let deliveries = ref 0 and settlements = ref 0 in
  let uncertain op body = match op with
    | Worker.Settle -> incr settlements; Error "connection lost before acknowledgement"
    | Claim -> post op body in
  let send attempt = match Gate.claim attempt with
    | Ok () -> incr deliveries; Ok ()
    | Error _ as denied -> denied in
  let first = left ~post:uncertain in
  ignore (ok (send first) : unit);
  check bool "same physical request cannot send twice" true (Result.is_error (send first));
  check bool "second worker cannot use occupied account" true
    (send (right ~post) = Error Gate.At_capacity);
  check int "transport loss / EOF alone did not settle" 1 (outstanding ());
  Gate.terminal (Some first) ~evidence:{|{"done":true,"done_reason":"stop"}|};
  check int "terminal is durable while acknowledgement is unavailable" 1 !settlements;
  check int "lost settlement retains the worker row for recovery" 1 (left_rows ());
  check int "unsettled authority remains full" 1 (outstanding ());
  let replayed = ref 0 in
  let recovered op body = (match op with Worker.Settle -> incr replayed | Claim -> ()); post op body in
  let next = left ~post:recovered in
  ignore (ok (send next) : unit);
  check int "reopened worker delivered only the prior settlement" 1 !replayed;
  Gate.terminal (Some next) ~evidence:{|{"done":true,"done_reason":"stop"}|};
  check int "both terminals confirmed" 0 (outstanding ());
  check int "confirmed terminals leave no worker rows" 0 (left_rows ());
  check int "one physical send per fresh call" 2 !deliveries

let local_guard_after_recovery () =
  Eio_main.run (fun _ -> workers @@ fun ~left ~right:_ ~post ~outstanding ~left_rows ->
    let first = left ~post:(fun op body ->
      match op with Worker.Claim -> post op body | Settle -> Error "lost terminal") in
    ignore (ok (Gate.claim first) : unit);
    Gate.terminal (Some first) ~evidence:{|{"done":true,"done_reason":"stop"}|};
    check int "old settlement awaits recovery" 1 (left_rows ());
    let valid = ref true and claims = ref 0 in
    let next = left ~post:(fun op body ->
      (match op with Worker.Settle -> valid := false | Claim -> incr claims);
      post op body) in
    let allowed () = if !valid then Ok () else Error "retired" in
    let answer = Llm_provider.Http_client.with_post_guard allowed (fun () ->
      Gate.claim next) in
    check bool "permission changed while recovering" true (answer = Error (Gate.Denied "retired"));
    check int "no new claim" 0 !claims;
    check int "old settlement finished" 0 (outstanding ());
    check int "no unused intent" 0 (left_rows ());
    let interrupted = left ~post in
    (match Llm_provider.Http_client.with_post_guard (fun () -> raise Exit)
        (fun () -> Gate.claim interrupted) with
     | exception Exit -> ()
     | Ok () | Error _ -> fail "authority exception swallowed");
    check int "no admission after interrupted observation" 0 (outstanding ());
    check int "interrupted intent removed" 0 (left_rows ());
    let waiting, entered = Eio.Promise.create () in
    let cancelled = left ~post in
    Eio.Fiber.first
      (fun () ->
        let block () = Eio.Promise.resolve entered (); Eio.Fiber.await_cancel () in
        ignore (Llm_provider.Http_client.with_post_guard block (fun () -> Gate.claim cancelled));
        fail "cancelled admission returned")
      (fun () -> Eio.Promise.await waiting);
    check int "no grant after cancellation" 0 (outstanding ());
    check int "cancelled intent removed" 0 (left_rows ()))

let worker_ambiguous_claims () =
  List.iter (fun alter -> workers @@ fun ~left ~right ~post ~outstanding ~left_rows ->
    let altered op body = match post op body with
      | Ok (201,answer) -> alter answer
      | other -> other in
    let attempt = left ~post:altered in
    check bool "lost or mismatched claim cannot dispatch" true (Result.is_error (Gate.claim attempt));
    Gate.terminal (Some attempt) ~evidence:"no upstream call was authorized";
    check bool "reopened sender cannot resend an ambiguous call" true
      (Gate.claim (left ~post) = Error Gate.At_capacity);
    check bool "independent worker sees the same hold" true
      (Gate.claim (right ~post) = Error Gate.At_capacity);
    check int "authority retains the outstanding grant" 1 (outstanding ());
    check int "unsent calls retain no local keys" 0 (left_rows ()))
    [ (fun _ -> Error "lost claim acknowledgement")
    ; (fun answer -> Ok (200,answer))
    ; (fun answer -> Ok (201,`Assoc (("disposition",`String "send_once") :: Yojson.Safe.Util.to_assoc answer)))
    ; (fun answer ->
        let receipt = Yojson.Safe.Util.(answer |> member "receipt" |> to_assoc) in
        Ok (201,`Assoc ["disposition",`String "send_once";
          "receipt",`Assoc (("request_sha256",`String (String.make 64 '0')) :: List.remove_assoc "request_sha256" receipt)]))
    ]

let () =
  match Array.to_list Sys.argv with
  | [_; "--claim-child"; root; authority; call_id; name; request; commitment] ->
      child root authority call_id name request commitment
  | _ -> run "provider dispatch" ["authority",
    [test_case "competing processes and duplicate dispatch" `Quick concurrent_claims;
     test_case "lost responses, delegated settlement and cap shrink" `Quick retirement_and_recovery;
     test_case "missing and replaced ledger" `Quick ledger_identity;
     test_case "old results are cleaned up beside the ledger" `Quick results_are_cleaned_up_beside_the_ledger;
     test_case "same authority stale grant, settlement or delegation" `Quick restore_same_authority;
     test_case "witness failure rolls back the grant" `Quick refused_witness_write];
     "workers", [test_case "recheck after delayed settlement" `Quick local_guard_after_recovery;
                 test_case "two worker roots and terminal recovery" `Quick worker_recovery;
                 test_case "ambiguous or mismatched grant stays occupied" `Quick worker_ambiguous_claims]]
