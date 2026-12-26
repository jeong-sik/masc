(* masc.design_studio_worker as the host calls it, with an engine that is
   played: what a Keeper said is kept before anything is drawn and makes one
   draft, a refusal keeps nothing, looking changes nothing, and a long answer
   can be read to its end. *)

open Design_studio_worker
open Design_studio_played

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let numbers = Alcotest.(check (list int))
let ok = function Ok value -> value | Error why -> Alcotest.fail why
let has text part = Alcotest.(check bool) part true (String_util.contains_substring text part)

(* -- An engine that knows as much as these tests need. -- *)

let text_of = function `String text -> text | _ -> Alcotest.fail "not a text"
let list_of = function `List list -> list | _ -> Alcotest.fail "not a list"

let line written : Yojson.Safe.t =
  let read key sort = `Assoc [ "key", string key; "sort", string sort; "needs", `List []; "text", string written ] in
  match String.split_on_char ' ' written with
  | "keep" :: what :: _ -> read ("keep " ^ what) "keep"
  | name :: "=" :: _ -> read name "colour"
  | _ -> `Null

let reads text answer = match List.map line (String.split_on_char '\n' text) with
  | lines when List.mem `Null lines -> Refuses "unreadable"
  | lines -> Answers (answer lines)

let swapped sheet edit = Option.bind sheet (fun sheet ->
    let old = text_of (get "old" edit) and new_ = text_of (get "new" edit) in
    if String_util.contains_substring sheet old then Some (String_util.replace_substring ~needle:old ~by:new_ sheet)
    else None)

let knows ~kept ~drawn { ask; question; _ } =
  let field key = get key question in
  let sheet_of json = ok (Bytes.get kept (text_of (get "sheet" json))) in
  match ask with
  | "frames" -> Answers (`Assoc [ "frames", field "frames" ])
  | "read" -> reads (text_of (field "text")) (fun lines -> `Assoc [ "name", string "bread"; "lines", `List lines ])
  | "changes" ->
    reads (text_of (field "text")) (fun lines ->
        `Assoc [ "changes", `List (List.map (fun line : Yojson.Safe.t -> `Assoc [ "set", line ]) lines) ])
  | "edit" ->
    (match List.fold_left swapped (Some (sheet_of question)) (list_of (field "edits")) with
     | None -> Refuses "not_applied"
     | Some sheet ->
       Answers (`Assoc [ "sheet", string sheet; "parts", `List []; "marks", `List []; "edited", `List [] ]))
  | "fonts" -> Answers (`Assoc [ "missing", `List [] ])
  | "draw" ->
    let page = sheet_of (field "draft") in
    Answers (drawing drawn page (List.map text_of (list_of (field "frames"))))
  | "differ" -> Answers (`Assoc [ "changes", `List []; "same", `List [] ])
  | "element" -> Answers (`Assoc [ "text", string "<h1>빵</h1>" ])
  | "look" | "beside" ->
    let picture = string (ok (Bytes.put drawn "a picture")) in
    Answers (`Assoc ([ "picture", picture; "width", `Int 390; "height", `Int 865 ]
                     @ if ask = "look" then [ "say", `List [ string "the whole page" ] ] else []))
  | _ -> Refuses "bad_question"

(* -- One run of the worker. -- *)

type run = { clock : clock; played : t; kit : Kit.t; worker : State.t }

let start ~sw ?(max_reply_bytes = 1_000_000) ?(begins = Design_studio_played.start) folder =
  let inside name = Bytes.create (Filename.concat folder name) in
  let clock = clock () and played = create (knows ~kept:(inside "kept") ~drawn:(inside "drawn")) in
  let kit = Kit.create ~sw ~state:folder ~folder:None ~browser:None ~start:(begins played)
      ~now:(fun () -> clock.time) ~sleep:(sleep clock) in
  { clock; played; kit; worker = State.create kit ~guide:"how to write a page" ~max_reply_bytes }

type told = { text : string; pictures : string list; refused : bool }

let call ?(keeper = "bakery") run tool arguments =
  let asked = Lane_addon_call_context.to_json ~tool ~arguments:(`Assoc arguments) ~principal:(Keeper keeper) in
  let result = State.answer run.worker Lane_addon_call_context.tool_name (Some asked) in
  let texts, pictures = List.partition_map (function
      | Mcp_protocol.Mcp_types.TextContent { text; _ } -> Either.Left text
      | ImageContent { data; _ } -> Right (Base64.decode_exn data)
      | _ -> Alcotest.fail "neither a text nor a picture") result.content in
  { text = String.concat "\n" texts; pictures; refused = result.is_error = Some true }

let drafts run = ok (Store.read run.kit.store (fun db -> Drafts.of_design db "slow-bread"))
let kept run = List.map (fun (draft : Drafts.t) -> draft.n) (drafts run)
let asks run ask = List.exists (fun asked -> String.equal asked.ask ask) run.played.heard

let holding ask run =
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask ask then Waits else knows asked)

let page = "<h1>느린빵</h1>"
let foundation = "paper = #fff\nink = #000\nkeep sizes <= 4"
let first = [ "design", string "slow-bread"; "brief", string "동네 빵집 첫 화면"; "page", string page;
              "foundation", string foundation ]
let edit ?(draft = "slow-bread/1") more = ("draft", string draft) :: more
let swap old new_ = "page", `List [ `Assoc [ "old", string old; "new", string new_ ] ]

let with_folder run () = in_a_folder (fun folder ->
    Eio_mock.Backend.run (fun () -> Eio.Switch.run (fun sw -> run ~sw folder)))

(* -- What was said is kept. -- *)

let a_draft_is_kept_before_it_is_drawn ~sw folder =
  let run = start ~sw folder in
  holding "draw" run;
  let answer = later ~sw (fun () -> call run "design_draw" first) in
  Alcotest.(check bool) "it is still being drawn" true (Option.is_none (answer ()));
  let restarted = start ~sw folder in
  numbers "and it is there" [ 1 ] (kept restarted);
  pass run.clock 20.;
  (match answer () with
   | Some told -> Alcotest.(check bool) "the call does not wait for ever" false told.refused; has told.text "slow-bread/1"
   | None -> Alcotest.fail "the call waits");
  let again = call restarted "design_draw" first in
  texts "the same call to the next run draws it" [ "glance of " ^ page ^ " at 390" ] again.pictures;
  numbers "and makes no other one" [ 1 ] (kept restarted);
  answers run.played (last run.played).id (`Assoc []); settle ()

let the_same_call_makes_one_draft ~sw folder =
  let run = start ~sw folder in
  let told = call run "design_draw" first in
  Alcotest.(check bool) "it is kept" false told.refused;
  let other_words = call run "design_draw" (("see", `List [ string "1440" ]) :: List.rev first) in
  texts "what it wants to see is no part of it" [ "glance of " ^ page ^ " at 1440" ] other_words.pictures;
  numbers "one draft" [ 1 ] (kept run);
  let change = edit [ swap "느린" "바쁜" ] in
  ignore (call run "design_edit" change : told);
  ignore (call (start ~sw folder) "design_edit" change : told);
  numbers "an edit is one, too" [ 2; 1 ] (kept run);
  ignore (call run "design_edit" (edit [ swap "느린" "빠른" ]) : told);
  numbers "another edit is another one" [ 3; 2; 1 ] (kept run)

let a_refusal_keeps_nothing ~sw folder =
  let run = start ~sw folder in
  let without key = List.remove_assoc key first and with_ key value = (key, value) :: List.remove_assoc key first in
  let refused ?keeper tool arguments = (call ?keeper run tool arguments).refused in
  let all_are_refused calls = List.iteri (fun n (tool, arguments) ->
      Alcotest.(check bool) (Printf.sprintf "%s %d" tool n) true (refused tool arguments)) calls in
  all_are_refused [
    "design_draw", without "brief"; "design_draw", without "page";
    "design_draw", with_ "foundation" (string "paper is white");
    "design_draw", with_ "see" (`List [ string "700" ]);
    "design_draw", with_ "pictures" (`List [ `Assoc [ "name", string "loaf.webp"; "file", string "loaf.webp" ] ]);
    "design_draw", with_ "from" (`Int 1);
    "design_draw", with_ "colour" (string "red");
    "design_edit", edit [ swap "느린" "바쁜" ];
    "design_undo", [] ];
  numbers "no draft" [] (kept run);
  Alcotest.(check bool) "and the name is free" false (refused "design_draw" first);
  all_are_refused [
    "design_edit", edit []; "design_edit", edit [ swap "빠른" "바쁜" ]; "design_edit", edit [ swap "느린" "느린" ];
    "design_edit", edit [ "foundation", string "paper white" ];
    "design_edit", edit [ "take", `Assoc [ "colour", string "slow-bread/7" ] ];
    "design_edit", edit ~draft:"slow-bread/7" [ swap "느린" "바쁜" ] ];
  Alcotest.(check bool) "somebody who was not let in" true
    (refused ~keeper:"sign-painter" "design_edit" (edit [ swap "느린" "바쁜" ]));
  Alcotest.(check bool) "nor under the same name" true (refused ~keeper:"sign-painter" "design_draw" first);
  numbers "one draft" [ 1 ] (kept run)

let a_page_is_kept_without_the_engine ~sw folder =
  let broken = start ~sw folder ~begins:(fun _ () -> Error "node is not on PATH") in
  let told = call broken "design_draw" (List.remove_assoc "foundation" first) in
  Alcotest.(check bool) "it is kept" false told.refused;
  has told.text "node is not on PATH";
  numbers "it is there" [ 1 ] (kept broken);
  let mended = start ~sw folder in
  texts "and is drawn when there is one" [ "glance of " ^ page ^ " at 390" ]
    (call mended "design_look" [ "of", `List [ string "slow-bread/1" ] ]).pictures

(* -- Together. -- *)

let two_keepers_go_on_from_one_draft ~sw folder =
  let run = start ~sw folder in
  ignore (call run "design_draw" first : told);
  ok (Store.write run.kit.store (fun db ->
      Designs.let_in db ~design:"slow-bread" ~keeper:"sign-painter" ~now:1. true));
  holding "draw" run;
  let edits keeper new_ = later ~sw (fun () -> call run ~keeper "design_edit" (edit [ swap "느린" new_ ])) in
  let one = edits "bakery" "바쁜" in
  let other = edits "sign-painter" "빠른" in
  texts "both are kept, each with its number" [ "3 of 1 by sign-painter"; "2 of 1 by bakery"; "1 of 0 by bakery" ]
    (List.map (fun (draft : Drafts.t) ->
         Printf.sprintf "%d of %d by %s" draft.n (Option.value draft.parent ~default:0) draft.who) (drafts run));
  pass run.clock 20.;
  match one (), other () with
  | Some one, Some other ->
    has one.text "slow-bread/2"; has other.text "slow-bread/3"; has other.text "slow-bread/2"
  | (Some _ | None), (Some _ | None) -> Alcotest.fail "somebody waits"

let what_is_left_out_is_as_before ~sw folder =
  let run = start ~sw folder in
  let words n = match ok (Store.read run.kit.store (fun db -> Drafts.find db ~design:"slow-bread" n)) with
    | Some draft -> ok (Words.get run.kit.kept draft.words)
    | None -> Alcotest.failf "no draft %d" n in
  let written n = Option.fold (words n).foundation ~none:"nothing" ~some:Foundation.text in
  ignore (call run "design_draw" (("frames", `List [ string "700" ]) :: first) : told);
  ignore (call run "design_draw" [ "design", string "slow-bread"; "page", string "<p>빵</p>"; "from", `Int 1 ] : told);
  check "the foundation of the draft that it goes on from" (written 1) (written 2);
  check "and its frames" "700" (String.concat " " (List.hd (drafts run)).frames);
  ignore (call run "design_draw" [ "design", string "slow-bread"; "page", string "<p>빵</p>" ] : told);
  check "none without that" "nothing" (written 3);
  ignore (call run "design_edit" (edit [ "foundation", string "paper = #eee" ]) : told);
  ignore (call run "design_edit" (edit ~draft:"slow-bread/2" [ "take", `Assoc [ "colour", string "slow-bread/4" ] ]) : told);
  check "a line that is changed, and a facet that is taken" (written 4) (written 5);
  has (written 5) "paper = #eee"; has (written 5) "ink = #000"; has (written 5) "keep sizes <= 4"

(* -- Answers. -- *)

let last_line text = List.hd (List.rev (String.split_on_char '\n' text))

(* The text of a draft, put together from as many answers as it takes. *)
let rec read_on run arguments ~from =
  let { text; refused; _ } = call run "design_read" arguments in
  Alcotest.(check bool) "it is an answer" false refused;
  Alcotest.(check bool) "of a length that every client takes" true (String.length text <= Reply.most);
  Alcotest.(check bool) "with whole letters" true (String.is_valid_utf_8 text);
  let body = String.sub text (String.index text '\n' + 1) (String.length text - String.index text '\n' - 1) in
  let last = last_line text in
  match String_util.find_substring last "design_read {" with
  | None -> body
  | Some at ->
    let next = Yojson.Safe.from_string (String.sub last (at + 12) (String.length last - at - 12)) in
    let further = match get "from" next with `Int further -> further | _ -> Alcotest.fail "from nowhere" in
    let shown = String.sub body 0 (String.length body - String.length last - 1) in
    (* The line break that it was cut at goes without saying. *)
    let shown = if further - from > String.length shown then shown ^ "\n" else shown in
    Alcotest.(check int) "it goes on where it stopped" (further - from) (String.length shown);
    shown ^ read_on run (match next with `Assoc arguments -> arguments | _ -> []) ~from:further

let a_long_text_is_read_to_its_end ~sw folder =
  let run = start ~sw folder in
  let lines = String.concat "\n" (List.init 700 (fun n -> Printf.sprintf "<p>%d번째 줄, 천천히 구운 빵</p>" n)) in
  let one_line = String.concat " " (List.init 3000 (fun _ -> "느린빵")) in
  List.iteri (fun n text ->
      ignore (call run "design_draw" (("page", string text) :: List.remove_assoc "page" first) : told);
      let address = Printf.sprintf "slow-bread/%d" (n + 1) in
      check "all of it" text (read_on run [ "of", string address; "what", string "page" ] ~from:0);
      let whole = (call run "design_read" [ "of", string address ]).text in
      Alcotest.(check bool) "beside other things, too" true (String.length whole <= Reply.most);
      has whole (Printf.sprintf "design_read {\"of\":\"%s\",\"what\":\"page\",\"from\":" address);
      has whole "ink = #000") [ lines; one_line ]

let a_picture_without_room_is_named ~sw folder =
  let run = start ~sw folder ~max_reply_bytes:4_000 in
  let { text; pictures; refused } = call run "design_draw" (("page", string (String.make 6_000 'x')) :: List.remove_assoc "page" first) in
  Alcotest.(check bool) "the draft is kept" false refused;
  texts "no picture" [] pictures;
  has text "design_look {\"of\":[\"slow-bread/1\"],\"frame\":\"390\"}"

let looking_changes_nothing ~sw folder =
  let run = start ~sw folder in
  ignore (call run "design_draw" first : told);
  Alcotest.(check bool) "whoever draws brings fonts" true (asks run "fonts");
  let rows () = State.answer run.worker Tools.observe (Some (`Assoc [ "binding", `Assoc [ "sources", `List [] ]; "sources", `List [] ])) in
  let before = rows () in
  let drawn = Filename.concat folder "drawn" and restarted = start ~sw folder in
  List.iter (fun (tool, arguments) ->
      Fs_compat.remove_tree drawn;
      let told = call restarted tool arguments in
      if told.refused then Alcotest.fail told.text) [
    "design_read", []; "design_read", [ "of", string "slow-bread" ]; "design_read", [ "of", string "slow-bread/1" ];
    "design_read", [ "of", string "slow-bread/1#e1" ];
    "design_read", [ "of", string "slow-bread/1"; "what", string "report" ];
    "design_look", [ "of", `List [ string "slow-bread/1" ]; "frame", string "1440" ];
    "design_look", [ "of", `List [ string "slow-bread/1"; string "slow-bread/1#e1" ] ] ];
  Alcotest.(check bool) "whoever looks draws what is gone" true (asks restarted "draw");
  Alcotest.(check bool) "and brings no font" false (asks restarted "fonts");
  numbers "no other draft" [ 1 ] (kept run);
  Alcotest.(check bool) "and the lane shows what it showed" true (before = rows ());
  ignore (call run "design_edit" (edit [ swap "느린" "바쁜" ]) : told);
  Alcotest.(check bool) "until there is another draft" false (before = rows ())

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_calls" [
    "what was said", [
      test "is kept before it is drawn" a_draft_is_kept_before_it_is_drawn;
      test "makes one draft" the_same_call_makes_one_draft;
      test "is not kept when it is refused" a_refusal_keeps_nothing;
      test "is kept without the engine" a_page_is_kept_without_the_engine ];
    "together", [
      test "two Keepers go on from one draft" two_keepers_go_on_from_one_draft;
      test "what is left out is as before" what_is_left_out_is_as_before ];
    "answers", [
      test "a long text is read to its end" a_long_text_is_read_to_its_end;
      test "a picture without room is named" a_picture_without_room_is_named;
      test "looking changes nothing" looking_changes_nothing ] ]
