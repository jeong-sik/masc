open Alcotest



let child_exit_ok = 0
let child_exit_send_failed = 3

let with_fd path flags f =
  let fd = Unix.openfile path flags 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)
;;

let test_fd_passes_over_socketpair () =
  let path = Filename.temp_file "masc-fdpass-" ".txt" in
  let sentinel = "fd passing sentinel" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
       with_fd path [ Unix.O_CREAT; Unix.O_WRONLY ] (fun fd ->
         ignore (Unix.write_substring fd sentinel 0 (String.length sentinel)));
       let a, b = Unix.socketpair Unix.PF_UNIX Unix.SOCK_STREAM 0 in
       Fun.protect
         ~finally:(fun () -> Unix.close b)
         (fun () ->
            let pid = Unix.fork () in
            match pid with
            | 0 ->
              (* child: hand the descriptor to the parent, then die
                 quietly — never run alcotest's at_exit machinery. *)
              (try
                 Unix.close b;
                 let fd = Unix.openfile path [ Unix.O_RDONLY ] 0 in
                 Shim_fdpass.send_fd a fd;
                 Unix.close fd;
                 Unix.close a;
                 exit child_exit_ok
               with _ -> exit child_exit_send_failed)
            | pid ->
              Unix.close a;
              let received = Shim_fdpass.recv_fd b in
              Fun.protect
                ~finally:(fun () -> Unix.close received)
                (fun () ->
                   let buf = Bytes.create (String.length sentinel) in
                   let n = Unix.read received buf 0 (Bytes.length buf) in
                   check int "received length" (String.length sentinel) n;
                   check string "received content" sentinel (Bytes.sub_string buf 0 n));
              let _, status = Unix.waitpid [] pid in
              check
                int
                "child exit status"
                child_exit_ok
                (match status with
                 | Unix.WEXITED c -> c
                 | Unix.WSIGNALED s -> 128 + s
                 | Unix.WSTOPPED s -> 128 + s)))
;;

(* /proc/self/fd lists this process's open descriptors; Linux only, as this
   suite is. *)
let open_descriptors () = Array.length (Sys.readdir "/proc/self/fd")

(* One message carries one descriptor. A message that carries more is
   refused whole, and every descriptor it delivered is closed, so none stays
   open in the receiver. Python's socket.send_fds attaches [count] copies of
   its stdout in one SCM_RIGHTS block; 9 is more than the receiver's eight
   slots, so the kernel delivers eight and sets MSG_CTRUNC. Both counts
   also fail the length check, so this test does not show the MSG_CTRUNC
   check is needed. That check alone refuses a message of which the kernel
   installed one descriptor of several (RLIMIT_NOFILE leaving one free
   slot); no test here reaches that case. *)
let test_extra_descriptors_are_refused_and_closed () =
  List.iter
    (fun count ->
       let a, b = Unix.socketpair Unix.PF_UNIX Unix.SOCK_STREAM 0 in
       Fun.protect
         ~finally:(fun () -> Unix.close b)
         (fun () ->
            let sender =
              Fun.protect
                ~finally:(fun () -> Unix.close a)
                (fun () ->
                   Unix.create_process
                     "python3"
                     [| "python3"; "-I"; "-B"; "-c";
                        "import socket, sys\n\
                         sock = socket.socket(fileno=0)\n\
                         socket.send_fds(sock, [b'F'], [1] * int(sys.argv[1]))\n";
                        string_of_int count |]
                     a
                     Unix.stdout
                     Unix.stderr)
            in
            check
              bool
              (Printf.sprintf "sender of %d descriptors exited 0" count)
              true
              (snd (Unix.waitpid [] sender) = Unix.WEXITED 0);
            let before = open_descriptors () in
            (match Shim_fdpass.recv_fd b with
             | fd ->
               Unix.close fd;
               failf "a message of %d descriptors was accepted" count
             | exception Failure _ -> ());
            check
              int
              (Printf.sprintf "no descriptor of the %d stays open" count)
              before
              (open_descriptors ())))
    [ 2; 9 ]
;;

let () =
  run
    "shim_fdpass"
    [ ( "scm_rights"
      , [ test_case "fd passes over socketpair" `Quick test_fd_passes_over_socketpair
        ; test_case
            "extra descriptors are refused and closed"
            `Quick
            test_extra_descriptors_are_refused_and_closed
        ]
      ) ]
;;
