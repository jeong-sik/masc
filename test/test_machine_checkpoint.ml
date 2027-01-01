(* Machine_checkpoint — the slot store every machine lane shares.

   What it pins: a slot is a file name and never a path; a checkpoint reads
   back only as the machine and the format that wrote it; the core identity
   is carried and not compared; a flipped byte, a truncation or garbage is
   refused as corrupt; a replace is atomic (no temporary file stays, and a
   failed write leaves the old checkpoint); and a listing names every slot,
   including one whose header does not read, newest first, one page at a
   time, with a cursor that resumes exactly where a page stopped. *)

open Alcotest
module C = Machine_checkpoint

let with_dir f =
  let dir = Filename.temp_dir "masc-machine-checkpoint-" "" in
  Fun.protect ~finally:(fun () -> ignore (Sys.command (Filename.quote_command "rm" [ "-rf"; dir ])))
    (fun () -> f dir)
;;

let slot s =
  match C.slot_of_string s with
  | Ok slot -> slot
  | Error message -> fail message
;;

let header ?(machine = C.Dos) ?(format = 1) ?(core = "core-a") () =
  { C.machine; format; core }
;;

(* Large enough and repetitive enough that zstd takes it, so the compressed
   path is the one exercised. *)
let machine_bytes = String.concat "" (List.init 4096 (fun i -> string_of_int (i mod 97)))
let meta = `Assoc [ ("steps", `Int 42) ]

let write_ok dir s h =
  match C.write ~dir (slot s) h ~meta:(C.Meta.of_json meta) ~machine_bytes with
  | Ok () -> ()
  | Error message -> fail message
;;

let read dir s = C.read ~dir (slot s) ~machine:C.Dos ~format:1
let file dir s = C.path ~dir (slot s)
let read_file path = In_channel.with_open_bin path In_channel.input_all
let write_file path s = Out_channel.with_open_bin path (fun oc -> output_string oc s)

let expect_error name pred result =
  match result with
  | Error e when pred e -> ()
  | Error e -> fail (Printf.sprintf "%s: wrong error %s" name (C.error_to_string e))
  | Ok _ -> fail (name ^ ": read")
;;

let test_slot_names () =
  List.iter
    (fun s -> check bool (s ^ " is a slot") true (Result.is_ok (C.slot_of_string s)))
    [ "quick"; "a"; "liu-bei_209-05"; String.make 64 'x' ];
  List.iter
    (fun s -> check bool (Printf.sprintf "%S is refused" s) false (Result.is_ok (C.slot_of_string s)))
    [ ""; String.make 65 'x'; "../up"; "a/b"; "a.b"; "with space"; "슬롯"; "." ]
;;

let test_round_trip () =
  with_dir (fun dir ->
    write_ok dir "one" (header ());
    match read dir "one" with
    | Ok { C.header = h; meta = m; machine_bytes = b } ->
      check string "machine bytes" machine_bytes b;
      check string "meta" (Yojson.Safe.to_string meta) (Yojson.Safe.to_string m);
      check string "core carried" "core-a" h.core;
      check bool "stored compressed" true
        (String.length (read_file (file dir "one")) < String.length machine_bytes)
    | Error e -> fail (C.error_to_string e))
;;

(* A lane adds to the text of a history instead of writing it again. What is
   read back is the value those pieces spell, whatever characters they hold,
   and a checkpoint keeps the history it was written with. *)
let test_meta_made_in_pieces () =
  with_dir (fun dir ->
    let items = C.Meta.no_items () in
    let save s =
      let meta = C.Meta.(obj [ ("by \"who\"", of_json (`String "a\\b\n")); ("history", array items) ]) in
      match C.write ~dir (slot s) (header ()) ~meta ~machine_bytes with
      | Ok () -> ()
      | Error message -> fail message
    in
    let reads s history =
      match read dir s with
      | Ok { C.meta; _ } ->
        check string s
          (Yojson.Safe.to_string
             (`Assoc [ ("by \"who\"", `String "a\\b\n"); ("history", `List history) ]))
          (Yojson.Safe.to_string meta)
      | Error e -> fail (C.error_to_string e)
    in
    let first = `Assoc [ ("key", `String "\"") ] and second = `List [ `Null; `Int 7 ] in
    save "none";
    C.Meta.add items first;
    save "one";
    C.Meta.add items second;
    save "two";
    reads "none" [];
    reads "one" [ first ];
    reads "two" [ first; second ])
;;

let test_refusals () =
  with_dir (fun dir ->
    expect_error "never saved" (function C.No_slot _ -> true | _ -> false) (read dir "none");
    write_ok dir "msx" (header ~machine:C.Msx ());
    expect_error "another machine"
      (function C.Other_machine { saved = C.Msx; expected = C.Dos } -> true | _ -> false)
      (read dir "msx");
    write_ok dir "v2" (header ~format:2 ());
    expect_error "another format"
      (function C.Other_format { saved = 2; expected = 1 } -> true | _ -> false)
      (read dir "v2");
    write_ok dir "other-core" (header ~core:"core-b" ());
    check bool "another core reads" true (Result.is_ok (read dir "other-core"));
    write_ok dir "flip" (header ());
    let s = read_file (file dir "flip") in
    let b = Bytes.of_string s in
    let last = Bytes.length b - 1 in
    Bytes.set b last (Char.chr (Char.code s.[last] lxor 1));
    write_file (file dir "flip") (Bytes.to_string b);
    expect_error "a flipped byte" (function C.Corrupt _ -> true | _ -> false) (read dir "flip");
    write_ok dir "short" (header ());
    let s = read_file (file dir "short") in
    write_file (file dir "short") (String.sub s 0 (String.length s - 10));
    expect_error "a truncated file" (function C.Corrupt _ -> true | _ -> false) (read dir "short");
    List.iter
      (fun (name, garbage) ->
        write_file (file dir name) garbage;
        expect_error name (function C.Corrupt _ -> true | _ -> false) (read dir name))
      [ ("empty", ""); ("text", "not a checkpoint at all"); ("magic-only", "MASC-MACHINE-CHECKPOINT\000") ])
;;

let test_replace_is_atomic () =
  with_dir (fun dir ->
    write_ok dir "slot" (header ~core:"first" ());
    write_ok dir "slot" (header ~core:"second" ());
    (match read dir "slot" with
     | Ok { C.header = h; _ } -> check string "the second write replaced the first" "second" h.core
     | Error e -> fail (C.error_to_string e));
    check (list string) "no temporary file stays" [ "slot.ckpt" ]
      (Array.to_list (Sys.readdir dir));
    (* A write that cannot finish leaves the old checkpoint whole. A directory
       where the file would go makes the rename fail after the bytes landed. *)
    let blocked = Filename.concat dir "blocked" in
    Sys.mkdir blocked 0o755;
    Sys.mkdir (file blocked "slot") 0o755;
    check bool "the write reports it" true
      (Result.is_error (C.write ~dir:blocked (slot "slot") (header ())
           ~meta:(C.Meta.of_json meta) ~machine_bytes));
    check (list string) "and leaves no temporary file" [ "slot.ckpt" ]
      (Array.to_list (Sys.readdir blocked)))
;;

let first_page = { C.after = None; limit = C.default_limit }

let page_of listing dir =
  match C.list listing ~dir with
  | Ok page -> page
  | Error message -> fail message
;;

let slots_of (page : C.listed C.page) =
  List.map (fun (l : C.listed) -> C.slot_to_string l.slot) page.rows
;;

let set_mtime dir name t = Unix.utimes (Filename.concat dir name) t t

let test_list () =
  with_dir (fun dir ->
    check int "a missing directory lists nothing" 0
      (List.length (page_of first_page (Filename.concat dir "missing")).rows);
    write_ok dir "b" (header ());
    write_ok dir "a" (header ~machine:C.Msx ~format:3 ());
    write_file (file dir "broken") "garbage";
    write_file (Filename.concat dir "notes.txt") "not a checkpoint name";
    set_mtime dir "a.ckpt" 300.;
    set_mtime dir "b.ckpt" 200.;
    set_mtime dir "broken.ckpt" 100.;
    let listed = page_of first_page dir in
    check (list string) "every slot, newest first" [ "a"; "b"; "broken" ] (slots_of listed);
    check bool "one page holds them all" true (Option.is_none listed.next);
    match listed.rows with
    | [ a; b; broken ] ->
      check bool "a header reads" true
        (match a.header with Ok { C.machine = C.Msx; format = 3; _ } -> true | _ -> false);
      check bool "b's too" true (Result.is_ok b.header);
      check bool "a broken one is listed with why" true (Result.is_error broken.header);
      check bool "sizes are the files'" true (b.size > 0)
    | _ -> fail "three rows")
;;

(* Pages follow one total order, newest first and by name within one
   instant, so a cursor resumes after exactly the row a page stopped at and
   no row shows twice or never. *)
let test_list_pages () =
  with_dir (fun dir ->
    List.iter
      (fun (name, t) ->
        write_file (file dir name) "x";
        set_mtime dir (name ^ ".ckpt") t)
      [ ("a", 100.); ("b", 300.); ("c", 200.); ("d", 300.); ("e", 400.) ];
    let limit n =
      match C.limit_of_int n with
      | Ok limit -> limit
      | Error message -> fail message
    in
    let resume (page : C.listed C.page) =
      match page.next with
      | None -> fail "rows remain"
      | Some position ->
        (match C.position_of_cursor ~machine:C.Dos (C.cursor_of_position ~machine:C.Dos position) with
         | Ok position -> Some position
         | Error message -> fail message)
    in
    let p1 = page_of { C.after = None; limit = limit 2 } dir in
    check (list string) "newest first, by name within one instant" [ "e"; "b" ] (slots_of p1);
    let p2 = page_of { C.after = resume p1; limit = limit 2 } dir in
    check (list string) "the cursor resumes after the last row shown" [ "d"; "c" ] (slots_of p2);
    let p3 = page_of { C.after = resume p2; limit = limit 2 } dir in
    check (list string) "the last page" [ "a" ] (slots_of p3);
    check bool "and it has no cursor" true (Option.is_none p3.next);
    check bool "a page that ends on the last row has no cursor" true
      (Option.is_none (page_of { C.after = None; limit = limit 5 } dir).next);
    let cursor =
      match p1.next with
      | Some position -> C.cursor_of_position ~machine:C.Dos position
      | None -> fail "rows remain"
    in
    check bool "a cursor of the other machine is refused" true
      (Result.is_error (C.position_of_cursor ~machine:C.Msx cursor));
    check bool "a cursor this module did not issue is refused" true
      (Result.is_error (C.position_of_cursor ~machine:C.Dos "abc"));
    check bool "limit 0 is refused" true (Result.is_error (C.limit_of_int 0));
    check bool "a limit past the ceiling is refused" true
      (Result.is_error (C.limit_of_int (C.max_limit + 1))))
;;

(* A file the listing cannot stat has no time to be placed by, so the
   listing names it and fails instead of paging around a hole. *)
let test_list_names_a_file_it_cannot_stat () =
  with_dir (fun dir ->
    write_ok dir "kept" (header ());
    Unix.symlink "loop.ckpt" (file dir "loop");
    match C.list first_page ~dir with
    | Ok _ -> fail "a symlink loop listed"
    | Error message ->
      check bool "the error names the file" true
        (String.length message >= 9 && String.sub message 0 9 = "loop.ckpt"))
;;

(* One reading of a restore's arguments for every machine: a slot restores
   and takes only the restore's own fields; no slot lists and takes only
   cursor and limit; anything else is named, never dropped. *)
let test_restore_call_of_arguments () =
  let call fields =
    C.restore_call_of_arguments ~machine:C.Dos ~restore_only:[ "discard" ] (`Assoc fields)
  in
  let refused label fields = check bool label true (Result.is_error (call fields)) in
  check bool "no field lists the first page" true
    (match call [] with
     | Ok (C.List_slots { after = None; limit }) -> (limit :> int) = (C.default_limit :> int)
     | Ok (C.List_slots _ | C.Restore _) | Error _ -> false);
  check bool "a slot restores, with the restore's own field" true
    (match call [ ("slot", `String "quick"); ("discard", `Bool true) ] with
     | Ok (C.Restore slot) -> C.slot_to_string slot = "quick"
     | Ok (C.List_slots _) | Error _ -> false);
  check bool "a limit pages" true
    (match call [ ("limit", `Int 3) ] with
     | Ok (C.List_slots { limit; _ }) -> (limit :> int) = 3
     | Ok (C.Restore _) | Error _ -> false);
  refused "a cursor beside a slot" [ ("slot", `String "quick"); ("cursor", `String "x") ];
  refused "a limit beside a slot" [ ("slot", `String "quick"); ("limit", `Int 1) ];
  refused "a restore field without a slot" [ ("discard", `Bool true) ];
  refused "an unknown field with a slot" [ ("slot", `String "quick"); ("frames", `Int 1) ];
  refused "an unknown field without one" [ ("frames", `Int 1) ];
  refused "an empty slot" [ ("slot", `String "") ];
  refused "a slot that is not a string" [ ("slot", `Int 1) ];
  refused "a limit that is not an integer" [ ("limit", `String "3") ];
  check bool "arguments that are not an object" true
    (Result.is_error (C.restore_call_of_arguments ~machine:C.Dos ~restore_only:[] (`List [])))
;;

(* A machine keeps a fixed number of named slots: the names it writes itself
   are not counted, a new name past the cap is refused with the count, and
   nothing is removed to make room. A slot goes only when it is removed. *)
let test_room_and_remove () =
  with_dir (fun dir ->
    let cap n =
      match C.slot_cap_of_int n with
      | Ok cap -> cap
      | Error message -> fail message
    in
    check bool "a cap of 0 is refused" true (Result.is_error (C.slot_cap_of_int 0));
    List.iter (fun s -> write_ok dir s (header ())) [ "a"; "b"; "autosave" ];
    let machines = [ slot "autosave" ] in
    let room n own = C.room (cap n) ~there:false ~dir ~suffix:C.extension ~own in
    check bool "two named slots fill a cap of two" true
      (match room 2 machines with
       | Error (C.Full { kept = 2; cap = _; to_free = 1 }) -> true
       | Ok () | Error (C.Full _ | C.Uncounted _) -> false);
    check bool "the machine's own slot is not counted" true (Result.is_ok (room 3 machines));
    check bool "a machine that keeps no name counts every file" true
      (match room 3 [] with
       | Error (C.Full { kept = 3; cap = _; to_free = 1 }) -> true
       | Ok () | Error (C.Full _ | C.Uncounted _) -> false);
    check bool "the refusal removed nothing" true (Sys.file_exists (file dir "a"));
    check bool "a removal" true (Result.is_ok (C.remove ~dir ~suffix:C.extension (slot "a")));
    check bool "takes the file" false (Sys.file_exists (file dir "a"));
    check bool "and makes room" true (Result.is_ok (room 2 machines));
    check bool "a second removal finds nothing" true
      (match C.remove ~dir ~suffix:C.extension (slot "a") with
       | Error (C.Nothing_saved s) -> C.slot_to_string s = "a"
       | Ok () | Error (C.Not_removed _) -> false);
    Unix.symlink "loop.ckpt" (file dir "loop");
    check bool "a file that will not stat leaves the count unknown, not empty" true
      (match room 100 machines with
       | Error (C.Uncounted _) -> true
       | Ok () | Error (C.Full _) -> false))
;;

(* A delete has no default slot and takes no other field: a call that names
   nothing, or something besides the slot, removes nothing. *)
let test_slot_to_remove_of_arguments () =
  let parsed fields = C.slot_to_remove_of_arguments (`Assoc fields) in
  check bool "a slot" true
    (match parsed [ ("slot", `String "quick") ] with
     | Ok s -> C.slot_to_string s = "quick"
     | Error _ -> false);
  List.iter
    (fun (label, fields) -> check bool label true (Result.is_error (parsed fields)))
    [ ("no slot", [])
    ; ("an empty slot", [ ("slot", `String "") ])
    ; ("a slot that is a path", [ ("slot", `String "../quick") ])
    ; ("a slot that is not a string", [ ("slot", `Int 1) ])
    ; ("another field", [ ("slot", `String "quick"); ("force", `Bool true) ])
    ];
  check bool "arguments that are not an object" true
    (Result.is_error (C.slot_to_remove_of_arguments (`List [])))
;;

(* Bytes the listing allocates are the proof it read the front of the file and
   not the file: the fixture is a valid header followed by a 256 MiB sparse
   body, which a whole-file read would allocate and a header read never
   touches. Allocation, not time, so a slow machine cannot fake a pass. *)
let test_list_reads_only_the_header () =
  with_dir (fun dir ->
    write_ok dir "small" (header ~core:"small-core" ());
    let big = file dir "big" in
    let encoded = read_file (file dir "small") in
    let body_bytes = 256 * 1024 * 1024 in
    Out_channel.with_open_bin big (fun oc -> output_string oc encoded);
    let fd = Unix.openfile big [ Unix.O_WRONLY ] 0 in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.ftruncate fd body_bytes);
    set_mtime dir "small.ckpt" 100.;
    set_mtime dir "big.ckpt" 200.;
    let allocated_before = Gc.allocated_bytes () in
    let listed = (page_of first_page dir).rows in
    let allocated = Gc.allocated_bytes () -. allocated_before in
    check bool "the listing allocated far less than the body" true
      (allocated < float_of_int (1024 * 1024));
    match listed with
    | [ big_row; small_row ] ->
      check int "the size is the file's, not what was read" body_bytes big_row.size;
      check bool "the big file's header reads" true
        (match big_row.header with Ok { C.core = "small-core"; _ } -> true | _ -> false);
      check bool "and so does the small one's" true (Result.is_ok small_row.header)
    | _ -> fail "two rows")
;;

(* The header's own lengths are not trusted past the end of the file: a length
   no file can honour is a truncation, never an allocation. *)
let test_list_refuses_a_header_that_outgrows_its_file () =
  with_dir (fun dir ->
    let int64_bytes n =
      let b = Bytes.create 8 in
      Bytes.set_int64_be b 0 (Int64.of_int n);
      Bytes.to_string b
    in
    write_file (file dir "liar")
      ("MASC-MACHINE-CHECKPOINT\000" ^ int64_bytes (1 lsl 40) ^ "dos");
    let allocated_before = Gc.allocated_bytes () in
    let listed = (page_of first_page dir).rows in
    check bool "nothing near the claimed length was allocated" true
      (Gc.allocated_bytes () -. allocated_before < float_of_int (1024 * 1024));
    match listed with
    | [ row ] ->
      check bool "the row says the file is corrupt" true
        (match row.header with Error (C.Corrupt _) -> true | _ -> false)
    | _ -> fail "one row")
;;

(* A copy is the bytes of one slot under another, replaced as a write is: the
   source is never touched, the target is the old file or the whole copy, and
   a file this server cannot decode copies like any other. *)
let test_copy () =
  with_dir (fun dir ->
    write_ok dir "from" (header ~core:"source" ());
    let source_before = Digest.file (file dir "from") in
    write_ok dir "to" (header ~core:"old" ());
    check bool "the copy succeeds" true (Result.is_ok (C.copy ~dir ~from:(slot "from") ~to_:(slot "to")));
    check string "the target is the source's bytes" source_before (Digest.file (file dir "to"));
    check string "the source is untouched" source_before (Digest.file (file dir "from"));
    check (list string) "no temporary file stays" [ "from.ckpt"; "to.ckpt" ]
      (List.sort String.compare (Array.to_list (Sys.readdir dir)));
    write_file (file dir "junk") "not a checkpoint";
    check bool "a file that does not decode copies" true
      (Result.is_ok (C.copy ~dir ~from:(slot "junk") ~to_:(slot "junk-copy")));
    check string "byte for byte" "not a checkpoint" (read_file (file dir "junk-copy")))
;;

let test_copy_failures_leave_the_target () =
  with_dir (fun dir ->
    write_ok dir "to" (header ~core:"old" ());
    let target_before = Digest.file (file dir "to") in
    check bool "a missing source is an error" true
      (Result.is_error (C.copy ~dir ~from:(slot "missing") ~to_:(slot "to")));
    check string "and the target is as it was" target_before (Digest.file (file dir "to"));
    write_ok dir "from" (header ());
    Sys.mkdir (file dir "blocked") 0o755;
    check bool "a target that cannot be replaced is an error" true
      (Result.is_error (C.copy ~dir ~from:(slot "from") ~to_:(slot "blocked")));
    check bool "and the blocker stays a directory" true (Sys.is_directory (file dir "blocked"));
    check (list string) "no temporary file stays" [ "blocked.ckpt"; "from.ckpt"; "to.ckpt" ]
      (List.sort String.compare (Array.to_list (Sys.readdir dir))))
;;

let read_meta dir s = C.read_meta ~dir (slot s) ~machine:C.Dos ~format:1

(* What [read_meta] gives up to stay cheap: the machine bytes never come
   back, so it cannot claim to carry them. What it keeps: the same header,
   the same meta, and the same refusals [read] gives -- checked here against
   [read] on the same files, not restated by hand. *)
let test_read_meta_matches_read_without_the_machine_bytes () =
  with_dir (fun dir ->
    write_ok dir "one" (header ());
    match read_meta dir "one", read dir "one" with
    | Ok { C.header = mh; meta = mm; modified }, Ok { C.header = rh; meta = rm; machine_bytes = _ } ->
      check string "same header core" rh.core mh.core;
      check int "same header format" rh.format mh.format;
      check string "same meta" (Yojson.Safe.to_string rm) (Yojson.Safe.to_string mm);
      check bool "modified is the file's own mtime" true
        (Float.abs (modified -. (Unix.stat (file dir "one")).Unix.st_mtime) < 1.0)
    | Error e, _ | _, Error e -> fail (C.error_to_string e))
;;

let test_read_meta_refusals_match_read () =
  with_dir (fun dir ->
    check bool "never saved" true
      (match read_meta dir "none", read dir "none" with
       | Error (C.No_slot _), Error (C.No_slot _) -> true
       | _ -> false);
    write_ok dir "msx" (header ~machine:C.Msx ());
    check bool "another machine" true
      (match read_meta dir "msx", read dir "msx" with
       | Error (C.Other_machine _ as a), Error (C.Other_machine _ as b) ->
         String.equal (C.error_to_string a) (C.error_to_string b)
       | _ -> false);
    write_ok dir "v2" (header ~format:2 ());
    check bool "another format" true
      (match read_meta dir "v2", read dir "v2" with
       | Error (C.Other_format _ as a), Error (C.Other_format _ as b) ->
         String.equal (C.error_to_string a) (C.error_to_string b)
       | _ -> false);
    write_ok dir "flip" (header ());
    let s = read_file (file dir "flip") in
    let b = Bytes.of_string s in
    let last = Bytes.length b - 1 in
    Bytes.set b last (Char.chr (Char.code s.[last] lxor 1));
    write_file (file dir "flip") (Bytes.to_string b);
    check bool "a flipped byte" true
      (match read_meta dir "flip" with Error (C.Corrupt _) -> true | _ -> false))
;;

(* The slot a checkpoint call names. Both machines' save tools read their
   arguments through this one definition. *)
let test_slot_of_arguments () =
  let named json =
    match C.slot_of_arguments ~default:"quick" json with
    | Ok slot -> Some (C.slot_to_string slot)
    | Error _ -> None in
  check (option string) "no field is the default" (Some "quick") (named (`Assoc []));
  check (option string) "a named slot" (Some "campaign-2")
    (named (`Assoc [ "slot", `String "campaign-2" ]));
  List.iter (fun (label, json) -> check (option string) label None (named json))
    [ "a slot that is not a string", `Assoc [ "slot", `Int 3 ]
    ; "a slot that is a path", `Assoc [ "slot", `String "../escape" ]
    ; "an empty slot", `Assoc [ "slot", `String "" ]
    ; "a slot of 65 characters", `Assoc [ "slot", `String (String.make 65 'a') ]
    ; "two slot fields", `Assoc [ "slot", `String "a"; "slot", `String "b" ]
    ; "another field", `Assoc [ "extra", `Bool true ]
    ; "a field beside the slot", `Assoc [ "slot", `String "a"; "extra", `Bool true ]
    ; "arguments that are not an object", `List [] ];
  check bool "a default that is not a valid slot is an error, not a silent pass" true
    (Result.is_error (C.slot_of_arguments ~default:"not a slot" (`Assoc [])))

let () =
  run "machine-checkpoint"
    [ ( "store"
      , [ test_case "slot names" `Quick test_slot_names
        ; test_case "slot of arguments" `Quick test_slot_of_arguments
        ; test_case "round trip" `Quick test_round_trip
        ; test_case "a meta made in pieces" `Quick test_meta_made_in_pieces
        ; test_case "refusals" `Quick test_refusals
        ; test_case "atomic replace" `Quick test_replace_is_atomic
        ; test_case "copy" `Quick test_copy
        ; test_case "a failed copy leaves the target" `Quick test_copy_failures_leave_the_target
        ; test_case "list" `Quick test_list
        ; test_case "list pages" `Quick test_list_pages
        ; test_case "list names a file it cannot stat" `Quick
            test_list_names_a_file_it_cannot_stat
        ; test_case "restore call of arguments" `Quick test_restore_call_of_arguments
        ; test_case "room and remove" `Quick test_room_and_remove
        ; test_case "slot to remove of arguments" `Quick test_slot_to_remove_of_arguments
        ; test_case "list reads only the header" `Quick test_list_reads_only_the_header
        ; test_case "list refuses a header that outgrows its file" `Quick
            test_list_refuses_a_header_that_outgrows_its_file
        ; test_case "read_meta matches read" `Quick
            test_read_meta_matches_read_without_the_machine_bytes
        ; test_case "read_meta refusals match read" `Quick test_read_meta_refusals_match_read
        ] )
    ]
;;
