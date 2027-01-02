(* The worker of masc.design_studio_worker as the host calls it, for the tests
   of its calls. *)

open Design_studio_worker
open Design_studio_played

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let has text part = Alcotest.(check bool) part true (String_util.contains_substring text part)

(* -- Files, as the engine packs them. Nobody here reads the sums of the blocks. -- *)

let block = 512

let tar files =
  let filled text length = text ^ String.make (length - String.length text) '\000' in
  let file (path, bytes) =
    let size = String.length bytes in
    String.concat "" [
      filled path 124; filled (Printf.sprintf "%011o" size) 32; filled "0" 101; filled "ustar" 255;
      filled bytes ((size + block - 1) / block * block) ] in
  String.concat "" (List.map file files) ^ String.make (2 * block) '\000'

let lost place what outcome say =
  `Assoc [ "in", string place; "what", string what; "outcome", string outcome; "say", string say ]

let packed ?(story = []) ?version ?begins design files =
  let size (path, bytes) =
    path, `Assoc [ "sha256", string (Bytes.name bytes); "bytes", `Int (String.length bytes) ] in
  let about = `Assoc ([
      "name", string design; "story", `List (List.map string story); "files", `Assoc (List.map size files);
      "lost", `List [ lost "tokens.json" "ink" "frozen" "it stands alone" ] ]
      @ Option.to_list (Option.map (fun version -> "version", version) version)
      @ Option.to_list (Option.map (fun begins -> "begin", begins) begins)) in
  tar (List.map (fun (path, bytes) -> design ^ "/" ^ path, bytes)
         (files @ [ "release.json", Yojson.Safe.to_string about ]))

(* How to begin with them, as the engine writes it. The worker only hands it on. *)
let begins : Yojson.Safe.t =
  `List [ `Assoc [ "kit", string "web"; "needs", `List []; "opens", string "page.html"; "writes", `List [] ] ]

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
  | "place" -> Answers (`Assoc [ "mark", string "e1"; "say", string "h1" ])
  | "named" ->
    let at x y width height = Answers (`Assoc [ "say", string "section"; "x", `Float x; "y", `Float y;
                                                "width", `Float width; "height", `Float height ]) in
    (match text_of (field "mark") with
     | "e404" -> Refuses "no_place"
     | "e9" -> at (-300.) 800. 100. 400. (* most of it lies beside the page *)
     | _ -> at 20.5 40. 350. 60.)
  | "look" | "beside" ->
    let picture = string (ok (Bytes.put drawn "a picture")) in
    Answers (`Assoc ([ "picture", picture; "width", `Int 390; "height", `Int 865 ]
                     @ if ask = "look" then [ "say", `List [ string "the whole page" ] ] else []))
  | "carry" ->
    let named key = text_of (field key) in
    let files = [ "page.html", ok (Bytes.get drawn (named "page")) ] in
    let story = List.map text_of (list_of (field "story")) in
    let version = if field "version" = `Null then None else Some (field "version") in
    let tar = packed (named "name") files ?version ~story ~begins in
    Answers (`Assoc [ "tar", string (ok (Bytes.put drawn tar)); "bytes", `Int (String.length tar);
                      "files", `List []; "lost", `List [] ])
  | "lift" when field "from" = string "picture" ->
    Answers (`Assoc [ "say", `List [ string "For paper: #f3ead9" ]; "lost", `List [] ])
  | "lift" ->
    let itself = "sheet", string (ok (Bytes.get kept (text_of (field "bytes")))) in
    Answers (`Assoc ([ "foundation", string "paper = #fff\nink = #000"; "say", `List [ string "It has two colours." ];
                       "lost", `List [ lost "the styles" "--gone" "dropped" "nothing has it" ] ]
                     @ if field "from" = string "page" then [ itself ] else []))
  | _ -> Refuses "bad_question"

(* -- One run of the worker. -- *)

type run = { clock : clock; played : t; kit : Kit.t; worker : State.t }

let start ~sw ?(max_reply_bytes = 1_000_000) ?(begins = Design_studio_played.start) ?shared folder =
  let inside name = Bytes.create (Filename.concat folder name) in
  let clock = clock () and played = create (knows ~kept:(inside "kept") ~drawn:(inside "drawn")) in
  let kit = Kit.create ~sw ~state:folder ~folder:shared ~browser:None ~start:(begins played)
      ~now:(fun () -> clock.time) ~chance:(Fun.const 0) ~sleep:(sleep clock) in
  { clock; played; kit = kit (); worker = State.create kit ~guide:"how to write a page" ~max_reply_bytes }

type told = { text : string; pictures : string list; files : (string * string) list; refused : bool }

(* [files]: what masc sends along, each under what the arguments call it. *)
let call ?(keeper = "bakery") ?(files = []) run tool arguments =
  let module Call = Lane_addon_call_context in
  let files = Call.files_to_send (List.map (fun (name, bytes) ->
      name, { Call.mime_type = "application/octet-stream"; bytes }) files) in
  let asked = Call.to_json_with_admission ~admission:None ~files ~model:None ~tool ~arguments:(`Assoc arguments)
      ~principal:(Keeper keeper) in
  let result = State.answer run.worker Call.tool_name (Some asked) in
  let texts, beside = List.partition_map (function
      | Mcp_protocol.Mcp_types.TextContent { text; _ } -> Either.Left text
      | ImageContent { data; _ } -> Right (Either.Left (Base64.decode_exn data))
      | ResourceContent { resource = { uri; blob = Some blob; _ }; _ } -> Right (Right (uri, Base64.decode_exn blob))
      | _ -> Alcotest.fail "neither a text, nor a picture, nor a file") result.content in
  let pictures, files = List.partition_map Fun.id beside in
  { text = String.concat "\n" texts; pictures; files; refused = result.is_error = Some true }

let observed run =
  let nothing = [ "sources", `List [] ] in
  State.answer run.worker Ports.observe (Some (`Assoc (("binding", `Assoc nothing) :: nothing)))

(* What the host gets from a tool of its own. [None]: a failure. *)
let structured (result : Mcp_protocol.Mcp_types.tool_result) = match result.is_error, result.structured_content with
  | Some false, Some answer -> Some answer
  | (Some _ | None), (Some _ | None) -> None

(* What the operator calls, how it ended with what it says, and what it does to the lanes. *)
let action kind more : Yojson.Safe.t = `Assoc [ "action", `Assoc (("kind", string kind) :: more) ]
let operates run arguments = match structured (State.answer run.worker Operator.tool.name (Some arguments)) with
  | None -> Alcotest.fail "the host ends this worker"
  | Some answer ->
    let does_, answer = Lane_addon_call_context.inspect_operator_reply answer in
    text_of (get "status" answer), get "result" answer, does_

let drafts run = ok (Store.read run.kit.store (fun db -> Drafts.of_design db "slow-bread"))
let kept run = List.map (fun (draft : Drafts.t) -> draft.n) (drafts run)
let asks run ask = List.exists (fun asked -> String.equal asked.ask ask) run.played.heard

(* A call of a Keeper that is not answered before its time is over. *)
let as_long_as_it_waits ~sw run ?keeper tool arguments =
  let answer = later ~sw (fun () -> call run ?keeper tool arguments) in
  pass run.clock 29.;
  Alcotest.(check bool) "it waits" true (Option.is_none (answer ()));
  pass run.clock 1.;
  match answer () with
  | Some told -> told
  | None -> Alcotest.fail "it waits for ever"

let holding ask run =
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask ask then Waits else knows asked)

(* The engine answers what it was asked last of this kind, and nobody waits at that moment. *)
let goes_on ?ask folder run =
  let asked = match ask with
    | None -> last run.played
    | Some ask -> List.find (fun asked -> String.equal asked.ask ask) run.played.heard in
  (match knows ~kept:run.kit.kept ~drawn:(Bytes.create (Filename.concat folder "drawn")) asked with
   | Answers answer -> answers run.played asked.id answer
   | Refuses _ | Waits -> Alcotest.fail "it knows no answer");
  settle ()

let page = "<h1>느린빵</h1>"
let foundation = "paper = #fff\nink = #000\nkeep sizes <= 4"
let first = [ "design", string "slow-bread"; "brief", string "동네 빵집 첫 화면"; "page", string page;
              "foundation", string foundation ]
let edit ?(draft = "slow-bread/1") more = ("draft", string draft) :: more
let swap old new_ = "page", `List [ `Assoc [ "old", string old; "new", string new_ ] ]

let lines = String.split_on_char '\n'

(* What a line of an answer ends with: a call, with what it is given. *)
let call_in line = match String_util.find_substring line "design_read {" with
  | None -> None
  | Some at ->
    match Yojson.Safe.from_string (String.sub line (at + 12) (String.length line - at - 12)) with
    | `Assoc arguments -> Some arguments
    | _ -> Alcotest.fail "a call without arguments"

let does ?keeper ?files run tool arguments =
  let told = call ?keeper ?files run tool arguments in
  if told.refused then Alcotest.fail told.text;
  told

(* Two drafts with other colours. *)
let two_drafts ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" first : told);
  ignore (does run "design_edit" (edit [ swap "느린" "바쁜"; "foundation", string "paper = #eee" ]) : told);
  run

let show more = ("design", string "slow-bread") :: more

let ask ?(decides = "look") drafts =
  show [ "drafts", `List (List.map (fun n -> `Int n) drafts); "question", string "어느 쪽이 가게 앞 같으세요?";
         "decides", string decides ]

let with_folder run () = in_a_folder (fun folder ->
    Eio_mock.Backend.run (fun () -> Eio.Switch.run (fun sw -> run ~sw folder)))
