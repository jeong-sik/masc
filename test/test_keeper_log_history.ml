(* A trace page is read between two inventories of its files. An append made
   meanwhile leaves the page valid. An edit, a cut or a rotation does not. *)
open Alcotest
module H = Keeper_log_history

let current_filename = "trace.jsonl"

let with_trace f =
  let dir = Filename.temp_dir "keeper-log-history-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    let path = Filename.concat dir current_filename in
    Out_channel.with_open_bin path (fun oc -> output_string oc "1\n2\n3\n");
    f ~dir ~path)

(* A write gives a file its new times before its new length. The writer stops
   between the two, holding the append mutex, until the reader is about to
   wait for that mutex or has given up. [f] starts it. *)
let with_append path f =
  let times_changed = Semaphore.Binary.make false in
  let finish = Semaphore.Binary.make false in
  let append () =
    Storage_lock_path.(Append.with_canonical (canonical path)) (fun () ->
      let before = Unix.stat path in
      Unix.utimes path before.st_atime (before.st_mtime +. 1.);
      Semaphore.Binary.release times_changed;
      Semaphore.Binary.acquire finish;
      Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 path (fun oc ->
        output_string oc "4\n"))
  in
  let writer = ref None in
  let start () =
    writer := Some (Thread.create append ());
    Semaphore.Binary.acquire times_changed
  in
  let release () = if Option.is_some !writer then Semaphore.Binary.release finish in
  Fun.protect ~finally:(fun () -> release (); Option.iter Thread.join !writer) (fun () ->
    Fs_compat.Lstat_between_appends_for_testing.with_before_lock (fun _ -> release ())
      (fun () -> f start))

let snapshot_while ~dir change =
  H.with_snapshot ~current_filename ~dir (fun files -> change (); Ok (List.length files))

let test_append_during_read () =
  with_trace (fun ~dir ~path ->
    with_append path (fun start ->
      check (result int string) "the read stands" (Ok 1) (snapshot_while ~dir start)))

let page ?cursor path =
  H.read_page ~current_path:path ~trace_id:"trace" ~turn_id:None ~limit:1 ~max_lines:1 ?cursor ()

let texts = function
  | Ok (tail : H.tail) -> List.map (fun (line : H.line) -> line.H.text) tail.H.lines
  | Error H.Invalid_cursor -> fail "invalid cursor"
  | Error H.Source_changed -> fail "an append was taken for a changed trace"
  | Error (H.Read_error detail) -> fail detail

let after_the_newest_page path =
  let first = page path in
  check (list string) "the newest row" [ "3" ] (texts first);
  match first with
  | Ok { H.older = Some cursor; _ } -> cursor
  | Ok { H.older = None; _ } | Error _ -> fail "an older page exists"

let test_append_before_an_older_page () =
  with_trace (fun ~dir:_ ~path ->
    let cursor = after_the_newest_page path in
    with_append path (fun start ->
      start ();
      check (list string) "the row before it" [ "2" ] (texts (page ~cursor path))))

let test_change_during_read change () =
  with_trace (fun ~dir ~path ->
    match snapshot_while ~dir (fun () -> change path) with
    | Error _ -> ()
    | Ok _ -> fail "a changed trace was read as if rows had been appended")

let rewrite_same_length path =
  let before = Unix.stat path in
  Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun oc ->
    output_string oc "9\n");
  Unix.utimes path before.st_atime (before.st_mtime +. 1.)

let cut_short path = Unix.truncate path 0

let add_rows path =
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 path (fun oc ->
    output_string oc "7\n8\n9\n")

let refuses_an_older_page path =
  let cursor = after_the_newest_page path in
  fun () ->
    match page ~cursor path with
    | Error H.Source_changed -> ()
    | Ok _ -> fail "a changed trace was read as if rows had been appended"
    | Error H.Invalid_cursor -> fail "invalid cursor"
    | Error (H.Read_error detail) -> fail detail

let test_edit_before_an_older_page () =
  with_trace (fun ~dir:_ ~path ->
    let refused = refuses_an_older_page path in
    rewrite_same_length path;
    refused ())

(* The cut trace outgrows its old length by the time it could be looked at
   again. The row the cursor stands on is still there, so only the shorter
   length shows the cut. *)
let test_cut_before_an_older_page () =
  with_trace (fun ~dir:_ ~path ->
    let refused = refuses_an_older_page path in
    Unix.truncate path 4;
    Fs_compat.Lstat_between_appends_for_testing.with_before_lock (fun _ -> add_rows path) refused)

let rotate path =
  Unix.rename path (path ^ ".1");
  Out_channel.with_open_bin path (fun oc -> output_string oc "4\n")

let () =
  run "keeper_log_history"
    [ ( "changes during a read"
      , [ test_case "an append" `Quick test_append_during_read
        ; test_case "an append before an older page" `Quick test_append_before_an_older_page
        ; test_case "a same-length edit" `Quick (test_change_during_read rewrite_same_length)
        ; test_case "a cut" `Quick (test_change_during_read cut_short)
        ; test_case "a rotation" `Quick (test_change_during_read rotate)
        ] )
    ; ( "changes before an older page"
      , [ test_case "a same-length edit" `Quick test_edit_before_an_older_page
        ; test_case "a cut" `Quick test_cut_before_an_older_page
        ] )
    ]
