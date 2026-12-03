open Masc_desktop_session

let wait_readable fd = ignore (Unix.select [ fd ] [] [] (-1.0))

(* Another domain pushes; this one waits on the pipe and takes. *)
let across_domains () =
  let count = 10_000 in
  let mailbox = Mailbox.create () in
  let pusher = Domain.spawn (fun () -> for value = 1 to count do Mailbox.push mailbox value done) in
  let rec collect taken =
    if List.length taken >= count then taken
    else begin
      wait_readable (Mailbox.wake_fd mailbox);
      collect (taken @ Mailbox.take_all mailbox)
    end
  in
  let taken = collect [] in
  Domain.join pusher;
  Alcotest.(check (list int)) "every value once, in order" (List.init count (fun index -> index + 1)) taken;
  Mailbox.close mailbox

(* More pushes than the pipe holds bytes: push still returns. *)
let a_full_pipe () =
  let count = 100_000 in
  let mailbox = Mailbox.create () in
  for value = 1 to count do
    Mailbox.push mailbox value
  done;
  Alcotest.(check int) "all kept" count (List.length (Mailbox.take_all mailbox));
  Alcotest.(check (list int)) "nothing after" [] (Mailbox.take_all mailbox);
  Mailbox.close mailbox

let () =
  Alcotest.run "mailbox"
    [
      ( "mailbox",
        [ Alcotest.test_case "across domains" `Quick across_domains; Alcotest.test_case "a full pipe" `Quick a_full_pipe ]
      );
    ]
