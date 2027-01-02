open Alcotest
open Test_dos_tools_fixture

(* A game in miniature: if SAVE.DAT opens it prints it, otherwise it writes
   "NEW$" there -- create, write, close -- and waits for a key either way.

   100 mov ax,3D00h / mov dx,fname / int 21h / jc create
   10A mov bx,ax / mov ah,3Fh / mov cx,16 / mov dx,buf / int 21h
   116 mov ah,3Eh / int 21h / mov ah,9 / mov dx,buf / int 21h / jmp wait
   123 create: mov ah,3Ch / xor cx,cx / mov dx,fname / int 21h / mov bx,ax
       mov ah,40h / mov cx,4 / mov dx,msg / int 21h / mov ah,3Eh / int 21h
   13C wait: mov ah,0 / int 16h / or ax,ax / jz wait / int 20h
   146 fname "SAVE.DAT",0   14F msg "NEW$"   153 buf 16 x "$" *)
let saver_com_named fname =
  let word n = String.init 2 (fun i -> Char.chr ((n lsr (8 * i)) land 0xff)) in
  let fname_at = 0x146 in
  let msg_at = fname_at + String.length fname + 1 in
  let buf_at = msg_at + 4 in
  "\xb8\x00\x3d\xba" ^ word fname_at ^ "\xcd\x21\x72\x19"
  ^ "\x89\xc3\xb4\x3f\xb9\x10\x00\xba" ^ word buf_at ^ "\xcd\x21"
  ^ "\xb4\x3e\xcd\x21\xb4\x09\xba" ^ word buf_at ^ "\xcd\x21\xeb\x19"
  ^ "\xb4\x3c\x31\xc9\xba" ^ word fname_at ^ "\xcd\x21\x89\xc3"
  ^ "\xb4\x40\xb9\x04\x00\xba" ^ word msg_at ^ "\xcd\x21\xb4\x3e\xcd\x21"
  ^ "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20"
  ^ fname ^ "\000" ^ "NEW$" ^ String.make 16 '$'
;;

let saver_com = saver_com_named "SAVE.DAT"

let eject () = eject_held ()

(* A game saves by writing a file, and the machine kept what the guest wrote
   only in memory: an eject or a server restart took the campaign with it,
   as the MSX 삼국지2 lane's Keepers found. What the program wrote is now on
   disk after the call that wrote it, and the next load mounts it. *)
let test_a_save_outlives_its_machine () =
  with_workspace (fun base_path ->
    install_game ~base_path "quest" [ ("QUEST.COM", saver_com) ];
    let first = load ~base_path "quest" in
    check bool "the first run boots" true (is_completed first);
    let kept = Filename.concat (saves_of ~base_path "quest") "SAVE.DAT" in
    check bool "the save is on disk after the call that wrote it" true (Sys.file_exists kept);
    check string "with what the program wrote" "NEW$"
      (In_channel.with_open_bin kept In_channel.input_all);
    eject ();
    let second = load ~base_path "quest" in
    check bool "the next machine finds the save and prints it" true
      (contains "NEW" (string_field "screen_text" second)))
;;

(* A save made earlier stands in for the inventory's copy of the same file,
   matched the way DOS matches names. *)
let test_a_save_is_mounted_over_the_inventory_copy () =
  with_workspace (fun base_path ->
    install_game ~base_path "quest" [ ("QUEST.COM", saver_com); ("SAVE.DAT", "OLD$") ];
    let saves = saves_of ~base_path "quest" in
    mkdir_p saves;
    write_file (Filename.concat saves "save.dat") "MINE$";
    let loaded = load ~base_path "quest" in
    let text = string_field "screen_text" loaded in
    check bool "the save wins" true (contains "MINE" text);
    check bool "the inventory copy is not what the guest opened" false (contains "OLD" text))
;;

(* When the save cannot be written the call still returns what the guest did
   -- it moved either way, and an error would be answered by sending the same
   keys again -- and lists the save that did not reach disk. *)
let test_a_save_that_cannot_be_written_is_reported () =
  with_workspace (fun base_path ->
    install_game ~base_path "quest" [ ("QUEST.COM", saver_com) ];
    let saves = saves_of ~base_path "quest" in
    mkdir_p (Filename.dirname saves);
    write_file saves "a file where the save directory would be";
    let loaded = load ~base_path "quest" in
    check bool "the call returns the screen" true (is_completed loaded);
    (match unsaved loaded with
     | [ line ] -> check bool "naming the save" true (contains "SAVE.DAT" line)
     | lines -> fail (Printf.sprintf "expected one unsaved line, got %d" (List.length lines)));
    let next = dispatch ~base_path "masc_dos_screen" [] in
    check bool "the machine is still there" true (is_completed next))
;;

(* The address is hex digits and nothing else. It used to become -1 on any
   other text and fail as "got -1", with a comment claiming decimal parsed. *)
let test_peek_takes_hex_digits_only () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let peek text =
      dispatch ~base_path "masc_dos_peek" [ ("address", `String text); ("length", `Int 1) ]
    in
    List.iter
      (fun text -> check bool (Printf.sprintf "%S reads" text) true (is_completed (peek text)))
      [ "b8000"; "0xB8000"; " 0XB8000 "; "0"; "fffff"; "000b8000" ];
    check string "a number is hex: 255 is 0x255" "00255" (string_field "address" (peek "255"));
    List.iter
      (fun text -> refused_before_any_effect (Printf.sprintf "%S" text) (peek text))
      [ ""; "0x"; "-1"; "b_8000"; "12 34"; "zz"; "100000"; "123456789"; "1.5" ])
;;

let ledger_keys () = List.map (fun e -> e.Dos_lane.key_name) (Dos_lane.ledger ())

let ledger_file ~base_path =
  Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos") "ledger.jsonl"
;;

(* The contract the whole feature stands on: load, play, save, eject,
   restore, play on -- and the machine is where it would have been had the
   eject never happened. Screen, step count, CS:IP and ledger all agree. *)
let test_a_restored_machine_plays_on_as_if_never_stopped () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    let play_rest () =
      ignore (press_as ~base_path "dos-test" "b");
      press_as ~base_path "dos-test" "c"
    in
    boot ~base_path "echo.com";
    ignore (press_as ~base_path "dos-test" "a");
    let direct = play_rest () in
    let direct_ledger = ledger_keys () in
    eject ();
    boot ~base_path "echo.com";
    ignore (press_as ~base_path "dos-test" "a");
    let saved = save_as ~base_path "mid" in
    check bool "save succeeds" true (is_completed saved);
    check string "and names its slot" "mid" (string_field "slot" saved);
    eject ();
    let restored = restore_as ~base_path "mid" in
    let files = member "files" (Tool_result.data restored) in
    check bool "the restore names the mounted files" true (files <> None);
    let screen_files ?(asked = []) include_frame =
      member "files"
        (Tool_result.data
           (dispatch ~base_path "masc_dos_screen"
              (("include_frame", `Bool include_frame) :: asked)))
    in
    List.iter
      (fun include_frame ->
        check bool "a screen read leaves the files out" true (screen_files include_frame = None);
        check bool "and names the same ones when asked" true
          (screen_files ~asked:[ ("include_files", `Bool true) ] include_frame = files))
      [ true; false ];
    check bool "restore succeeds with no machine loaded" true (is_completed restored);
    check bool "the saved screen is back" true
      (contains "a" (string_field "screen_text" restored));
    let resumed = play_rest () in
    check string "the same screen" (string_field "screen_text" direct)
      (string_field "screen_text" resumed);
    check int "the same step count" (int_field "steps" direct) (int_field "steps" resumed);
    check string "the same CS:IP" (string_field "cs_ip" direct) (string_field "cs_ip" resumed);
    check (list string) "the same ledger" direct_ledger (ledger_keys ()))
;;

(* A restore is a new history even when it installs the same bytes twice:
   an observer holding the old incarnation must see the machine was
   replaced, and the change count moves. *)
let test_a_restore_is_a_new_incarnation () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    ignore (save_as ~base_path "same");
    let loaded = mark () in
    ignore (restore_as ~base_path "same");
    let first = mark () in
    ignore (restore_as ~base_path "same");
    let second = mark () in
    check bool "the restore is not the loaded machine" true
      (loaded.Dos_lane.incarnation <> first.Dos_lane.incarnation);
    check bool "restoring the same slot again is another one" true
      (first.Dos_lane.incarnation <> second.Dos_lane.incarnation);
    check bool "the count rises" true
      (first.Dos_lane.count > loaded.Dos_lane.count
       && second.Dos_lane.count > first.Dos_lane.count))
;;

(* The ledger is the replay record, so a restore puts back the checkpoint's
   ledger -- the keys pressed after the save belong to a history that no
   longer exists -- and the next key continues it, in memory and on disk. *)
let test_the_ledger_continues_from_the_checkpoint () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    ignore (press_as ~base_path "dos-test" "a");
    ignore (save_as ~base_path "after-a");
    ignore (press_as ~base_path "dos-test" "x");
    ignore (press_as ~base_path "dos-test" "y");
    ignore (restore_as ~base_path "after-a");
    check (list string) "the checkpoint's ledger" [ "a" ] (ledger_keys ());
    ignore (press_as ~base_path "dos-test" "b");
    check (list string) "continued" [ "a"; "b" ] (ledger_keys ());
    let lines =
      In_channel.with_open_bin (ledger_file ~base_path) In_channel.input_all
      |> String.split_on_char '\n'
      |> List.filter (fun l -> l <> "")
      |> List.map (fun l ->
        match Yojson.Safe.from_string l with
        | `Assoc fields ->
          (match List.assoc_opt "key" fields with Some (`String k) -> k | _ -> fail l)
        | _ -> fail l)
    in
    check (list string) "and the file says the same" [ "a"; "b" ] lines)
;;

(* A restore does not write the saves directory. A game may have saved after
   the checkpoint; putting the older machine back must not put its older
   save file over the newer one. The directory changes again only when the
   guest writes. *)
let test_a_restore_leaves_the_saves_directory () =
  with_workspace (fun base_path ->
    install_game ~base_path "quest" [ ("QUEST.COM", saver_com) ];
    ignore (load ~base_path "quest");
    let kept = Filename.concat (saves_of ~base_path "quest") "SAVE.DAT" in
    check string "the game saved" "NEW$" (In_channel.with_open_bin kept In_channel.input_all);
    ignore (save_as ~base_path "early");
    write_file kept "LATER$";
    let restored = restore_as ~base_path "early" in
    check bool "restored" true (is_completed restored);
    check string "the newer save is still there" "LATER$"
      (In_channel.with_open_bin kept In_channel.input_all);
    ignore (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 10_000) ]);
    check string "and a run that writes nothing leaves it" "LATER$"
      (In_channel.with_open_bin kept In_channel.input_all))
;;

(* A damaged checkpoint is the server's failure and not the caller's, but the
   restore read it before it changed anything, so the turn goes on too. *)
let test_a_damaged_checkpoint_declares_no_effect () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let checkpoints =
      Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos")
        "checkpoints"
    in
    write_file (Filename.concat checkpoints "damaged.ckpt") "not a checkpoint";
    match restore_as ~base_path "damaged" with
    | Tool_result.Failed { Tool_result.class_ = Tool_result.Runtime_failure;
                           effect_disposition = Tool_result.Proven_pre_effect; _ } -> ()
    | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
      fail "a damaged checkpoint should fail with a runtime failure that had no effect")
;;

(* What the caller can get wrong is refused before anything changes: a name
   that is not a slot, a slot never saved, a file that is not a DOS
   checkpoint. With no slot the tool lists what there is. *)
let test_restore_refusals_and_listing () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    ignore (save_as ~base_path "kept");
    let before = mark () in
    let unchanged name result =
      check bool (name ^ " is refused") false (is_completed result);
      check string (name ^ " changes nothing") before.Dos_lane.incarnation
        (mark ()).Dos_lane.incarnation
    in
    unchanged "a path" (restore_as ~base_path "../kept");
    unchanged "a slot never saved" (restore_as ~base_path "never");
    let dir =
      Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos")
        "checkpoints"
    in
    write_file (Filename.concat dir "junk.ckpt") "not a checkpoint";
    unchanged "a file that is not a checkpoint" (restore_as ~base_path "junk");
    check bool "a save to a path is refused" false
      (is_completed (save_as ~base_path "a/b"));
    (* [boot] above ran the guest, so it autosaved too: a third slot
       alongside the two this test saved itself. Their times are set so the
       newest-first order is the test's, not the clock's. *)
    List.iter
      (fun (name, t) -> Unix.utimes (Filename.concat dir (name ^ ".ckpt")) t t)
      [ ("autosave", 100.); ("kept", 200.); ("junk", 300.) ];
    let listing = dispatch ~base_path "masc_dos_restore" [] in
    check bool "no slot lists" true (is_completed listing);
    let slots_of rows =
      List.map (fun r -> match member "slot" r with Some (`String s) -> s | _ -> "") rows
    in
    let rows_of result =
      match member "checkpoints" (Tool_result.data result) with
      | Some (`List rows) -> rows
      | _ -> fail "no checkpoints list"
    in
    let next_cursor_of result =
      match member "next_cursor" (Tool_result.data result) with
      | Some (`String cursor) -> Some cursor
      | None -> None
      | Some _ -> fail "next_cursor is not a string"
    in
    let rows = rows_of listing in
    check (list string) "every slot, newest first" [ "junk"; "kept"; "autosave" ] (slots_of rows);
    check bool "one page holds them all" true (next_cursor_of listing = None);
    (match rows with
     | [ junk; kept; _autosave ] ->
       check bool "the broken one says why" true (member "unreadable" junk <> None);
       check bool "the good one names its core" true
         (member "core" kept = Some (`String Dos_core_identity.source_digest))
     | _ -> fail "three rows");
    (* A page at a time: the cursor a page hands back resumes after it. *)
    let page fields = dispatch ~base_path "masc_dos_restore" (("limit", `Int 1) :: fields) in
    let p1 = page [] in
    check (list string) "a page of one" [ "junk" ] (slots_of (rows_of p1));
    let resume result =
      match next_cursor_of result with
      | Some cursor -> [ ("cursor", `String cursor) ]
      | None -> fail "rows remain"
    in
    let p2 = page (resume p1) in
    check (list string) "the next page" [ "kept" ] (slots_of (rows_of p2));
    let p3 = page (resume p2) in
    check (list string) "the last page" [ "autosave" ] (slots_of (rows_of p3));
    check bool "and it has no cursor" true (next_cursor_of p3 = None);
    unchanged "a cursor beside a slot"
      (dispatch ~base_path "masc_dos_restore" (("slot", `String "kept") :: resume p1));
    unchanged "a limit beside a slot"
      (dispatch ~base_path "masc_dos_restore" [ ("slot", `String "kept"); ("limit", `Int 1) ]);
    unchanged "discard_previous_autosave without a slot"
      (dispatch ~base_path "masc_dos_restore" [ ("discard_previous_autosave", `Bool true) ]);
    unchanged "a cursor this tool did not issue"
      (dispatch ~base_path "masc_dos_restore" [ ("cursor", `String "abc") ]);
    unchanged "a limit of 0" (dispatch ~base_path "masc_dos_restore" [ ("limit", `Int 0) ]);
    unchanged "a limit that is not an integer"
      (dispatch ~base_path "masc_dos_restore" [ ("limit", `String "2") ]))
;;

(* A worker keeps a fixed number of named slots. Past it a save under a new
   name is refused, names masc_dos_delete and writes nothing; a save over a
   kept name still goes, and a delete makes room without a machine. The
   lane's own two slots are neither counted nor deletable. *)
let test_delete_and_slot_cap () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let two =
      match Machine_checkpoint.slot_cap_of_int 2 with
      | Ok cap -> cap
      | Error message -> fail message
    in
    let save slot = dispatch ~base_path ~slot_cap:two "masc_dos_save" [ ("slot", `String slot) ] in
    let delete fields = dispatch ~base_path "masc_dos_delete" fields in
    let dir =
      Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos")
        "checkpoints"
    in
    let kept slot = Sys.file_exists (Filename.concat dir (slot ^ ".ckpt")) in
    check bool "autosave is on disk and not counted" true (kept "autosave");
    check bool "a first name" true (is_completed (save "a"));
    check bool "a second name" true (is_completed (save "b"));
    let full = save "c" in
    refused_before_any_effect "a third name past the cap" full;
    check bool "and the refusal says how many to delete, with which tool" true
      (contains "delete 1 of them with masc_machine_delete" (Tool_result.message full));
    check bool "nothing was written" false (kept "c");
    check bool "both kept slots are still there" true (kept "a" && kept "b");
    check bool "a save over a kept name needs no room" true (is_completed (save "a"));
    List.iter
      (fun (label, fields) -> refused_before_any_effect label (delete fields))
      [ ("autosave", [ ("slot", `String "autosave") ])
      ; ("autosave-prev in another case", [ ("slot", `String "AUTOSAVE-PREV") ])
      ; ("a slot never saved", [ ("slot", `String "never") ])
      ; ("a delete without a slot", [])
      ];
    check bool "the lane's slot survives its refused delete" true (kept "autosave");
    eject_held ();
    let deleted = delete [ ("slot", `String "b") ] in
    check bool "a delete needs no machine" true (is_completed deleted);
    check bool "the delete says which slot went" true
      (member "deleted" (Tool_result.data deleted) = Some (`String "b"));
    check bool "and what it held" true
      (Option.bind (member "deleted_checkpoint" (Tool_result.data deleted)) (member "program")
       = Some (`String "echo.com"));
    check bool "and takes its file" false (kept "b");
    boot ~base_path "echo.com";
    check bool "the freed place takes a new name" true (is_completed (save "c")))
;;

(* The page bounds live twice: in Machine_checkpoint, which enforces them,
   and in the two restore schemas, which the caller reads and which refuse a
   value before the handler runs. They must be the same numbers. *)
let test_restore_schemas_name_the_page_bounds () =
  List.iter
    (fun name ->
      let schema = (Tool_definition_embedded.schema name).input_schema in
      let limit =
        match member "properties" schema with
        | Some properties -> member "limit" properties
        | None -> None
      in
      let bound key = Option.bind limit (member key) in
      check bool (name ^ " limit minimum is 1") true (bound "minimum" = Some (`Int 1));
      check bool (name ^ " limit maximum is the ceiling") true
        (bound "maximum" = Some (`Int Machine_checkpoint.max_limit)))
    [ "masc_dos_restore"; "masc_msx_restore" ]
;;

(* A manual save cannot take a slot the lane writes itself. Saving under the
   autosave name replaced the campaign every load and restore offers back,
   with no confirmation. *)
let test_a_save_cannot_take_the_autosave_slot () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let autosave = Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos")
        "checkpoints" in
    let before = Digest.file (Filename.concat autosave "autosave.ckpt") in
    List.iter
      (fun slot ->
        let refused = save_as ~base_path slot in
        (match refused with
         | Tool_result.Failed
             { Tool_result.class_ = Tool_result.Workflow_rejection
             ; effect_disposition = Tool_result.Proven_pre_effect
             ; _
             } -> ()
         | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
           fail (slot ^ ": not a refusal that declares no effect"));
        check string (slot ^ " left the autosave as it was") before
          (Digest.file (Filename.concat autosave "autosave.ckpt")))
      [ "autosave"; "AUTOSAVE"; "autosave-prev"; "Autosave-Prev" ];
    check bool "autosave-prev was not created" false
      (Sys.file_exists (Filename.concat autosave "autosave-prev.ckpt")))
;;

(* Reusing a name replaces that checkpoint; the answer says what it held, so a
   caller who reused "quick" for a different game finds out. *)
let test_a_save_reports_what_it_replaced () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~agent:"liu-bei" ~base_path "echo.com";
    let first = save_as ~base_path "mid" in
    check bool "a new name replaces nothing" true (member "replaced" (Tool_result.data first) = None);
    ignore (press_as ~base_path "dos-test" "a");
    let second = save_as ~agent:"cao-cao" ~base_path "mid" in
    check bool "the save completes" true (is_completed second);
    match member "replaced" (Tool_result.data second) with
    | Some replaced ->
      check bool "it names the program" true
        (member "program" replaced = Some (`String "echo.com"));
      check bool "and who saved it" true (member "saved_by" replaced = Some (`String "dos-test"));
      check bool "and its step count" true
        (match member "steps" replaced with Some (`Int n) -> n > 0 | _ -> false)
    | None -> fail "the second save did not say what it replaced")
;;

(* A save without a slot writes "quick". One with an empty name names nothing:
   it is refused, and "quick" stays as it was. *)
let test_a_save_with_an_empty_name_is_refused () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    check bool "no slot writes quick" true
      (is_completed (dispatch ~base_path "masc_dos_save" []));
    let quick =
      Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos")
        (Filename.concat "checkpoints" "quick.ckpt")
    in
    let before = Digest.file quick in
    ignore (press_as ~base_path "dos-test" "a");
    refused_before_any_effect "an empty name" (save_as ~base_path "");
    check string "quick is as it was" before (Digest.file quick))
;;

(* ---------- autosave ---------- *)

let autosave_field result =
  match member "autosave" (Tool_result.data result) with
  | Some a -> a
  | None -> fail (Printf.sprintf "no autosave in %s" (Tool_result.message result))
;;

let autosave_saved result = member "saved" (autosave_field result) = Some (`Bool true)

let autosave_file ~base_path = Filename.concat (checkpoints_dir ~base_path) "autosave.ckpt"

let offered_steps result =
  match member "steps" (autosave_field result) with
  | Some (`Int n) -> n
  | _ -> fail (Printf.sprintf "the autosave names no step count in %s" (Tool_result.message result))
;;

let test_autosave_written_after_a_successful_step () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let stepped = dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] in
    check bool "the step succeeds" true (is_completed stepped);
    check bool "and reports the autosave as saved" true (autosave_saved stepped);
    let before_steps = int_field "steps" stepped in
    let restored = restore_as ~base_path "autosave" in
    check bool "the autosave slot restores" true (is_completed restored);
    check int "at the same step count" before_steps (int_field "steps" restored))
;;

(* Every tool that moves the guest ends in the one lane tail that autosaves,
   but a tool that stopped calling it would still pass every other test. Each
   case removes the file the boot wrote, so only this call can bring it back. *)
let test_every_tool_that_moves_the_guest_autosaves () =
  let saves name tool args =
    with_workspace (fun base_path ->
      install_program ~base_path "echo.com" echo_com;
      boot ~base_path "echo.com";
      Sys.remove (autosave_file ~base_path);
      let result = dispatch ~base_path tool args in
      check bool (name ^ " succeeds") true (is_completed result);
      check bool (name ^ " reports the autosave as saved") true (autosave_saved result);
      check bool (name ^ " left the file") true (Sys.file_exists (autosave_file ~base_path)))
  in
  saves "step" "masc_dos_step" [ ("steps", `Int 1_000) ];
  saves "press" "masc_dos_press" [ ("keys", `List [ `String "a" ]) ];
  saves "type" "masc_dos_type" [ ("text", `String "a") ];
  saves "click" "masc_dos_click" [ ("x", `Int 1); ("y", `Int 1); ("buttons", `Int 1) ]
;;

(* Reads a slot's step count through [Machine_checkpoint] directly, the way
   [Dos_lane.lookup_autosave] reads [autosave_slot] -- never through
   [masc_dos_restore], which would itself start a new incarnation and make
   "the same incarnation's second autosave" a different scenario than the one
   being checked. *)
let steps_in_slot ~base_path slot_name =
  match Machine_checkpoint.slot_of_string slot_name with
  | Error message -> fail message
  | Ok slot ->
    (match
       Machine_checkpoint.read_meta ~dir:(checkpoints_dir ~base_path) slot
         ~machine:Machine_checkpoint.Dos ~format:Dos_lane.checkpoint_format
     with
     | Error e -> fail (Machine_checkpoint.error_to_string e)
     | Ok { meta; _ } ->
       (match member "steps" meta with
        | Some (`Int n) -> n
        | _ -> fail "the checkpoint's meta names no step count"))
;;

(* A restart looks like a fresh [masc_dos_load]: a new incarnation in memory
   that has kept nothing yet, and the previous incarnation's autosave still on
   disk at the one slot everything writes to. With nothing in
   autosave-prev the new machine's first write moves that file there instead of
   overwriting it, and no consent is asked because nothing is discarded. *)
let test_a_load_keeps_the_previous_incarnations_autosave_in_autosave_prev () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let stepped = dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] in
    let steps_before_restart = int_field "steps" stepped in
    let prev_file = Filename.concat (checkpoints_dir ~base_path) "autosave-prev.ckpt" in
    check bool "no autosave-prev before a restart" false (Sys.file_exists prev_file);
    let reloaded =
      dispatch ~base_path "masc_dos_load" [ ("program", `String "echo.com") ]
    in
    check bool "the reload succeeds" true (is_completed reloaded);
    check bool "the previous incarnation's autosave moved to autosave-prev" true
      (Sys.file_exists prev_file);
    check bool "the new incarnation's own load autosaved too" true (autosave_saved reloaded);
    check int "autosave-prev holds the step count from before the restart"
      steps_before_restart (steps_in_slot ~base_path "autosave-prev");
    (* A second autosave by the same (new) incarnation is its own history
       replacing its own history: [autosave-prev] does not move again. *)
    ignore (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] : Tool_result.result);
    check int "and a later autosave by the same incarnation leaves it alone"
      steps_before_restart (steps_in_slot ~base_path "autosave-prev"))
;;

let prev_file ~base_path = Filename.concat (checkpoints_dir ~base_path) "autosave-prev.ckpt"

let object_field name result =
  match member name (Tool_result.data result) with
  | Some (`Assoc _ as fields) -> fields
  | Some _ | None -> fail (Printf.sprintf "no %s object in %s" name (Tool_result.message result))
;;

(* A third start used to replace autosave-prev with a fresh boot, so the
   campaign the second start had moved there was gone without anyone having
   asked for that. The first start asks nothing: autosave-prev was empty and
   the campaign moved into it. *)
let ambiguous_consents =
  let key = "discard_previous_autosave" in
  [ [ key, `String "true" ]
  ; [ key, `Bool true; key, `Bool false ]
  ; [ key, `Bool true; key, `Bool true ]
  ]
;;

let test_a_load_that_would_discard_the_previous_autosave_is_refused () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let stepped = dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] in
    let campaign_steps = int_field "steps" stepped in
    let program = ("program", `String "echo.com") in
    let second = dispatch ~base_path "masc_dos_load" [ program ] in
    check bool "a load that discards nothing needs no consent" true (is_completed second);
    let boot_steps = int_field "steps" second in
    check int "and the campaign is in autosave-prev" campaign_steps
      (steps_in_slot ~base_path "autosave-prev");
    let autosave_before = Digest.file (autosave_file ~base_path)
    and previous_before = Digest.file (prev_file ~base_path) in
    let machine = (mark ()).Dos_lane.incarnation in
    let check_untouched name =
      check string (name ^ ": the autosave is byte for byte as it was") autosave_before
        (Digest.file (autosave_file ~base_path));
      check string (name ^ ": autosave-prev is byte for byte as it was") previous_before
        (Digest.file (prev_file ~base_path));
      check string (name ^ ": the running machine is the same one") machine
        (mark ()).Dos_lane.incarnation
    in
    let default_refusal = dispatch ~base_path "masc_dos_load" [ program ] in
    refused_before_any_effect "a load with no consent" default_refusal;
    let discarded = object_field "would_discard" default_refusal in
    check bool "the refusal names the slot it would empty" true
      (member "slot" discarded = Some (`String "autosave-prev"));
    check bool "the program it holds" true (member "program" discarded = Some (`String "echo.com"));
    check bool "and the step count it would discard" true
      (member "steps" discarded = Some (`Int campaign_steps));
    let moved = object_field "moves_to_previous" default_refusal in
    check bool "it also names the autosave that moves in" true
      (member "slot" moved = Some (`String "autosave") && member "steps" moved = Some (`Int boot_steps));
    check_untouched "no consent";
    let explicit_refusal =
      dispatch ~base_path "masc_dos_load" [ program; ("discard_previous_autosave", `Bool false) ]
    in
    refused_before_any_effect "a load that declines to discard" explicit_refusal;
    check_untouched "declined";
    List.iter
      (fun fields ->
        refused_before_any_effect "ambiguous load consent"
          (dispatch ~base_path "masc_dos_load" (program :: fields));
        check_untouched "ambiguous load consent")
      ambiguous_consents;
    check bool "listing the inventory is not a load" true
      (is_completed (dispatch ~base_path "masc_dos_load" []));
    let consented =
      dispatch ~base_path "masc_dos_load" [ program; ("discard_previous_autosave", `Bool true) ]
    in
    check bool "with consent the load goes through" true (is_completed consented);
    check int "and the autosave that was current is in autosave-prev" boot_steps
      (steps_in_slot ~base_path "autosave-prev"))
;;

(* An unreadable file counts as there: it may hold the only copy of a
   campaign. Alone in autosave it moves to autosave-prev byte for byte; in
   autosave-prev it is what the next start would discard. *)
let test_an_unreadable_autosave_file_is_kept_or_asked_about () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    mkdir_p (checkpoints_dir ~base_path);
    write_file (autosave_file ~base_path) "not a checkpoint";
    let moved = dispatch ~base_path "masc_dos_load" [ ("program", `String "echo.com") ] in
    check bool "an unreadable autosave alone needs no consent" true (is_completed moved);
    check string "and moves to autosave-prev as it was" "not a checkpoint"
      (In_channel.with_open_bin (prev_file ~base_path) In_channel.input_all);
    eject ();
    write_file (prev_file ~base_path) "damaged";
    let refused = dispatch ~base_path "masc_dos_load" [ ("program", `String "echo.com") ] in
    refused_before_any_effect "a load over an unreadable autosave-prev" refused;
    check bool "the refusal carries the reason" true
      (member "unreadable" (object_field "would_discard" refused) <> None);
    check string "and the file is as it was" "damaged"
      (In_channel.with_open_bin (prev_file ~base_path) In_channel.input_all);
    let consented =
      dispatch ~base_path "masc_dos_load"
        [ ("program", `String "echo.com"); ("discard_previous_autosave", `Bool true) ]
    in
    check bool "with consent it loads" true (is_completed consented))
;;

(* A call refused before anything ran leaves the previous autosave as it was.
   The boot's file is removed first, so a write by a refused call would show
   up as a file that should not be there, not as an unchanged one. *)
let test_a_refused_call_writes_no_autosave () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~agent:"liu-bei" ~base_path "echo.com";
    Sys.remove (autosave_file ~base_path);
    let writes_nothing name result =
      check bool (name ^ " is refused") false (is_completed result);
      check bool (name ^ " wrote nothing") false (Sys.file_exists (autosave_file ~base_path))
    in
    writes_nothing "another player's press"
      (dispatch ~base_path ~agent:"cao-cao" "masc_dos_press" [ ("keys", `List [ `String "a" ]) ]);
    writes_nothing "the holder's press with no keys"
      (dispatch ~base_path ~agent:"liu-bei" "masc_dos_press" [ ("keys", `List []) ]);
    eject ();
    writes_nothing "a step with no machine" (dispatch ~base_path "masc_dos_step" []))
;;

(* wait: mov ah,0 / int 16h / or ax,ax / jz wait / loadall: polls for a key
   the way [echo_com] does (INT 16h does not block), then faults. The machine a
   fault leaves faults again on its next step, so it must not replace the
   autosave a Keeper can still resume. *)
let test_a_fault_leaves_the_last_good_autosave () =
  with_workspace (fun base_path ->
    install_program ~base_path "key-then-fault.com"
      ("\xb4\x00\xcd\x16\x09\xc0\x74\xf8" ^ unimplemented);
    let booted = load ~base_path "key-then-fault.com" in
    check bool "the load settles on the key wait" true (is_completed booted);
    let steps_at_boot = int_field "steps" booted in
    let faulted =
      dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "a" ]) ]
    in
    (match faulted with
     | Tool_result.Failed { Tool_result.class_ = Tool_result.Runtime_failure;
                            effect_disposition = Tool_result.Effect_outcome_unknown;
                            message; _ } ->
       check bool "the press says that a restart does not bring the machine back" true
         (contains "a restart loads no machine by itself" message)
     | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
       fail "the press should reach the fault, and its effect is unknown");
    check bool "and does not report an autosave of its own" true
      (member "autosave" (Tool_result.data faulted) = None);
    eject ();
    check int "the autosave on file is the one from before the fault" steps_at_boot
      (offered_steps (dispatch ~base_path "masc_dos_screen" [])))
;;

(* A program that has exited has nothing to resume. Its exit step would
   replace the last state a Keeper could pick up mid-game. *)
let test_an_exited_program_does_not_replace_the_autosave () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let booted = load ~base_path "hello.com" in
    let steps_at_boot = int_field "steps" booted in
    let pressed = dispatch ~base_path "masc_dos_press" [ ("keys", `List [ `String "a" ]) ] in
    check bool "the press succeeds" true (is_completed pressed);
    check bool "the program exited" true
      (member "exited" (Tool_result.data pressed) = Some (`Bool true));
    check bool "and the answer has no autosave field" true
      (member "autosave" (Tool_result.data pressed) = None);
    eject ();
    check int "the autosave on file is the one from before the exit" steps_at_boot
      (offered_steps (dispatch ~base_path "masc_dos_screen" [])))
;;

let test_no_autosave_offered_when_nothing_ever_ran () =
  with_workspace (fun base_path ->
    List.iter
      (fun (include_frame, include_ints) ->
         let args =
           [ "include_frame", `Bool include_frame; "include_ints", `Bool include_ints ]
         in
         let result = dispatch ~base_path "masc_dos_screen" args in
         check bool "no machine" false (is_completed result);
         check bool "and nothing to offer" true
           (member "autosave" (Tool_result.data result) = None);
         (* Tool_bridge drops only a Null data field from the model-facing
            message, so every plain refusal must leave it absent. *)
         check bool "and the refusal carries no data envelope at all" true
           (Tool_result.data result = `Null))
      [ (true, false); (true, true); (false, false); (false, true) ])
;;

let test_a_failed_autosave_does_not_fail_the_call () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    let checkpoints_dir = checkpoints_dir ~base_path in
    mkdir_p (Filename.dirname checkpoints_dir);
    write_file checkpoints_dir "a file where the checkpoints directory would be";
    let loaded = load ~base_path "echo.com" in
    check bool "the load still succeeds" true (is_completed loaded);
    let autosave = autosave_field loaded in
    check bool "reports the write as failed" true (member "saved" autosave = Some (`Bool false));
    check bool "and says why" true (member "reason" autosave <> None))
;;

(* The step at which the autosave was written, read the way a caller does once
   no machine is loaded. *)
let steps_saved ~base_path =
  eject ();
  match member "steps" (autosave_field (dispatch ~base_path "masc_dos_screen" [])) with
  | Some (`Int steps) -> steps
  | _ -> fail "no autosave is offered"
;;

(* A person who holds a key sends calls that all end with it down. Whatever
   ends that, the autosave has what the program did meanwhile. *)
let hold ~base_path frames =
  dispatch ~base_path "masc_dos_press"
    [ ("keys", `List [ `String "x" ]); ("hold_frames", `Int frames); ("frames", `Int frames) ]
;;

let held_then ~base_path ends =
  install_program ~base_path "keys.com" key_watcher_com;
  boot ~base_path "keys.com";
  let held = hold ~base_path 30 in
  check bool "half a second of holding writes no autosave" true
    (member "autosave" (Tool_result.data held) = None);
  ends ();
  check int "the autosave is where the hold ended" (int_field "steps" held) (steps_saved ~base_path)
;;

let test_a_controller_handed_on_saves_what_a_hold_did () =
  with_workspace (fun base_path ->
    held_then ~base_path (fun () ->
      let passed = dispatch ~base_path "masc_dos_pass" [ ("to", `String "sun-quan") ] in
      check bool "passed" true (is_completed passed)))
;;

let test_a_holder_who_left_has_what_a_hold_did_saved () =
  with_workspace (fun base_path ->
    held_then ~base_path (fun () ->
      match Dos_lane.release_left ~holder:"dos-test" ~announce:ignore with
      | Ok released -> check bool "released" true released
      | Error error -> fail (Dos_lane.error_to_string error)))
;;

let test_a_missing_final_release () =
  with_workspace (fun base_path ->
    install_program ~base_path "keys.com" key_watcher_com;
    boot ~base_path "keys.com";
    let down () = dispatch ~base_path "masc_dos_press"
      [ "keys", `List [ `String "x" ]; "hold_frames", `Int 5; "frames", `Int 5;
        "hold_id", `String "window" ] in
    let at instant = Dos_lane.expire_hold ~now:(fun () -> instant) in
    let deadline () =
      match at Mtime.min_stamp with
      | Some remaining -> Mtime.of_uint64_ns (Mtime.Span.to_uint64_ns remaining)
      | None -> fail "a named hold has no deadline"
    in
    ignore (down () : Tool_result.result);
    let first = deadline () in
    let latest = down () in
    let renewed = deadline () in
    check bool "the previous deadline cannot release the renewed press" true (Option.is_some (at first));
    check bool "without a final POST the hold ends at its own deadline" true (Option.is_none (at renewed));
    check bool "nothing remains to expire" true (Option.is_none (at Mtime.max_stamp));
    let screen = dispatch ~base_path "masc_dos_screen" [] in
    check int "no game time passed" (int_field "steps" latest) (int_field "steps" screen);
    check int "the last piece is in the autosave" (int_field "steps" latest) (steps_saved ~base_path))
;;

let test_a_long_hold_is_saved_every_second () =
  with_workspace (fun base_path ->
    install_program ~base_path "keys.com" key_watcher_com;
    boot ~base_path "keys.com";
    let saved () = member "autosave" (Tool_result.data (hold ~base_path 40)) <> None in
    let first = saved () in
    let second = saved () in
    let third = saved () in
    let fourth = saved () in
    check (list bool) "calls of two thirds of a second" [ false; true; false; true ]
      [ first; second; third; fourth ])
;;

let test_no_machine_names_the_autosave_after_an_eject () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~agent:"liu-bei" ~base_path "echo.com";
    eject ();
    let names_it name result =
      check bool (name ^ " is refused: no machine") false (is_completed result);
      check bool (name ^ " points at the autosave") true
        (contains "autosave" (Tool_result.message result));
      let autosave = autosave_field result in
      check bool (name ^ " names the program") true
        (member "program" autosave = Some (`String "echo.com"));
      check bool (name ^ " names who saved it") true
        (member "saved_by" autosave = Some (`String "liu-bei"));
      check bool (name ^ " names how to resume") true
        (match member "resume" autosave with
         | Some (`String s) -> contains "masc_machine_restore" s && contains "autosave" s
         | _ -> false)
    in
    names_it "screen" (dispatch ~base_path "masc_dos_screen" []);
    names_it "peek" (dispatch ~base_path "masc_dos_peek" [ ("address", `String "0") ]))
;;

(* With no machine loaded the autosave is the way back: [masc_dos_restore]
   works with no machine loaded. The guidance is a value first and a sentence
   second, so the order the sentence gives is the order of the constructor,
   not of some string edit. The previous autosave is part of the value: it is
   what a load would discard, and the only thing left to resume when the
   autosave is gone. *)
let held_lookup ?(program = "echo.com") steps =
  Dos_lane.Autosave { Dos_lane.program; steps; saved_by = "liu-bei"; mtime = 1.0 }
;;

let discards_of = function
  | Dos_tools.Restore_autosave { discards; _ } | Dos_tools.Unreadable_autosave { discards; _ }
  | Dos_tools.Restore_failed_at_start { discards; _ } ->
    discards
  | Dos_tools.Restore_previous_autosave _ | Dos_tools.Unreadable_previous_autosave _
  | Dos_tools.Load_a_program -> None
;;

let test_no_machine_guidance_leads_with_the_autosave () =
  let guide current previous =
    Dos_tools.no_machine_guidance ~start_failure:None { Dos_tools.current; previous }
  in
  (match guide (held_lookup 120) Dos_lane.No_autosave with
   | Dos_tools.Restore_autosave { autosave; discards = None } ->
     check string "restore names the program" "echo.com" autosave.Dos_lane.program;
     check int "and its steps" 120 autosave.Dos_lane.steps
   | Dos_tools.Restore_autosave { discards = Some _; _ } ->
     fail "with autosave-prev empty nothing is discarded"
   | Dos_tools.Unreadable_autosave _ | Dos_tools.Restore_previous_autosave _
   | Dos_tools.Unreadable_previous_autosave _ | Dos_tools.Restore_failed_at_start _ | Dos_tools.Load_a_program ->
     fail "a readable autosave must lead with a restore");
  (match guide (held_lookup 120) (held_lookup 90) with
   | Dos_tools.Restore_autosave { autosave; discards = Some (Dos_lane.Held previous) } ->
     check int "the autosave is still what resumes" 120 autosave.Dos_lane.steps;
     check int "autosave-prev is what a load would discard" 90 previous.Dos_lane.steps
   | Dos_tools.Restore_autosave _ | Dos_tools.Unreadable_autosave _
   | Dos_tools.Restore_previous_autosave _ | Dos_tools.Unreadable_previous_autosave _
   | Dos_tools.Restore_failed_at_start _ | Dos_tools.Load_a_program -> fail "a readable autosave-prev is at stake");
  (match discards_of (guide (held_lookup 120) (Dos_lane.Autosave_unreadable "damaged")) with
   | Some (Dos_lane.Held_unreadable reason) ->
     check string "with the reason" "damaged" reason
   | Some (Dos_lane.Held _) | None -> fail "an unreadable autosave-prev is still at stake");
  (match guide (Dos_lane.Autosave_unreadable "damaged") Dos_lane.No_autosave with
   | Dos_tools.Unreadable_autosave { reason = "damaged"; discards = None } -> ()
   | Dos_tools.Unreadable_autosave _ | Dos_tools.Restore_autosave _
   | Dos_tools.Restore_previous_autosave _ | Dos_tools.Unreadable_previous_autosave _
   | Dos_tools.Restore_failed_at_start _ | Dos_tools.Load_a_program -> fail "an unreadable autosave cannot be restored");
  (match discards_of (guide (Dos_lane.Autosave_unreadable "damaged") (held_lookup 90)) with
   | Some (Dos_lane.Held previous) -> check int "autosave-prev is at stake" 90 previous.Dos_lane.steps
   | Some (Dos_lane.Held_unreadable _) | None -> fail "a readable autosave-prev is at stake");
  (match guide Dos_lane.No_autosave (held_lookup 90) with
   | Dos_tools.Restore_previous_autosave status ->
     check int "with only autosave-prev left, it is what resumes" 90 status.Dos_lane.steps
   | Dos_tools.Restore_autosave _ | Dos_tools.Unreadable_autosave _
   | Dos_tools.Unreadable_previous_autosave _ | Dos_tools.Restore_failed_at_start _ | Dos_tools.Load_a_program ->
     fail "autosave-prev alone must lead with its restore");
  (match guide Dos_lane.No_autosave (Dos_lane.Autosave_unreadable "damaged") with
   | Dos_tools.Unreadable_previous_autosave "damaged" -> ()
   | Dos_tools.Unreadable_previous_autosave _ | Dos_tools.Restore_autosave _
   | Dos_tools.Unreadable_autosave _ | Dos_tools.Restore_previous_autosave _
   | Dos_tools.Restore_failed_at_start _ | Dos_tools.Load_a_program -> fail "an unreadable autosave-prev alone is reported as such");
  match guide Dos_lane.No_autosave Dos_lane.No_autosave with
  | Dos_tools.Load_a_program -> ()
  | Dos_tools.Restore_autosave _ | Dos_tools.Unreadable_autosave _
  | Dos_tools.Restore_failed_at_start _ | Dos_tools.Restore_previous_autosave _
  | Dos_tools.Unreadable_previous_autosave _ ->
    fail "with nothing saved, loading is the only way forward"
;;

(* A start that could not restore the autosave it still finds: the guidance
   gives the reason and does not lead with that restore again. *)
let test_no_machine_guidance_after_a_failed_start () =
  let guide current previous =
    Dos_tools.no_machine_guidance ~start_failure:(Some "cut short") { Dos_tools.current; previous }
  in
  (match guide (held_lookup 120) (held_lookup 90) with
   | Dos_tools.Restore_failed_at_start { reason; discards = Some (Dos_lane.Held previous) } ->
     check string "the start's reason" "cut short" reason;
     check int "and what a load would discard" 90 previous.Dos_lane.steps
   | Dos_tools.Restore_failed_at_start _ | Dos_tools.Restore_autosave _
   | Dos_tools.Unreadable_autosave _ | Dos_tools.Restore_previous_autosave _
   | Dos_tools.Unreadable_previous_autosave _ | Dos_tools.Load_a_program ->
     fail "a readable autosave the start could not restore is not offered again");
  match guide (Dos_lane.Autosave_unreadable "damaged") Dos_lane.No_autosave with
  | Dos_tools.Unreadable_autosave { reason = "damaged"; discards = None } -> ()
  | Dos_tools.Unreadable_autosave _ | Dos_tools.Restore_failed_at_start _
  | Dos_tools.Restore_autosave _ | Dos_tools.Restore_previous_autosave _
  | Dos_tools.Unreadable_previous_autosave _ | Dos_tools.Load_a_program ->
    fail "an unreadable autosave is reported with its own reason"
;;

(* With both autosave files on disk, so that the command named here is one a
   consent rule could refuse: it is not, because restoring the autosave
   discards nothing, and autosave-prev is untouched by its first save. *)
let test_a_refusal_with_no_machine_carries_the_restore_command () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    ignore (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] : Tool_result.result);
    ignore (dispatch ~base_path "masc_dos_load" [ ("program", `String "echo.com") ] : Tool_result.result);
    eject ();
    let previous = Digest.file (prev_file ~base_path) in
    let refused = dispatch ~base_path "masc_dos_screen" [] in
    refused_before_any_effect "a screen with no machine" refused;
    check bool "the data names the restore command" true
      (member "resume" (autosave_field refused)
       = Some (`String "masc_machine_restore machine=dos slot=autosave"));
    (* The command the refusal names works as named, with no machine loaded. *)
    check bool "and that command restores" true
      (is_completed (dispatch ~base_path "masc_dos_restore" [ ("slot", `String "autosave") ]));
    ignore (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] : Tool_result.result);
    check string "and its first save leaves autosave-prev as it was" previous
      (Digest.file (prev_file ~base_path)))
;;

(* Right after a restart with only autosave-prev left: the refusal names it
   and the command it names works with no consent, because the restored machine
   already holds what the next save would replace. *)
let test_a_refusal_with_only_autosave_prev_left_names_it () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let campaign_steps = int_field "steps" (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ]) in
    ignore (dispatch ~base_path "masc_dos_load" [ ("program", `String "echo.com") ] : Tool_result.result);
    eject ();
    Sys.remove (autosave_file ~base_path);
    let refused = dispatch ~base_path "masc_dos_screen" [] in
    refused_before_any_effect "a screen with no machine" refused;
    check bool "there is no autosave to name" true (member "autosave" (Tool_result.data refused) = None);
    let previous = object_field "previous_autosave" refused in
    check bool "autosave-prev is named with its steps" true
      (member "steps" previous = Some (`Int campaign_steps));
    check bool "and the command that resumes it" true
      (member "resume" previous = Some (`String "masc_machine_restore machine=dos slot=autosave-prev"));
    let resumed =
      dispatch ~base_path "masc_dos_restore" [ ("slot", `String "autosave-prev") ]
    in
    check bool "which asks for nothing" true (is_completed resumed);
    check int "and brings the campaign back" campaign_steps (int_field "steps" resumed))
;;

(* The second way to lose the campaign: autosave A, restore a named slot, run,
   restore it again, run. The second run's first save replaced the copy of A. *)
let test_restore_asks_before_discarding_the_previous_autosave () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    let campaign_steps = int_field "steps" (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ]) in
    check bool "the named slot saves" true (is_completed (save_as ~base_path "quick"));
    let restore_quick args =
      dispatch ~base_path "masc_dos_restore" (("slot", `String "quick") :: args)
    in
    check bool "the first restore asks nothing: autosave-prev is empty" true
      (is_completed (restore_quick []));
    ignore (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] : Tool_result.result);
    check int "and its first save moved the campaign to autosave-prev" campaign_steps
      (steps_in_slot ~base_path "autosave-prev");
    let autosave_before = Digest.file (autosave_file ~base_path)
    and previous_before = Digest.file (prev_file ~base_path) in
    let machine = (mark ()).Dos_lane.incarnation in
    let refused = restore_quick [] in
    refused_before_any_effect "a second restore with no consent" refused;
    check bool "the refusal names the campaign it would discard" true
      (member "steps" (object_field "would_discard" refused) = Some (`Int campaign_steps));
    List.iter
      (fun fields -> refused_before_any_effect "ambiguous restore consent" (restore_quick fields))
      ambiguous_consents;
    check string "the autosave is byte for byte as it was" autosave_before
      (Digest.file (autosave_file ~base_path));
    check string "autosave-prev is byte for byte as it was" previous_before
      (Digest.file (prev_file ~base_path));
    check string "the running machine is the same one" machine (mark ()).Dos_lane.incarnation;
    check bool "a restore that declines is refused too" false
      (is_completed (restore_quick [ ("discard_previous_autosave", `Bool false) ]));
    check bool "a slot that does not exist is reported, not asked about" true
      (contains "never-saved"
         (Tool_result.message
            (dispatch ~base_path "masc_dos_restore" [ ("slot", `String "never-saved") ])));
    (* The autosave's machine carries on writing the autosave, as uninterrupted
       play does, so it asks nothing and the campaign stays in autosave-prev. *)
    check bool "a restore of the autosave asks nothing" true
      (is_completed (dispatch ~base_path "masc_dos_restore" [ ("slot", `String "autosave") ]));
    ignore (dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1_000) ] : Tool_result.result);
    check string "and its save leaves autosave-prev byte for byte as it was" previous_before
      (Digest.file (prev_file ~base_path));
    check bool "with consent the restore goes through" true
      (is_completed (restore_quick [ ("discard_previous_autosave", `Bool true) ])))
;;

let test_inventory_names_the_autosave () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    eject ();
    let listing = dispatch ~base_path "masc_dos_load" [] in
    check bool "listing succeeds" true (is_completed listing);
    check bool "and names the program it holds" true
      (member "program" (autosave_field listing) = Some (`String "echo.com")))
;;

(* A file that is there but will not read is not "no autosave": the next call
   that runs the guest would replace it without anyone having been told. *)
let test_a_damaged_autosave_is_named_not_hidden () =
  with_workspace (fun base_path ->
    mkdir_p (checkpoints_dir ~base_path);
    write_file (autosave_file ~base_path) "not a checkpoint";
    let screen = dispatch ~base_path "masc_dos_screen" [] in
    check bool "still no machine" false (is_completed screen);
    check bool "the message says the file cannot be read" true
      (contains "cannot read" (Tool_result.message screen));
    check bool "and the data carries the reason" true
      (member "unreadable" (autosave_field screen) <> None);
    let listing = dispatch ~base_path "masc_dos_load" [] in
    check bool "the inventory names it too" true
      (member "unreadable" (autosave_field listing) <> None))
;;

(* An autosave whose outer checkpoint format and meta are valid but whose inner
   Dos_snapshot format version is unsupported must be reported as unreadable
   rather than advertised as resumable (#39960). *)
let test_an_autosave_with_unsupported_snapshot_format_is_unreadable () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    eject ();
    let dir = checkpoints_dir ~base_path in
    let { Machine_checkpoint.header; meta; machine_bytes } =
      match
        Machine_checkpoint.read ~dir Dos_lane.autosave_slot
          ~machine:Machine_checkpoint.Dos ~format:Dos_lane.checkpoint_format
      with
      | Ok checkpoint -> checkpoint
      | Error e -> fail (Machine_checkpoint.error_to_string e)
    in
    let magic = "OCAML-DOS-SNAPSHOT\000" in
    let magic_len = String.length magic in
    let current_format = Int64.to_int (String.get_int64_be machine_bytes magic_len) in
    let bumped = Bytes.of_string machine_bytes in
    Bytes.set_int64_be bumped magic_len (Int64.of_int (current_format + 1));
    (match
       Machine_checkpoint.write ~dir Dos_lane.autosave_slot header
         ~meta:(Machine_checkpoint.Meta.of_json meta)
         ~machine_bytes:(Bytes.to_string bumped)
     with
     | Ok () -> ()
     | Error message -> fail message);
    (match Dos_lane.lookup_autosave ~dir with
     | Dos_lane.Autosave_unreadable reason ->
       check bool "unreadable reason names the unsupported format" true
         (contains (Printf.sprintf "format %d" (current_format + 1)) reason)
     | Dos_lane.No_autosave | Dos_lane.Autosave _ ->
       fail "lookup_autosave treated an unsupported inner snapshot format as readable");
    let screen = dispatch ~base_path "masc_dos_screen" [] in
    check bool "still no machine" false (is_completed screen);
    check bool "screen does not advertise resuming an unreadable snapshot format" false
      (contains "resume with masc_machine_restore" (Tool_result.message screen));
    check bool "screen reports that the autosave cannot be read" true
      (contains "cannot read" (Tool_result.message screen));
    check bool "autosave field carries unreadable reason" true
      (member "unreadable" (autosave_field screen) <> None);
    check bool "autosave field omits resume command" true
      (member "resume" (autosave_field screen) = None))
;;

let restore_stages ~base_path =
  let dir = Dos_tools.dos_dir ~base_path in
  Sys.readdir dir |> Array.to_list
  |> List.filter (fun name -> String.starts_with ~prefix:".restore-ledger-" name)
  |> List.map (Filename.concat dir)

let prepare_restore_fixture ~base_path slot =
  Dos_lane.prepare_restore ~dir:(checkpoints_dir ~base_path) ~slot
    ~previous_autosave:Dos_lane.Discard_previous_autosave ~ledger_dir:(Dos_tools.dos_dir ~base_path)
    ~saves_dir_of:(Dos_tools.saves_dir ~base_path)

let test_restore_stages_before_admission_and_cleans_refusal () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    check bool "fixture writes a nonempty input ledger" true
      (Tool_result.is_success (dispatch ~base_path "masc_dos_press" ["keys",`List [`String "a"]]));
    ignore (save_as ~base_path "staged");
    let ledger = Filename.concat (Dos_tools.dos_dir ~base_path) "ledger.jsonl" in
    let original = In_channel.with_open_bin ledger In_channel.input_all in
    check bool "staged fixture ledger has input bytes" true (String.length original > 0);
    let before = mark () in
    (match prepare_restore_fixture ~base_path (Machine_checkpoint.slot_of_string "staged"
       |> function Ok slot -> slot | Error detail -> fail detail) with
     | Ok prepared ->
        (match restore_stages ~base_path with
         | [path] -> check string "full ledger is already staged before credential admission"
             original (In_channel.with_open_bin path In_channel.input_all)
         | _ -> fail "expected one owned staging file");
        (* The admission the commit would run under refused, so the caller
           discards the preparation instead of committing it. *)
        Dos_lane.discard_prepared_restore prepared
     | Error error -> fail (Dos_lane.error_to_string error));
    check (list string) "refusal discards staged ledger" [] (restore_stages ~base_path);
    check string "installed ledger retained" original (In_channel.with_open_bin ledger In_channel.input_all);
    check int "refusal leaves machine untouched" before.count (mark ()).count)
;;

let test_prepared_restore_uses_snapshot_and_rechecks_controller () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    ignore (save_as ~base_path "prepared");
    let slot = match Machine_checkpoint.slot_of_string "prepared" with
      | Ok slot -> slot | Error detail -> fail detail in
    let prepared = match Dos_lane.prepare_restore ~dir:(checkpoints_dir ~base_path) ~slot
        ~previous_autosave:Dos_lane.Discard_previous_autosave ~ledger_dir:(Dos_tools.dos_dir ~base_path)
        ~saves_dir_of:(Dos_tools.saves_dir ~base_path) with
      | Ok value -> value | Error error -> fail (Dos_lane.error_to_string error) in
    Fun.protect ~finally:(fun () -> Dos_lane.discard_prepared_restore prepared) (fun () ->
    check int "preparation owns one unique staging file" 1 (List.length (restore_stages ~base_path));
    write_file (Machine_checkpoint.path ~dir:(checkpoints_dir ~base_path) slot) "replaced after preparation";
    (match Dos_lane.commit_restore ~who:"other" prepared ~announce:ignore with
     | Error (Dos_lane.Held_by _) -> ()
     | Error error -> fail (Dos_lane.error_to_string error)
     | Ok _ -> fail "prepared restore ignored current controller");
    (match Dos_lane.commit_restore ~who:"dos-test" prepared ~announce:ignore with
     | Ok _ -> () | Error error -> fail (Dos_lane.error_to_string error));
    let after = mark () in
    (match Dos_lane.commit_restore ~who:"dos-test" prepared ~announce:ignore with
     | Error (Dos_lane.Invalid_request _) -> ()
     | Error error -> fail (Dos_lane.error_to_string error)
     | Ok _ -> fail "prepared mutable guest was installed twice");
    check int "consumed preparation cannot replace current screen" after.count (mark ()).count;
    Dos_lane.discard_prepared_restore prepared;
    Dos_lane.discard_prepared_restore prepared;
    check (list string) "commit/discard never leaves or removes installed ledger" [] (restore_stages ~base_path);
    check bool "installed ledger survives repeated cleanup" true
      (Sys.file_exists (Filename.concat (Dos_tools.dos_dir ~base_path) "ledger.jsonl"))))
;;

let test_prepared_restore_refuses_a_slot_saved_again () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~base_path "echo.com";
    ignore (save_as ~base_path "raced");
    let slot = match Machine_checkpoint.slot_of_string "raced" with
      | Ok slot -> slot | Error detail -> fail detail in
    let prepare () = match prepare_restore_fixture ~base_path slot with
      | Ok value -> value | Error error -> fail (Dos_lane.error_to_string error) in
    let raced = prepare () in
    Fun.protect ~finally:(fun () -> Dos_lane.discard_prepared_restore raced) (fun () ->
      (* A lane save lands on the prepared slot between preparation and commit:
         installing the older prepared bytes would fit neither serial order. *)
      check bool "concurrent save of the same slot succeeds" true
        (Tool_result.is_success (save_as ~base_path "raced"));
      let before = mark () in
      (match Dos_lane.commit_restore ~who:"dos-test" raced ~announce:ignore with
       | Error (Dos_lane.Invalid_request _) -> ()
       | Error error -> fail (Dos_lane.error_to_string error)
       | Ok _ -> fail "a restore installed bytes older than its slot");
      check int "refused restore leaves the current machine" before.count (mark ()).count;
      check (list string) "refused restore leaves no stage" [] (restore_stages ~base_path));
    let other = prepare () in
    Fun.protect ~finally:(fun () -> Dos_lane.discard_prepared_restore other) (fun () ->
      check bool "a save to another slot succeeds" true
        (Tool_result.is_success (save_as ~base_path "elsewhere"));
      match Dos_lane.commit_restore ~who:"dos-test" other ~announce:ignore with
      | Ok _ -> ()
      | Error error -> fail ("another slot's save refused the restore: " ^ Dos_lane.error_to_string error)))
;;

let suites =
  [ ( "checkpoints"
    , [ test_case "save outlives machine" `Quick test_a_save_outlives_its_machine
      ; test_case "save over inventory" `Quick
            test_a_save_is_mounted_over_the_inventory_copy
      ; test_case "save not written" `Quick test_a_save_that_cannot_be_written_is_reported
      ; test_case "prepared restore snapshots bytes and rechecks ownership" `Quick test_prepared_restore_uses_snapshot_and_rechecks_controller
      ; test_case "prepared restore refuses a slot saved again" `Quick test_prepared_restore_refuses_a_slot_saved_again
      ; test_case "checkpoint round trip" `Quick
            test_a_restored_machine_plays_on_as_if_never_stopped
      ; test_case "restore is a new incarnation" `Quick test_a_restore_is_a_new_incarnation
      ; test_case "ledger continues" `Quick test_the_ledger_continues_from_the_checkpoint
      ; test_case "restore leaves saves" `Quick test_a_restore_leaves_the_saves_directory
      ; test_case "restore refusals and listing" `Quick test_restore_refusals_and_listing
      ; test_case "restore schemas name the page bounds" `Quick
            test_restore_schemas_name_the_page_bounds
      ; test_case "delete and slot cap" `Quick test_delete_and_slot_cap
      ; test_case "a damaged checkpoint declares no effect" `Quick
            test_a_damaged_checkpoint_declares_no_effect
      ; test_case "autosave after a step" `Quick test_autosave_written_after_a_successful_step
      ; test_case "every tool that moves the guest autosaves" `Quick
            test_every_tool_that_moves_the_guest_autosaves
      ; test_case "peek takes hex digits only" `Quick test_peek_takes_hex_digits_only
      ; test_case "a save cannot take the autosave slot" `Quick
            test_a_save_cannot_take_the_autosave_slot
      ; test_case "a save reports what it replaced" `Quick test_a_save_reports_what_it_replaced
      ; test_case "a save with an empty name is refused" `Quick
            test_a_save_with_an_empty_name_is_refused
      ; test_case "a load keeps the previous incarnation's autosave in autosave-prev" `Quick
            test_a_load_keeps_the_previous_incarnations_autosave_in_autosave_prev
      ; test_case "a load that would discard the previous autosave is refused" `Quick
            test_a_load_that_would_discard_the_previous_autosave_is_refused
      ; test_case "an unreadable autosave file is kept or asked about" `Quick
            test_an_unreadable_autosave_file_is_kept_or_asked_about
      ; test_case "a restore asks before discarding the previous autosave" `Quick
            test_restore_asks_before_discarding_the_previous_autosave
      ; test_case "a refusal with only autosave-prev left names it" `Quick
            test_a_refusal_with_only_autosave_prev_left_names_it
      ; test_case "autosave skips a refusal" `Quick test_a_refused_call_writes_no_autosave
      ; test_case "a fault keeps the last good autosave" `Quick
            test_a_fault_leaves_the_last_good_autosave
      ; test_case "an exited program keeps the last autosave" `Quick
            test_an_exited_program_does_not_replace_the_autosave
      ; test_case "no autosave to offer" `Quick test_no_autosave_offered_when_nothing_ever_ran
      ; test_case "a hold before the controller is handed on" `Quick
          test_a_controller_handed_on_saves_what_a_hold_did
      ; test_case "a hold by somebody who left" `Quick
          test_a_holder_who_left_has_what_a_hold_did_saved
      ; test_case "a long hold" `Quick test_a_long_hold_is_saved_every_second
      ; test_case "a lost final release" `Quick test_a_missing_final_release
      ; test_case "a failed autosave still returns the call" `Quick
            test_a_failed_autosave_does_not_fail_the_call
      ; test_case "no machine names the autosave" `Quick
            test_no_machine_names_the_autosave_after_an_eject
      ; test_case "no-machine guidance leads with the autosave" `Quick
            test_no_machine_guidance_leads_with_the_autosave
      ; test_case "no-machine guidance after a failed start" `Quick
            test_no_machine_guidance_after_a_failed_start
      ; test_case "a no-machine refusal carries the restore command" `Quick
            test_a_refusal_with_no_machine_carries_the_restore_command
      ; test_case "inventory names the autosave" `Quick test_inventory_names_the_autosave
      ; test_case "restore stages before admission and cleans refusal" `Quick
            test_restore_stages_before_admission_and_cleans_refusal
      ; test_case "a damaged autosave is named" `Quick test_a_damaged_autosave_is_named_not_hidden
      ; test_case "an autosave with an unsupported snapshot format is unreadable" `Quick
            test_an_autosave_with_unsupported_snapshot_format_is_unreadable
      ] )
  ]
