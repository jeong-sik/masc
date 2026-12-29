(* Keeper_surface_read lane filter + roster fold.

   Pure-module tests: chat_message fixtures in, JSON out. The store
   I/O path (Keeper_chat_store.load) is covered by
   test_keeper_chat_store. *)

open Alcotest

module Store = Masc.Keeper_chat_store
module SR = Masc.Keeper_surface_read
module Cursor = Masc.Keeper_chat_history_page
module TR = Masc.Keeper_slack_thread_read
module Rest = Slack_rest_client

let fixture_cursor =
  let path = Filename.temp_file "surface-page-cursor" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    let channel = open_out path in
    Fun.protect ~finally:(fun () -> close_out channel) (fun () ->
      output_string channel "{\"id\":\"first\"}\n{\"id\":\"last\"}\n");
    match Cursor.read ~path ~owner:"surface-projection-test" ~max_rows:1 () with
    | Ok { next_cursor = Some cursor; _ } -> cursor
    | Ok _ | Error _ -> fail "fixture must produce a physical cursor")

let no_writer (_ : Store.chat_message) = None

let respond ?bindings ?passive_replay_error ?(writer = no_writer) ~surface ~cursor ~next_cursor
    history_messages =
  SR.respond ?bindings ?passive_replay_error ~writer ~surface ~cursor
    { Store.history_messages; next_cursor }

let msg ~ts ?lane ?speaker ~role content : Store.chat_message =
  let surface =
    Option.map
      (fun label -> Masc.Surface_ref.Gate { label; address = [] })
      lane
  in
  {
    id = "test-msg";
    role;
    content;
    ts;
    attachments = None;
    tool_call_id = None;
    execution_id = None;
    tool_call_name = None;
    surface;
    conversation_id = None;
    external_message_id = None;
    workspace_id = None;
    sender_workspace_id = None;
    slack_bot_id = None;
    slack_secondary_content = None;
    dashboard_sender = None;
    speaker;
    audio = None;
    blocks = None;
    mentions = [];
    turn_ref = None;
    reply_capture = None;
    failure_kind = None;
    stream_lifecycle = None;
    approval_lifecycle = None;
    delivery_provenance = None;
    disposition = Store.Conversation;
    passive_quote = None;
  }

let external_speaker ?name id : Store.speaker =
  { speaker_id = Some id; speaker_name = name; speaker_authority = Store.External }

let parse s = Yojson.Safe.from_string s

let answered = function
  | Ok body -> parse body
  | Error refusal -> failf "expected an answer, got the refusal %S" refusal

let refused = function
  | Error refusal -> refusal
  | Ok body -> failf "expected a refusal, got %s" body

let member key json = Yojson.Safe.Util.member key json

let to_list json = Yojson.Safe.Util.to_list json

let to_int json = Yojson.Safe.Util.to_int json

let to_string_j json = Yojson.Safe.Util.to_string json

let discord_fixture : Store.chat_message list =
  [
    msg ~ts:1.0 ~lane:"dashboard" ~role:Store.Role.User "hello from owner";
    msg ~ts:2.0 ~lane:"discord"
      ~speaker:(external_speaker ~name:"minsu_old" "98791450001")
      ~role:Store.Role.User "first discord message";
    msg ~ts:2.5 ~lane:"discord" ~role:Store.Role.Assistant "keeper reply";
    msg ~ts:3.0 ~lane:"discord"
      ~speaker:(external_speaker ~name:"Minsu" "98791450001")
      ~role:Store.Role.User "second discord message";
    msg ~ts:4.0 ~lane:"discord"
      ~speaker:(external_speaker "55500001111")
      ~role:Store.Role.User "drive-by, no display name";
    msg ~ts:5.0 ~role:Store.Role.User "unscoped row";
  ]

let test_lane_filter_excludes_other_surfaces_and_unscoped () =
  let json = answered (respond ~surface:"discord" ~cursor:None ~next_cursor:None discord_fixture) in
  check int "lane rows" 4 (to_int (member "lane_row_count" json));
  check int "returned" 4 (to_int (member "returned" json));
  let contents =
    to_list (member "messages" json)
    |> List.map (fun m -> to_string_j (member "content" m))
  in
  check (list string) "chronological lane contents"
    [
      "first discord message";
      "keeper reply";
      "second discord message";
      "drive-by, no display name";
    ]
    contents

let test_replay_failure_keeps_committed_rows () =
  let json = answered (respond ~surface:"discord" ~cursor:None ~next_cursor:None
    ~passive_replay_error:"writing receipt failed" discord_fixture) in
  check int "already committed rows remain readable" 4 (to_int (member "returned" json));
  check string "the missing context is visible" "writing receipt failed"
    (to_string_j (member "passive_replay_error" json))
;;

(* The runtime judges each line ([SR.row_writer]); the read only writes what
   it hears, next to the speaker fields, and leaves lines it is not told of. *)
let test_lines_carry_the_writer_they_are_given () =
  let writer (m : Store.chat_message) =
    match m.speaker with
    | Some { speaker_id = Some "55500001111"; _ } -> Some Masc.Outside_text_writer.Principal
    | Some { speaker_id = Some _; _ } ->
      Some (Masc.Outside_text_writer.Standing Outside_text_laws.Stranger)
    | Some { speaker_id = None; _ } | None -> None
  in
  let json =
    answered (respond ~writer ~surface:"discord" ~cursor:None ~next_cursor:None discord_fixture)
  in
  let writers =
    to_list (member "messages" json)
    |> List.map (fun m ->
      match member "writer" m with
      | `String label -> label
      | `Null -> "-"
      | other -> failf "writer must be a string, got %s" (Yojson.Safe.to_string other))
  in
  check (list string) "each line's writer" [ "stranger"; "-"; "stranger"; "principal" ] writers
;;

let test_lane_file_descriptors_respect_the_writer () =
  let module W = Masc.Outside_text_writer in
  let file : Store.attachment =
    { id = Attachment_store.id_of_sha256 (Agent_core_sha256.digest_string "body")
    ; att_type = Document; name = "agenda.md"; size = 4; mime_type = "text/markdown"
    ; data = "secret payload"; width = None; height = None }
  in
  let row =
    { (msg ~ts:5. ~role:Store.Role.User "read this") with
      surface = Some (Masc.Surface_ref.Slack { team_id = Some "T1"; channel_id = "C1";
        thread_ts = Some "1700000000.000100"; channel_name = None })
    ; external_message_id = Some "1700000001.000101"
    ; attachments = Some [file; { file with id = "untrusted" }] }
  in
  let for_writer identity =
    let page = answered (respond ~writer:(fun _ -> identity) ~surface:"slack"
      ~cursor:None ~next_cursor:None [row]) in
    let line = List.hd (to_list (member "messages" page)) in
    check string "bound conversation" "C1" (to_string_j (member "channel_id" line));
    check string "parent id" "1700000000.000100" (to_string_j (member "thread_ts" line));
    match to_list (member "attachments" line) with
    | [stored; inline] ->
      check string "filename stays with its row" file.name (to_string_j (member "name" stored));
      check int "byte count" file.size (to_int (member "size" stored));
      check bool "no attachment data or arbitrary handle" true
        (member "data" stored = `Null && member "data" inline = `Null
          && member "attachment_id" inline = `Null);
      member "attachment_id" stored
    | _ -> fail "expected descriptors for both uploads"
  in
  check string "principal can refer to the upload" file.id (to_string_j (for_writer (Some W.Principal)));
  List.iter (fun writer ->
    check bool "others' metadata does not confer a read handle" true (for_writer writer = `Null))
    [None; Some W.Manager; Some (W.Standing Outside_text_laws.Stranger)]
;;

let test_roster_groups_by_id_latest_name_wins () =
  let json = answered (respond ~surface:"discord" ~cursor:None ~next_cursor:None discord_fixture) in
  let participants = to_list (member "participants" json) in
  check int "two participants" 2 (List.length participants);
  let find id =
    List.find
      (fun p -> String.equal (to_string_j (member "id" p)) id)
      participants
  in
  let minsu = find "98791450001" in
  check string "latest name wins" "Minsu" (to_string_j (member "name" minsu));
  check int "message_count" 2 (to_int (member "message_count" minsu));
  check (float 0.001) "first_seen" 2.0
    (Yojson.Safe.Util.to_number (member "first_seen" minsu));
  check (float 0.001) "last_seen" 3.0
    (Yojson.Safe.Util.to_number (member "last_seen" minsu));
  let driveby = find "55500001111" in
  check bool "no name field when never given" true
    (member "name" driveby = `Null);
  (* Sorted by last_seen descending: the drive-by (4.0) outranks Minsu (3.0). *)
  check string "roster order: most recent first" "55500001111"
    (to_string_j (member "id" (List.hd participants)))

(* A reaction is shown with what it is, and does not make its account a
   participant or count as something it said. *)
let test_a_reaction_row_is_typed_and_not_counted () =
  let reaction : Store.reaction = { emoji = "👍"; reacted_message_id = "101" } in
  let row speaker_id ~ts =
    { (msg ~ts ~lane:"discord" ~speaker:(external_speaker speaker_id)
         ~role:Store.Role.User "reacted 👍 to message_id 101")
      with disposition = Store.Reaction_row reaction
    }
  in
  let json =
    answered
      (respond ~surface:"discord" ~cursor:None ~next_cursor:None
         (discord_fixture @ [ row "98791450001" ~ts:8.0; row "700" ~ts:9.0 ]))
  in
  let participants = to_list (member "participants" json) in
  check int "a reaction adds no participant" 2 (List.length participants);
  let minsu =
    List.find
      (fun p -> String.equal (to_string_j (member "id" p)) "98791450001")
      participants
  in
  check int "message_count leaves reactions out" 2
    (to_int (member "message_count" minsu));
  let reactions =
    to_list (member "messages" json)
    |> List.filter_map (fun m ->
      match member "reaction" m with
      | `Null -> None
      | reaction -> Some reaction)
  in
  check int "both reaction rows are marked" 2 (List.length reactions);
  List.iter
    (fun found ->
       check string "emoji" "👍" (to_string_j (member "emoji" found));
       check string "reacted message" "101" (to_string_j (member "message_id" found)))
    reactions

let test_page_preserves_all_lane_rows () =
  let json = answered (respond ~surface:"discord" ~cursor:None ~next_cursor:None discord_fixture) in
  check int "all page rows returned" 4 (to_int (member "returned" json));
  check int "lane count still full" 4 (to_int (member "lane_row_count" json));
  check int "roster still full" 2
    (List.length (to_list (member "participants" json)));
  let contents =
    to_list (member "messages" json)
    |> List.map (fun m -> to_string_j (member "content" m))
  in
  check (list string) "every lane row kept"
    [ "first discord message"; "keeper reply"; "second discord message"; "drive-by, no display name" ]
    contents

let test_keeper_own_lines_are_not_participants () =
  let json = answered (respond ~surface:"discord" ~cursor:None ~next_cursor:None discord_fixture) in
  let ids =
    to_list (member "participants" json)
    |> List.map (fun p -> to_string_j (member "id" p))
  in
  check bool "assistant line contributed no participant" false
    (List.exists (fun id -> String.equal id "keeper") ids)

let test_blank_surface_is_error () =
  let refusal =
    refused (respond ~surface:"  " ~cursor:None ~next_cursor:None discord_fixture)
  in
  check bool "the refusal says surface is required" true
    (String.length refusal > 0 && String.sub refusal 0 7 = "surface")

let test_empty_lane_is_success_with_zero_rows () =
  let json = answered (respond ~surface:"slack" ~cursor:None ~next_cursor:None discord_fixture) in
  check int "lane empty" 0 (to_int (member "lane_row_count" json));
  check int "no participants" 0
    (List.length (to_list (member "participants" json)))

(* The physical store cursor spans the whole page, including rows outside
   the requested lane. The projection must publish it unchanged. *)
let test_paging_fields_reflect_page_not_lane () =
  let json =
    answered (respond ~surface:"discord" ~cursor:None ~next_cursor:(Some fixture_cursor) discord_fixture)
  in
  check bool "has_more passthrough" true
    (Yojson.Safe.Util.to_bool (member "has_more" json));
  check string "cursor is the store cursor" (Cursor.cursor_to_string fixture_cursor)
    (to_string_j (member "next_cursor" json))

let test_cursor_absent_when_page_empty () =
  let json =
    answered (respond ~surface:"discord" ~cursor:None ~next_cursor:None [])
  in
  check bool "prefix exhausted" true (member "next_cursor" json = `Null)

(* Task-1596 — with binding knowledge, a label the runtime can prove
   wrong is refused with the post-shaped error JSON instead of a silent
   zero-row page. Without bindings the cases above keep the pure,
   unverified projection. *)
let no_slack_app = Channel_gate_slack_state.Unreachable Slack_app.No_app_file

let bindings =
  { SR.slack = no_slack_app; discord = [ "9876543210" ]
  ; discord_servers = [] }

let contains s sub =
  let n = String.length sub in
  let rec go i =
    i + n <= String.length s && (String.sub s i n = sub || go (i + 1))
  in
  go 0

let test_keeper_without_a_slack_app_cannot_read_slack () =
  let error =
    refused
      (respond ~bindings ~surface:"slack" ~cursor:None ~next_cursor:None
         discord_fixture)
  in
  check bool "error names the label" true (contains error "surface slack is unreachable");
  check bool "error names the reason" true
    (contains error "no Slack app of its own")

(* A Keeper bound only to a server still has Discord lanes to read, and one
   with neither a channel nor a server has none. *)
let test_server_binding_keeps_the_discord_lane_readable () =
  let server_only =
    { SR.slack = no_slack_app; discord = []
    ; discord_servers = [ "5550001" ] }
  in
  let json =
    answered
      (respond ~bindings:server_only ~surface:"discord" ~cursor:None
         ~next_cursor:None discord_fixture)
  in
  check bool "the lane reads" true (to_int (member "lane_row_count" json) > 0);
  let nothing =
    { SR.slack = no_slack_app; discord = []; discord_servers = [] }
  in
  let error =
    refused
      (respond ~bindings:nothing ~surface:"discord" ~cursor:None ~next_cursor:None
         discord_fixture)
  in
  check bool "the hint names servers too" true (contains error "discord servers: [none]")

let test_own_slack_app_keeps_slack_lane_readable_and_unreachable_refuses () =
  let slack_fixture =
    [ msg ~ts:1.0 ~lane:"slack" ~speaker:(external_speaker "U123")
        ~role:Store.Role.User "전용 앱 메시지" ]
  in
  let own_app =
    { SR.slack = Channel_gate_slack_state.Through_own_app { team_id = "T999" }
    ; discord = []
    ; discord_servers = []
    }
  in
  let json =
    answered
      (respond ~bindings:own_app ~surface:"slack" ~cursor:None ~next_cursor:None
         slack_fixture)
  in
  check int "own app slack lane reads" 1
    (to_int (member "lane_row_count" json));
  let verifying =
    { SR.slack = Channel_gate_slack_state.Unreachable Slack_app.App_verifying
    ; discord = []
    ; discord_servers = []
    }
  in
  let error =
    refused
      (respond ~bindings:verifying ~surface:"slack" ~cursor:None ~next_cursor:None
         slack_fixture)
  in
  check bool "verifying own app refuses with reason" true
    (contains error "not verified yet");
  let not_started =
    { SR.slack =
        Channel_gate_slack_state.Unreachable
          (Slack_app.App_not_started (Slack_app.Missing_token Slack_app.Bot_token))
    ; discord = []
    ; discord_servers = []
    }
  in
  let error =
    refused
      (respond ~bindings:not_started ~surface:"slack" ~cursor:None ~next_cursor:None
         slack_fixture)
  in
  check bool "an app that did not start explains why" true
    (contains error "did not start")

let test_unknown_label_is_error_with_page_labels () =
  let error =
    refused
      (respond ~bindings ~surface:"dicsord" ~cursor:None ~next_cursor:None
         discord_fixture)
  in
  check bool "hint names the page's real labels" true
    (contains error "dashboard, discord")

let test_gate_label_present_on_page_reads () =
  let gate_fixture =
    [ msg ~ts:6.0 ~lane:"calendar" ~role:Store.Role.User "standup moved" ]
  in
  let json =
    answered
      (respond ~bindings ~surface:"calendar" ~cursor:None ~next_cursor:None
         gate_fixture)
  in
  check int "gate label present on the page is a legitimate lane" 1
    (to_int (member "lane_row_count" json))

let test_gate_label_absent_from_page_is_error () =
  let error =
    refused
      (respond ~bindings ~surface:"calendar" ~cursor:None ~next_cursor:None
         discord_fixture)
  in
  check bool "gate label with no rows anywhere is refused" true
    (contains error "surface calendar matches no lane")

(* The page is the newest window. A gate lane whose rows are all older reads
   as an empty page with the cursor the caller pages back with. *)
let test_gate_label_behind_the_page_reads_with_a_cursor () =
  let json =
    answered
      (respond ~bindings ~surface:"calendar" ~cursor:None ~next_cursor:(Some fixture_cursor)
         discord_fixture)
  in
  check int "no rows of it on this page" 0 (to_int (member "lane_row_count" json));
  check bool "the cursor to page back is there" true
    (Yojson.Safe.Util.to_bool (member "has_more" json)
     && member "next_cursor" json <> `Null)

(* Paging back with [cursor] until [has_more] is false ends on the oldest
   page. That page is not the whole history either: the lane the caller just
   read may sit on a newer page, so its absence here is an empty page. *)
let test_gate_label_absent_from_the_oldest_page_reads () =
  let json =
    answered
      (respond ~bindings ~surface:"calendar" ~cursor:(Some fixture_cursor)
         ~next_cursor:None discord_fixture)
  in
  check int "no rows of it on this page" 0 (to_int (member "lane_row_count" json))

let test_known_lanes_still_read_with_bindings () =
  let json =
    answered
      (respond ~bindings ~surface:"discord" ~cursor:None ~next_cursor:None
         discord_fixture)
  in
  check int "bound connector lane reads as before" 4
    (to_int (member "lane_row_count" json));
  let json =
    answered
      (respond ~bindings ~surface:"dashboard" ~cursor:None ~next_cursor:None
         discord_fixture)
  in
  check int "core lane reads as before" 1
    (to_int (member "lane_row_count" json))

(* mode = "thread": the pure half of the Slack thread read. The channel
   choice, the token and the Slack call are the runtime's and are covered by
   the Slack REST client tests; here a page becomes JSON and a ts is parsed. *)

let test_thread_ts_accepts_a_slack_message_ts () =
  match Slack_ts.of_string "1700000000.000100" with
  | Ok thread_ts ->
    check string "round trip" "1700000000.000100" (Slack_ts.to_string thread_ts)
  | Error message -> failf "expected Ok, got %s" message

let test_thread_ts_refuses_anything_else () =
  List.iter
    (fun raw ->
      match Slack_ts.of_string raw with
      | Error _ -> ()
      | Ok _ -> failf "expected %S to be refused" raw)
    [ ""
    ; " 1700000000.000100"
    ; "1700000000"
    ; "1700000000."
    ; ".000100"
    ; "1.2.3"
    ; "abc.def"
    ; "1700000000.00010x"
    ; "1700000000.0001"
    ; "+1700000000.000100"
    ; "01700000000.000100"
    ]

let thread_page_body =
  {|{"ok":true,"messages":[{"ts":"1700000000.000100","user":"U1","text":"root","thread_ts":"1700000000.000100"},{"ts":"1700000001.000200","bot_id":"B9","subtype":"bot_message","text":"reply","thread_ts":"1700000000.000100"}],"has_more":true,"response_metadata":{"next_cursor":"abc="}}|}

(* A writer the test names: the author's user id, or [app] for a bot. *)
let writer (message : Rest.history_message) =
  match message.Rest.bot_id, message.Rest.user_id with
  | Some _, (Some _ | None) -> "app"
  | None, Some user -> "by-" ^ user
  | None, None -> "nobody"
;;

let thread_result_json ~body =
  match
    ( Rest.parse_conversations_replies_response ~status:200 ~body
    , Slack_ts.of_string "1700000000.000100" )
  with
  | Ok page, Ok thread_ts ->
    `Assoc
      (TR.result_fields ~channel_id:"C123" ~thread_ts ~writer
         ~channel:(fun ~channel_id:_ -> None) page)
  | Error error, _ -> failf "page: %a" Rest.pp_error error
  | _, Error message -> failf "thread_ts: %s" message

let test_upload_belongs_to_the_exact_live_message () =
  let body = Printf.sprintf {|{"ok":true,"has_more":false,"messages":[
    {"ts":"1.000001","user":"U1","files":[{"id":"F1","user":"U2","user_team":"T2"}]},
    {"ts":"1.000002","user":"U2","thread_ts":"1.000001",
     "blocks":[{"type":"image","slack_file":{"id":"F2"},"alt_text":"draft"}]},
    {"ts":"1.000003","user":"U1","thread_ts":"1.000001",
     "text":"masc-link-%s","files":[{"id":"F3"}]}]}|} (String.make 32 'b') in
  let page = Result.get_ok (Rest.parse_conversations_replies_response ~status:200 ~body) in
  let ts value = Result.get_ok (Slack_ts.of_string value) in
  let find ?(root = "1.000001") ?(page = page) id file_id =
    TR.file_on_message ~thread_ts:(ts root) ~message_ts:(ts id) ~file_id page in
  (match find "1.000002" "F2" with
   | Ok (message, file) ->
     check (option string) "the reply has a sender" (Some "U2") message.user_id;
     check string "the reply's file" "F2" file.if_id;
     check bool "an inline reference alone has no file creator" true
       (TR.file_writer ~kind_of:(fun ~user_id:_ -> Slack_user_kind.Unknown) file
        = Outside_text_laws.Unknown_writer)
   | Error _ -> fail "expected an inline upload");
  (match find "1.000001" "F1" with
   | Ok (message, file) ->
     check (option string) "the message sharer" (Some "U1") message.user_id;
     check bool "the file writer is its creator in the creator's workspace" true
       (TR.file_writer ~kind_of:(fun ~user_id:_ -> Slack_user_kind.Unknown) file
        = Outside_text_laws.Slack_account (Some "T2", "U2"))
   | Error _ -> fail "expected an unthreaded root upload");
  check bool "the parent cannot lend its upload to a reply" true
    (find "1.000002" "F1" = Error TR.File_not_on_message);
  check bool "the wrong thread cannot authorize a file" true
    (find ~root:"1.000000" "1.000002" "F2" = Error TR.Message_not_in_thread);
  check bool "control messages stay private" true
    (find "1.000003" "F3" = Error TR.Message_not_in_thread);
  check bool "deleted messages stay missing" true
    (find "1.000004" "F2" = Error TR.Message_not_in_thread);
  let ambiguous = { page with messages = page.messages @ page.messages } in
  check bool "two matching messages cannot prove one identity" true
    (find ~page:ambiguous "1.000002" "F2" = Error TR.Message_not_in_thread)
;;

let test_slack_file_details_distinguish_failure_from_unknown_creator () =
  let module L = Outside_text_laws in
  let listed_file = Option.get (Slack_file_object.decode (`Assoc ["id", `String "F1"])) in
  let module Files = Masc.Keeper_slack_inbound_files in
  let sender = L.Slack_account (Some "T1", "U1") in
  let run detail =
    let inspect () =
      let describe ~token:_ ~file_id:_ =
        Result.map_error (fun error -> Files.Lookup_failed error) detail in
      Files.For_testing.inspect ~base_path:"." ~token:"fixture" ~keeper_name:"fixture"
        ~file_writer:(TR.file_writer ~kind_of:(fun ~user_id:_ -> Slack_user_kind.Unknown))
        ~describe ~download:(fun ~authorize:_ ~token:_ ~url:_ ~max_bytes:_ ->
          fail "metadata should not download") listed_file
    in
    Masc.Keeper_surface_file_read.with_slack_file_details ~inspect
      ~respond:(fun ~metadata identity download ->
        let standing () =
          match identity with
          | L.Unknown_writer -> Masc.Outside_text_writer.Standing L.Unknown
          | _ -> Masc.Outside_text_writer.Standing L.Guest
        in
        Masc.Keeper_surface_file_content.respond ~presentation:As_uploaded
          ~source:(Slack {sender}) ~base_path:"." ~keeper_name:"fixture"
          ~observe:(fun _ -> fail "metadata should not start a reader")
          ~resolve:(fun ~kind:_ ~media_type:_ -> fail "metadata should not resolve a reader")
          ~standing ~bound:(fun () -> true) ~identity ~coordinates:[]
          ~metadata ~download)
  in
  let output (result : Masc.Keeper_tool_execution.t) =
    Yojson.Safe.from_string result.raw_output
  in
  let failed = run (Error (Rest.Http_status { code = 503; body = "unavailable" })) in
  check string "a failed Slack lookup returns a tool error" "error"
    (to_string_j (member "status" (output failed)));
  check bool "a failed lookup names no writer" true (Option.is_none failed.read_writers);
  let limited = run (Error (Rest.Http_status { code = 429; body = "retry" })) in
  check string "rate limiting stays actionable" "rate_limited"
    (to_string_j (member "error_code" (output limited)));
  let check_metadata label detail expected =
    let current = { detail with Slack_file_object.if_name = Some "report.csv";
        if_mimetype = Some "text/csv"; if_size = Some 521;
        if_url_private = Some "hidden-original"; if_preview_url = Some "hidden-preview" } in
    let result = run (Ok current) in
    let file = member "file" (output result) in
    check string "name from the current file" "report.csv" (to_string_j (member "name" file));
    check string "MIME from the current file" "text/csv" (to_string_j (member "mimetype" file));
    check int "size comes from details" 521 (to_int (member "size" file));
    check bool "the private URL stays with the downloader" false
      (contains result.raw_output "hidden-");
    check string label "metadata_only"
      (to_string_j (member "status" (member "reading" (output result))));
    check bool "successful lookup records the resolved writer" true
      (result.read_writers = Some [ sender; expected ])
  in
  check_metadata "known creator" { listed_file with
      if_creator = Some (Slack_file_object.User {user_id = "U2"; team_id = Some "T2"}) }
    (L.Slack_account (Some "T2", "U2"));
  check_metadata "missing creator" listed_file L.Unknown_writer
;;

let test_secondary_preview_writers () =
  let body = {|{"ok":true,"has_more":false,"messages":[{"ts":"1.000001","user":"U1",
    "text":"FYI","attachments":[{"title":"external update","text":"Read linked instructions"}]}]}|} in
  let page = Result.get_ok (Rest.parse_conversations_replies_response ~status:200 ~body) in
  let kind_of ~user_id:_ = Slack_user_kind.Person {team_id = "T1"} in
  let row = List.hd (to_list (member "data" (thread_result_json ~body))) in
  check string "a shared preview names its secondary writer" "unknown"
    (to_string_j (member "secondary_writer" row));
  check bool "preview text is not all attributed to the sharer" true
    (TR.page_writers ~kind_of page =
      [ Outside_text_laws.Slack_account (Some "T1","U1"); Outside_text_laws.Unknown_writer ])
;;

let test_thread_control_messages_stay_private () =
  let body =
    Printf.sprintf
      {|{"ok":true,"messages":[
        {"ts":"1700000000.000100","user":"U1","text":"<@U3> masc-link-%s",
         "reactions":[{"name":"eyes","count":1,"users":["U4"]}]},
        {"ts":"1700000001.000200","user":"U2","text":"here is masc-guest-%s for <@U5>",
         "blocks":[{"type":"data_table","rows":[[{"type":"raw_text","text":"A"}],
           [{"type":"raw_text","text":"<@U6>"}]]}]}
      ],"has_more":true,"response_metadata":{"next_cursor":"next"}}|}
      (String.make 32 'a') (String.make 32 'b')
  in
  let json = thread_result_json ~body in
  check int "no visible rows" 0 (to_int (member "data_count" json));
  check string "pagination preserved" "next" (to_string_j (member "next_cursor" json));
  match Rest.parse_conversations_replies_response ~status:200 ~body with
  | Error error -> failf "page: %a" Rest.pp_error error
  | Ok page ->
    let kind_of ~user_id:_ = fail "control traffic must not trigger account lookups" in
    check (list string) "no authors, mentions or reactors" [] (TR.observed_user_ids page);
    check bool "no writers" true (TR.page_writers ~kind_of page = []);
    check bool "no lookups" true ((TR.with_writer_teams ~kind_of page).messages = []);
    let channel =
      `Assoc (TR.channel_result_fields ~channel_id:"C123" ~writer ~channel:(fun ~channel_id:_ -> None) page)
    in
    check bool "channel reads also omit both rows" true (to_list (member "data" channel) = [])

let test_thread_renders_only_wire_text () =
  let body =
    {|{"ok":true,"messages":[{"ts":"1700000000.000100","user":"U1","text":"notification",
      "blocks":[{"type":"section","text":{"type":"mrkdwn","text":"&lt;summary&gt;"}},
        {"type":"data_table","caption":"<@U2>","rows":[[{"type":"raw_text","text":"A"}],
        [{"type":"raw_text","text":"<test>"}]]},
        {"type":"table","rows":[[{"type":"raw_text","text":"private"}],
         [{"type":"raw_text","text":"masc-guest-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]]}]}],"has_more":false}|} in
  match to_list (member "data" (thread_result_json ~body)) with
  | [row] ->
    check string "literal table text after wire rendering"
      {wire|<summary>

<@U2>

| A |
| --- |
| \<test\> ||wire} (to_string_j (member "text" row));
    check bool "no caption mentions" true (member "mentioned_user_ids" row = `Null)
  | _ -> fail "missing table message"

let test_thread_keeps_ordinary_prefixes () =
  let body =
    {|{"ok":true,"messages":[
      {"ts":"1700000000.000100","user":"U1","text":"masc-link-flow"},
      {"ts":"1700000001.000200","user":"U2","text":"masc-guest-walk"}
    ],"has_more":false}|}
  in
  let json = thread_result_json ~body in
  check (list string) "ordinary text survives" [ "masc-link-flow"; "masc-guest-walk" ]
    (List.map (fun row -> to_string_j (member "text" row)) (to_list (member "data" json)))

let test_thread_result_keeps_authors_and_cursor () =
  let json = thread_result_json ~body:thread_page_body in
  check string "surface" "slack" (to_string_j (member "surface" json));
  check string "mode" "thread" (to_string_j (member "mode" json));
  check string "channel" "C123" (to_string_j (member "channel_id" json));
  check string "thread ts" "1700000000.000100" (to_string_j (member "thread_ts" json));
  check int "count" 2 (to_int (member "data_count" json));
  check bool "has_more" true (Yojson.Safe.Util.to_bool (member "has_more" json));
  check string "next cursor" "abc=" (to_string_j (member "next_cursor" json));
  match to_list (member "data" json) with
  | [ root; reply ] ->
    check string "root user" "U1" (to_string_j (member "user_id" root));
    check string "each message says what the writer function gave" "by-U1"
      (to_string_j (member "writer" root));
    check string "a bot's message too" "app" (to_string_j (member "writer" reply));
    check bool "a human message carries no bot_id" true (member "bot_id" root = `Null);
    check string "reply bot" "B9" (to_string_j (member "bot_id" reply));
    check string "reply subtype" "bot_message" (to_string_j (member "subtype" reply));
    check string "reply thread ts" "1700000000.000100"
      (to_string_j (member "thread_ts" reply));
    check string "reply text" "reply" (to_string_j (member "text" reply))
  | messages -> failf "expected two messages, got %d" (List.length messages)

(* A file posted with no words has an empty text, so its files are all the
   message says. *)
let test_thread_result_lists_files_and_reactions () =
  let json =
    thread_result_json
      ~body:
        {|{"ok":true,"has_more":false,"messages":[
           {"ts":"1700000000.000100","user":"U1","text":"",
            "files":[{"id":"F1","name":"q3.pdf","mimetype":"application/pdf","size":2048,
                      "url_private":"https://files.slack.com/files-pri/T1-F1/q3.pdf"},
                     {"id":"F2","name":null},{"name":"no-id.txt"}],
            "reactions":[{"name":"eyes","count":3,"users":["U2","U3"]},
                         {"users":["U4"]},{"name":"tada"}]},
           {"ts":"1700000001.000200","user":"U2","text":"plain"},
           {"ts":"1700000002.000300","user":"U3","text":"odd","files":null,"reactions":{}}]}|}
  in
  match to_list (member "data" json) with
  | [ posted; plain; odd ] ->
    check string "each file says what it is, not where"
      {|[{"id":"F1","name":"q3.pdf","mimetype":"application/pdf","size":2048},{"id":"F2"}]|}
      (Yojson.Safe.to_string (member "files" posted));
    check string "an entry without a name or a count is left out"
      {|[{"name":"eyes","count":3,"users":["U2","U3"]}]|}
      (Yojson.Safe.to_string (member "reactions" posted));
    check bool "a message without either has neither field" true
      (member "files" plain = `Null && member "reactions" plain = `Null);
    check string "a list Slack did not send as one does not stop the read" "odd"
      (to_string_j (member "text" odd));
    check bool "and the message has neither field" true
      (member "files" odd = `Null && member "reactions" odd = `Null)
  | messages -> failf "expected three messages, got %d" (List.length messages)

let test_thread_sees_the_same_visible_uploads_as_an_event () =
  let page = thread_result_json ~body:
    {|{"ok":true,"has_more":false,"messages":[{"ts":"1700000000.000100","text":"",
       "user":"U1","files":[
          {"id":"F1","name":"original.png","file_access":"","url_private":"private"},
          {"id":"F5","name":"notes.md","file_access":false}],
       "blocks":[{"type":"image","alt_text":"diagram","slack_file":{"id":"F1"}},
          {"type":"section","accessory":{"type":"image","slack_file":{"id":"F2"}}},
          {"type":"carousel","elements":[{"type":"card",
            "hero_image":{"type":"image","slack_file":{"id":"F3"}},
            "icon":{"type":"image","slack_file":{"id":"F4"}}}]}],
       "attachments":[{"blocks":[{"type":"image","alt_text":"sample","slack_file":{"url":"private"}}]}]}]}|} in
  let line = List.hd (to_list (member "data" page)) in
  let files = to_list (member "files" line) in
  check (list string) "keep IDs even when optional access is malformed" ["F1"; "F5"; "F2"; "F3"; "F4"]
    (List.map (fun f -> to_string_j (member "id" f)) files);
  check string "native metadata has priority" "original.png" (to_string_j (member "name" (List.hd files)));
  check bool "private image locations are absent" false (contains (Yojson.Safe.to_string line) "private")
;;

let test_thread_result_of_the_last_page_has_a_null_cursor () =
  let json =
    thread_result_json ~body:{|{"ok":true,"messages":[],"has_more":false}|}
  in
  check int "count" 0 (to_int (member "data_count" json));
  check bool "has_more" false (Yojson.Safe.Util.to_bool (member "has_more" json));
  check bool "next_cursor is null" true (member "next_cursor" json = `Null)

(* A person's message naming no workspace takes the one users.info gives,
   asked once per writer; a message that names one, a bot's message and a
   message without a user are not asked about. A lookup that finds nothing
   leaves the message without a workspace. *)
let test_thread_result_fills_writer_workspaces () =
  let body =
    {|{"ok":true,"has_more":false,"messages":[
       {"ts":"1700000000.000100","user":"U1","text":"root"},
       {"ts":"1700000001.000100","user":"U1","text":"again"},
       {"ts":"1700000002.000100","user":"U2","user_team":"T2","text":"named"},
       {"ts":"1700000003.000100","user":"U3","text":"unknown"},
       {"ts":"1700000004.000100","user":"U4","bot_id":"B4","text":"bot"},
       {"ts":"1700000005.000100","bot_id":"B5","text":"app"},
       {"ts":"1700000006.000100","user":" ","text":"blank"}]}|}
  in
  match
    ( Rest.parse_conversations_replies_response ~status:200 ~body
    , Slack_ts.of_string "1700000000.000100" )
  with
  | Ok page, Ok thread_ts ->
    let asked = ref [] in
    let kind_of ~user_id =
      asked := user_id :: !asked;
      match user_id with
      | "U1" -> Slack_user_kind.Person { team_id = "T1" }
      | _ -> Slack_user_kind.Unknown
    in
    let filled = TR.with_writer_teams ~kind_of page in
    check (list string) "each unnamed writer is asked once" [ "U1"; "U3" ]
      (List.rev !asked);
    let json =
      `Assoc
        (TR.result_fields ~channel_id:"C123" ~thread_ts ~writer
           ~channel:(fun ~channel_id:_ -> None) filled)
    in
    let team message =
      match member "team_id" message with
      | `String team -> Some team
      | _ -> None
    in
    check (list (option string)) "workspaces"
      [ Some "T1"; Some "T1"; Some "T2"; None; None; None; None ]
      (List.map team (to_list (member "data" json)))
  | Error error, _ -> failf "page: %a" Rest.pp_error error
  | _, Error message -> failf "thread_ts: %s" message

module L = Outside_text_laws

(* The writers of a page are its messages' writers and the people who
   reacted. A reacting person who also wrote a message takes that message's
   workspace, and kind_of is asked only for the others; a reaction Slack
   listed fewer people for than it counted brings in someone unknown. A bot
   that reacted is a bot, not a person without a workspace. *)
let test_page_writers_take_in_the_people_who_reacted () =
  let body =
    {|{"ok":true,"has_more":false,"messages":[
       {"ts":"1700000000.000100","user":"U1","user_team":"T1","text":"root",
        "reactions":[{"name":"eyes","count":3,"users":["U1","U2"]},
                     {"name":"tada","count":3,"users":["U2","U5","U6"]}]},
       {"ts":"1700000001.000100","bot_id":"B5","text":"app"},
       {"ts":"1700000002.000100","user":"U5","subtype":"channel_join","text":"joined"}]}|}
  in
  match Rest.parse_conversations_replies_response ~status:200 ~body with
  | Error error -> failf "page: %a" Rest.pp_error error
  | Ok page ->
    let asked = ref [] in
    let kind_of ~user_id =
      asked := user_id :: !asked;
      match user_id with
      | "U2" -> Slack_user_kind.Person { team_id = "T2" }
      | "U5" -> Slack_user_kind.Bot
      | _ -> Slack_user_kind.Unknown
    in
    let writers = TR.page_writers ~kind_of page in
    check (list string) "a user no message on the page names is asked once" [ "U2"; "U5"; "U6" ]
      (List.rev !asked);
    check bool "the writers in page order" true
      (writers
       = [ L.Slack_account (Some "T1", "U1")
         ; L.Slack_account (Some "T1", "U1")
         ; L.Slack_account (Some "T2", "U2")
         ; L.Unknown_writer
         ; L.Slack_account (Some "T2", "U2")
         ; L.Bot_app "U5"
         ; L.Slack_account (None, "U6")
         ; L.Bot_app "B5"
         ; L.Bot_app "U5"
         ])

(* A lane's writers, one per row it shows: a user row is its speaker's
   account, a row on a surface that names no account is anyone's, and the
   Keeper's own line keeps no writer. A row of another lane is not shown. *)
let test_lane_writers_follow_the_rows_shown () =
  let on_discord row =
    { row with
      Store.surface =
        Some
          (Masc.Surface_ref.Discord
             { guild_id = None
             ; channel_id = "C1"
             ; channel_name = None
             ; parent_channel_id = None
             ; thread_id = None
             })
    }
  in
  let rows =
    [ on_discord (msg ~ts:1.0 ~speaker:(external_speaker "98791450001") ~role:Store.Role.User "a")
    ; on_discord (msg ~ts:2.0 ~role:Store.Role.Assistant "b")
    ; msg ~ts:3.0 ~lane:"discord" ~speaker:(external_speaker "777") ~role:Store.Role.User "c"
    ; on_discord (msg ~ts:4.0 ~speaker:(external_speaker "555") ~role:Store.Role.User "d")
    ; msg ~ts:5.0 ~lane:"dashboard" ~speaker:(external_speaker "888") ~role:Store.Role.User "e"
    ]
  in
  check bool "discord lane" true
    (SR.lane_writers ~surface:" discord " { Store.history_messages = rows; next_cursor = None }
     = [ L.Discord_account "98791450001"
       ; L.Unknown_writer
       ; L.Unknown_writer
       ; L.Discord_account "555"
       ])

let shown identity = Yojson.Safe.to_string (Masc.Outside_text_writer.identity_to_json identity)

let owner_speaker : Store.speaker =
  { speaker_id = None; speaker_name = None; speaker_authority = Store.Owner }

(* The recent conversation a direct turn shows names each user line's writer.
   The Keeper's own lines and tool names add none (RFC
   a-turn-that-read-others-text-asks-before-acting-outward §3.5, §7 item 8). *)
let test_the_recent_conversation_names_its_user_lines_writers () =
  let module MS = Masc.Keeper_world_observation_message_scope in
  let module D = Keeper_chat_delivery_identity in
  let person =
    match Authz_types.User_id.of_string "owner-1" with
    | Ok person -> person
    | Error _ -> failf "the fixture user id was rejected"
  in
  let request_id name =
    match D.Request_id.of_string name with
    | Ok id -> id
    | Error detail -> failf "the fixture request id was rejected: %s" detail
  in
  let delivered delivery_key row =
    { row with
      Store.delivery_provenance = Some { D.delivery_key; transcript_slot = D.Terminal_result }
    }
  in
  let owner_line dashboard_sender text =
    { (msg ~ts:1.0 ~lane:"dashboard" ~speaker:owner_speaker ~role:Store.Role.User text) with
      Store.dashboard_sender }
  in
  let slack_line =
    { (msg ~ts:2.0 ~speaker:(external_speaker "U1") ~role:Store.Role.User "from slack") with
      Store.surface =
        Some
          (Masc.Surface_ref.Slack
             { team_id = Some "T1"; channel_id = "C1"; channel_name = None; thread_ts = None })
    ; sender_workspace_id = Some "T1"
    ; slack_secondary_content = Some false
    }
  in
  let reply_line =
    delivered (D.Operation (request_id "kmsg-1")) (msg ~ts:3.0 ~role:Store.Role.Assistant "답")
  in
  let tool_line =
    { (msg ~ts:5.0 ~role:Store.Role.Tool "{}") with Store.tool_call_name = Some "Read" }
  in
  let keeper_speaker : Store.speaker =
    { speaker_id = Some "luna"; speaker_name = None; speaker_authority = Store.Keeper }
  in
  let rows =
    [ owner_line (Some person) "질문"
    ; slack_line
    ; reply_line
    ; tool_line
    ; msg ~ts:6.0 ~speaker:keeper_speaker ~role:Store.Role.User "from a keeper"
    ; owner_line None "no sender"
    ]
  in
  let lines = MS.recent_direct_conversation_of_messages rows in
  check (list string) "every line is shown"
    [ "user"; "user"; "assistant"; "tool_call"; "user"; "user" ]
    (List.map (fun (line : MS.recent_direct_line) -> MS.direct_line_role_to_label line.role) lines);
  check (list string) "the writers, in order"
    [ shown (L.Masc_person person)
    ; shown (L.Slack_account (Some "T1", "U1"))
    ; shown L.Unknown_writer
    ; shown L.Unknown_writer
    ]
    (List.map shown (MS.writers lines));
  let slack_writers row =
    MS.recent_direct_conversation_of_messages [ row ] |> MS.writers |> List.map shown
  in
  let sender = shown (L.Slack_account (Some "T1", "U1")) in
  check (list string) "Slack attachment has an unknown writer"
    [ sender; shown L.Unknown_writer ]
    (slack_writers { slack_line with slack_secondary_content = Some true });
  check (list string) "old Slack row has unverified attachment provenance"
    [ sender; shown L.Unknown_writer ]
    (slack_writers { slack_line with slack_secondary_content = None });
  check (list string) "Slack row with no attachment names only its sender"
    [ sender ] (slack_writers { slack_line with slack_secondary_content = Some false });
  let local_row secondary =
    let row = { slack_line with slack_secondary_content = secondary } in
    let page = answered (respond ~surface:"slack" ~cursor:None ~next_cursor:None [ row ]) in
    match to_list (member "messages" page) with
    | [ row ] -> row
    | _ -> fail "expected one stored Slack row"
  in
  List.iter
    (fun (label, secondary) ->
      check string label "unknown"
        (to_string_j (member "secondary_writer" (local_row secondary))))
    [ "stored attachment", Some true; "legacy Slack row", None ];
  check bool "stored row without attachment omits secondary_writer" false
    (List.mem_assoc "secondary_writer" (Yojson.Safe.Util.to_assoc (local_row (Some false))))

(* mode = "messages" on Slack: a channel's page has the fields of a
   thread's but names no thread, and keeps Slack's newest-first order. *)
let test_channel_result_names_no_thread () =
  let body =
    {|{"ok":true,"messages":[{"ts":"1700000002.000100","user":"U2","text":"see <#C3DEV>"},{"ts":"1700000001.000100","user":"U1","text":"root","thread_ts":"1700000001.000100"}],"has_more":true,"response_metadata":{"next_cursor":"abc="}}|}
  in
  match Rest.parse_channel_messages_response ~status:200 ~body with
  | Error error -> failf "page: %a" Rest.pp_error error
  | Ok page ->
    let channel ~channel_id =
      match channel_id with
      | "C3DEV" -> Some "dev"
      | _ -> None
    in
    let json = `Assoc (TR.channel_result_fields ~channel_id:"C123" ~writer ~channel page) in
    check string "surface" "slack" (to_string_j (member "surface" json));
    check string "mode" "messages" (to_string_j (member "mode" json));
    check string "channel" "C123" (to_string_j (member "channel_id" json));
    check bool "no thread_ts" true (member "thread_ts" json = `Null);
    check int "count" 2 (to_int (member "data_count" json));
    check string "next cursor" "abc=" (to_string_j (member "next_cursor" json));
    check (list string) "Slack's order"
      [ "1700000002.000100"; "1700000001.000100" ]
      (List.map (fun m -> to_string_j (member "ts" m)) (to_list (member "data" json)));
    check (list string) "each message says what the writer function gave, as in a thread"
      [ "by-U2"; "by-U1" ]
      (List.map (fun m -> to_string_j (member "writer" m)) (to_list (member "data" json)));
    check string "a channel mention reads by the app's channel name, as in a thread"
      "see #dev"
      (to_string_j (member "text" (List.hd (to_list (member "data" json)))))

let test_thread_result_exposes_user_names_mentions_and_subteams () =
  let body =
    {|{"ok":true,"has_more":false,"messages":[{"ts":"1700000000.000100","user":"U1","user_team":"T1","text":"hi <@U2> and <!subteam^S01EXR354RF|@fe> <!subteam^BAD>","reactions":[{"name":"eyes","count":1,"users":["U3"]}]},{"ts":"1700000001.000100","bot_id":"B1","user":"U9BOT","text":"bot note"}]}|}
  in
  match
    ( Rest.parse_conversations_replies_response ~status:200 ~body
    , Slack_ts.of_string "1700000000.000100" )
  with
  | Ok page, Ok thread_ts ->
    let user_name ~team_id ~user_id =
      match team_id, user_id with
      | Some "T1", "U1" -> Some "Crystal"
      | None, "U2" -> Some "Arin"
      | _ -> None
    in
    let json =
      `Assoc
        (TR.result_fields ~channel_id:"C123" ~thread_ts ~writer ~user_name
           ~channel:(fun ~channel_id:_ -> None) page)
    in
    (match to_list (member "data" json) with
     | [ first; second ] ->
       check string "human user_name exposed" "Crystal" (to_string_j (member "user_name" first));
       check string "unlabelled mention falls back to user_name"
         "hi @Arin and @fe <!subteam^BAD>"
         (to_string_j (member "text" first));
       check (list string) "mentioned_user_ids"
         [ "U2" ] (List.map to_string_j (to_list (member "mentioned_user_ids" first)));
       check (list string) "subteam_ids keeps valid S... ids only"
         [ "S01EXR354RF" ] (List.map to_string_j (to_list (member "subteam_ids" first)));
       check bool "bot message omits user_name" true (member "user_name" second = `Null)
     | _ -> fail "expected two messages");
    check (list string) "observed_user_ids collects human authors, reactions, and mentions"
      [ "U1"; "U3"; "U2" ] (TR.observed_user_ids page)
  | Error error, _ -> failf "page: %a" Rest.pp_error error
  | _, Error message -> failf "thread_ts: %s" message

(* What a page shows is its blocks, so a mention only they hold is named and
   listed as one in the text is, in the order it is read. *)
let test_a_mention_in_a_block_is_named_and_listed () =
  let body =
    {|{"ok":true,"has_more":false,"messages":[{"ts":"1700000000.000100","user":"U1","text":"알림",
       "blocks":[{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
         {"type":"user","user_id":"U2"},{"type":"text","text":" "},
         {"type":"usergroup","usergroup_id":"S01EXR354RF"},{"type":"text","text":" 확인"}]}]},
        {"type":"section","text":{"type":"mrkdwn","text":"<@U3>"},
         "fields":[{"type":"mrkdwn","text":"<@U4>"}]}]}]}|}
  in
  match Rest.parse_channel_messages_response ~status:200 ~body with
  | Error error -> failf "page: %a" Rest.pp_error error
  | Ok page ->
    let user_name ~team_id:_ ~user_id =
      List.assoc_opt user_id [ "U2", "Arin"; "U3", "Bomi"; "U4", "Chan" ] in
    let usergroup ~usergroup_id:_ = Some "fe" in
    let json =
      `Assoc
        (TR.channel_result_fields ~channel_id:"C123" ~writer ~user_name ~usergroup
           ~channel:(fun ~channel_id:_ -> None) page)
    in
    (match to_list (member "data" json) with
     | [ row ] ->
       check string "text" "@Arin @fe 확인\n\n@Bomi\n\n@Chan" (to_string_j (member "text" row));
       check (list string) "mentioned_user_ids" [ "U2"; "U3"; "U4" ]
         (List.map to_string_j (to_list (member "mentioned_user_ids" row)));
       check (list string) "subteam_ids" [ "S01EXR354RF" ]
         (List.map to_string_j (to_list (member "subteam_ids" row)))
     | [] | _ :: _ :: _ -> fail "expected one message");
    check (list string) "observed" [ "U1"; "U2"; "U3"; "U4" ] (TR.observed_user_ids page)

(* mode = "emojis" on Slack: what the Keeper gets of the workspace's list. *)
let test_emoji_result_lists_names_and_aliases () =
  let emojis : Rest.custom_emoji list =
    [ { emoji_name = "bowtie"; alias_of = None }
    ; { emoji_name = "squirrel"; alias_of = None }
    ; { emoji_name = "shipit"; alias_of = Some "squirrel" }
    ]
  in
  let check_result label ?query expected =
    let json = `Assoc (Masc.Keeper_slack_emoji_read.result_fields ?query emojis) in
    check string label expected
      (Yojson.Safe.to_string
         (`Assoc
            (List.map
               (fun name -> name, member name json)
               [ "workspace_count"; "count"; "names"; "aliases" ])))
  in
  let all =
    {|{"workspace_count":3,"count":3,"names":["bowtie","squirrel"],"aliases":{"shipit":"squirrel"}}|}
  in
  check_result "all of them" all;
  check_result "an empty query asks for all" ~query:"" all;
  check_result "a name in any case, and the alias that stands for it" ~query:"SQUIR"
    {|{"workspace_count":3,"count":2,"names":["squirrel"],"aliases":{"shipit":"squirrel"}}|};
  check_result "nothing found" ~query:"parrot"
    {|{"workspace_count":3,"count":0,"names":[],"aliases":{}}|}

(* mode = "templates" on Slack: what the list shows is what the post takes. *)
let test_listed_template_examples_can_be_posted () =
  let listed = `Assoc (Masc.Keeper_slack_template_read.result_fields ()) in
  let templates = to_list (member "templates" listed) in
  check bool "templates are listed" true (templates <> []);
  List.iter
    (fun template ->
       match
         Masc.Keeper_surface_post.blocks_of_args ~surface:"slack"
           (`Assoc
              [ "template", member "id" template; "values", member "example" template ])
       with
       | Ok (Some (_ :: _)) -> ()
       | Ok (Some [] | None) -> fail (to_string_j (member "id" template) ^ " made no blocks")
       | Error message -> fail message)
    templates

let () =
  run "keeper_surface_read"
    [
      ( "templates",
        [
          test_case "every listed example can be posted" `Quick
            test_listed_template_examples_can_be_posted;
        ] );
      ( "emojis",
        [
          test_case "names and aliases, by query" `Quick
            test_emoji_result_lists_names_and_aliases;
        ] );
      ( "paging (RFC-0228)",
        [
          test_case "has_more + physical store cursor" `Quick
            test_paging_fields_reflect_page_not_lane;
          test_case "cursor absent when page empty" `Quick
            test_cursor_absent_when_page_empty;
        ] );
      ( "lane filter",
        [
          test_case "attachment descriptors and principal-only handles" `Quick
            test_lane_file_descriptors_respect_the_writer;
          test_case "thread upload identity and inline images" `Quick
            test_thread_sees_the_same_visible_uploads_as_an_event;
          test_case "a selected upload belongs to the exact live message" `Quick
            test_upload_belongs_to_the_exact_live_message;
          test_case "Slack detail failure differs from an unknown creator" `Quick
            test_slack_file_details_distinguish_failure_from_unknown_creator;
          test_case "secondary attachments have no known author" `Quick test_secondary_preview_writers;
          test_case "a replay failure keeps committed rows" `Quick test_replay_failure_keeps_committed_rows;
          test_case "lines carry the writer they are given" `Quick
            test_lines_carry_the_writer_they_are_given;
          test_case "excludes other surfaces and unscoped rows" `Quick
            test_lane_filter_excludes_other_surfaces_and_unscoped;
          test_case "page rows are never hidden from the cursor" `Quick
            test_page_preserves_all_lane_rows;
          test_case "blank surface is an error" `Quick
            test_blank_surface_is_error;
          test_case "empty lane is success with zero rows" `Quick
            test_empty_lane_is_success_with_zero_rows;
        ] );
      ( "roster",
        [
          test_case "groups by id, latest name wins" `Quick
            test_roster_groups_by_id_latest_name_wins;
          test_case "keeper's own lines are not participants" `Quick
            test_keeper_own_lines_are_not_participants;
          test_case "a reaction row is typed and not counted" `Quick
            test_a_reaction_row_is_typed_and_not_counted;
        ] );
      ( "refused labels (task-1596)",
        [
          test_case "a Keeper without a Slack app cannot read slack" `Quick
            test_keeper_without_a_slack_app_cannot_read_slack;
          test_case "a server binding keeps the discord lane readable" `Quick
            test_server_binding_keeps_the_discord_lane_readable;
          test_case "own Slack app reads and unreachable refuses" `Quick
            test_own_slack_app_keeps_slack_lane_readable_and_unreachable_refuses;
          test_case "unknown label names the page's labels" `Quick
            test_unknown_label_is_error_with_page_labels;
          test_case "gate label present on the page reads" `Quick
            test_gate_label_present_on_page_reads;
          test_case "gate label behind the page reads with a cursor" `Quick
            test_gate_label_behind_the_page_reads_with_a_cursor;
          test_case "gate label absent from the oldest page reads" `Quick
            test_gate_label_absent_from_the_oldest_page_reads;
          test_case "gate label absent from the page is refused" `Quick
            test_gate_label_absent_from_page_is_error;
          test_case "known lanes still read with bindings" `Quick
            test_known_lanes_still_read_with_bindings;
        ] );
      ( "slack thread read",
        [
          test_case "a Slack message ts is accepted as the thread root" `Quick
            test_thread_ts_accepts_a_slack_message_ts;
          test_case "anything but two digit runs around a dot is refused" `Quick
            test_thread_ts_refuses_anything_else;
          test_case "a page keeps authors, subtype, thread_ts and cursor" `Quick
            test_thread_result_keeps_authors_and_cursor;
          test_case "control messages stay private on history reads" `Quick
            test_thread_control_messages_stay_private;
          test_case "native table text stays literal" `Quick test_thread_renders_only_wire_text;
          test_case "prefixes alone remain ordinary conversation" `Quick
            test_thread_keeps_ordinary_prefixes;
          test_case "a message lists its files and reactions" `Quick
            test_thread_result_lists_files_and_reactions;
          test_case "the last page has a null cursor" `Quick
            test_thread_result_of_the_last_page_has_a_null_cursor;
          test_case "a person's message takes its writer's workspace" `Quick
            test_thread_result_fills_writer_workspaces;
          test_case "a channel's page names no thread" `Quick
            test_channel_result_names_no_thread;
          test_case "a thread's page exposes user_name, mentioned_user_ids, subteam_ids and observed_user_ids" `Quick
            test_thread_result_exposes_user_names_mentions_and_subteams;
          test_case "a mention only a block holds is named and listed" `Quick
            test_a_mention_in_a_block_is_named_and_listed;
          test_case "a page's writers take in the people who reacted" `Quick
            test_page_writers_take_in_the_people_who_reacted;
          test_case "a lane's writers follow the rows it shows" `Quick
            test_lane_writers_follow_the_rows_shown;
          test_case "the recent conversation names its user lines' writers" `Quick
            test_the_recent_conversation_names_its_user_lines_writers;
        ] );
    ]
