(** Which SSH connection a command uses and when one is let go of (RFC
    an-ssh-connection-is-opened-once-and-used-again, §7 step 3): every state
    against everything that can happen in it, and then long random runs
    against a count kept on the side. *)

open Alcotest
module Plan = Masc.Keeper_ssh_connection_plan

let contents = Plan.files ~identity:"key" ~known_hosts:"hosts"
let new_key = Plan.files ~identity:"another key" ~known_hosts:"hosts"
let new_hosts = Plan.files ~identity:"key" ~known_hosts:"other hosts"

(* ── Every state against every event ───────────────────────────────────── *)

type named = { name : string }

let let_go_name = function
  | Plan.Files_changed -> "files changed"
  | Plan.Files_unreadable -> "files unreadable"
  | Plan.Served_long_enough -> "served long enough"
  | Plan.Silent -> "silent"
  | Plan.Session_refused -> "session refused"

(* "open a2; draining b1": a takes new commands and has two users, b waits for
   its last one. *)
let state (plan : named Plan.t) =
  match plan with
  | Plan.Cut -> "cut"
  | Plan.Serving { accepting; draining } ->
    let held word (held : named Plan.held) =
      [ Printf.sprintf "%s %s%d" word held.connection.name held.users ]
    in
    let accepting =
      match accepting with
      | Plan.Nothing -> [ "nothing" ]
      | Plan.Opening it -> held "opening" it
      | Plan.Open it -> held "open" it
    in
    let draining =
      List.map
        (fun (it : named Plan.draining) ->
          Printf.sprintf "draining %s%d" it.leaving.name it.still_used_by)
        draining
    in
    String.concat "; " (accepting @ draining)

let after (step : named Plan.after) =
  String.concat ", "
    (state step.plan
     :: List.map
          (fun (it, why) -> Printf.sprintf "end %s (%s)" it.name (let_go_name why))
          step.finish)

let use = function
  | Plan.Use it -> "use " ^ it.name
  | Plan.Wait it -> "wait for " ^ it.name
  | Plan.Start it -> "start " ^ it.name
  | Plan.Cut_off -> "cut off"

let a = { name = "a" }
let b = { name = "b" }
let c = { name = "c" }

let want plan files next =
  let step, answer = Plan.want plan files ~fresh:(fun () -> next) in
  step.Plan.plan, use answer ^ " -> " ^ after step

let want_again plan it files next =
  match Plan.want_after_opening plan it files ~fresh:(fun () -> next) with
  | None -> "it has ended"
  | Some (step, answer) -> use answer ^ " -> " ^ after step

let opening = fst (want Plan.none contents a)
let without_users = (Plan.leave opening a).plan
let open_busy = Plan.opened opening a
let open_idle = Plan.opened without_users a
let draining = (Plan.release open_busy a Plan.Silent).plan
let draining_and_opening = fst (want draining contents b)
let draining_and_open = Plan.opened draining_and_opening b

(* What each of the events does to [a], the connection this row is about, and
   to the machine's plan. The columns are the same in every row. *)
type row =
  { given : string
  ; plan : named Plan.t
  ; wanted : string  (* a command comes, the files are what they were *)
  ; wanted_with_new_key : string
  ; asked_again : string  (* the command that waited for a asks again *)
  ; asked_again_with_new_hosts : string
  ; joined : string
  ; left : string
  ; opened : string
  ; released : string
  ; unreadable : string
  ; ended : string
  }

(* Nobody can leave a connection without users, or wait for one. *)
let nobody = "nobody does"

let rows =
  [ { given = "nothing"
    ; plan = Plan.none
    ; wanted = "start c -> opening c1"
    ; wanted_with_new_key = "start c -> opening c1"
    ; asked_again = "it has ended"
    ; asked_again_with_new_hosts = "it has ended"
    ; joined = "nothing"
    ; left = "nothing"
    ; opened = "nothing"
    ; released = "nothing"
    ; unreadable = "nothing"
    ; ended = "nothing"
    }
  ; { given = "opening a1"
    ; plan = opening
    ; wanted = "wait for a -> opening a2"
    ; wanted_with_new_key = "wait for a -> opening a2"
    ; asked_again = "wait for a -> opening a1"
    ; asked_again_with_new_hosts = "wait for a -> opening a1"
    ; joined = "opening a2"
    ; left = "opening a0"
    ; opened = "open a1"
    ; released = "opening a1"
    ; unreadable = "opening a1"
    ; ended = "nothing"
    }
  ; { given = "opening a0"
    ; plan = without_users
    ; wanted = "wait for a -> opening a1"
    ; wanted_with_new_key = "wait for a -> opening a1"
    ; asked_again = nobody
    ; asked_again_with_new_hosts = nobody
    ; joined = "opening a1"
    ; left = nobody
    ; opened = "open a0"
    ; released = "opening a0"
    ; unreadable = "opening a0"
    ; ended = "nothing"
    }
  ; { given = "open a1"
    ; plan = open_busy
    ; wanted = "use a -> open a2"
    ; wanted_with_new_key = "start c -> opening c1; draining a1"
    ; asked_again = "use a -> open a1"
    ; asked_again_with_new_hosts = "start c -> opening c1, end a (files changed)"
    ; joined = "open a2"
    ; left = "open a0"
    ; opened = "open a1"
    ; released = "nothing; draining a1"
    ; unreadable = "nothing; draining a1"
    ; ended = "nothing"
    }
  ; { given = "open a0"
    ; plan = open_idle
    ; wanted = "use a -> open a1"
    ; wanted_with_new_key = "start c -> opening c1, end a (files changed)"
    ; asked_again = nobody
    ; asked_again_with_new_hosts = nobody
    ; joined = "open a1"
    ; left = nobody
    ; opened = "open a0"
    ; released = "nothing, end a (served long enough)"
    ; unreadable = "nothing, end a (files unreadable)"
    ; ended = "nothing"
    }
  ; { given = "nothing; draining a1"
    ; plan = draining
    ; wanted = "start c -> opening c1; draining a1"
    ; wanted_with_new_key = "start c -> opening c1; draining a1"
    ; asked_again = "start c -> opening c1, end a (silent)"
    ; asked_again_with_new_hosts = "start c -> opening c1, end a (silent)"
    ; joined = "nothing; draining a2"
    ; left = "nothing, end a (silent)"
    ; opened = "nothing; draining a1"
    ; released = "nothing; draining a1"
    ; unreadable = "nothing; draining a1"
    ; ended = "nothing"
    }
  ; { given = "opening b1; draining a1"
    ; plan = draining_and_opening
    ; wanted = "wait for b -> opening b2; draining a1"
    ; wanted_with_new_key = "wait for b -> opening b2; draining a1"
    ; asked_again = "wait for b -> opening b2, end a (silent)"
    ; asked_again_with_new_hosts = "wait for b -> opening b2, end a (silent)"
    ; joined = "opening b1; draining a2"
    ; left = "opening b1, end a (silent)"
    ; opened = "opening b1; draining a1"
    ; released = "opening b1; draining a1"
    ; unreadable = "opening b1; draining a1"
    ; ended = "opening b1"
    }
  ; { given = "open b1; draining a1"
    ; plan = draining_and_open
    ; wanted = "use b -> open b2; draining a1"
    ; wanted_with_new_key = "start c -> opening c1; draining b1; draining a1"
    ; asked_again = "use b -> open b2, end a (silent)"
    ; asked_again_with_new_hosts = "start c -> opening c1; draining b1, end a (silent)"
    ; joined = "open b1; draining a2"
    ; left = "open b1, end a (silent)"
    ; opened = "open b1; draining a1"
    ; released = "open b1; draining a1"
    ; unreadable = "nothing; draining b1; draining a1"
    ; ended = "open b1"
    }
  ; { given = "cut"
    ; plan = Plan.cut
    ; wanted = "cut off -> cut"
    ; wanted_with_new_key = "cut off -> cut"
    ; asked_again = "it has ended"
    ; asked_again_with_new_hosts = "it has ended"
    ; joined = "cut"
    ; left = "cut"
    ; opened = "cut"
    ; released = "cut"
    ; unreadable = "cut"
    ; ended = "cut"
    }
  ]

let test_row row () =
  let expect event expected actual =
    if not (String.equal expected nobody)
    then check string (Printf.sprintf "%s: %s" row.given event) expected (actual ())
  in
  let plan = row.plan in
  expect "is what the row says" row.given (fun () -> state plan);
  expect "a command comes" row.wanted (fun () -> snd (want plan contents c));
  expect "a command comes with a new key" row.wanted_with_new_key (fun () ->
    snd (want plan new_key c));
  expect "a command that waited for a asks again" row.asked_again (fun () ->
    want_again plan a contents c);
  expect "it asks again with new host keys" row.asked_again_with_new_hosts (fun () ->
    want_again plan a new_hosts c);
  expect "one more user of a" row.joined (fun () -> state (Plan.join plan a));
  expect "a user leaves a" row.left (fun () -> after (Plan.leave plan a));
  expect "a has opened" row.opened (fun () -> state (Plan.opened plan a));
  expect "a is let go of" row.released (fun () ->
    after (Plan.release plan a Plan.Served_long_enough));
  expect "a file cannot be read" row.unreadable (fun () -> after (Plan.files_unreadable plan));
  expect "a is over" row.ended (fun () -> state (Plan.ended plan a))

(* ── Random runs ───────────────────────────────────────────────────────── *)

type phase =
  | Being_opened
  | Taking_commands
  | Set_aside  (* takes no more, and is not told to end yet *)
  | Told_to_end
  | Over

(* A connection as this test counts it, apart from the plan. *)
type counted =
  { number : int
  ; opened_with : int  (* which contents the two files had *)
  ; mutable phase : phase
  ; mutable users : int
  }

(* A command and the connection it holds. *)
type command =
  { mutable on : counted
  ; mutable waits : bool
  }

let version_files version =
  Plan.files ~identity:(Printf.sprintf "key %d" version) ~known_hosts:"hosts"

let random_run seed =
  (* Alcotest prints a line for every check it is given, and the runs make
     160,000. It gets the one that fails. *)
  let check testable what expected actual =
    if not (equal testable expected actual)
    then check testable (Printf.sprintf "run %d: %s" seed what) expected actual
  in
  let random = Random.State.make [| seed |] in
  let plan = ref Plan.none in
  let all = ref [] in
  let commands = ref [] in
  let version = ref 0 in
  let fresh () =
    let it =
      { number = List.length !all; opened_with = !version; phase = Being_opened; users = 0 }
    in
    all := it :: !all;
    it
  in
  let accepting () =
    List.filter (fun it -> it.phase = Being_opened || it.phase = Taking_commands) !all
  in
  (* Set-aside connections nobody uses are exactly the ones the plan ends. *)
  let adopt (step : counted Plan.after) =
    plan := step.plan;
    let due = List.filter (fun it -> it.phase = Set_aside && it.users = 0) !all in
    let told = List.map (fun ((it : counted), _) -> it.number) step.finish in
    check (list int) "ends each unused connection it let go of, once"
      (List.sort compare (List.map (fun it -> it.number) due))
      (List.sort compare told);
    List.iter (fun it -> it.phase <- Told_to_end) due
  in
  let set_aside it = if it.phase = Taking_commands then it.phase <- Set_aside in
  let set_aside_open () = List.iter set_aside (accepting ()) in
  let outdated it = it.opened_with <> !version in
  let hold command answer =
    let on, waits =
      match answer with
      | Plan.Use it ->
        check bool "uses only an open connection" true (it.phase = Taking_commands);
        check bool "opened with what the files hold now" false (outdated it);
        it, false
      | Plan.Wait it | Plan.Start it ->
        check bool "waits only for one being opened" true (it.phase = Being_opened);
        it, true
      | Plan.Cut_off -> fail "nothing was cut"
    in
    on.users <- on.users + 1;
    command.on <- on;
    command.waits <- waits
  in
  let ask before =
    List.iter (fun it -> if it.phase = Taking_commands && outdated it then set_aside it)
      (accepting ());
    before ()
  in
  let come () =
    let command = { on = { number = -1; opened_with = 0; phase = Over; users = 0 }; waits = false } in
    let step, answer = ask (fun () -> Plan.want !plan (version_files !version) ~fresh) in
    hold command answer;
    commands := command :: !commands;
    adopt step
  in
  let ask_again command =
    let it = command.on in
    if it.phase = Over
    then (
      check bool "an ended connection is not opened again for its command" true
        (Option.is_none (Plan.want_after_opening !plan it (version_files !version) ~fresh));
      commands := List.filter (fun other -> other != command) !commands)
    else (
      it.users <- it.users - 1;
      match
        ask (fun () -> Plan.want_after_opening !plan it (version_files !version) ~fresh)
      with
      | None -> fail "a connection that is there was taken for an ended one"
      | Some (step, answer) ->
        hold command answer;
        adopt step)
  in
  let leave command =
    let it = command.on in
    commands := List.filter (fun other -> other != command) !commands;
    if it.phase <> Over then it.users <- it.users - 1;
    adopt (Plan.leave !plan it)
  in
  let pick = function
    | [] -> None
    | some -> Some (List.nth some (Random.State.int random (List.length some)))
  in
  let end_ it =
    plan := Plan.ended !plan it;
    it.phase <- Over
  in
  let step () =
    match Random.State.int random 12 with
    | 0 | 1 | 2 -> come ()
    | 3 | 4 ->
      Option.iter ask_again
        (pick (List.filter (fun it -> it.waits && it.on.phase <> Being_opened) !commands))
    | 5 | 6 -> Option.iter leave (pick !commands)
    | 7 | 8 ->
      Option.iter
        (fun it ->
          it.phase <- Taking_commands;
          plan := Plan.opened !plan it)
        (pick (List.filter (fun it -> it.phase = Being_opened) !all))
    | 9 -> Option.iter end_ (pick (List.filter (fun it -> it.phase <> Over) !all))
    | 10 -> incr version
    | _ ->
      (match Random.State.bool random, pick (List.filter (fun it -> it.phase <> Over) !all) with
       | true, Some it ->
         set_aside it;
         adopt (Plan.release !plan it Plan.Silent)
       | true, None | false, _ ->
         set_aside_open ();
         adopt (Plan.files_unreadable !plan))
  in
  for _ = 1 to 400 do
    step ();
    check bool "one connection at most takes new commands" true (List.length (accepting ()) <= 1)
  done;
  List.iter leave !commands;
  List.iter
    (fun it ->
      if it.phase = Being_opened
      then (
        it.phase <- Taking_commands;
        plan := Plan.opened !plan it))
    !all;
  set_aside_open ();
  adopt (Plan.files_unreadable !plan);
  check bool "no connection is left behind" true
    (List.for_all (fun it -> it.phase = Told_to_end || it.phase = Over) !all)

let test_random_runs () = List.iter random_run (List.init 200 Fun.id)

let () =
  run "keeper ssh connection plan"
    [ ( "every state"
      , List.map (fun row -> test_case row.given `Quick (test_row row)) rows )
    ; "random runs", [ test_case "against a count" `Quick test_random_runs ]
    ]
