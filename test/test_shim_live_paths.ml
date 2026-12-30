(* Which paths below a Keeper's root live processes use, and when the shim has
   to say that it does not know. The table stands in for /proc: users,
   sessions and parents that only root could set up. The last case reads one
   real process. *)
open Alcotest

type process =
  { pid : int
  ; uid : int
  ; parent : int
  ; session : int
  ; links : Shim_live_paths.links
  }

let proc table =
  let find pid = List.find_opt (fun process -> process.pid = pid) table in
  { Shim_live_paths.pids = (fun () -> List.map (fun process -> process.pid) table)
  ; owner = (fun pid -> Option.map (fun process -> process.uid) (find pid))
  ; parent_and_session =
      (fun pid -> Option.map (fun process -> process.parent, process.session) (find pid))
  ; links =
      (fun pid ->
        match find pid with
        | Some process -> process.links
        | None -> Shim_live_paths.Exited)
  }

let root_user = 0
let me = 5001
let other = 5002
let root = "/masc-work/keeper"
let closed = Shim_live_paths.Closed "Permission denied"
let private_root = 0o700
let shared_root = 0o755

(* One connection as sshd leaves it: the side that stays root leads the
   session, the side that dropped to the Keeper stays in it, and the shim
   leads the session sshd started for the command. *)
let init = { pid = 1; uid = root_user; parent = 0; session = 1; links = closed }
let monitor = { pid = 100; uid = root_user; parent = 1; session = 100; links = closed }
let sshd = { pid = 101; uid = me; parent = 100; session = 100; links = closed }
let shim = { pid = 102; uid = me; parent = 101; session = 102; links = closed }
let connection = [ init; monitor; sshd; shim ]
let self = shim.pid

let below ?(root_mode = private_root) table =
  Shim_live_paths.below ~proc:(proc table) ~me ~self ~root ~root_mode

let answer = result (list string) string

let test_paths_of_readable_processes () =
  let worker =
    { pid = 200
    ; uid = me
    ; parent = 102
    ; session = 200
    ; links =
        Links
          [ root ^ "/w/src"
          ; "/usr/bin/git"
          ; root ^ "/w/log"
          ; root ^ "/w/src"
          ; "socket:[7]"
          ; root
          ; root ^ "-2/x"
          ]
    }
  in
  check answer "only what is below the root, once each"
    (Ok [ root ^ "/w/log"; root ^ "/w/src" ])
    (below (worker :: connection));
  check answer "nothing in use" (Ok []) (below connection)

let test_the_connection_itself_is_no_obstacle () =
  let second_sshd = { sshd with pid = 301; parent = 300; session = 300 } in
  let second =
    [ { monitor with pid = 300; session = 300 }
    ; second_sshd
    ; { shim with pid = 302; parent = second_sshd.pid; session = 302 }
    ]
  in
  check answer "another request's sshd and shim are passed over" (Ok [])
    (below (connection @ second))

(* Every process here may be inside the root, so no path can be trusted to be
   free. *)
let test_a_closed_process_is_an_answer_of_its_own () =
  let refused label process =
    match below (process :: connection) with
    | Error reason ->
      check bool (label ^ ": the process is named") true
        (String.starts_with ~prefix:(Printf.sprintf "process %d: " process.pid) reason)
    | Ok _ -> failf "%s was passed over" label
  in
  let command = { pid = 400; uid = me; parent = 102; session = 400; links = closed } in
  refused "a command that turned inspection off" command;
  refused "one the shim's payload started" { command with parent = 399 };
  refused "an orphan of such a command" { command with parent = init.pid };
  refused "one whose session's leader exited" { command with session = 398 };
  refused "one led from another PID namespace" { command with parent = 0; session = 0 }

let test_other_users_matter_only_in_a_shared_root () =
  let stranger = { pid = 500; uid = other; parent = 1; session = 500; links = closed } in
  check answer "a private root keeps them out" (Ok []) (below (stranger :: connection));
  match below ~root_mode:shared_root (stranger :: connection) with
  | Ok _ -> fail "a shared root lets another user's process in"
  | Error _ -> ()

let test_a_process_that_exits_meanwhile_is_passed_over () =
  let leaving = { pid = 600; uid = me; parent = 102; session = 600; links = Exited } in
  check answer "gone before its links were read" (Ok []) (below (leaving :: connection));
  (* Its links were refused, and it was gone when its user was asked again. *)
  let reaped = { leaving with links = closed } in
  let table = proc (reaped :: connection) in
  let asked = ref 0 in
  let owner pid =
    if pid <> reaped.pid then table.owner pid
    else (
      incr asked;
      if !asked = 1 then Some me else None)
  in
  check answer "gone after its links were refused" (Ok [])
    (Shim_live_paths.below
       ~proc:{ table with owner; parent_and_session = (fun pid ->
                 if pid = reaped.pid then None else table.parent_and_session pid) }
       ~me ~self ~root ~root_mode:private_root)

let test_a_real_process () =
  if not (Sys.file_exists "/proc/self/stat") then skip ();
  let dir = Unix.realpath (Filename.temp_dir "shim-live-paths" "") in
  let file = Filename.concat dir "open file" in
  Out_channel.with_open_bin file ignore;
  let null = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
  let input = Unix.openfile file [ Unix.O_RDONLY ] 0 in
  let ready_r, ready_w = Unix.pipe ~cloexec:true () in
  let script = Printf.sprintf "cd %s && echo && exec sleep 60" (Filename.quote dir) in
  let pid =
    Unix.create_process "/bin/sh" [| "/bin/sh"; "-c"; script |] input ready_w null
  in
  Fun.protect
    ~finally:(fun () ->
      Unix.kill pid Sys.sigkill;
      ignore (Unix.waitpid [] pid);
      List.iter Unix.close [ null; input; ready_r; ready_w ];
      Sys.remove file;
      Unix.rmdir dir)
    (fun () ->
      ignore (Unix.read ready_r (Bytes.create 1) 0 1);
      check (option int) "its user" (Some (Unix.geteuid ())) (Shim_live_paths.linux.owner pid);
      check (option int) "its parent" (Some (Unix.getpid ()))
        (Option.map fst (Shim_live_paths.linux.parent_and_session pid));
      check bool "it is listed" true (List.mem pid (Shim_live_paths.linux.pids ()));
      match Shim_live_paths.linux.links pid with
      | Links links ->
        check bool "its directory" true (List.mem dir links);
        check bool "its open file" true (List.mem file links)
      | Closed reason -> fail reason
      | Exited -> fail "the process is gone")

let () =
  run "shim live paths"
    [ ( "live paths",
        [ test_case "paths of readable processes" `Quick test_paths_of_readable_processes
        ; test_case "the connection itself is no obstacle" `Quick
            test_the_connection_itself_is_no_obstacle
        ; test_case "a closed process is an answer of its own" `Quick
            test_a_closed_process_is_an_answer_of_its_own
        ; test_case "other users matter only in a shared root" `Quick
            test_other_users_matter_only_in_a_shared_root
        ; test_case "a process that exits meanwhile is passed over" `Quick
            test_a_process_that_exits_meanwhile_is_passed_over
        ; test_case "a real process" `Quick test_a_real_process
        ] )
    ]
