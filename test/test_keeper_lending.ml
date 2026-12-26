(* The server's side of what it lends, with the processes played here: what one
   of them does or fails to do costs the server and the others a bounded
   amount. The cases between real processes are in
   test_keeper_process_lending.ml. *)
module Admission = Llm_provider.Provider_admission
module Config = Llm_provider.Provider_config
module Lending = Server_keeper_lending
module Record = Server_keeper_lending_record
module Slot_scheduler = Llm_provider.Slot_scheduler
module Wire = Keeper_process_lending_wire

(* Schedulers live as long as this program, so each case has a pool of its own. *)
type pool =
  { resource : Wire.resource
  ; slots : unit -> int * int  (** Held, and requests in line. *)
  }

let pool_of_one name =
  let config =
    Config.make ~kind:Config.OpenAI_compat ~model_id:"model" ~api_key:"key"
      ~base_url:(Printf.sprintf "http://127.0.0.1:9/%s" name)
      ~max_concurrent_requests:1 ()
  in
  (match Admission.allowances_of_configs [ name, config ] with
   | Ok allowances -> Admission.publish allowances
   | Error _ -> Alcotest.fail "one config disagrees with itself");
  let key =
    Llm_provider.Provider_admission_state.key
      ~kind:(Config.string_of_provider_kind config.kind)
      ~base_url:config.base_url
      ~secret:(Llm_provider.Secret.identity config.api_key)
  in
  let slots () =
    let { Slot_scheduler.active; queue_length; _ } =
      Slot_scheduler.snapshot (Option.get (Admission.lend key))
    in
    active, queue_length
  in
  { resource = Provider_permit { pool = Server_keeper_lending_codec.pool_to_wire key }; slots }
;;

type here =
  { base_path : string
  ; lending : Lending.t
  }

let with_server run =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  let base_path = Unix.realpath (Filename.temp_dir "masc-lending" "") in
  Fun.protect
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       run { base_path; lending = Lending.start ~sw ~base_path })
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
;;

let nothing : Wire.declaration = { held = []; wanted = []; standings = [] }

type played =
  { process : Lending.process
  ; heard : Wire.to_keeper Queue.t
  }

(* [on] runs before the message is kept, as a connection could fail. *)
let play ?(on = ignore) ?(declares = nothing) { base_path; lending; _ } keeper_name =
  Server_keeper_process_paths.prepare ~base_path ~keeper_name;
  let process = Lending.process lending ~keeper_name and heard = Queue.create () in
  Lending.connected process ~say:(fun message ->
    on message;
    Queue.add message heard);
  Lending.said_hello process declares;
  { process; heard }
;;

let take_all { heard; _ } =
  let messages = List.of_seq (Queue.to_seq heard) in
  Queue.clear heard;
  messages
;;

(* A loan ends in a fiber of its own. *)
let await what holds =
  let rec wait turns =
    if not (holds ())
    then
      if turns = 0
      then Alcotest.failf "it did not come to this: %s" what
      else (
        Eio.Fiber.yield ();
        wait (turns - 1))
  in
  wait 1000
;;

let ask { process; _ } lease { resource; _ } =
  Lending.receive process (Wanted { lease; resource; patience = In_line Standard })
;;

let give_back { process; _ } lease = Lending.receive process (Given_back { lease })
let is_free { slots; _ } () = slots () = (0, 0)

let messages = Alcotest.testable (Fmt.of_to_string (fun message ->
    Yojson.Safe.to_string (Wire.to_keeper_to_yojson message))) ( = )

let lent lease : Wire.to_keeper = Lent { lease; grant = None }

(* {1 Loans} *)

let test_failing_loan () =
  with_server @@ fun here ->
  let pool = pool_of_one "failing" in
  let fails = ref true in
  let one =
    play here "one" ~on:(function
      | Lent _ when !fails ->
        fails := false;
        failwith "this loan fails"
      | _ -> ())
  in
  let other = play here "other" in
  ignore (take_all one : Wire.to_keeper list);
  ignore (take_all other : Wire.to_keeper list);
  ask one "fails" pool;
  await "its slot is free" (is_free pool);
  await "it is answered" (fun () -> not (Queue.is_empty one.heard));
  (match take_all one with
   | [ Refused { lease = "fails"; refusal = Not_counted _ } ] -> ()
   | _ -> Alcotest.fail "the request that failed was not refused");
  ask other "next" pool;
  Alcotest.(check (list messages)) "the server lends on" [ lent "next" ] (take_all other);
  give_back other "next"
;;

let test_no_record_no_loan () =
  with_server @@ fun here ->
  let pool = pool_of_one "unrecorded" in
  let one = play here "one" in
  ignore (take_all one : Wire.to_keeper list);
  let loans = Server_keeper_process_paths.loans ~base_path:here.base_path ~keeper_name:"one" in
  Unix.rename loans (loans ^ "-away");
  ask one "first" pool;
  (match take_all one with
   | [ Refused { refusal = Not_counted _; _ } ] -> ()
   | _ -> Alcotest.fail "a loan without a record was not refused");
  await "its slot is free" (is_free pool);
  Unix.rename (loans ^ "-away") loans;
  ask one "second" pool;
  Alcotest.(check (list messages)) "the next one is lent" [ lent "second" ] (take_all one);
  give_back one "second"
;;

let test_record () =
  let pool = pool_of_one "recorded" in
  with_server @@ fun ({ base_path; _ } as here) ->
  let record = Record.of_keeper ~base_path ~keeper_name:"one" in
  let leases () = List.map (fun ({ lease; _ } : Wire.held) -> lease) (Record.all record) in
  let one = play here "one" in
  ask one "first" pool;
  ask one "second" pool;
  Alcotest.(check (list string)) "what is lent, and not what waits" [ "first" ] (leases ());
  give_back one "first";
  await "the next one is lent, and what was given back is gone" (fun () ->
    leases () = [ "second" ]);
  (* The server ends while the process has it. *)
  (match
     Eio.Switch.run (fun sw ->
       let next = { here with lending = Lending.start ~sw ~base_path } in
       let other = play next "other" in
       Lending.receive other.process
         (Wanted
            { lease = "third"; patience = In_line Standard
            ; resource = Official_client_seat { provider_id = "unlimited" }
            });
       Eio.Switch.fail sw Exit)
   with
   | () -> ()
   | exception Exit -> ());
  Alcotest.(check int) "a server that ends takes no loan back" 1
    (List.length (Record.all (Record.of_keeper ~base_path ~keeper_name:"other")));
  Lending.ended one.process;
  Alcotest.(check (list string)) "a process that has ended holds nothing" [] (leases ());
  await "its slot is free" (is_free pool)
;;

let test_claimed_loan () =
  with_server @@ fun here ->
  let pool = pool_of_one "claimed" in
  let held : Wire.held list = [ { lease = "never lent"; resource = pool.resource } ] in
  let (_ : played) = play here "one" ~declares:{ nothing with held } in
  Alcotest.(check (pair int int)) "it is not counted" (0, 0) (pool.slots ())
;;

(* {1 Standings} *)

let account name : Wire.scope = Provider_row name

let spent_until name resets_at : Wire.to_server =
  Noted (Quota { scope = account name; note = Spent_until { resets_at; cause = Usage_read } })
;;

let answered name at : Wire.to_server =
  Noted (Quota { scope = account name; note = Succeeded at })
;;

let told = function
  | Wire.Told standings ->
    Some
      (List.filter_map
         (function
           | Wire.Of_account { scope = Provider_row name; quota; _ } ->
             Some
               ( name
               , match quota.entry with
                 | Some (Until { resets_at; _ }) -> Some resets_at
                 | Some (Observed _) | None -> None )
           | _ -> None)
         standings)
  | _ -> None
;;

let told_to played = List.filter_map told (take_all played)
let tellings = Alcotest.(list (list (pair string (option (float 0.)))))

let test_slow_process () =
  with_server @@ fun here ->
  let fast = play here "fast" and slow = play here "slow" in
  let far = 4.0e9 in
  for change = 1 to 1000 do
    Lending.receive fast.process (spent_until "one" (far +. float change))
  done;
  Lending.receive fast.process (spent_until "two" far);
  Alcotest.check tellings "it is told once until it has heard" [ [ "one", Some (far +. 1.) ] ]
    (told_to slow);
  Lending.receive slow.process Heard;
  Alcotest.check tellings "then what holds now, once for each account"
    [ [ "one", Some (far +. 1000.); "two", Some far ] ]
    (told_to slow);
  Lending.receive slow.process Heard;
  Alcotest.check tellings "and nothing is left" [] (told_to slow)
;;

let test_answers_are_not_told () =
  with_server @@ fun here ->
  let one = play here "one" and other = play here "other" in
  for at = 1 to 100 do
    Lending.receive one.process (answered "fine" (float at))
  done;
  Alcotest.(check int) "an account in use is no news" 0
    (List.length (told_to one) + List.length (told_to other))
;;

(* The process told what it saw, and the server had an answer from after it. *)
let test_late_refusal () =
  with_server @@ fun here ->
  let one = play here "one" and other = play here "other" in
  Lending.receive other.process (answered "late" 20.);
  Lending.receive one.process
    (Noted
       (Quota
          { scope = account "late"
          ; note = Spent { cause = Payment_refused; noted_at = 10.; rests_until = 4.0e9 }
          }));
  Alcotest.check tellings "it is put right" [ [ "late", None ] ] (told_to one);
  Alcotest.check tellings "the others hear nothing" [] (told_to other)
;;

let test_attach () =
  with_server @@ fun here ->
  let accounts = List.init 10 (Printf.sprintf "attach-%d") in
  let standings =
    List.map
      (fun name ->
         Server_keeper_lending_codec.standing_to_wire
           (Of_account
              { scope = Runtime_quota_window.scope_of_provider_row ~provider_id:name
              ; quota =
                  { Runtime_quota_window.nothing_held with
                    entry = Some (Until { resets_at = 4.0e9; cause = Usage_read })
                  }
              ; credential = Runtime_credential_refusal.nothing_held
              }))
      accounts
  in
  let said = ref 0 in
  let count = 200 in
  for index = 1 to count do
    let (_ : played) =
      play here (Printf.sprintf "keeper-%d" index)
        ~on:(fun _ -> incr said)
        ~declares:{ nothing with standings }
    in
    ()
  done;
  if !said > 3 * count
  then Alcotest.failf "%d processes that know the same were told %d times" count !said
;;

let () =
  let case what run = Alcotest.test_case what `Quick run in
  Alcotest.run "what the server lends"
    [ ( "loans"
      , [ case "one that fails" test_failing_loan
        ; case "one that cannot be recorded" test_no_record_no_loan
        ; case "the record" test_record
        ; case "one that nobody made" test_claimed_loan
        ] )
    ; ( "standings"
      , [ case "a slow process" test_slow_process
        ; case "answers" test_answers_are_not_told
        ; case "a late refusal" test_late_refusal
        ; case "many processes at once" test_attach
        ] )
    ]
;;
