(** The append-once writers of [Keeper_chat_store] answer from an index of the
    transcript's rows. They keep it between appends, in a file beside the
    transcript, and bring it up to date from the rows written since, their
    own and any other writer's. These cases pin what a writer answers when the
    transcript changed between two of its appends: the same as a writer that
    reads the whole file. *)

open Alcotest
module K = Masc.Keeper_chat_store
module D = Keeper_chat_delivery_identity
module Transcript_index = Masc.Keeper_chat_store_transcript_index
module Sidecar = Masc.Keeper_chat_store_index_sidecar

let keeper_name = "transcript-index-fixture"

let with_store f =
  let base_dir = Filename.temp_dir "masc_chat_index_" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () -> f base_dir)
;;

let with_eio_fs f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs f
;;

let path ~base_dir = K.chat_path ~base_dir ~keeper_name
let bytes ~base_dir = In_channel.with_open_bin (path ~base_dir) In_channel.input_all
let unwrap = function Ok value -> value | Error detail -> fail detail

let write path contents =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel contents)
;;

(* Bytes another writer puts at the end of the transcript. *)
let append_raw ~base_dir contents =
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_binary ]
    0o600
    (path ~base_dir)
    (fun channel -> Out_channel.output_string channel contents)
;;

type answer =
  | Appended
  | Present of string (* the id of the row that was already there *)
  | Refused of string

let pp_answer ppf = function
  | Appended -> Format.pp_print_string ppf "Appended"
  | Present row_id -> Format.fprintf ppf "Present %s" row_id
  | Refused detail -> Format.fprintf ppf "Refused %S" detail
;;

let answer_testable = testable pp_answer ( = )

let answer = function
  | Ok (K.Appended _) -> Appended
  | Ok (K.Already_present { row_id }) -> Present row_id
  | Error detail -> Refused detail
;;

let check_present label = function
  | Present _ -> ()
  | (Appended | Refused _) as other -> failf "%s: %a" label pp_answer other
;;

let check_refused label ~needle = function
  | Refused detail ->
    if not (String_util.contains_substring detail needle)
    then failf "%s: %S is missing from %S" label needle detail
  | (Appended | Present _) as other -> failf "%s: %a" label pp_answer other
;;

let key name =
  match D.Request_id.of_string name with
  | Ok id -> D.Operation id
  | Error detail -> fail detail
;;

let question name ~base_dir =
  K.append_user_message_once
    ~base_dir
    ~keeper_name
    ~delivery_key:(key name)
    ~content:("question " ^ name)
    ()
  |> answer
;;

(* A question whose one row is longer than everything [warm] writes. *)
let long_question name ~base_dir =
  K.append_user_message_once
    ~base_dir
    ~keeper_name
    ~delivery_key:(key name)
    ~content:(String.make 4096 'q')
    ()
  |> answer
;;

let reply name ~base_dir =
  K.append_assistant_message_once
    ~base_dir
    ~keeper_name
    ~delivery_key:(key name)
    ~content:("reply " ^ name)
    ()
  |> answer
;;

let turn absolute_turn = Ids.Turn_ref.make ~trace_id:"trace-transcript-index" ~absolute_turn

let tools turn_ref execution_ids ~base_dir =
  let input_binding =
    [ unwrap
        (D.approval_input_binding
           ~approval_id:"approval-a"
           ~input_fingerprint:(Agent_core_sha256.digest_string "approval input"))
    ]
  in
  let call id : K.tool_call =
    { call_id = "call-" ^ id
    ; execution_id = Some (Ids.Execution_id.of_string id)
    ; call_name = "Read"
    ; args = "{}"
    }
  in
  K.append_autonomous_tool_calls_once
    ~base_dir
    ~keeper_name
    ~turn_ref
    ~input_binding
    ~tool_calls:(List.map call execution_ids)
    ()
  |> Result.map fst
  |> answer
;;

(* The rows [deliver] writes in a store of its own: what another writer would
   put in a transcript. *)
let rows_of deliver =
  with_store (fun donor ->
    check answer_testable "the donor delivery" Appended (deliver ~base_dir:donor);
    bytes ~base_dir:donor)
;;

(* What [deliver] answers in a new store that holds the same bytes, or no
   transcript when there is none yet. That store has no index, so its writer
   reads the whole file. *)
let in_copy ~base_dir deliver =
  with_store (fun copy ->
    if Sys.file_exists (path ~base_dir)
    then (
      Fs_compat.mkdir_p (Filename.dirname (path ~base_dir:copy));
      write (path ~base_dir:copy) (bytes ~base_dir));
    deliver ~base_dir:copy)
;;

(* Two rows and a third call that reads both, so the kept index covers the
   whole file and the next call starts reading at its end. *)
let warm ~base_dir =
  check answer_testable "the first question" Appended (question "warm" ~base_dir);
  check answer_testable "its reply" Appended (reply "warm" ~base_dir);
  check_present "the reply, asked again" (reply "warm" ~base_dir)
;;

(* Two questions and their replies: longer than what [warm] leaves. *)
let another_transcript () =
  with_store (fun donor ->
    List.iter
      (fun name ->
         check answer_testable "a donor question" Appended (question name ~base_dir:donor);
         check answer_testable "a donor reply" Appended (reply name ~base_dir:donor))
      [ "other-a"; "other-b" ];
    bytes ~base_dir:donor)
;;

let test_rows_of_another_writer_are_found () =
  with_store (fun base_dir ->
    warm ~base_dir;
    append_raw ~base_dir (rows_of (question "other"));
    let before = bytes ~base_dir in
    check_present "a delivery another writer stored" (question "other" ~base_dir);
    check string "nothing was written for it" before (bytes ~base_dir);
    check_present "a delivery from before" (question "warm" ~base_dir);
    check answer_testable "a delivery nobody stored" Appended (question "new" ~base_dir))
;;

(* A user row id leads back to its row, whoever wrote it: the delivery it
   is the accepted row of, or none, and the sha256 of what it holds. Other
   rows' ids and unknown ids lead nowhere, and an id on two rows is refused. *)
let test_a_user_row_id_names_its_delivery () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let row_id = function
      | Ok (K.Appended { row_id } | K.Already_present { row_id }) -> row_id
      | Error detail -> fail detail
    in
    let asked =
      row_id
        (K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:(key "asked")
           ~content:"question asked" ())
    in
    let replied =
      row_id
        (K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key:(key "asked")
           ~content:"reply asked" ())
    in
    let connector_key =
      match D.Request_id.of_string "connector-1" with
      | Ok id -> D.Connector_message id
      | Error detail -> fail detail
    in
    let connector =
      row_id
        (K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:connector_key
           ~content:"from a connector" ())
    in
    append_raw ~base_dir (rows_of (question "other"));
    let other =
      match K.accepted_user_row_id ~base_dir ~keeper_name ~delivery_key:(key "other") with
      | Ok (Some row_id) -> row_id
      | Ok None -> fail "the other writer's row is not indexed"
      | Error detail -> fail detail
    in
    (* An ambient connector message: a user row with no provenance. *)
    K.append_user_message ~base_dir ~keeper_name ~content:"an ambient message" ();
    let ambient =
      let id_of line =
        match Yojson.Safe.from_string line with
        | `Assoc fields
          when List.assoc_opt "content" fields = Some (`String "an ambient message") ->
          (match List.assoc_opt "id" fields with
           | Some (`String id) -> Some id
           | Some (_ : Yojson.Safe.t) | None -> None)
        | (_ : Yojson.Safe.t) -> None
      in
      let lines = List.filter (fun line -> line <> "") (String.split_on_char '\n' (bytes ~base_dir)) in
      match List.find_map id_of lines with
      | Some id -> id
      | None -> fail "the ambient row is not in the file"
    in
    let lookup row_id = unwrap (K.user_row ~base_dir ~keeper_name ~row_id) in
    let key_name key = Yojson.Safe.to_string (D.delivery_key_to_yojson key) in
    let delivery_of = function
      | None -> "none"
      | Some { K.delivery = K.Accepted_for key; _ } -> key_name key
      | Some { K.delivery = K.No_accepted_delivery; _ } -> "no delivery"
    in
    let sha_of = function
      | None -> "none"
      | Some { K.content_sha256; _ } -> content_sha256
    in
    let sha text = K.user_text_sha256 ~base_dir ~keeper_name text in
    check string "an operation's user row" (key_name (key "asked")) (delivery_of (lookup asked));
    check string "its text" (sha "question asked") (sha_of (lookup asked));
    check string "a connector's user row" (key_name connector_key) (delivery_of (lookup connector));
    check string "another writer's user row" (key_name (key "other")) (delivery_of (lookup other));
    check string "an ambient user row" "no delivery" (delivery_of (lookup ambient));
    check string "its text" (sha "an ambient message") (sha_of (lookup ambient));
    check string "an assistant row" "none" (delivery_of (lookup replied));
    check string "an id no row has" "none" (delivery_of (lookup "msg-0-0"));
    (* The ambient line written a second time: no provenance can tell the two
       apart, only the user row table. *)
    let id_field = Printf.sprintf "\"id\":\"%s\"" ambient in
    let has_id line =
      let n = String.length id_field in
      let rec at i = i + n <= String.length line && (String.equal (String.sub line i n) id_field || at (i + 1)) in
      at 0
    in
    (match List.find_opt has_id (String.split_on_char '\n' (bytes ~base_dir)) with
     | None -> fail "the ambient line is not in the file"
     | Some line -> append_raw ~base_dir (line ^ "\n"));
    match K.user_row ~base_dir ~keeper_name ~row_id:ambient with
    | Error (_ : string) -> ()
    | Ok (_ : K.user_row option) -> fail "a row id on two user rows was answered")
;;

let test_rows_without_provenance_do_not_hide_a_delivery () =
  with_store (fun base_dir ->
    warm ~base_dir;
    K.append_assistant_message_result ~base_dir ~keeper_name ~content:"a row without provenance" () |> Result.get_ok |> ignore;
    K.append_user_message ~base_dir ~keeper_name ~content:"another one" ();
    check_present "a delivery from before those rows" (reply "warm" ~base_dir);
    check answer_testable "a new delivery" Appended (question "next" ~base_dir);
    check_present "the new delivery, asked again" (question "next" ~base_dir))
;;

(* Every line of the transcript, each ending with its newline and reading as
   one JSON value. *)
let row_count label ~base_dir =
  let contents = bytes ~base_dir in
  check bool (label ^ ": the transcript ends with a newline") true
    (String.ends_with ~suffix:"\n" contents);
  let rows = List.filter (fun line -> line <> "") (String.split_on_char '\n' contents) in
  List.iter
    (fun row ->
       match Yojson.Safe.from_string row with
       | _ -> ()
       | exception Yojson.Json_error detail -> failf "%s: %S is not one row: %s" label row detail)
    rows;
  List.length rows
;;

(* The row of [question "other"] with its last byte, the newline, missing:
   what an append leaves when the process dies one byte short. *)
let other_without_its_newline () =
  let row = rows_of (question "other") in
  check bool "the donor row ends with a newline" true (String.ends_with ~suffix:"\n" row);
  String.sub row 0 (String.length row - 1)
;;

let test_a_last_row_without_its_newline_is_written_again () =
  with_store (fun base_dir ->
    warm ~base_dir;
    append_raw ~base_dir (other_without_its_newline ());
    check answer_testable "a delivery whose row has no newline" Appended
      (question "other" ~base_dir);
    check int "the two rows of [warm] and one row for it" 3
      (row_count "after the delivery" ~base_dir);
    check_present "the same delivery, asked again" (question "other" ~base_dir);
    check int "nothing more was written" 3 (row_count "asked again" ~base_dir))
;;

let test_a_row_is_not_joined_to_a_last_row_without_its_newline () =
  with_store (fun base_dir ->
    warm ~base_dir;
    append_raw ~base_dir (other_without_its_newline ());
    check answer_testable "another delivery" Appended (question "next" ~base_dir);
    check int "the two rows of [warm] and the new row" 3
      (row_count "after another delivery" ~base_dir);
    check_present "the new delivery, asked again" (question "next" ~base_dir);
    check_present "a delivery from before the cut" (reply "warm" ~base_dir);
    check answer_testable "the delivery whose append stopped" Appended
      (question "other" ~base_dir);
    check int "one row more" 4 (row_count "after it was sent again" ~base_dir))
;;

let test_a_replaced_transcript_is_read_again () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let old = bytes ~base_dir in
    let other = another_transcript () in
    check bool "the replacement is longer than what was read" true
      (String.length other > String.length old);
    (* Renamed over the path while the old file still exists: another inode. *)
    let replacement = path ~base_dir ^ ".new" in
    write replacement other;
    Sys.rename replacement (path ~base_dir);
    check answer_testable "a delivery only the old file held" Appended (question "warm" ~base_dir);
    check_present "a delivery the new file holds" (reply "other-b" ~base_dir))
;;

let test_a_shortened_transcript_is_read_again () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let first_row = String.index (bytes ~base_dir) '\n' + 1 in
    Unix.truncate (path ~base_dir) first_row;
    check answer_testable "the reply that was cut off" Appended (reply "warm" ~base_dir);
    check_present "the question that stayed" (question "warm" ~base_dir))
;;

let test_a_purged_transcript_is_read_again () =
  with_store (fun base_dir ->
    warm ~base_dir;
    check (list string) "the transcript as loaded before the purge"
      [ "question warm"; "reply warm" ]
      (List.map (fun (message : K.chat_message) -> message.K.content)
         (K.load_all ~base_dir ~keeper_name));
    let old = bytes ~base_dir in
    let other = another_transcript () in
    check bool "the new transcript is longer than what was read" true
      (String.length other > String.length old);
    (* The same inode on purpose. After a removal a new file at the path can
       get the old inode number, and then nothing but the purge tells the two
       files apart. *)
    K.purge_transcript (path ~base_dir) ~remove:(fun path -> write path other);
    check (list string) "the loaded transcript is the new one"
      [ "question other-a"; "reply other-a"; "question other-b"; "reply other-b" ]
      (List.map (fun (message : K.chat_message) -> message.K.content)
         (K.load_all ~base_dir ~keeper_name));
    check_present "a delivery the new transcript holds" (reply "other-b" ~base_dir);
    check answer_testable "a delivery only the purged transcript held" Appended
      (question "warm" ~base_dir))
;;

let test_a_transcript_rewritten_across_the_kept_place_is_read_again () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let read_end = String.length (bytes ~base_dir) in
    let other = rows_of (long_question "other") in
    check bool "the new row ends after the place the reading ended" true
      (String.length other > read_end);
    (* Written through the path: the same inode, and longer than what was
       read. The place the reading ended lies inside the one new row. *)
    write (path ~base_dir) other;
    check answer_testable "a delivery only the old rows held" Appended (question "warm" ~base_dir);
    check_present "the delivery the new row holds" (long_question "other" ~base_dir))
;;

(* Fibers that deliver at the same time take turns at the transcript. Each
   reads the rows the one before it wrote, and no row goes into the index
   twice. *)
let test_fibers_take_turns_at_a_transcript () =
  with_eio_fs (fun () ->
    with_store (fun base_dir ->
      warm ~base_dir;
      let names = List.init 6 (Printf.sprintf "fiber-%d") in
      (* Every delivery twice, each from a fiber of its own. *)
      let answers =
        Eio.Fiber.List.map (fun name -> name, question name ~base_dir) (names @ names)
      in
      List.iter
        (fun name ->
           let of_name =
             List.filter_map
               (fun (asked, answer) -> if String.equal asked name then Some answer else None)
               answers
           in
           match of_name with
           | [ Appended; Present _ ] | [ Present _; Appended ] -> ()
           | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ ->
             failf
               "%s: %a"
               name
               (Format.pp_print_list ~pp_sep:Format.pp_print_space pp_answer)
               of_name)
        names;
      check_present "a delivery from before the fibers" (reply "warm" ~base_dir)))
;;

(* A fiber that is cancelled before it delivers writes nothing and is not
   answered. The delivery then goes in when it is asked again. *)
let test_a_cancelled_fiber_writes_nothing () =
  with_eio_fs (fun () ->
    with_store (fun base_dir ->
      warm ~base_dir;
      let before = bytes ~base_dir in
      (match
         Eio.Cancel.sub (fun context ->
           Eio.Cancel.cancel context Exit;
           question "cancelled" ~base_dir)
       with
       | exception Eio.Cancel.Cancelled _ -> ()
       | (Appended | Present _ | Refused _) as answered ->
         failf "a cancelled fiber was answered: %a" pp_answer answered);
      check string "the transcript" before (bytes ~base_dir);
      check
        answer_testable
        "the same delivery, asked again"
        Appended
        (question "cancelled" ~base_dir)))
;;

let test_an_unreadable_row_refuses_every_delivery () =
  with_store (fun base_dir ->
    warm ~base_dir;
    (* Lines 1 and 2 are the rows of [warm]. *)
    append_raw ~base_dir "not a row\n";
    let at_line_3 label answer = check_refused label ~needle:"at line 3" answer in
    at_line_3 "a new delivery" (question "next" ~base_dir);
    append_raw ~base_dir (rows_of (question "other"));
    let before = bytes ~base_dir in
    at_line_3 "the same delivery after another row arrived" (question "next" ~base_dir);
    at_line_3 "a delivery stored before the unreadable row" (question "warm" ~base_dir);
    at_line_3 "a delivery stored after it" (question "other" ~base_dir);
    check string "nothing was written" before (bytes ~base_dir))
;;

let test_a_torn_tail_is_cut_by_the_next_delivery () =
  with_store (fun base_dir ->
    warm ~base_dir;
    append_raw ~base_dir {|{"id":"msg-torn","role":"us|};
    check answer_testable "a delivery behind a torn row" Appended (question "next" ~base_dir);
    check int "the two rows of [warm] and the new row" 3 (row_count "after the cut" ~base_dir);
    check_present "a delivery from before the fragment" (reply "warm" ~base_dir))
;;

(* A delivery that was refused is asked of the whole file the next time. Both
   rewrites here keep the inode, the length and a row start where the reading
   ended, so nothing about the file tells the old rows from the new ones. *)
let test_a_refused_delivery_is_asked_of_the_whole_file_again () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let read_end = String.length (bytes ~base_dir) in
    let other = rows_of (question "other") in
    check bool "one row is shorter than the two that were read" true
      (String.length other < read_end);
    (* Empty lines are not rows. They bring the next row to the place the
       reading ended. *)
    let up_to_read_end = other ^ String.make (read_end - String.length other) '\n' in
    write (path ~base_dir) (up_to_read_end ^ "not a row\n");
    (match question "warm" ~base_dir with
     | Refused _ -> ()
     | (Appended | Present _) as answered ->
       failf "a delivery behind an unreadable row: %a" pp_answer answered);
    write (path ~base_dir) (up_to_read_end ^ rows_of (question "repaired"));
    check answer_testable "a delivery only the first rows held" Appended (question "warm" ~base_dir);
    check_present "a delivery the repaired transcript holds" (question "repaired" ~base_dir);
    check_present "another one it holds" (question "other" ~base_dir))
;;

let test_tool_rows_wait_for_their_binding_row () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let turn_ref = turn 7 in
    let binding_row, tool_row =
      match String.split_on_char '\n' (rows_of (tools turn_ref [ "exec-a" ])) with
      | [ binding_row; tool_row; "" ] -> binding_row, tool_row
      | lines ->
        failf "the fixture turn wrote %d rows, not a binding row and a tool row"
          (List.length lines - 1)
    in
    append_raw ~base_dir (tool_row ^ "\n");
    check_refused
      "tool rows whose binding row is missing"
      ~needle:"autonomous tool rows have no input binding"
      (tools turn_ref [ "exec-a" ] ~base_dir);
    append_raw ~base_dir (binding_row ^ "\n");
    let whole_read = in_copy ~base_dir (tools turn_ref [ "exec-a" ]) in
    check_present "a whole read, once the binding row arrived" whole_read;
    check answer_testable "the kept index answers the same" whole_read
      (tools turn_ref [ "exec-a" ] ~base_dir))
;;

type step =
  | Deliver of (base_dir:string -> answer)
  | Other_writer of string
  | Row_without_provenance

type expected =
  | Is_appended
  | Is_present
  | Is_refused

(* Each delivery is asked twice: of a copy of the transcript in a new store,
   whose writer reads the whole file, and of the transcript itself, whose
   writer has read every earlier step. The two must give the same answer. *)
let test_a_kept_index_answers_as_a_whole_read_does () =
  with_store (fun base_dir ->
    let turn_a = turn 1
    and turn_b = turn 2 in
    let other = rows_of (question "other") in
    let steps =
      [ "question a", Deliver (question "a"), Some Is_appended
      ; "reply a", Deliver (reply "a"), Some Is_appended
      ; "question a again", Deliver (question "a"), Some Is_present
      ; "a row without provenance", Row_without_provenance, None
      ; "question b", Deliver (question "b"), Some Is_appended
      ; "another writer stores question other", Other_writer other, None
      ; "question other", Deliver (question "other"), Some Is_present
      ; "reply other", Deliver (reply "other"), Some Is_appended
      ; "a tool of turn 1", Deliver (tools turn_a [ "exec-a" ]), Some Is_appended
      ; "one more tool of turn 1", Deliver (tools turn_a [ "exec-a"; "exec-b" ]), Some Is_appended
      ; "the same tools again", Deliver (tools turn_a [ "exec-a"; "exec-b" ]), Some Is_present
      ; "turn 2 claims an execution of turn 1", Deliver (tools turn_b [ "exec-a" ]), Some Is_refused
      ; "another writer stores question other again", Other_writer other, None
      ; "question other, now stored twice", Deliver (question "other"), Some Is_refused
      ; "reply b", Deliver (reply "b"), Some Is_appended
      ; "question c", Deliver (question "c"), Some Is_appended
      ]
    in
    List.iter
      (fun (label, step, expected) ->
         match step, expected with
         | Row_without_provenance, _ ->
           K.append_assistant_message_result ~base_dir ~keeper_name ~content:"a row without provenance" () |> Result.get_ok |> ignore
         | Other_writer rows, _ -> append_raw ~base_dir rows
         | Deliver deliver, expected ->
           let whole_read = in_copy ~base_dir deliver in
           let kept = deliver ~base_dir in
           check answer_testable (label ^ ": the kept index and a whole read") whole_read kept;
           (match expected, kept with
            | Some Is_appended, Appended
            | Some Is_present, Present _
            | Some Is_refused, Refused _ -> ()
            | (Some (Is_appended | Is_present | Is_refused) | None), (Appended | Present _ | Refused _)
              ->
              failf "%s: %a" label pp_answer kept))
      steps)
;;

(* The accepted user row of a delivery comes back from one read of the index
   with its digest. A user row whose slot poisons its key is refused, and so
   are the rows of a key in quarantine. *)
let test_a_refused_key_refuses_its_user_rows () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let asked =
      match
        K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:(key "asked")
          ~content:"question asked" ()
      with
      | Ok (K.Appended { row_id } | K.Already_present { row_id }) -> row_id
      | Error detail -> fail detail
    in
    let accepted name = K.accepted_user_row ~base_dir ~keeper_name ~delivery_key:(key name) in
    (match accepted "asked" with
     | Ok (Some { K.delivery = K.Accepted_for _; content_sha256 }) ->
       check string "the accepted row's text"
         (K.user_text_sha256 ~base_dir ~keeper_name "question asked")
         content_sha256
     | Ok (Some { K.delivery = K.No_accepted_delivery; _ } | None) ->
       fail "the accepted row is not found"
     | Error detail -> fail detail);
    (match accepted "never" with
     | Ok None -> ()
     | Ok (Some (_ : K.user_row)) -> fail "a delivery with no row has one"
     | Error detail -> fail detail);
    (* Another writer's reply line written back as a user row: a user row in
       the terminal slot poisons its key. *)
    let poisoned_id, poisoned_line =
      let donor =
        rows_of (fun ~base_dir ->
          check answer_testable "the donor question" Appended (question "poisoned" ~base_dir);
          reply "poisoned" ~base_dir)
      in
      let as_user line =
        match Yojson.Safe.from_string line with
        | `Assoc fields when List.assoc_opt "role" fields = Some (`String "assistant") ->
          (match List.assoc_opt "id" fields with
           | Some (`String id) ->
             let fields =
               List.map
                 (fun (name, value) -> if name = "role" then name, `String "user" else name, value)
                 fields
             in
             Some (id, Yojson.Safe.to_string (`Assoc fields))
           | Some (_ : Yojson.Safe.t) | None -> None)
        | (_ : Yojson.Safe.t) -> None
      in
      match List.find_map as_user (List.filter (fun line -> line <> "") (String.split_on_char '\n' donor)) with
      | Some found -> found
      | None -> fail "the donor wrote no reply line"
    in
    (* The key already has a sound accepted user row, and a delivery beside
       it stays sound through everything below. *)
    check answer_testable "the poisoned key's question" Appended (question "poisoned" ~base_dir);
    check answer_testable "a sound question" Appended (question "sound" ~base_dir);
    append_raw ~base_dir (poisoned_line ^ "\n");
    (match K.user_row ~base_dir ~keeper_name ~row_id:poisoned_id with
     | Error (_ : string) -> ()
     | Ok (_ : K.user_row option) -> fail "a user row that poisons its key was answered");
    (match accepted "poisoned" with
     | Error (_ : string) -> ()
     | Ok (_ : K.user_row option) -> fail "the accepted row of a poisoned key was answered");
    (* The same delivery's user row from another writer quarantines the key. *)
    append_raw ~base_dir (rows_of (question "asked"));
    (match K.user_row ~base_dir ~keeper_name ~row_id:asked with
     | Error (_ : string) -> ()
     | Ok (_ : K.user_row option) -> fail "a user row of a quarantined key was answered");
    (match accepted "asked" with
     | Error (_ : string) -> ()
     | Ok (_ : K.user_row option) -> fail "the accepted row of a quarantined key was answered");
    match accepted "sound" with
    | Ok (Some { K.content_sha256; _ }) ->
      check string "a sound delivery still reads"
        (K.user_text_sha256 ~base_dir ~keeper_name "question sound")
        content_sha256
    | Ok None -> fail "the sound delivery lost its row"
    | Error detail -> fail detail)
;;

(* ── The index kept beside the transcript ── *)

let index_path ~base_dir = K.chat_index_path (path ~base_dir)

(* More rows than an index in memory used to keep (10,000). *)
let long_transcript_rows = 12_000

(* Rows of no delivery, as a long transcript holds them. *)
let bulk_rows count =
  String.concat
    ""
    (List.init count (fun i ->
       Printf.sprintf {|{"id":"msg-bulk-%d","role":"assistant","content":"row %d","ts":1.0}|} i i
       ^ "\n"))
;;

let write_long_transcript transcript =
  Fs_compat.mkdir_p (Filename.dirname transcript);
  write transcript (bulk_rows long_transcript_rows)
;;

(* The first row of [transcript] as bytes no reader can read, of the same
   length, written through the path: the same inode and the same length. *)
let spoil_first_row transcript =
  let contents = In_channel.with_open_bin transcript In_channel.input_all in
  let first = String.index contents '\n' in
  write
    transcript
    (String.make first '#' ^ String.sub contents first (String.length contents - first))
;;

let with_index ~base_dir f =
  let { Sidecar.sidecar; remade = (_ : string option) } =
    unwrap (Sidecar.open_index (index_path ~base_dir))
  in
  Fun.protect ~finally:(fun () -> Sidecar.close sidecar) (fun () -> f sidecar)
;;

let end_of_index ~base_dir =
  with_index ~base_dir (fun sidecar ->
    match unwrap (Sidecar.read_end sidecar) with
    | Some { Sidecar.end_offset; _ } -> end_offset
    | None -> fail "the index has no end")
;;

(* Runs [sql] on the index file, as a process that is not the store would. *)
let edit_index ~base_dir sql =
  let db = Sqlite3.db_open (index_path ~base_dir) in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let rc = Sqlite3.exec db sql in
       if not (Sqlite3.Rc.is_success rc) then fail (sql ^ ": " ^ Sqlite3.Rc.to_string rc))
;;

(* A row of the question "ghost" that the transcript never held. *)
let ghost_row_sql =
  let provenance =
    { D.delivery_key = key "ghost"; transcript_slot = D.Accepted_user }
  in
  Printf.sprintf
    "INSERT INTO valid_provenance (provenance, row_id, role) VALUES ('%s', 'msg-ghost', 'user')"
    (Yojson.Safe.to_string (`Assoc (D.delivery_provenance_fields provenance)))
;;

(* T2: a long transcript whose first row became unreadable after its index
   was made. A whole read refuses at line 1; the index reads only the rows
   after its end. *)
let test_an_update_reads_only_the_rows_after_the_index () =
  with_store (fun base_dir ->
    write_long_transcript (path ~base_dir);
    check answer_testable "the first delivery" Appended (question "first" ~base_dir);
    spoil_first_row (path ~base_dir);
    check_refused "a whole read of the same bytes" ~needle:"at line 1"
      (in_copy ~base_dir (question "next"));
    check answer_testable "a delivery after the first row was spoiled" Appended
      (question "next" ~base_dir);
    check_present "the same delivery, asked again" (question "next" ~base_dir);
    check_present "the delivery before it" (question "first" ~base_dir))
;;

(* T3: an index that does not describe the transcript is folded again from
   the first row, and answers as a whole read does. A row the transcript
   never held, written into the index, shows which index answered. *)
let test_an_index_that_does_not_match_is_folded_again () =
  let cases =
    [ ( "its end has another sha256"
      , fun ~base_dir ->
          edit_index ~base_dir ghost_row_sql;
          edit_index
            ~base_dir
            (Printf.sprintf
               "UPDATE transcript_end SET prefix_sha256 = '%s'"
               (String.make 64 'f')) )
    ; ( "it has another schema version"
      , fun ~base_dir ->
          edit_index ~base_dir ghost_row_sql;
          edit_index
            ~base_dir
            (Printf.sprintf "PRAGMA user_version=%Ld" (Int64.succ Sidecar.schema_version)) )
    ; ( "SQLite cannot open it"
      , fun ~base_dir ->
          List.iter
            (fun suffix ->
               let file = index_path ~base_dir ^ suffix in
               if Sys.file_exists file then Sys.remove file)
            [ "-wal"; "-shm" ];
          write (index_path ~base_dir) (String.make 4096 'x') )
    ]
  in
  with_store (fun base_dir ->
    warm ~base_dir;
    edit_index ~base_dir ghost_row_sql;
    check_present "the row written into the index, while the index is kept"
      (question "ghost" ~base_dir));
  List.iter
    (fun (label, spoil) ->
       with_store (fun base_dir ->
         warm ~base_dir;
         spoil ~base_dir;
         List.iter
           (fun (asked, deliver) ->
              let whole_read = in_copy ~base_dir deliver in
              check answer_testable (label ^ ": " ^ asked) whole_read (deliver ~base_dir))
           [ "a question the transcript never held", question "ghost"
           ; "a question it holds", question "warm"
           ; "a reply it holds", reply "warm"
           ]))
    cases
;;

(* The root page of [table] in the index file, overwritten with bytes that
   are no b-tree page. SQLite still opens the file and reads its header, its
   schema and its other tables; every statement that reads [table] fails as a
   malformed image. The page size and the root page are read from the file:
   both are part of the documented file format. *)
let spoil_index_table ~base_dir table =
  let file = index_path ~base_dir in
  let db = Sqlite3.db_open file in
  let single sql =
    let stmt = Sqlite3.prepare db sql in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
      (fun () ->
         match Sqlite3.step stmt with
         | Sqlite3.Rc.ROW -> Int64.to_int (Sqlite3.column_int64 stmt 0)
         | rc -> fail (sql ^ ": " ^ Sqlite3.Rc.to_string rc))
  in
  let page_size, root =
    Fun.protect
      ~finally:(fun () -> check bool "closed the index" true (Sqlite3.db_close db))
      (fun () ->
         (* SQLite may keep the WAL file after close. Flush all frames so no
            newer copy can mask the page this fixture overwrites. *)
         check int "checkpoint completed" 0 (single "PRAGMA wal_checkpoint(TRUNCATE)");
         ( single "PRAGMA page_size"
         , single
             (Printf.sprintf "SELECT rootpage FROM sqlite_master WHERE name = '%s'" table) ))
  in
  (match Unix.stat (file ^ "-wal") with
   | stats -> check int "no WAL frames remain" 0 stats.st_size
   | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
  let fd = Unix.openfile file [ Unix.O_WRONLY ] 0o600 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
       ignore (Unix.lseek fd ((root - 1) * page_size) Unix.SEEK_SET : int);
       let written = Unix.write fd (Bytes.make page_size 'x') 0 page_size in
       check int "the whole page is overwritten" page_size written)
;;

(* T3, an index whose table SQLite cannot read although the file opens and
   its end reads: the update that meets it is refused and removes the file,
   and the next one folds the transcript from its first row into a new file
   and answers as a whole read does. With no row to fold the lookup fails;
   with another writer's row to fold the fold fails. *)
let test_an_index_with_an_unreadable_table_is_removed () =
  List.iter
    (fun (label, before) ->
       with_store (fun base_dir ->
         warm ~base_dir;
         spoil_index_table ~base_dir "valid_provenance";
         before ~base_dir;
         (match question "warm" ~base_dir with
          | Refused (_ : string) -> ()
          | (Appended | Present _) as answered ->
            failf "%s: the update that met the spoiled table: %a" label pp_answer answered);
         check bool (label ^ ": the index file is removed") false
           (Sys.file_exists (index_path ~base_dir));
         List.iter
           (fun (asked, deliver) ->
              let whole_read = in_copy ~base_dir deliver in
              check answer_testable (label ^ ": " ^ asked) whole_read (deliver ~base_dir))
           [ "a question it holds", question "warm"
           ; "a reply it holds", reply "warm"
           ; "a question it never held", question "never"
           ]))
    [ "a lookup fails", (fun ~base_dir:_ -> ())
    ; "a fold fails", (fun ~base_dir -> append_raw ~base_dir (rows_of (question "other")))
    ]
;;

(* T3, the check alone: a process that has not hashed the bytes before the
   end hashes them all, and refuses bytes edited by hand while no process
   ran. A process that has hashed them hashes only what came after. *)
let test_a_new_process_refuses_a_prefix_edited_by_hand () =
  let original = "row one\nrow two\n" in
  let edited = "row 1!!\nrow two\n" in
  let locked ?(inode = 2) contents : Fs_compat.private_jsonl_locked_file =
    { locked_device = 1
    ; locked_inode = inode
    ; locked_length = String.length contents
    ; read_locked = (fun ~offset ~length -> String.sub contents offset length)
    }
  in
  let stored contents : Sidecar.transcript_end =
    { device = 1
    ; inode = 2
    ; end_offset = String.length contents
    ; row_count = 1
    ; prefix_sha256 = Agent_core_sha256.hex contents
    }
  in
  let refused label = function
    | Error (_ : string) -> ()
    | Ok (_ : Transcript_index.hashed_prefix) -> fail (label ^ ": accepted")
  in
  let accepted label = function
    | Ok hashed -> hashed
    | Error detail -> fail (label ^ ": " ^ detail)
  in
  let first_row = "row one\n" in
  let kept =
    accepted "the first row" (Transcript_index.check_prefix None (locked original) (stored first_row))
  in
  ignore
    (accepted "the bytes after what the process hashed"
       (Transcript_index.check_prefix (Some kept) (locked original) (stored original))
     : Transcript_index.hashed_prefix);
  ignore
    (accepted "the unedited bytes, in a new process"
       (Transcript_index.check_prefix None (locked original) (stored original))
     : Transcript_index.hashed_prefix);
  refused "the edited bytes, in a new process"
    (Transcript_index.check_prefix None (locked edited) (stored original));
  refused "another inode" (Transcript_index.check_prefix None (locked ~inode:3 original) (stored original));
  refused "a shorter file" (Transcript_index.check_prefix None (locked first_row) (stored original));
  ignore
    (accepted "the edited bytes, in the process that hashed the originals"
       (Transcript_index.check_prefix
          (Some (accepted "the originals" (Transcript_index.check_prefix None (locked original) (stored original))))
          (locked edited)
          (stored original))
     : Transcript_index.hashed_prefix)
;;

(* T4: rows another writer appended past the index's end are folded by the
   next update, and the end moves past them. *)
let test_rows_appended_past_the_index_are_folded () =
  with_store (fun base_dir ->
    warm ~base_dir;
    let before = end_of_index ~base_dir in
    append_raw ~base_dir (rows_of (question "other"));
    let file_length = String.length (bytes ~base_dir) in
    check_present "the other writer's delivery" (question "other" ~base_dir);
    check int "the index's end is the end of the transcript" file_length (end_of_index ~base_dir);
    check bool "the end moved" true (file_length > before))
;;

(* T5 *)
let test_a_purge_removes_the_index_file () =
  with_store (fun base_dir ->
    warm ~base_dir;
    check bool "the index file is there" true (Sys.file_exists (index_path ~base_dir));
    K.purge_transcript (path ~base_dir) ~remove:Sys.remove;
    check bool "the index file is gone" false (Sys.file_exists (index_path ~base_dir));
    check answer_testable "a delivery the purged transcript held" Appended
      (question "warm" ~base_dir))
;;

(* T6, the writes the settle hook of a cancelled chat operation makes: its
   tool rows and its settled failure. Seven Keepers with long transcripts
   whose first row is unreadable write them at the same time. A write that
   read the transcript from its first row would be refused at line 1. *)
let test_settling_writes_read_only_new_rows () =
  with_eio_fs (fun () ->
    with_store (fun base_dir ->
      let keepers = List.init 7 (Printf.sprintf "settling-keeper-%d") in
      List.iter
        (fun keeper_name ->
           let transcript = K.chat_path ~base_dir ~keeper_name in
           write_long_transcript transcript;
           check answer_testable (keeper_name ^ ": its question") Appended
             (K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:(key keeper_name)
                ~content:"question" ()
              |> answer);
           spoil_first_row transcript)
        keepers;
      let settled =
        Eio.Fiber.List.map
          (fun keeper_name ->
             let call : K.tool_call =
               { call_id = "call-" ^ keeper_name
               ; execution_id = Some (Ids.Execution_id.of_string ("exec-" ^ keeper_name))
               ; call_name = "Read"
               ; args = "{}"
               }
             in
             let tools =
               K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key:(key keeper_name)
                 ~tool_calls:[ call ] ()
               |> answer
             in
             let failure =
               K.append_settled_failure_once ~base_dir ~keeper_name
                 ~delivery_key:(key keeper_name) ~content:"cancelled when the server stopped"
                 ~route:(lazy K.Row_route.none) ~tool_calls:(lazy []) ()
               |> answer
             in
             keeper_name, tools, failure)
          keepers
      in
      List.iter
        (fun (keeper_name, tools, failure) ->
           check answer_testable (keeper_name ^ ": its tool rows") Appended tools;
           check answer_testable (keeper_name ^ ": its settled failure") Appended failure)
        settled))
;;

let () =
  run
    "keeper_chat_store_transcript_index"
    [ ( "rows written since the last append"
      , [ test_case "rows of another writer are found" `Quick test_rows_of_another_writer_are_found
        ; test_case "a user row id names its delivery" `Quick test_a_user_row_id_names_its_delivery
        ; test_case "a refused key refuses its user rows" `Quick
            test_a_refused_key_refuses_its_user_rows
        ; test_case
            "rows without provenance do not hide a delivery"
            `Quick
            test_rows_without_provenance_do_not_hide_a_delivery
        ; test_case
            "a last row without its newline is written again"
            `Quick
            test_a_last_row_without_its_newline_is_written_again
        ; test_case
            "a row is not joined to a last row without its newline"
            `Quick
            test_a_row_is_not_joined_to_a_last_row_without_its_newline
        ; test_case
            "tool rows wait for their binding row"
            `Quick
            test_tool_rows_wait_for_their_binding_row
        ; test_case
            "a kept index answers as a whole read does"
            `Quick
            test_a_kept_index_answers_as_a_whole_read_does
        ] )
    ; ( "a transcript that is not the one that was read"
      , [ test_case "a replaced transcript is read again" `Quick test_a_replaced_transcript_is_read_again
        ; test_case
            "a shortened transcript is read again"
            `Quick
            test_a_shortened_transcript_is_read_again
        ; test_case "a purged transcript is read again" `Quick test_a_purged_transcript_is_read_again
        ; test_case
            "a transcript rewritten across the kept place is read again"
            `Quick
            test_a_transcript_rewritten_across_the_kept_place_is_read_again
        ] )
    ; ( "rows that cannot be read"
      , [ test_case
            "an unreadable row refuses every delivery"
            `Quick
            test_an_unreadable_row_refuses_every_delivery
        ; test_case
            "a torn tail is cut by the next delivery"
            `Quick
            test_a_torn_tail_is_cut_by_the_next_delivery
        ; test_case
            "a refused delivery is asked of the whole file again"
            `Quick
            test_a_refused_delivery_is_asked_of_the_whole_file_again
        ] )
    ; ( "deliveries at the same time"
      , [ test_case "fibers take turns at a transcript" `Quick test_fibers_take_turns_at_a_transcript
        ; test_case
            "a cancelled fiber writes nothing"
            `Quick
            test_a_cancelled_fiber_writes_nothing
        ] )
    ; ( "the index kept beside the transcript"
      , [ test_case
            "an update reads only the rows after the index"
            `Quick
            test_an_update_reads_only_the_rows_after_the_index
        ; test_case
            "an index that does not match is folded again"
            `Quick
            test_an_index_that_does_not_match_is_folded_again
        ; test_case
            "an index with an unreadable table is removed"
            `Quick
            test_an_index_with_an_unreadable_table_is_removed
        ; test_case
            "a new process refuses a prefix edited by hand"
            `Quick
            test_a_new_process_refuses_a_prefix_edited_by_hand
        ; test_case
            "rows appended past the index are folded"
            `Quick
            test_rows_appended_past_the_index_are_folded
        ; test_case "a purge removes the index file" `Quick test_a_purge_removes_the_index_file
        ; test_case
            "settling writes read only new rows"
            `Slow
            test_settling_writes_read_only_new_rows
        ] )
    ]
;;
