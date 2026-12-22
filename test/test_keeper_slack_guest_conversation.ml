(** A Slack guest's conversation as the next guest walk reads it (RFC
    a-keeper-answers-its-slack-guests §3.5): which conversation a key names,
    what an append leaves, how the newest exchanges are bounded by count and
    by bytes, and where a bad or torn row stops the read, on real files in a
    temporary directory. *)

open Alcotest

module Conversation = Masc.Keeper_slack_guest_conversation

let engine_name = "sangsu"
let team_id = "T0001"
let channel_id = "C0001"
let root_ts = "1712345678.000100"

(* The guest who wrote: [U0001] of [T0001] unless a test says. *)
let sender_exn ?(team = "T0001") ?(user = "U0001") () =
  match
    Authz_types.Slack_team_id.of_string team, Authz_types.Slack_user_id.of_string user
  with
  | Ok team, Ok user -> { Conversation.team; user }
  | Error error, (Ok (_ : Authz_types.Slack_user_id.t) | Error (_ : Authz_id.error))
  | Ok (_ : Authz_types.Slack_team_id.t), Error error ->
    failf "sender refused: %s" (Authz_id.error_to_string error)
;;

let key_exn ?(engine_name = engine_name) ?(team_id = team_id) ?(channel_id = channel_id)
    ?(thread = Conversation.Thread root_ts) ?(sender = sender_exn ()) () =
  match Conversation.key ~engine_name ~team_id ~channel_id ~thread ~sender with
  | Ok key -> key
  | Error error -> failf "key refused: %s" (Conversation.key_error_to_string error)
;;

let turn_exn ~text ~ts =
  match Conversation.turn ~text ~ts with
  | Ok turn -> turn
  | Error error -> failf "turn %S refused: %s" text (Conversation.turn_error_to_string error)
;;

let exchange question question_ts answer answer_ts =
  { Conversation.guest = turn_exn ~text:question ~ts:question_ts
  ; keeper = turn_exn ~text:answer ~ts:answer_ts
  }
;;

let with_base_path f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "slack-guest-conversation-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)
;;

let append_exn ~base_path key exchange =
  match Conversation.append ~base_path key exchange with
  | Ok () -> ()
  | Error error -> fail (Conversation.error_to_string error)
;;

let recent_exn ~base_path key ~max_exchanges ~max_bytes =
  match Conversation.recent ~base_path key ~max_exchanges ~max_bytes with
  | Ok recent -> recent
  | Error error -> fail (Conversation.error_to_string error)
;;

let questions (recent : Conversation.recent) =
  List.map (fun (exchange : Conversation.exchange) -> exchange.guest.text) recent.exchanges
;;

(* The exchanges, and that no bad row stopped the walk. *)
let unstopped_questions label (recent : Conversation.recent) =
  (match recent.stopped_at with
   | None -> ()
   | Some { offset; error } ->
     failf "%s: stopped at byte %d: %s" label offset (Conversation.row_error_to_string error));
  questions recent
;;

(* The rows on disk, each with its line break: what the byte bound counts. *)
let row_sizes ~base_path key =
  In_channel.with_open_bin (Conversation.path ~base_path key) In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (fun row -> row <> "")
  |> List.map (fun row -> String.length row + 1)
;;

let append_raw ~base_path key bytes =
  Out_channel.with_open_gen
    [ Open_append; Open_binary ]
    0o600
    (Conversation.path ~base_path key)
    (fun channel -> Out_channel.output_string channel bytes)
;;

let file_size ~base_path key = (Unix.stat (Conversation.path ~base_path key)).Unix.st_size

let refused label result =
  match result with
  | Ok (_ : Conversation.key) -> failf "%s was accepted" label
  | Error (_ : Conversation.key_error) -> ()
;;

let test_a_key_refuses_blank_fields () =
  List.iter
    (fun blank ->
       let shown = Printf.sprintf "%S" blank in
       refused
         ("engine name " ^ shown)
         (Conversation.key ~engine_name:blank ~team_id ~channel_id
            ~thread:(Conversation.Thread root_ts) ~sender:(sender_exn ()));
       refused
         ("team id " ^ shown)
         (Conversation.key ~engine_name ~team_id:blank ~channel_id
            ~thread:(Conversation.Thread root_ts) ~sender:(sender_exn ()));
       refused
         ("channel id " ^ shown)
         (Conversation.key ~engine_name ~team_id ~channel_id:blank
            ~thread:(Conversation.Thread root_ts) ~sender:(sender_exn ()));
       refused
         ("thread ts " ^ shown)
         (Conversation.key ~engine_name ~team_id ~channel_id
            ~thread:(Conversation.Thread blank) ~sender:(sender_exn ())))
    [ ""; " "; "\t" ];
  refused
    "an engine name that is a path segment"
    (Conversation.key ~engine_name:".." ~team_id ~channel_id
       ~thread:Conversation.Direct_message ~sender:(sender_exn ()));
  let key = key_exn ~thread:Conversation.Direct_message () in
  check string "a direct message keeps its channel" channel_id key.channel_id
;;

let test_the_file_stem_names_one_conversation () =
  let stem = Conversation.file_stem (key_exn ()) in
  check int "16 hexadecimal digits" 16 (String.length stem);
  check bool "hexadecimal" true
    (String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) stem);
  check string "the same key, the same stem" stem (Conversation.file_stem (key_exn ()));
  let others =
    [ "engine name", key_exn ~engine_name:"seoul" ()
    ; "team id", key_exn ~team_id:"T0002" ()
    ; "channel id", key_exn ~channel_id:"C0002" ()
    ; "thread root", key_exn ~thread:(Conversation.Thread "1712345678.000200") ()
    ; "direct message", key_exn ~thread:Conversation.Direct_message ()
    ; "guest's user", key_exn ~sender:(sender_exn ~user:"U0002" ()) ()
    ; "guest's workspace", key_exn ~sender:(sender_exn ~team:"T0002" ()) ()
    ]
  in
  List.iter
    (fun (field, other) ->
       check bool (field ^ " changes the stem") false
         (String.equal stem (Conversation.file_stem other)))
    others;
  (* "TA"+"BC" and "TAB"+"C" join to the same text; each field carries its
     length, so they stay two conversations. *)
  check bool "a field boundary changes the stem" false
    (String.equal
       (Conversation.file_stem (key_exn ~team_id:"TA" ~channel_id:"BC" ()))
       (Conversation.file_stem (key_exn ~team_id:"TAB" ~channel_id:"C" ())))
;;

let e1 = exchange "q1" "1.1" "a1" "1.2"
let e2 = exchange "q2" "2.1" "a2" "2.2"
let e3 = exchange "q3" "3.1" "a3" "3.2"
let roomy = 32768

let test_history_has_a_grant_boundary () =
  with_base_path (fun base_path ->
    List.iter (fun thread ->
      let address = key_exn ~thread () in
      let granted id =
        let grant_id = Authz_types.Slack_guest_grant_id.of_string id |> Result.get_ok in
        Conversation.for_grant address ~grant_id
      in
      let first = granted "grant-1" and second = granted "grant-2" in
      let history key = questions (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy) in
      append_exn ~base_path address e1;
      append_exn ~base_path first e2;
      check (list string) "fresh invitation starts empty" [] (history second);
      append_exn ~base_path second e3;
      check (list string) "old file remains readable" [ "q1" ] (history address);
      check (list string) "old grant is isolated" [ "q2" ] (history first);
      check (list string) "same grant can resume" [ "q3" ] (history (granted "grant-2")))
      [ Conversation.Thread root_ts; Conversation.Direct_message ])
;;

let test_appended_exchanges_come_back_oldest_first () =
  with_base_path (fun base_path ->
    let key = key_exn () in
    check (list string) "a conversation nobody wrote is empty" []
      (unstopped_questions "empty" (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy));
    append_exn ~base_path key e1;
    append_exn ~base_path key e2;
    check int "one row per exchange" 2 (List.length (row_sizes ~base_path key));
    let recent = recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy in
    check (list string) "oldest first" [ "q1"; "q2" ] (unstopped_questions "two" recent);
    check bool "both turns and their ts read back" true (recent.exchanges = [ e1; e2 ]);
    check (list string) "another thread is another conversation" []
      (questions
         (recent_exn ~base_path
            (key_exn ~thread:(Conversation.Thread "1712345678.000200") ())
            ~max_exchanges:20 ~max_bytes:roomy));
    (* Two guests in one thread: each walk reads only its own guest's
       exchanges (RFC a-keeper-answers-its-slack-guests §3.5). *)
    let other_guest = key_exn ~sender:(sender_exn ~user:"U0002" ()) () in
    check (list string) "another guest in the same thread sees none of them" []
      (questions (recent_exn ~base_path other_guest ~max_exchanges:20 ~max_bytes:roomy));
    append_exn ~base_path other_guest e3;
    check (list string) "and its own exchange stays out of the first guest's" [ "q1"; "q2" ]
      (questions (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy)))
;;

(* The bound counts exchanges, so the result starts with a guest's message
   and alternates. *)
let test_the_count_bound_keeps_the_newest_exchanges () =
  with_base_path (fun base_path ->
    let key = key_exn () in
    List.iter (append_exn ~base_path key) [ e1; e2; e3 ];
    let recent = recent_exn ~base_path key ~max_exchanges:2 ~max_bytes:roomy in
    check bool "the two newest, whole" true (recent.exchanges = [ e2; e3 ]);
    check (list string) "no exchange" []
      (questions (recent_exn ~base_path key ~max_exchanges:0 ~max_bytes:roomy)))
;;

let test_the_byte_bound_drops_from_the_oldest_side () =
  with_base_path (fun base_path ->
    let key = key_exn () in
    append_exn ~base_path key e1;
    append_exn ~base_path key e2;
    let s1, s2 =
      match row_sizes ~base_path key with
      | [ s1; s2 ] -> s1, s2
      | other -> failf "expected two rows, found %d" (List.length other)
    in
    (* Exactly the newest row: the tail window starts at e2. *)
    check (list string) "the row that fills the bound exactly" [ "q2" ]
      (unstopped_questions "s2" (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:s2));
    check (list string) "a row one byte too large stays out" [ "q2" ]
      (unstopped_questions "s1+s2-1"
         (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:(s1 + s2 - 1)));
    check (list string) "e1 joins once it fits" [ "q1"; "q2" ]
      (unstopped_questions "s1+s2"
         (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:(s1 + s2))))
;;

let test_an_exchange_larger_than_the_bound_is_dropped_whole () =
  with_base_path (fun base_path ->
    let key = key_exn () in
    append_exn ~base_path key (exchange "q1" "1.1" (String.make 1000 'x') "1.2");
    check (list string) "the newest exchange does not fit, so nothing does" []
      (unstopped_questions "long" (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:500));
    append_exn ~base_path key e2;
    check (list string) "exchanges older than the long one stay out" [ "q2" ]
      (unstopped_questions "after long"
         (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:500)))
;;

(* A row that is not an exchange ends the walk back like a bound does, and
   comes back next to the exchanges after it instead of failing the read. *)
let test_a_bad_row_stops_the_walk_back () =
  with_base_path (fun base_path ->
    let key = key_exn () in
    append_exn ~base_path key e1;
    let bad_at = file_size ~base_path key in
    append_raw ~base_path key "not json\n";
    append_exn ~base_path key e2;
    let recent = recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy in
    check (list string) "the exchanges after the bad row" [ "q2" ] (questions recent);
    (match recent.stopped_at with
     | Some { offset; error = Conversation.Not_json (_ : string) } ->
       check int "the bad row's byte" bad_at offset
     | Some { error = Conversation.Not_an_exchange | Conversation.Invalid_turn _; offset = (_ : int) } ->
       fail "read as JSON"
     | None -> fail "the walk passed the bad row");
    check (list string) "a bad row older than the result is not read" [ "q2" ]
      (unstopped_questions "count 1" (recent_exn ~base_path key ~max_exchanges:1 ~max_bytes:roomy));
    (* A direct message is one conversation for good, so a bad row in it
       must not end the guest's conversation. *)
    let dm = key_exn ~thread:Conversation.Direct_message () in
    append_exn ~base_path dm e1;
    let bad_at = file_size ~base_path dm in
    append_raw ~base_path dm "{\"role\":\"guest\",\"text\":\"hi\",\"ts\":\"1.5\"}\n";
    append_exn ~base_path dm e2;
    append_exn ~base_path dm e3;
    let recent = recent_exn ~base_path dm ~max_exchanges:20 ~max_bytes:roomy in
    check bool "the two exchanges after the bad row" true (recent.exchanges = [ e2; e3 ]);
    (match recent.stopped_at with
     | Some { offset; error = Conversation.Not_an_exchange } ->
       check int "the bad row's byte" bad_at offset
     | Some { error = Conversation.Not_json detail; offset = (_ : int) } ->
       failf "not read as JSON: %s" detail
     | Some { error = Conversation.Invalid_turn error; offset = (_ : int) } ->
       failf "read as an exchange shape: %s" (Conversation.turn_error_to_string error)
     | None -> fail "the walk passed the bad row");
    append_exn ~base_path dm (exchange "q4" "4.1" "a4" "4.2");
    check (list string) "the conversation goes on" [ "q2"; "q3"; "q4" ]
      (questions (recent_exn ~base_path dm ~max_exchanges:20 ~max_bytes:roomy)))
;;

(* A blank text would reach the provider as an empty text block, which it
   refuses. A Slack message that only carries a file has the text "". So no
   turn is blank: the constructor refuses one, and a stored row with one is a
   bad row like any other, not an exchange and not a crash. *)
let test_no_turn_is_blank () =
  List.iter
    (fun blank ->
       match Conversation.turn ~text:blank ~ts:"1.1" with
       | Ok (_ : Conversation.turn) -> failf "the blank text %S was accepted" blank
       | Error Conversation.Blank_text -> ())
    [ ""; " "; "\n\t" ];
  check string "a text is kept as written" " hi\n"
    (turn_exn ~text:" hi\n" ~ts:"1.1").text;
  with_base_path (fun base_path ->
    let key = key_exn () in
    append_exn ~base_path key e1;
    let bad_at = file_size ~base_path key in
    append_raw ~base_path key
      {|{"guest":{"text":"","ts":"1.5"},"keeper":{"text":"a","ts":"1.6"}}|};
    append_raw ~base_path key "\n";
    append_exn ~base_path key e2;
    let recent = recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy in
    check (list string) "the exchanges after the blank turn" [ "q2" ] (questions recent);
    match recent.stopped_at with
    | Some { offset; error = Conversation.Invalid_turn Conversation.Blank_text } ->
      check int "the blank row's byte" bad_at offset
    | Some { error = (Conversation.Not_json _ | Conversation.Not_an_exchange) as error; _ } ->
      failf "stopped for another reason: %s" (Conversation.row_error_to_string error)
    | None -> fail "a blank turn was read as an exchange")
;;

(* An append a crash cut short leaves part of an exchange row with no line
   break. It is no row, the rows before it still fill the byte bound, and the
   next append removes it instead of writing after it. *)
let test_a_torn_row_is_not_read_and_the_next_append_removes_it () =
  with_base_path (fun base_path ->
    let key = key_exn () in
    append_exn ~base_path key e1;
    append_exn ~base_path key e2;
    let s1, s2 =
      match row_sizes ~base_path key with
      | [ s1; s2 ] -> s1, s2
      | other -> failf "expected two rows, found %d" (List.length other)
    in
    append_raw ~base_path key {|{"guest":{"text":"q3","ts":"3.1"},"kee|};
    check (list string) "the row before the fragment, though the window ends in it" [ "q2" ]
      (unstopped_questions "s2" (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:s2));
    check (list string) "every row, when the window holds the whole file" [ "q1"; "q2" ]
      (unstopped_questions "roomy" (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy));
    append_exn ~base_path key e3;
    check (list string) "the next append starts a clean row" [ "q1"; "q2"; "q3" ]
      (unstopped_questions "after append"
         (recent_exn ~base_path key ~max_exchanges:20 ~max_bytes:roomy));
    let alone = key_exn ~thread:(Conversation.Thread "1712345678.000300") () in
    append_exn ~base_path alone e3;
    check int "no byte of the fragment is left"
      (s1 + s2 + file_size ~base_path alone)
      (file_size ~base_path key))
;;

module Guests = Env_config_keeper.KeeperSlackGuests

(* A base path whose runtime.toml is [content], read the way the server's boot
   load reads it. *)
let load_runtime_toml content =
  let base_path = Filename.temp_dir "slack-guest-settings-" "" in
  let config_dir = Filename.concat (Filename.concat base_path ".masc") "config" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Fs_compat.mkdir_p config_dir;
       Out_channel.with_open_bin
         (Filename.concat config_dir Config_dir_resolver.runtime_toml_filename)
         (fun channel -> Out_channel.output_string channel content);
       Keeper_runtime_config.load_and_apply ~base_path)
;;

let bounds () = Guests.history_exchanges (), Guests.history_bytes (), Guests.max_concurrent_walks ()

(* RFC §7: the operator writes the three values under [slack_guests]. *)
let test_the_runtime_file_sets_the_guest_walk_bounds () =
  Config_boot_overrides.reset_for_tests ();
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests (fun () ->
    check (triple int int int) "this build's defaults" (10, 32768, 2) (bounds ());
    (match
       load_runtime_toml
         "[slack_guests]\nhistory_exchanges = 7\nhistory_bytes = 4096\nmax_concurrent_walks = 3\n"
     with
     | Ok count -> check int "the three keys are applied" 3 count
     | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure));
    check (triple int int int) "the file's values" (7, 4096, 3) (bounds ());
    Config_boot_overrides.reset_for_tests ();
    match load_runtime_toml "[slack_guests]\nmax_concurrent_walks = 0\n" with
    | Ok (_ : int) -> fail "no guest walk at all was accepted"
    | Error failure ->
      check bool "the load fails in validation" true
        (failure.Keeper_runtime_config.kind = Keeper_runtime_config.Validate))
;;

let () =
  run
    "Keeper_slack_guest_conversation"
    [ ( "key"
      , [ test_case "a key refuses blank fields" `Quick test_a_key_refuses_blank_fields
        ; test_case "the file stem names one conversation" `Quick
            test_the_file_stem_names_one_conversation
        ] )
    ; ( "store"
      , [ test_case "appended exchanges come back oldest first" `Quick
            test_appended_exchanges_come_back_oldest_first
        ; test_case "each invitation has its own history" `Quick test_history_has_a_grant_boundary
        ; test_case "the count bound keeps the newest exchanges" `Quick
            test_the_count_bound_keeps_the_newest_exchanges
        ; test_case "the byte bound drops from the oldest side" `Quick
            test_the_byte_bound_drops_from_the_oldest_side
        ; test_case "an exchange larger than the bound is dropped whole" `Quick
            test_an_exchange_larger_than_the_bound_is_dropped_whole
        ; test_case "a bad row stops the walk back" `Quick test_a_bad_row_stops_the_walk_back
        ; test_case "no turn is blank" `Quick test_no_turn_is_blank
        ; test_case "a torn row is not read and the next append removes it" `Quick
            test_a_torn_row_is_not_read_and_the_next_append_removes_it
        ] )
    ; ( "settings"
      , [ test_case "the runtime file sets the guest walk bounds" `Quick
            test_the_runtime_file_sets_the_guest_walk_bounds
        ] )
    ]
;;
