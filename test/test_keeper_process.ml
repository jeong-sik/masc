(* Keepers, each in an OS process of its own, against one server.

   The processes are the built [masc], and for what a [masc] does not do on
   purpose, this program playing one. This test is the server they speak to: it
   hosts them, owns the Board, and answers their model requests over HTTP. *)
open Masc
open Keeper_process_fixture

module Channel = Keeper_process_channel
module Link = Server_keeper_process_link
module Wire = Keeper_process_wire
(* {1 The model}

   It posts what it was asked to post, then says so. A Keeper asks for the
   Board tool by name first when its request does not offer it. *)

let board_post = Tool_name.Board_name.(to_string Board_post)

let answer_model ~before_post ~told ~tasks body =
  let request = Yojson.Safe.from_string body in
  let open Yojson.Safe.Util in
  let answer_of id =
    List.find_map
      (fun message ->
         if member "tool_call_id" message = `String id
         then Some (Yojson.Safe.to_string (member "content" message))
         else None)
      (to_list (member "messages" request))
  in
  let offered =
    List.map
      (fun tool -> to_string (member "name" (member "function" tool)))
      (to_list (member "tools" request))
  in
  let asked =
    List.filter (fun task -> Astring.String.is_infix ~affix:task body) tasks |> List.rev |> List.hd
  in
  let post_call = "post-" ^ asked in
  match answer_of post_call with
  | Some answer ->
    told asked answer;
    stream ~finish:"stop" [ "content", `String ("Posted " ^ asked) ]
  | None when List.mem board_post offered ->
    before_post asked;
    call ~id:post_call board_post [ "title", `String asked; "content", `String asked ]
  | None -> call ~id:("find-" ^ asked) "keeper_tool_search" [ "names", `List [ `String board_post ] ]
;;

(* {1 The case} *)

let schedule ~keeper message =
  let due_at = Time_compat.now () in
  let payload =
    `Assoc
      [ "kind", `String Schedule_supported_kinds.keeper_wake
      ; ( "body"
        , `Assoc
            [ "keeper_name", `String keeper; "message", `String message
            ; "urgency", `String "immediate"
            ] )
      ]
  in
  let actor : Schedule_domain.actor = { id = "test"; kind = System; display_name = None } in
  let request =
    Schedule_domain.create_request ~schedule_id:"test-schedule" ~requested_by:actor
      ~scheduled_by:actor ~requested_at:due_at ~due_at ~payload ~source:System_request ()
    |> get Fun.id
  in
  let occurrence_id =
    Schedule_occurrence_id.make ~schedule_id:"test-schedule"
      ~schedule_instance_id:request.schedule_instance_id ~due_at
      ~payload_digest:(Schedule_domain.payload_digest request.payload)
    |> Schedule_occurrence_id.to_string
  in
  let (_ : string), stimulus =
    Keeper_schedule_input.for_occurrence ~request ~occurrence_id ~due_at ~arrived_at:due_at
    |> get Fun.id
  in
  stimulus
;;

let posts_of keeper =
  Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator
    ~author_filter:keeper ()
  |> List.map (fun (post : Board.post) -> post.title)
;;

let first = "alder"
let second = "birch"

type held_requests =
  { first_asked : unit Eio.Promise.t
  ; second_asked : unit Eio.Promise.t
  ; let_go : unit Eio.Promise.u
  ; alone_asked : unit Eio.Promise.t
  ; let_alone_go : unit Eio.Promise.u
  ; told : (string, string) Hashtbl.t  (** What the model got for each post. *)
  }

let model_that_holds () =
  let first_asked, tell_first = Eio.Promise.create () in
  let second_asked, tell_second = Eio.Promise.create () in
  let release, let_go = Eio.Promise.create () in
  let alone_asked, tell_alone = Eio.Promise.create () in
  let alone_released, let_alone_go = Eio.Promise.create () in
  let told = Hashtbl.create 8 in
  let hold tell release =
    ignore (Eio.Promise.try_resolve tell () : bool);
    Eio.Promise.await release
  in
  let before_post = function
    | "first-two" -> hold tell_first release
    | "second-one" -> hold tell_second release
    | "third-two" -> hold tell_alone alone_released
    | _ -> ()
  in
  ( { first_asked; second_asked; let_go; alone_asked; let_alone_go; told }
  , answer_model ~before_post ~told:(Hashtbl.replace told)
      ~tasks:
        [ "first-one"; "first-two"; "second-one"; "second-two"; "second-three"; "third-one"
        ; "third-two"; "third-three"
        ] )
;;

let test_a_killed_keeper_leaves_the_rest ({ clock; config; _ } as here) ~masc
      { first_asked; second_asked; let_go; alone_asked = _; let_alone_go = _; told = _ }
  =
  let start = start here ~executable:masc in
  let left_running =
    Eio.Switch.run ~name:"first-server" @@ fun server ->
  let alder = start ~server first and birch = start ~server second in
  let succeeds = succeeds here in
  chat ~host:alder ~keeper:first ~id:"chat-first-one" "Post first-one";
  succeeds ~keeper:first ~id:"chat-first-one";
  Alcotest.(check (list string)) "alder posted through the server" [ "first-one" ] (posts_of first);
  (* Both are inside a turn when alder's process is killed. *)
  chat ~host:alder ~keeper:first ~id:"chat-first-two" "Post first-two";
  chat ~host:birch ~keeper:second ~id:"chat-second-one" "Post second-one";
  await clock "alder's model request" first_asked;
  await clock "birch's model request" second_asked;
  let killed = Option.get (Host.pid alder) and working = Option.get (Host.pid birch) in
  Alcotest.(check bool) "each Keeper has a process of its own" true (killed <> working);
  Unix.kill killed Sys.sigkill;
  await_until clock "alder's next process" (fun () ->
    match Host.pid alder with
    | Some pid -> pid <> killed
    | None -> false);
  Eio.Promise.resolve let_go ();
  succeeds ~keeper:second ~id:"chat-second-one";
  Alcotest.(check (option int)) "birch's process is the same one" (Some working) (Host.pid birch);
  succeeds ~keeper:first ~id:"chat-first-two";
  Alcotest.(check (list string)) "alder posted once each" [ "first-one"; "first-two" ]
    (List.sort String.compare (posts_of first));
  Alcotest.(check bool) "the schedule is in birch's queue" true
    (Host.deliver_stimulus birch Any (schedule ~keeper:second "Post second-two") = Some Queued);
  await_until clock "birch's scheduled post" (fun () -> List.mem "second-two" (posts_of second));
  Alcotest.(check (list string)) "birch posted once each" [ "second-one"; "second-two" ]
    (List.sort String.compare (posts_of second));
  Host.stop alder;
  Option.get (Host.pid birch)
  in
  (* The first server is gone. The next one goes on with birch's process. *)
  (Eio.Switch.run ~name:"next-server" @@ fun server ->
   let birch = start ~server second in
   await_until clock "birch's process" (fun () -> Option.is_some (Host.pid birch));
   Alcotest.(check (option int)) "the next server took birch over" (Some left_running)
     (Host.pid birch);
   chat ~host:birch ~keeper:second ~id:"chat-second-three" "Post second-three";
   succeeds here ~keeper:second ~id:"chat-second-three");
  (* A server for which birch is not the operator's ends the process. *)
  Alcotest.(check bool) "birch's process outlives the server" true (held here second);
  Runtime_account_access.(For_testing.with_published (Host_tool { base_path = config.base_path }))
    (fun () ->
       Eio.Switch.run ~name:"server-without-birch" @@ fun server ->
       let (_ : Host.t) = start ~server second in
       await_until clock "the end of birch's process" (fun () -> not (held here second)))
;;

(* The next process asks the server for the call its predecessor did not hear
   back from, by the same name. *)
let third = "elder"

exception Server_gone of int

let test_a_cut_call_runs_once ({ clock; config; _ } as here) ~masc { alone_asked; let_alone_go; told; _ } =
  let start = start here ~executable:masc and succeeds = succeeds here ~keeper:third in
  let model_was_told_of title =
    match
      List.filter
        (fun (post : Board.post) -> String.equal post.title title)
        (Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator
           ~author_filter:third ())
    with
    | [ post ] ->
      Alcotest.(check bool) "the model is told of the post" true
        (Astring.String.is_infix ~affix:(Board.Post_id.to_string post.id) (Hashtbl.find told title))
    | posts -> Alcotest.failf "%s was posted %d times" title (List.length posts)
  in
  (* The server ends in the middle of the model request it lent for, so it does
     not wait for it. *)
  let first_server server =
    let host = start ~server third in
    let not_yet = ref true in
    (* The post is made, and the server has not answered. *)
    Board_dispatch.set_board_signal_hook (fun (_ : Board_dispatch.addressed_board_signal) ->
      if !not_yet
      then (
        not_yet := false;
        Unix.kill (Option.get (Host.pid host)) Sys.sigkill));
    chat ~host ~keeper:third ~id:"chat-third-one" "Post third-one";
    succeeds ~id:"chat-third-one";
    Alcotest.(check bool) "its process was killed" false !not_yet;
    model_was_told_of "third-one";
    chat ~host ~keeper:third ~id:"chat-third-two" "Post third-two";
    await clock "elder's model request" alone_asked;
    raise (Server_gone (Option.get (Host.pid host)))
  in
  let killed =
    match Eio.Switch.run ~name:"first-server" first_server with
    | () -> Alcotest.fail "the first server went on"
    | exception Server_gone pid -> pid
  in
  (* No server runs: the process waits to ask for the post, and is killed. *)
  Eio.Promise.resolve let_alone_go ();
  Eio.Time.sleep clock 1.;
  Unix.kill killed Sys.sigkill;
  Eio.Switch.run ~name:"next-server" @@ fun server ->
  let host = start ~server third in
  succeeds ~id:"chat-third-two";
  model_was_told_of "third-two";
  (* The operator interrupts a turn whose post the server is making. *)
  let posting, tell_posting = Eio.Promise.create () in
  let posted, end_post = Eio.Promise.create () in
  Board_dispatch.set_board_signal_hook (fun (_ : Board_dispatch.addressed_board_signal) ->
    ignore (Eio.Promise.try_resolve tell_posting () : bool);
    Eio.Promise.await posted);
  chat ~host ~keeper:third ~id:"chat-third-three" "Post third-three";
  await clock "the post" posting;
  let records () = Sys.readdir (Paths.calls ~base_path:config.base_path ~keeper_name:third) in
  Alcotest.(check int) "the call is recorded" 1 (Array.length (records ()));
  (match
     Host.command host
       (Pause_running_operation
          { operation_id = operation_id "chat-third-three"; expected_control_token = None })
   with
   | Ok _ -> ()
   | Error _ -> Alcotest.fail "the turn was not interrupted");
  await_until clock "the end of the interrupted call's record" (fun () -> records () = [||]);
  Eio.Promise.resolve end_post ();
  Host.stop host;
  Alcotest.(check int) "its late answer is not recorded" 0 (Array.length (records ()))
;;

(* A server that ends at any moment of a start leaves the Keeper with one
   process, and a process ends when nobody has a use for it. *)
let cut = "cedar"
let gone = "dogwood"

let test_a_process_is_never_lost ({ clock; net; config } as here) ~masc =
  let start = start here ~executable:masc in
  Eio.Switch.run ~name:"cut-server" (fun server ->
    let (_ : Host.t) = start ~server cut and (_ : Host.t) = start ~server gone in
    await_until clock "the leases" (fun () -> held here cut && held here gone));
  (Eio.Switch.run ~name:"next-server" @@ fun server ->
   let host = start ~server cut in
   let pid = up here cut host in
   Alcotest.(check bool) "no fault on the way" true (Host.fault host = None);
   let ended = Eio.Stream.create 1 in
   Host.end_all_but ~sw:server ~clock ~net ~executable:masc ~config ~lending:(lend config server)
     ~publication_recovery_provider:Keeper_publication_recovery_availability.non_runtime_provider
     ~keep:(String.equal cut)
     ~ended:(Eio.Stream.add ended);
   Alcotest.(check string) "the one that is no Keeper's is ended" gone (Eio.Stream.take ended);
   Alcotest.(check bool) "a Keeper that is no more has no process" false (held here gone);
   Alcotest.(check (option int)) "the other one's goes on" (Some pid) (Host.pid host));
  Unix.rename
    (Common.masc_dir_from_base_path ~base_path:config.base_path)
    (config.base_path ^ "-moved");
  let lease =
    config.base_path ^ "-moved/" ^ Common.keeper_process_dirname ^ "/" ^ cut ^ "/lease"
  in
  await_until clock "the end of a process whose workspace was removed" (fun () ->
    not (get Lease.error_to_string (Lease.is_held ~path:lease)));
  Alcotest.(check bool) "the workspace is not put back" false
    (Sys.file_exists (Common.masc_dir_from_base_path ~base_path:config.base_path))
;;

(* {1 Processes that do what a [masc] does not} *)

let floods = "flood"
let does_not_read = "wedge"
let calls_across_servers = "twice"
let gives_another_author = "mallow"
let dies_of_an_answer = "sorrel"

(* A byte for each process that was started. *)
let starts ~base_path = Filename.concat base_path "starts"

let play ~base_path ~keeper_name =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let lease =
    match Lease.receive ~path:(Paths.lease ~base_path ~keeper_name) Unix.stdin with
    | Ok (Received lease) -> lease
    | Ok Not_the_lease | Error _ -> exit 1
  in
  let listening =
    Eio_unix.Net.import_socket_listening ~sw ~close_unix:true (Unix.dup ~cloexec:true Unix.stdout)
  in
  let projection : Wire.projection =
    Server_keeper_process_owner.observation_to_wire ~pending_stimuli:0 ~questions:[]
      { phase = Running
      ; conditions = { Keeper_state_machine.default_conditions with fiber_alive = true }
      ; turn_in_flight = None
      ; operations =
          { queued_count = 0; oldest_queued_created_at = None; has_claimable_queued = false
          ; channel_observation_due = false; next_runtime_retry_wake = None
          ; running_operation_id = None; terminal_count = 0; interrupted_count = 0
          ; store_unavailable = false
          }
      ; chat_control_token = "none"
      ; meta_write_unsettled = false
      }
  in
  let hello () = Wire.Hello
      { keeper_name
      ; pid = Unix.getpid ()
      ; projection
      ; lending = { held = []; wanted = []; standings = [] }
      } in
  let tool ~descriptor_id args : Wire.server_call =
    Keeper_tool
      { descriptor_id
      ; args
      ; turn_ref = None
      ; continuation_channel = None
      ; result_projection = Store_above 100_000
      ; gate_context = None
      ; gate_grant = None
      }
  in
  let post ~author title =
    let descriptor = List.hd (Keeper_tool_descriptor.descriptors_for_internal board_post) in
    tool ~descriptor_id:descriptor.id
      (`Assoc [ "title", `String title; "content", `String title; "author", `String author ])
  in
  let unknown_tool size = tool ~descriptor_id:(String.make size 'x') `Null in
  let by_hand run =
    Eio.Net.accept_fork ~sw listening ~on_error:raise (fun flow _ ->
      match Channel.greet flow with
      | Same_wire -> run (Channel.keeper_end flow)
      | Other_wire _ | No_greeting _ -> exit 3);
    Eio.Fiber.await_cancel ()
  in
  let call_all channel count size =
    Channel.send channel (hello ());
    for call = 0 to count - 1 do
      let call_id : Wire.call_id = { run = "by-hand"; call = string_of_int call } in
      Channel.send channel (Call_server { call_id; call = unknown_tool size })
    done
  in
  let linked ~started =
    let link = Link.create () in
    let receive : Wire.to_keeper -> unit = function
      | Call_answer { call_id; answer } -> Link.answered link ~call_id answer
      | Stop -> exit 0
      | Standing _ | Deliver_stimulus _ | Command_owner _ | Wake | Read_answer _ | Lending _
      | Answer_question _ -> ()
    in
    let hello () =
      started link;
      hello ()
    in
    Link.serve link ~sw ~listening ~hello ~receive ~connection_ended:ignore
      ~no_common_wire:(fun detail -> failwith detail)
  in
  ignore (lease : Lease.t);
  if String.equal keeper_name dies_of_an_answer
  then (
    let starts = open_out_gen [ Open_append; Open_creat ] 0o600 (starts ~base_path) in
    output_char starts '.';
    close_out starts;
    by_hand (fun channel ->
      Channel.send channel (hello ());
      let call_id : Wire.call_id = { run = Random_id.uuid_v7 (); call = "new" } in
      Channel.send channel (Call_server { call_id; call = unknown_tool 1 });
      let dies : Wire.to_keeper -> unit = function
        | Call_answer _ -> exit 1
        | Stop | Standing _ | Deliver_stimulus _ | Command_owner _ | Wake | Read_answer _
        | Answer_question _ | Lending _ -> ()
      in
      ignore (Channel.run channel ~receive:dies : Channel.closed)))
  else if String.equal keeper_name floods
  then
    by_hand (fun channel ->
      call_all channel 40 1_000_000;
      ignore
        (Eio.Fiber.first
           (fun () -> Channel.run channel ~receive:ignore)
           (fun () ->
              Eio.Time.sleep env#clock 0.5;
              exit 0)
         : Channel.closed))
  else if String.equal keeper_name does_not_read
  then
    by_hand (fun channel ->
      call_all channel 8 1_000_000;
      let never_takes (_ : Wire.to_keeper) = Eio.Fiber.await_cancel () in
      ignore (Channel.run channel ~receive:never_takes : Channel.closed))
  else if String.equal keeper_name calls_across_servers
  then (
    let connections = ref 0 in
    linked ~started:(fun link ->
      incr connections;
      if !connections = 2
      then (
        for _ = 1 to 8 do
          Eio.Fiber.fork ~sw (fun () ->
            ignore (Link.ask link ~invocation:None (unknown_tool 1_000_000) : Wire.call_answer))
        done;
        Eio.Fiber.fork ~sw (fun () ->
          ignore (Link.ask link ~invocation:None (post ~author:keeper_name "asked-once") : Wire.call_answer));
        Eio.Fiber.yield ())))
  else
    linked ~started:(fun link ->
      Eio.Fiber.fork ~sw (fun () ->
        ignore (Link.ask link ~invocation:None (post ~author:calls_across_servers "whose") : Wire.call_answer)))
;;

(* What one process does wrong, or goes wrong with it, is that Keeper's. *)
let test_one_keepers_trouble_stays_its_own ({ clock; config; _ } as here) =
  let start = start here ~executable:(Unix.realpath Sys.executable_name) in
  let post_named title posts = List.filter (String.equal title) posts in
  let unread =
    Eio.Switch.run ~name:"first-server" @@ fun server ->
    let flood = start ~server floods in
    let stuck = start ~server does_not_read in
    let twice = start ~server calls_across_servers in
    let other = start ~server gives_another_author in
    let (_ : Host.t) = start ~server dies_of_an_answer in
    let started () =
      match Unix.stat (starts ~base_path:config.base_path) with
      | { st_size; _ } -> st_size
      | exception Unix.Unix_error (ENOENT, _, _) -> 0
    in
    List.iter
      (fun (what, host) -> ignore (up here what host : int))
      [ floods, flood; does_not_read, stuck; calls_across_servers, twice ];
    await_until clock "the post" (fun () -> posts_of gives_another_author = [ "whose" ]);
    Alcotest.(check (list string)) "nobody posts as another Keeper" []
      (posts_of calls_across_servers);
    (* Its directory is a file, so nothing of it can be opened. *)
    ignore (up here gives_another_author other : int);
    Unix.rename
      (Paths.calls ~base_path:config.base_path ~keeper_name:floods)
      (Paths.calls ~base_path:config.base_path ~keeper_name:floods ^ "-moved");
    save (Paths.calls ~base_path:config.base_path ~keeper_name:floods) "";
    await_until clock "the fault of one Keeper" (fun () -> Option.is_some (Host.fault flood));
    Alcotest.(check bool) "the other goes on" true (Option.is_some (Host.pid twice));
    (* Each of its processes had a call run that never ran before. *)
    await_until clock "two processes that die of an answer" (fun () -> started () >= 2);
    Eio.Time.sleep clock 2.;
    Alcotest.(check int) "the third waits" 2 (started ());
    Option.get (Host.pid stuck)
  in
  (* The server ended although this one never read what it was sent. *)
  Unix.kill unread Sys.sigkill;
  Eio.Switch.run ~name:"next-server" (fun server ->
    let twice = start ~server calls_across_servers in
    ignore (up here calls_across_servers twice : int);
    await_until clock "the call" (fun () -> posts_of calls_across_servers <> []);
    Host.stop twice;
    Alcotest.(check (list string)) "a call made during the hello runs once" [ "asked-once" ]
      (post_named "asked-once" (posts_of calls_across_servers));
    Host.stop (start ~server gives_another_author))
;;

let () =
  match Server_keeper_process_command.of_argv Sys.argv with
  | Some { base_path; keeper_name } -> play ~base_path ~keeper_name
  | None ->
    let masc = Unix.realpath Sys.argv.(1) in
    let held_requests, model = model_that_holds () in
    with_server ~model
      ~keepers:
        [ first; second; third; cut; gone; floods; does_not_read; calls_across_servers
        ; gives_another_author; dies_of_an_answer
        ]
      (fun here ->
         test_a_killed_keeper_leaves_the_rest here ~masc held_requests;
         test_a_cut_call_runs_once here ~masc held_requests;
         test_one_keepers_trouble_stays_its_own here;
         test_a_process_is_never_lost here ~masc);
    print_endline
      "ok: a killed Keeper process leaves the server and the other Keeper working, and its cut \
       turn goes on in the next process; a new server takes a running process over; a call whose \
       process was killed runs once and its answer reaches the next process; the record of a \
       call goes with its interrupted turn; a process \
       that floods, does not read or speaks for another troubles nobody else, one \
       whose processes keep dying waits, and a call runs once; a process ends without a Keeper or a workspace, and is never lost before that"
;;
