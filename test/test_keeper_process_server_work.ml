(* What a Keeper in a process of its own leaves to the server: the shared stores
   its Tools write, and the questions its Tool calls ask a person.

   The process is the built [masc]. This test is its server, the model and the
   person. *)
open Masc
open Keeper_process_fixture
module Registry = Keeper_tool_approval_registry
module Late = Keeper_late_approval
module Mode = Keeper_tool_approval_mode

(* {1 The model}

   It makes the one call that belongs to what it was asked, and ends its turn
   with the call's answer. *)

type work =
  { name : string
  ; tool : string
  ; arguments : (string * Yojson.Safe.t) list
  }

(* Everyone who may read the storage gets the file, so it is asked about. *)
let send name =
  { name
  ; tool = "keeper_artifact_transfer"
  ; arguments =
      [ "action", `String "to_storage"; "storage", `String "nowhere"; "path", `String name
      ; "name", `String name
      ]
  }
;;

let killed_waiting = send "file-one"
let answered_between = send "file-two"
let server_swapped = send "file-three"
let unasked = send "file-four"
let denied = send "file-five"

let task_title = "Water the plants on the roof"

let new_task =
  { name = "task-one"
  ; tool = "keeper_task_create"
  ; arguments =
      [ "title", `String task_title; "description", `String "They are dry since the summer." ]
  }
;;

(* In the order they are asked for: the last one a request names is the one to do. *)
let works = [ new_task; killed_waiting; answered_between; server_swapped; unasked; denied ]

let model told body =
  let request = Yojson.Safe.from_string body in
  let open Yojson.Safe.Util in
  let work =
    List.filter (fun { name; _ } -> Astring.String.is_infix ~affix:name body) works
    |> List.rev |> List.hd
  in
  let call_id = "call-" ^ work.name in
  let offered =
    List.map
      (fun tool -> to_string (member "name" (member "function" tool)))
      (to_list (member "tools" request))
  in
  match
    List.find_opt
      (fun message -> member "tool_call_id" message = `String call_id)
      (to_list (member "messages" request))
  with
  | Some message ->
    Hashtbl.replace told work.name (Yojson.Safe.to_string (member "content" message));
    stream ~finish:"stop" [ "content", `String ("Did " ^ work.name) ]
  | None when List.mem work.tool offered -> call ~id:call_id work.tool work.arguments
  | None ->
    call ~id:("find-" ^ work.name) "keeper_tool_search" [ "names", `List [ `String work.tool ] ]
;;

(* {1 The person} *)

let keeper = "alder"
let base_path { config; _ } = config.Workspace.base_path
let questions here = Registry.pending ~base_path:(base_path here) (Registry.shared ())

type receipt =
  | Applied
  | Remembered
  | Gone

let receipt_to_string = function
  | Applied -> "applied"
  | Remembered -> "remembered"
  | Gone -> "gone"
;;

let receipt = Alcotest.testable (Fmt.of_to_string receipt_to_string) ( = )

(* As the route that takes an answer does. *)
let answer here (question : Registry.pending) decision =
  let base_path = base_path here and { Registry.tool_call_id; approval_id; _ } = question in
  match
    Registry.settle_reviewed ~claim:(fun () -> true) ~base_path (Registry.shared ())
      ~keeper_name:keeper ~tool_call_id ~approval_id decision
  with
  | Settled -> Applied
  | Claim_lost | Question_obsolete -> Gone
  | Reviewer_unauthorized | Review_pending -> Alcotest.fail "nobody was to be checked"
  | No_waiter ->
    (match
       Late.remember_late (Late.shared ()) ~base_path ~keeper_name:keeper ~tool_call_id
         ~approval_id ~actor:"test" decision ()
     with
     | Late.Remembered _ -> Remembered
     | No_matching_ask -> Gone
     | Reviewer_unauthorized | Review_pending -> Alcotest.fail "nobody was to be checked")
;;

let asked ?except here =
  let found = ref None in
  await_until here.clock "a question" (fun () ->
    match questions here with
    | [ question ] when Some question.Registry.approval_id <> except ->
      found := Some question;
      true
    | [] | [ _ ] -> false
    | _ :: _ :: _ -> Alcotest.fail "one call asked twice at once");
  Option.get !found
;;

let kill here host =
  let killed = up here keeper host in
  Unix.kill killed Sys.sigkill
;;

let id work = "chat-" ^ work.name

let request host work = chat ~host ~keeper ~id:(id work) ("Do " ^ work.name)

(* {1 The cases} *)

let refusal = "denied"

let check_ran told work =
  let answer = Hashtbl.find told work.name in
  Alcotest.(check bool) (work.name ^ " ran: " ^ answer) false
    (Astring.String.is_infix ~affix:refusal (String.lowercase_ascii answer))
;;

let finished here told work =
  succeeds here ~keeper ~id:(id work);
  Alcotest.(check int) "no question is left" 0 (List.length (questions here));
  check_ran told work
;;

let test_questions here ~masc told =
  let start = start here ~executable:masc in
  let pid =
    Eio.Switch.run ~name:"first-server" @@ fun server ->
    let host = start ~server keeper in
    request host killed_waiting;
    let first = asked here in
    kill here host;
    let again = asked ~except:first.approval_id here in
    Alcotest.check receipt "the question of the ended process is over" Gone
      (answer here first Approve);
    Alcotest.check receipt "the one its next process asks is answered" Applied
      (answer here again Approve);
    finished here told killed_waiting;
    Alcotest.check receipt "and only once" Gone (answer here again Approve);
    request host answered_between;
    let first = asked here in
    kill here host;
    await_until here.clock "the end of its process" (fun () -> questions here = []);
    Alcotest.check receipt "nobody waits, so the answer is kept" Remembered
      (answer here first Approve);
    finished here told answered_between;
    Alcotest.(check int) "the kept answer was taken" 0 (Late.journal_uncertain (Late.shared ()));
    request host server_swapped;
    ignore (asked here : Registry.pending);
    up here keeper host
  in
  Alcotest.(check int) "without a server nobody shows it" 0 (List.length (questions here));
  Eio.Switch.run ~name:"next-server" @@ fun server ->
  let host = start ~server keeper in
  let waiting = asked here in
  Alcotest.(check int) "the same process waits" pid (up here keeper host);
  Alcotest.check receipt "the next server takes the answer" Applied (answer here waiting Approve);
  finished here told server_swapped;
  let set mode =
    match
      Mode.set (Mode.shared ()) ~base_path:(base_path here) ~actor:"test" ~keeper_name:keeper mode
    with
    | Ok Mode.Applied -> ()
    | Ok (Applied_audit_failed detail) | Error detail -> Alcotest.fail detail
  in
  set Mode.Yolo;
  request host unasked;
  finished here told unasked;
  set Mode.Auto;
  request host denied;
  Alcotest.check receipt "a refusal is an answer too" Applied (answer here (asked here) Deny);
  succeeds here ~keeper ~id:(id denied);
  Alcotest.(check bool) "the model is told of it" true
    (Astring.String.is_infix ~affix:refusal
       (String.lowercase_ascii (Hashtbl.find told denied.name)));
  Host.stop host
;;

let test_shared_stores here ~masc told =
  let heard = ref [] in
  Atomic.set Workspace_hooks.activity_emit_fn
    (fun _ ~actor:_ ?subject:_ ~kind ~payload:_ ~tags:_ () -> heard := kind :: !heard);
  Eio.Switch.run ~name:"server" @@ fun server ->
  let host = start here ~executable:masc ~server keeper in
  request host new_task;
  succeeds here ~keeper ~id:(id new_task);
  check_ran told new_task;
  let made =
    List.filter
      (fun (task : Masc_domain.task) -> String.equal task.title task_title)
      (Workspace.get_tasks_raw here.config)
  in
  Alcotest.(check int) "the Task is stored once" 1 (List.length made);
  Alcotest.(check (list string)) "the server's hooks hear of it" [ "task.created" ]
    (List.filter (String.equal "task.created") !heard);
  Host.stop host
;;

let () =
  let masc = Unix.realpath Sys.argv.(1) in
  let told = Hashtbl.create 8 in
  with_server ~keepers:[ keeper ] ~model:(model told) (fun here ->
    Late.bind_to_journal ~base_path:(base_path here) (Late.shared ());
    Mode.bind ~base_path:(base_path here) (Mode.shared ()) |> get Fun.id;
    test_shared_stores here ~masc told;
    test_questions here ~masc told);
  print_endline
    "ok: a Task made in a Keeper process is stored once and the server's hooks hear of it; a \
     question outlives its process and its server and is answered once; a change of the approval \
     mode reaches a running process"
;;
