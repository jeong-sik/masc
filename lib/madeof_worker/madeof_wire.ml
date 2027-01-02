(* The tools of the worker: what they take, and what they answer. *)
module Call = Lane_addon_call_context
module Ideas = Madeof_ideas
module Laws = Madeof_ideas_laws
module Preset = Madeof_preset
module Rpc = Mcp_protocol.Mcp_types
module Store = Madeof_store
open Argument_shape

let observe = "lane_observe"
let host_requests = "lane_host_requests"
let host_result = "lane_host_result"
let gather = "madeof_ideas"
let read = "madeof_ideas_read"

(* -- What they take. -- *)

(* The preset that an installation brings takes the place of the whole example. *)
let observation =
  let sources = need "sources" nothing_in_it in
  closed (
    let+ preset = need "binding" (closed (let+ () = sources and+ preset = may "preset" Preset.shape in preset))
    and+ () = sources in
    preset)

let further = closed (may "after" text)

let delivery = closed (
    let+ id = need "request_id" text and+ result = need "result" (by_name anything) in
    id, (`Assoc result : Yojson.Safe.t))

type facts = Written of Ideas.sheet | Stored of string

type page = {
  question : string;
  reader : string option;
  goal : string option;
  notes : string option;
  kind : string option;
  facts : facts;
}

(* What one file may have at most, as masc hands it over. What the sheet of a
   page may have is measured when it is here. *)
let most_handed_over = 1024 * 1024

let facts =
  that (function
      | Some sheet, None -> Ok (Written sheet)
      | None, Some file -> Ok (Stored file)
      | None, None | Some _, Some _ -> Error "Give the facts as facts or as facts_file, one of them")
    (let+ written = may "facts" (told "A Markdown table or tables, separated from preceding text by a blank line. Put | at both ends of each row. Use a unique plain number in the first cell (emphasis or inline code is allowed), with fact text after it."
                                   (checked Ideas.sheet text))
     and+ file = may "facts_file" (told "Or the same as a file that masc keeps, by its sha256 or the id of the \
                                         attachment, so that nobody has to copy a long sheet"
                                     (marked (Call.stored_file_mark ~max_bytes:most_handed_over) text)) in
     written, file)

let page = closed (
    let+ question = need "question" (told "What the reader wants to know, in one sentence" text)
    and+ facts = facts
    and+ kind = may "kind" (told "The kind of question, by its name in the preset. madeof_ideas_read lists them" text)
    and+ reader = may "reader" (told "Who reads the page, and what they know already" text)
    and+ goal = may "goal" (told "What the reader can explain afterwards" text)
    and+ notes = may "notes" (told "What was agreed on, and what the page is drawn with" text) in
    { question; reader; goal; notes; kind; facts })

let which = closed (may "ideas" (told "The name that madeof_ideas answered with. Left out: the kinds of question, and \
                                       the pages whose ideas are ready" text))

(* -- The tools. -- *)

let tool ?output_schema ~read_only name says input_schema : Rpc.tool =
  { name; description = Some says; input_schema; output_schema; title = None; icon = None; execution = None;
    annotations = Some { title = None; read_only_hint = Some read_only; destructive_hint = Some false;
                         idempotent_hint = Some true; open_world_hint = None } }

let gather_says =
  "Gather ideas for a page that explains something with pictures. Three are thought up apart from each other, each \
   to be drawn in another way, then ranked twice. The best two are kept with what is strong and weak in them. The \
   answer names the gathering. It goes on by itself: read it with madeof_ideas_read when its row comes out of the \
   output ready. The same call again gives the same gathering. When that ended without a ranking, the call asks \
   again for what is missing."

let read_says =
  "Read the ideas of one page: the kept ones, or how far the gathering is. When they were ranked the better one comes \
   first, and the one that is left out can still have something worth taking."

let tools =
  [ tool observe "Read the pages whose ideas are ready." (schema observation) ~read_only:true
      ~output_schema:Addon_worker.output_schema;
    tool Call.tool_name "Invoke a tool of this Add-on with the principal admitted by the host." Call.input_schema
      ~read_only:false;
    tool host_requests "The questions that wait for an answer." (schema further) ~read_only:true;
    tool host_result "What came of one question." (schema delivery) ~read_only:false;
    tool gather gather_says (schema page) ~read_only:false;
    tool read read_says (schema which) ~read_only:true ]

(* -- What they answer. -- *)

let clipped text =
  let longest = 200 in
  if String.length text <= longest then text else String_util.utf8_prefix ~max_bytes:longest text ^ "…"

let words = List.map (fun words -> (`String words : Yojson.Safe.t))

let told_of ({ gathering; questions; state } : Store.view) : Yojson.Safe.t =
  let by slot = List.find_map (fun ({ part; by; answer; _ } : Store.question) ->
      if part = Laws.Idea slot && Option.is_some answer then by else None) (List.rev questions) in
  let ways = Store.ways gathering in
  let way slot = Option.to_list (Option.map (fun { Madeof_way.name; _ } -> "way", `String name) (List.assoc_opt slot ways)) in
  let strong slot = "strong", `List (words (List.map (fun { Ideas.strong; _ } -> strong) (Ideas.notes state slot))) in
  let weak slot = "weak", `List (words (List.map (fun { Ideas.weak; _ } -> weak) (Ideas.notes state slot))) in
  let whole slot = Option.map (fun { Ideas.sent; _ } ->
      let by = Option.to_list (Option.map (fun by -> "answered_by", `String by) (by slot)) in
      `Assoc (sent @ way slot @ [ strong slot; weak slot ] @ by)) (Ideas.idea state slot) in
  let in_short slot = Option.map (fun { Ideas.name; _ } -> `Assoc (("name", `String name) :: way slot @ [ strong slot ]))
      (Ideas.idea state slot) in
  let came = Laws.came_to state in
  let misses = List.map (fun (part, why) ->
      `String (Printf.sprintf "%s: %s" (Ideas.part_name part) (clipped why))) (Ideas.misses state) in
  let of_page = [ "ideas", `String gathering.name; "question", `String gathering.brief.question ] in
  let how_far = match Ideas.next state with
    | Ask asks -> [ "state", `String "gathering"; "came", `Int (List.length came); "waiting", `Int (List.length asks) ]
    | Keep kept ->
      [ "state", `String "ready"; "came", `Int (List.length came); "ranked", `Bool (Laws.is_ranked state);
        "kept", `List (List.filter_map whole kept);
        "left_out", `List (List.filter_map in_short (List.filter (fun slot -> not (List.mem slot kept)) came)) ] in
  `Assoc (of_page @ how_far @ (match misses with [] -> [] | _ :: _ -> [ "unusable_answers", `List misses ]))

(* Where the preset in use comes from: an installation that brings none runs on
   the example of the package. *)
type source = Installation | Example

let source_word = function Installation -> "installation" | Example -> "example"

let listing (source, (preset : Preset.t)) ready : Yojson.Safe.t =
  `Assoc [
    "preset", `String (source_word source);
    "kinds", `List (words (List.map (fun { Preset.name; _ } -> name) preset.kinds));
    "ready", `List (List.map (fun ({ name; question; ranked; first; _ } : Store.ready) ->
        `Assoc (("ideas", `String name) :: ("question", `String (clipped question)) :: ("ranked", `Bool ranked)
                :: Option.to_list (Option.map (fun first -> "first", `String first) first))) ready) ]

let lane = "madeof/ready"

(* A page whose ideas are gathered anew comes out as a row of its own. *)
let row ({ name; calls; who; question; at; came; ranked; first } : Store.ready) : Yojson.Safe.t =
  `Assoc [
    "id", `String (Printf.sprintf "%s:%d" name calls); "kind", `String "event"; "lane_id", `String lane; "title", `String (clipped question);
    "subject_id", `String name; "observed_at", `Float at; "clock", `Null; "actor", `String who;
    "fields", `Assoc [ "ideas", `String name; "first", `String (Option.fold first ~none:"없음" ~some:clipped);
                       "came", `Int came; "ranked", `String (if ranked then "매김" else "못 매김") ];
    "evidence", `List []; "related_ids", `List [] ]

let rows ready : Yojson.Safe.t = `Assoc [ "rows", `List (List.map row ready); "coverage", `List [] ]

(* As many questions as one reply holds. One alone always fits: its sheet is bounded. *)
let page_of_requests ?id ~max_reply_bytes questions =
  let reply questions = Lane_worker_reply.text ~is_error:false "questions"
      ~structured:(`Assoc [ "requests", `List questions ]) in
  let rec that_fits questions =
    let whole = reply questions in
    if List.compare_length_with questions 1 <= 0 || Lane_worker_reply.bytes ?id whole <= max_reply_bytes then whole
    else that_fits (List.take (List.length questions / 2) questions) in
  that_fits questions
