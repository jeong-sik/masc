open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store

module MS = Masc.Keeper_world_observation_message_scope

let test_passive_rows_never_evict_the_direct_preview () =
  with_eio_fs (fun () ->
    let base_dir = temp_base_path "keeper-chat-direct-preview-passive" in
    Fun.protect
      ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
      (fun () ->
        let meta = make_meta "keeper-chat-direct-preview-passive" in
        let keeper_name = meta.name in
        K.append_turn ~base_dir ~keeper_name
          ~user_content:"what did you just say"
          ~user_attachments:[]
          ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
          ~assistant_content:"I just answered from direct chat."
          ();
        (* [load] keeps the newest 100 conversation rows. More passive rows than
           that arrive after the direct exchange. *)
        for index = 1 to 120 do
          let request_id =
            match
              Keeper_chat_delivery_identity.Request_id.of_string
                (Printf.sprintf "overheard-%d" index)
            with
            | Ok id -> id
            | Error detail -> Alcotest.fail detail
          in
          match
            K.append_user_message_once ~base_dir ~keeper_name
              ~delivery_key:
                (Keeper_chat_delivery_identity.Connector_message request_id)
              ~content:(Printf.sprintf "overheard %d" index)
              ~disposition:
                (if index mod 2 = 0
                 then K.Passive_row
                 else
                   K.Reaction_row
                     { emoji = "👍"; reacted_message_id = string_of_int index })
              ()
          with
          | Ok (K.Appended _) -> ()
          | Ok (K.Already_present _) ->
            Alcotest.failf "passive row %d was already present" index
          | Error error -> Alcotest.fail error
        done;
        let config = Masc.Workspace.default_config base_dir in
        Alcotest.(check (list string))
          "the preview keeps the direct exchange behind the passive rows"
          [ "what did you just say"; "I just answered from direct chat." ]
          (MS.collect_recent_direct_conversation ~config ~meta ()
           |> List.map (fun (line : MS.recent_direct_line) -> line.content))))

(* A passive row keeps its disposition across a reload and names no mention
   even when only the disposition is given, a later append still succeeds
   beside it, the strict read accepts it, an ordinary row reads as
   [Conversation], and a persisted disposition that is not known drops the row
   on the lenient read and fails the strict read with its reason. *)
let test_passive_row_disposition_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-passive-disposition" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-passive" in
      let connector_key value =
        match Keeper_chat_delivery_identity.Request_id.of_string value with
        | Ok id -> Keeper_chat_delivery_identity.Connector_message id
        | Error detail -> Alcotest.fail detail in
      let speaker = { K.speaker_id = Some "u1"; speaker_name = Some "ann";
                      speaker_authority = K.External } in
      let append ?disposition ~key content =
        match K.append_user_message_once ~base_dir ~keeper_name
            ~delivery_key:(connector_key key) ~content ~speaker
            ?disposition () with
        | Ok (K.Appended _) -> ()
        | Ok (K.Already_present _) -> Alcotest.failf "%s was already present" key
        | Error error -> Alcotest.fail error in
      let passive_text = "ask @keeper-passive later" in
      Alcotest.(check bool) "the passive text names a Keeper when parsed" true
        (Masc.Keeper_lane_mentions.mention_ids_of_content passive_text <> []);
      append ~key:"ordinary" "hello @keeper-passive";
      (* Only the disposition is given: the default [Parse_mentions] policy
         must not put the literal name into a passive row. *)
      append ~key:"overheard" ~disposition:K.Passive_row passive_text;
      append ~key:"after-passive" "a later ordinary row";
      let check_rows rows =
        match rows with
        | [ordinary; passive; later] ->
          Alcotest.(check bool) "an ordinary row reads as Conversation" true
            (ordinary.K.disposition = K.Conversation);
          Alcotest.(check bool) "an ordinary row keeps its parsed mention" true
            (ordinary.K.mentions <> []);
          Alcotest.(check bool) "a passive row keeps its disposition" true
            (passive.K.disposition = K.Passive_row);
          Alcotest.(check int) "a passive row names no mention" 0
            (List.length passive.K.mentions);
          Alcotest.(check bool) "a row after a passive row reads as Conversation" true
            (later.K.disposition = K.Conversation)
        | rows -> Alcotest.failf "expected 3 rows, got %d" (List.length rows) in
      check_rows (K.load ~base_dir ~keeper_name);
      (match K.load_all_result ~base_dir ~keeper_name with
       | Ok rows -> check_rows rows
       | Error error ->
         Alcotest.failf "strict load rejected a passive row: %s"
           (K.strict_decode_error_to_string error));
      let path = chat_path ~base_dir ~keeper_name in
      let raw = read_file path in
      Alcotest.(check bool) "the passive row persists its disposition" true
        (String_util.contains_substring raw {|"disposition":"passive"|});
      Alcotest.(check int) "only the passive row persists a disposition" 1
        (String.split_on_char '\n' raw
         |> List.filter (fun line -> String_util.contains_substring line {|"disposition"|})
         |> List.length);
      let unknown_line =
        {|{"id":"row-unknown","role":"user","content":"x","ts":1.0,"disposition":"shout"}|} in
      let oc = open_out_gen [ Open_append ] 0o600 path in
      output_string oc (unknown_line ^ "\n");
      close_out oc;
      Alcotest.(check int) "an unknown disposition drops its row" 3
        (List.length (K.load ~base_dir ~keeper_name));
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok _ -> Alcotest.fail "strict load accepted an unknown disposition"
      | Error error ->
        Alcotest.(check string) "the strict error names the disposition"
          (Printf.sprintf "%s:4 unknown chat row disposition \"shout\"" path)
          (K.strict_decode_error_to_string error))

module PC = Masc.Keeper_passive_context

let passive_room = "discord:guild:room"

let passive_other_room = "discord:guild:other"

let request_id value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok id -> id
  | Error detail -> Alcotest.fail detail

let appended_row_id = function
  | Ok (K.Appended { row_id }) -> row_id
  | Ok (K.Already_present _) -> Alcotest.fail "the row was already present"
  | Error error -> Alcotest.fail error

(* A transcript written the way the Discord path writes it: passive rows keyed
   by their message, a trigger's user row and its terminal row keyed by the
   operation. *)
let with_passive_transcript name run =
  let base_dir = temp_base_path name in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-passive-quote" in
      let speaker =
        { K.speaker_id = Some "u1"; speaker_name = Some "ann";
          speaker_authority = K.External }
      in
      let passive ?(conversation_id = passive_room) message_id content =
        appended_row_id
          (K.append_user_message_once ~base_dir ~keeper_name
             ~delivery_key:
               (Keeper_chat_delivery_identity.Connector_message
                  (request_id ("passive-" ^ message_id)))
             ~content ~speaker ~conversation_id ~external_message_id:message_id
             ~disposition:K.Passive_row ())
      in
      let operation op = Keeper_chat_delivery_identity.Operation (request_id op) in
      let trigger ?(conversation_id = passive_room) ?message_id ?passive_quote op =
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:(operation op) ~content:("trigger " ^ op) ~speaker
          ~conversation_id ?external_message_id:message_id ?passive_quote ()
      in
      let reply op =
        ignore
          (appended_row_id
             (K.append_assistant_message_once ~base_dir ~keeper_name
                ~delivery_key:(operation op) ~content:("reply " ^ op)
                ~conversation_id:passive_room ()))
      in
      (* Stands for the operation ledger. *)
      let ledger = ref [] in
      let succeed op = ledger := op :: !ledger in
      let succeeded id =
        Ok (List.mem (Keeper_chat_delivery_identity.Request_id.to_string id) !ledger)
      in
      let rows () =
        match K.load_all_result ~base_dir ~keeper_name with
        | Ok rows -> rows
        | Error error -> Alcotest.fail (K.strict_decode_error_to_string error)
      in
      run ~base_dir ~keeper_name ~passive ~trigger ~reply ~succeed ~succeeded ~rows)

let quote_shape (quote : K.passive_quote) =
  quote.earlier_row_ids, quote.through_row_id, quote.omitted_older

let selected ~succeeded ~trigger rows =
  match
    PC.select ~succeeded ~conversation_id:passive_room
      ~trigger_message_id:trigger rows
  with
  | Ok quote -> quote
  | Error error -> Alcotest.fail (PC.error_to_string error)

let check_selected label expected ~succeeded ~trigger rows =
  Alcotest.(check (option (triple (list string) string int)))
    label expected
    (Option.map quote_shape (selected ~succeeded ~trigger rows))

let required_quote ~succeeded ~trigger rows =
  match selected ~succeeded ~trigger rows with
  | Some quote -> quote
  | None -> Alcotest.fail "expected rows to quote"

let test_passive_quote_is_read_only_after_its_operation_succeeds () =
  with_passive_transcript "keeper-passive-quote-read"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply ~succeed ~succeeded
         ~rows ->
      let first = passive "101" "one" in
      ignore (passive ~conversation_id:passive_other_room "102" "elsewhere");
      ignore (appended_row_id (trigger "op-plain"));
      let second = passive "103" "two" in
      let third = passive "105" "three" in
      check_selected "newer rows and other rooms are not quoted"
        (Some ([ first ], second, 0)) ~succeeded ~trigger:"104" (rows ());
      let quote = required_quote ~succeeded ~trigger:"104" (rows ()) in
      ignore (appended_row_id (trigger ~message_id:"104" ~passive_quote:quote "op-undelivered"));
      reply "op-undelivered";
      check_selected "a reply row alone reads nothing"
        (Some ([ first; second ], third, 0)) ~succeeded ~trigger:"106" (rows ());
      succeed "op-plain";
      check_selected "the success of an operation that quoted nothing reads nothing"
        (Some ([ first; second ], third, 0)) ~succeeded ~trigger:"106" (rows ());
      ignore (appended_row_id (trigger ~message_id:"104" ~passive_quote:quote "op-posted"));
      succeed "op-posted";
      check_selected "a success without a reply row covers what it quoted"
        (Some ([], third, 0)) ~succeeded ~trigger:"106" (rows ());
      check_selected "nothing is left before a trigger already read past"
        None ~succeeded ~trigger:"104" (rows ()))

let test_late_passive_quote_preserves_coverage () =
  with_passive_transcript "keeper-passive-quote-late"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let record op message_id quote =
        ignore (appended_row_id (trigger ~message_id ~passive_quote:quote op))
      in
      ignore (passive "101" "one");
      let oldest = required_quote ~succeeded ~trigger:"150" (rows ()) in
      ignore (passive "201" "two");
      let middle = required_quote ~succeeded ~trigger:"250" (rows ()) in
      ignore (passive "301" "three");
      let newest = required_quote ~succeeded ~trigger:"350" (rows ()) in
      (* Neither the first nor the last user row holds the furthest quote. *)
      record "op-middle" "250" middle;
      record "op-newest" "350" newest;
      record "op-oldest" "150" oldest;
      succeed "op-newest";
      succeed "op-middle";
      succeed "op-oldest";
      let fourth = passive "401" "four" in
      check_selected "the late success keeps the newest quote covered"
        (Some ([], fourth, 0)) ~succeeded ~trigger:"450" (rows ()))

let test_passive_quote_preserves_later_message_written_first () =
  with_passive_transcript "keeper-passive-quote-inverted"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let newer = passive "300" "later message written first" in
      let older = passive "100" "earlier message written later" in
      let quote = required_quote ~succeeded ~trigger:"200" (rows ()) in
      Alcotest.(check (triple (list string) string int))
        "first trigger quotes only the earlier message"
        ([], older, 0) (quote_shape quote);
      ignore (appended_row_id (trigger ~message_id:"200" ~passive_quote:quote "op-first"));
      succeed "op-first";
      check_selected "the later trigger still quotes the unseen message"
        (Some ([], newer, 0)) ~succeeded ~trigger:"400" (rows ()))

let test_passive_quote_coverage_is_conversation_scoped () =
  with_passive_transcript "keeper-passive-quote-conversation-scope"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let row = passive "100" "only in this conversation" in
      let quote = required_quote ~succeeded ~trigger:"200" (rows ()) in
      ignore
        (appended_row_id
           (trigger ~conversation_id:passive_other_room ~message_id:"200"
              ~passive_quote:quote "op-other-room"));
      succeed "op-other-room";
      check_selected "a foreign conversation cannot consume the passive row"
        (Some ([], row, 0)) ~succeeded ~trigger:"300" (rows ()))

let test_succeeded_passive_quote_requires_trigger_id () =
  with_passive_transcript "keeper-passive-quote-missing-trigger"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let older = passive "100" "earlier message" in
      let quote = required_quote ~succeeded ~trigger:"200" (rows ()) in
      ignore (appended_row_id (trigger ~passive_quote:quote "op-missing-id"));
      check_selected "an unsettled quote does not consume the eligible row"
        (Some ([], older, 0)) ~succeeded ~trigger:"300" (rows ());
      succeed "op-missing-id";
      match
        PC.select ~succeeded ~conversation_id:passive_room
          ~trigger_message_id:"300" (rows ())
      with
      | Error (PC.Quote_trigger_id_unavailable { operation_id }) ->
        Alcotest.(check string) "the error identifies the operation"
          "op-missing-id" operation_id
      | Error (PC.Trigger_id_not_a_message_id _ | PC.Quoted_row_not_found _
              | PC.Operation_unread _) | Ok _ ->
        Alcotest.fail "a successful quote requires its recorded trigger ID")

let test_passive_quote_keeps_the_newest_lines () =
  with_passive_transcript "keeper-passive-quote-limit"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger:_ ~reply:_ ~succeed:_
         ~succeeded ~rows ->
      let limit = MS.default_recent_direct_limit in
      let ids =
        List.init (limit + 2) (fun index ->
          passive
            (string_of_int (101 + index))
            (if index = limit + 1
             then "first part\n" ^ String.make 700 'x'
             else Printf.sprintf "line %d" index))
      in
      let newest = List.nth ids (limit + 1) in
      let quote = required_quote ~succeeded ~trigger:"999" (rows ()) in
      Alcotest.(check (triple (list string) string int))
        "the newest rows are quoted and the older ones counted"
        (List.filteri (fun index _ -> index >= 2 && index <= limit) ids, newest, 2)
        (quote_shape quote);
      match PC.quoted_lines ~conversation_id:passive_room quote (rows ()) with
      | Error error -> Alcotest.fail (PC.error_to_string error)
      | Ok lines ->
        Alcotest.(check int) "one line per quoted row" limit (List.length lines);
        Alcotest.(check (list string)) "lines keep transcript order"
          (List.init (limit - 1) (fun index -> Printf.sprintf "line %d" (index + 2)))
          (List.filteri (fun index _ -> index < limit - 1) lines
           |> List.map (fun (line : PC.line) -> line.text));
        let long = List.nth lines (limit - 1) in
        Alcotest.(check string) "the speaker is the recorded name" "ann" long.speaker;
        Alcotest.(check bool) "a long body is one line with its cut marked" true
          (String.starts_with ~prefix:"first part x" long.text
           && String.ends_with ~suffix:"..." long.text
           && not (String.contains long.text '\n')))

let test_passive_quote_bounds_and_errors () =
  with_passive_transcript "keeper-passive-quote-errors"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed:_
         ~succeeded ~rows ->
      let shorter = passive "99" "older by number" in
      ignore (passive "1001" "newer by number");
      check_selected "message ids order as numbers, not as text"
        (Some ([], shorter, 0)) ~succeeded ~trigger:"100" (rows ());
      (match
         PC.select ~succeeded ~conversation_id:passive_room
           ~trigger_message_id:"msg-1" (rows ())
       with
       | Error (PC.Trigger_id_not_a_message_id { message_id }) ->
         Alcotest.(check string) "the error names the id" "msg-1" message_id
       | Error (PC.Quoted_row_not_found _ | PC.Operation_unread _ | PC.Quote_trigger_id_unavailable _) | Ok _ ->
         Alcotest.fail "a trigger id that is no message id bounded a quote");
      let quoted_ids ids =
        match List.rev ids with
        | through_row_id :: older ->
          { K.through_row_id; earlier_row_ids = List.rev older; omitted_older = 0 }
        | [] -> Alcotest.fail "a quote needs a row"
      in
      let refused label id =
        match
          PC.quoted_lines ~conversation_id:passive_room (quoted_ids [ id ])
            (rows ())
        with
        | Error (PC.Quoted_row_not_found { row_id }) ->
          Alcotest.(check string) label id row_id
        | Error (PC.Trigger_id_not_a_message_id _ | PC.Operation_unread _ | PC.Quote_trigger_id_unavailable _) | Ok _ ->
          Alcotest.failf "%s was read" label
      in
      let ordinary = appended_row_id (trigger "op-ordinary") in
      refused "an ordinary row" ordinary;
      refused "a passive row of another conversation"
        (passive ~conversation_id:passive_other_room "98" "elsewhere");
      ignore
        (appended_row_id (trigger ~message_id:"100" ~passive_quote:(quoted_ids [ shorter ]) "op-asked"));
      match
        PC.select
          ~succeeded:(fun _ -> Error "ledger closed")
          ~conversation_id:passive_room ~trigger_message_id:"100" (rows ())
      with
      | Error (PC.Operation_unread { operation_id; detail }) ->
        Alcotest.(check (pair string string))
          "an unanswered ledger is an error, not an unread quote"
          ("op-asked", "ledger closed") (operation_id, detail)
      | Error (PC.Trigger_id_not_a_message_id _ | PC.Quoted_row_not_found _ | PC.Quote_trigger_id_unavailable _)
      | Ok _ ->
        Alcotest.fail "a quote was selected without knowing the position")

let test_passive_quote_row_contract () =
  with_passive_transcript "keeper-passive-quote-contract"
    (fun ~base_dir ~keeper_name ~passive ~trigger ~reply:_ ~succeed:_
         ~succeeded:_ ~rows ->
      let first = passive "101" "one" in
      let second = passive "102" "two" in
      let quote =
        { K.earlier_row_ids = [ first ]; through_row_id = second; omitted_older = 3 }
      in
      let trigger_row = appended_row_id (trigger ~passive_quote:quote "op-retried") in
      (match trigger "op-retried" with
       | Ok (K.Already_present { row_id }) ->
         Alcotest.(check string) "a retry finds the same row" trigger_row row_id
       | Ok (K.Appended _) -> Alcotest.fail "a retry wrote a second user row"
       | Error error -> Alcotest.fail error);
      let stored =
        List.find_map
          (fun (row : K.chat_message) ->
             if String.equal row.id trigger_row then row.passive_quote else None)
          (rows ())
      in
      Alcotest.(check (option (triple (list string) string int)))
        "the retried row keeps what it first quoted"
        (Some (quote_shape quote))
        (Option.map quote_shape stored);
      let path = chat_path ~base_dir ~keeper_name in
      let before = read_file path in
      (match
         K.append_user_message_once ~base_dir ~keeper_name
           ~delivery_key:
             (Keeper_chat_delivery_identity.Connector_message (request_id "m3"))
           ~content:"overheard" ~disposition:K.Passive_row ~passive_quote:quote ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "a passive row accepted a quote");
      Alcotest.(check string) "the refused row was not written" before (read_file path);
      List.iter
        (fun (label, unreadable) ->
           (match trigger ~passive_quote:unreadable ("op-" ^ label) with
            | Error _ -> ()
            | Ok _ -> Alcotest.failf "a quote with %s was written" label);
           Alcotest.(check string) "an unreadable quote never reaches the file" before
             (read_file path))
        [ "repeat", { quote with earlier_row_ids = [ second ] }
        ; "blank", { quote with through_row_id = " " }
        ; "count", { quote with omitted_older = -1 }
        ];
      let rows_before = List.length (K.load ~base_dir ~keeper_name) in
      let bad_rows =
        [ {|{"id":"bad-role","role":"assistant","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0}}|}
        ; {|{"id":"bad-repeat","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":["a"],"omitted_older":0}}|}
        ; {|{"id":"bad-count","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":-1}}|}
        ; {|{"id":"bad-extra","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0,"at":1}}|}
        ; {|{"id":"bad-passive","role":"user","content":"x","ts":1.0,"disposition":"passive","passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0}}|}
        ; {|{"id":"bad-blank","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":" ","earlier_row_ids":[],"omitted_older":0}}|}
        ; {|{"id":"bad-number","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[1],"omitted_older":0}}|}
        ]
      in
      List.iter
        (fun line ->
           let channel = open_out_gen [ Open_append ] 0o600 path in
           output_string channel (line ^ "\n");
           close_out channel;
           (match K.load_all_result ~base_dir ~keeper_name with
            | Ok _ -> Alcotest.failf "strict load accepted %s" line
            | Error _ -> ());
           Alcotest.(check int) "a row with an untrusted quote is dropped" rows_before
             (List.length (K.load ~base_dir ~keeper_name));
           let channel = open_out_gen [ Open_trunc; Open_wronly ] 0o600 path in
           output_string channel before;
           close_out channel)
        bad_rows)

(* A reaction row keeps the emoji and the message it was put on as one typed
   value. It has no message id of its own, and the writer and both readers
   refuse one that does. *)
let test_reaction_row_contract () =
  let base_dir = temp_base_path "keeper-chat-store-reaction-row" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-reaction" in
      let reaction : K.reaction = { emoji = "👍"; reacted_message_id = "101" } in
      let append ?external_message_id ?(reaction = reaction) key =
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:
            (Keeper_chat_delivery_identity.Connector_message (request_id key))
          ~content:"reacted 👍 to message_id 101 @keeper-reaction"
          ~speaker:
            { K.speaker_id = Some "u1"; speaker_name = Some "ann";
              speaker_authority = K.External }
          ?external_message_id
          ~disposition:(K.Reaction_row reaction)
          ()
      in
      ignore (appended_row_id (append "reaction-1") : string);
      (match append "reaction-1" with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) -> Alcotest.fail "a redelivery wrote a second row"
       | Error error -> Alcotest.fail error);
      let path = chat_path ~base_dir ~keeper_name in
      let before = read_file path in
      List.iter
        (fun (label, refused) ->
           (match refused () with
            | Error _ -> ()
            | Ok _ -> Alcotest.failf "%s was written" label);
           Alcotest.(check string) (label ^ " never reaches the file") before
             (read_file path))
        [ ( "a reaction row with a message id"
          , fun () -> append ~external_message_id:"555" "reaction-2" )
        ; ( "a reaction without an emoji"
          , fun () -> append ~reaction:{ reaction with emoji = " " } "reaction-3" )
        ; ( "a reaction without a message"
          , fun () ->
              append ~reaction:{ reaction with reacted_message_id = "" } "reaction-4" )
        ];
      (match K.load_all_result ~base_dir ~keeper_name with
       | Ok [ row ] ->
         Alcotest.(check bool) "the row reads back as that reaction" true
           (row.K.disposition = K.Reaction_row reaction);
         Alcotest.(check int) "it names no mention" 0 (List.length row.K.mentions);
         Alcotest.(check (option string)) "it has no message id" None
           row.K.external_message_id
       | Ok rows -> Alcotest.failf "expected 1 row, got %d" (List.length rows)
       | Error error -> Alcotest.fail (K.strict_decode_error_to_string error));
      let valid = {|{"kind":"reaction","emoji":"👍","message_id":"101"}|} in
      let line ?(role = "user") ?(extra = "") disposition =
        Printf.sprintf
          {|{"id":"bad","role":"%s","content":"x","ts":1.0,"disposition":%s%s}|}
          role disposition extra
      in
      List.iter
        (fun bad ->
           let channel = open_out_gen [ Open_append ] 0o600 path in
           output_string channel (bad ^ "\n");
           close_out channel;
           (match K.load_all_result ~base_dir ~keeper_name with
            | Ok _ -> Alcotest.failf "strict load accepted %s" bad
            | Error _ -> ());
           Alcotest.(check int) "an untrusted reaction row is dropped" 1
             (List.length (K.load ~base_dir ~keeper_name));
           let channel = open_out_gen [ Open_trunc; Open_wronly ] 0o600 path in
           output_string channel before;
           close_out channel)
        [ line {|{"kind":"reaction","emoji":"👍"}|}
        ; line {|{"kind":"reaction","emoji":" ","message_id":"101"}|}
        ; line {|{"kind":"other","emoji":"👍","message_id":"101"}|}
        ; line {|{"kind":"reaction","emoji":"👍","message_id":"101","by":"u1"}|}
        ; line {|{"kind":"reaction","emoji":"👍","message_id":101}|}
        ; line ~role:"assistant" valid
        ; line ~extra:{|,"external_message_id":"555"|} valid
        ; line
            ~extra:
              {|,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0}|}
            valid
        ])

(* A window of four rows keeps one conversation row. Reaction rows take none of
   that room. *)
let test_a_reaction_takes_no_conversation_room () =
  let base_dir = temp_base_path "keeper-chat-store-reaction-window" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-reaction-window" in
      let append ?disposition key content =
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:
            (Keeper_chat_delivery_identity.Connector_message (request_id key))
          ~content
          ~speaker:
            { K.speaker_id = Some "u1"; speaker_name = Some "ann";
              speaker_authority = K.External }
          ?disposition
          ()
        |> appended_row_id
      in
      let react key =
        append
          ~disposition:(K.Reaction_row { emoji = "👍"; reacted_message_id = "101" })
          key "reacted 👍 to message_id 101"
      in
      let message = append "window-message" "hello" in
      let first = react "window-reaction-1" in
      let second = react "window-reaction-2" in
      let page : K.page = K.load_page ~base_dir ~keeper_name ~max_total:4 () in
      Alcotest.(check (list string)) "the message stays beside the reactions"
        [ message; first; second ]
        (List.map (fun (row : K.chat_message) -> row.id) page.messages))

let suites =
  [ ( "passive rows and reactions"
    , [ Alcotest.test_case "passive row keeps its disposition and names no mention" `Quick
            test_passive_row_disposition_roundtrip
      ; Alcotest.test_case "passive rows never evict the direct preview" `Quick
            test_passive_rows_never_evict_the_direct_preview
      ; Alcotest.test_case "a passive quote is read only after its operation succeeds"
            `Quick test_passive_quote_is_read_only_after_its_operation_succeeds
      ; Alcotest.test_case "a late success preserves existing passive quote coverage" `Quick
            test_late_passive_quote_preserves_coverage
      ; Alcotest.test_case "passive quote preserves later message written first" `Quick
            test_passive_quote_preserves_later_message_written_first
      ; Alcotest.test_case "passive quote coverage is conversation scoped" `Quick
            test_passive_quote_coverage_is_conversation_scoped
      ; Alcotest.test_case "a succeeded passive quote requires a trigger ID"
            `Quick test_succeeded_passive_quote_requires_trigger_id
      ; Alcotest.test_case "a passive quote keeps the newest lines" `Quick
            test_passive_quote_keeps_the_newest_lines
      ; Alcotest.test_case "passive quote bounds and errors" `Quick
            test_passive_quote_bounds_and_errors
      ; Alcotest.test_case "passive quote row contract" `Quick
            test_passive_quote_row_contract
      ; Alcotest.test_case "reaction row contract" `Quick
            test_reaction_row_contract
      ; Alcotest.test_case "a reaction takes no conversation room" `Quick
            test_a_reaction_takes_no_conversation_room
      ] )
  ]
