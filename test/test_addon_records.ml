[@@@warning "-a"]
module Q = Operator_quiz
module E = Q.Event
module P = Q.Parts
module Source = Addon_records.Source
module Grant = Addon_records.Grant
module Material = Addon_records.Material
let ok what = function Ok v -> v | Error e -> Alcotest.failf "%s: %s" what (Addon_records.Errors.message e)
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let str s = `String s
let sha = String.make 64 '0'
let source pin quote = ok "source" (Source.of_json (`Assoc [ "kind", str "board_post"; "source_id", str "board"; "pin", str pin; "quote", str quote; "sha256", str sha ]))
let material pin title text = ok "material" (Material.of_json (`Assoc [ "kind", str "board_post"; "source_id", str "board"; "pin", str pin; "sha256", str (String.make 64 '2');
  "author", `Null; "at", `Int 1; "title", str title; "text", str text ]))
let grants = [ ok "grant" (Grant.of_json (`Assoc [ "source_id", str "board"; "kind", str "board"; "paths", `List [] ])) ]
let item = lazy (
  let sessions = ok "fold" (Q.Session.fold [
    E.Session_opened { session_id = "s1"; action_request_id = "act"; questions = 2; grants; language = "ko"; opened_at = 1. };
    E.Posed { session_id = "s1"; ask_id = "ask"; question_id = "q1"; item_id = "i1"; topic = "t"; question = [ "question_id", str "q1"; "header", str "H" ];
      key = P.Key.Choices [ "a" ]; sources = [ source "p-9" "seen before"; source "p-1" "also seen" ] };
    E.Answer_received { ask_id = "ask"; answers = [ { P.Answer.question_id = "q1"; response = P.Response.Chose [ "a" ] } ]; responder = [ "surface", str "tui" ]; answered_at = 2. } ]) in
  match ok "items" (Q.Grading.items sessions) with [ item ] -> item | _ -> Alcotest.fail "one item")
let known = function "i1" -> Some (Lazy.force item) | _ -> None
let read = [ material "p-1" "The title" "the ledger records facts"; material "p-2" "" "other words" ]
let cite ?(kind = "board_post") ?(id = "board") pin quote = `Assoc [ "kind", str kind; "source_id", str id; "pin", str pin; "quote", str quote ]
let cites = [ cite "p-1" "the ledger"; cite "p-1" "title"; cite "p-1" "never said"; cite "p-1" " \t"; cite "p-2" "other words"; cite "p-3" "x"; cite "p-9" "seen before"; cite "p-9" "changed";
  cite "p-1" "also seen"; cite ~kind:"wiki_page" "p-1" "the ledger"; cite ~id:"elsewhere" "p-1" "the ledger"; cite "p-9" "\xe3\x80\x80" ]
let show = function Ok (sources, reask) -> "fits " ^ String.concat "," (List.map (fun s -> Yojson.Safe.to_string (Source.to_json s)) sources) ^ " again " ^ Option.value reask ~default:"-" | Error e -> "unfit " ^ e
let kind e = String.concat " " (List.filteri (fun i _ -> i < 6) (List.filter (fun w -> not (String.contains w '-')) (String.split_on_char ' ' e)))
let one ?(topic = "t") ?(header = "h") ?(prompt = "p") mode choices key rubric sources again =
  let json = `Assoc [ "topic", str topic; "header", str header; "prompt", str prompt; "mode", str mode;
    "choices", `List (List.map (fun (id, label) -> `Assoc [ "choice_id", str id; "label", str label ]) choices);
    "key", `List (List.map str key); "rubric", `List (List.map str rubric); "sources", `List sources; "reask_of", `List (List.map str again) ] in
  match Old_draft.of_json json, Q.Draft.of_json json with
  | Ok old, Ok fresh ->
    let old = Result.map (fun (c : Old_draft.checked) -> c.sources, c.reask) (Old_draft.check old ~material:read ~known) in
    let fresh = Result.map (fun (c : Q.Draft.checked) -> c.sources, c.reask) (Q.Draft.check fresh ~material:read ~known) in
    count "COMPARED"; count (match fresh with Ok _ -> "fits" | Error e -> "unfit: " ^ kind e);
    if show old <> show fresh then Alcotest.failf "DIFFERENT %s\nold: %s\nnew: %s" (Yojson.Safe.to_string json) (show old) (show fresh)
  | Error a, Error b when a = b -> count "not a draft"
  | _ -> Alcotest.fail "DIFFERENT reading"
let rec lists n of_ = if n = 0 then [ [] ] else [] :: List.concat_map (fun one -> List.map (fun rest -> one :: rest) (lists (n - 1) of_)) of_
let test_shapes () =
  let choices = List.sort_uniq compare (lists 3 [ ("a", "A"); ("b", "B"); ("c", " ") ]) and keys = List.sort_uniq compare (lists 3 [ "a"; "b"; "z" ]) in
  List.iter (fun mode -> List.iter (fun c -> List.iter (fun k -> List.iter (fun r -> List.iter (fun again ->
    one mode c k r [ List.hd cites ] again) [ []; [ "i1" ]; [ "nobody" ] ]) [ []; [ "x" ]; [ " " ]; [ "x"; "" ] ]) keys) choices) [ "single"; "multi"; "text" ]
let test_quotes () =
  let sources = List.sort_uniq compare (lists 3 cites) in
  List.iter (fun s -> List.iter (fun again -> one "single" [ "a", "A"; "b", "B" ] [ "a" ] [] s again; one "text" [] [] [ "x" ] s again) [ []; [ "i1" ]; [ "nobody" ] ]) sources
let test_blanks () =
  let words = [ "w"; ""; " "; "\xe3\x80\x80"; "\n\t"; "\xff" ] in
  List.iter (fun topic -> List.iter (fun header -> List.iter (fun prompt -> List.iter (fun label -> List.iter (fun id ->
    one ~topic ~header ~prompt "multi" [ id, label; "b", "B" ] [ "b" ] [] [ List.hd cites ] []) words) words) words) words) words
let finish () =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  if Hashtbl.length seen < 15 then Alcotest.failf "only %d kinds of answer" (Hashtbl.length seen)
let () = Alcotest.run "questions compared" [ "compared", [ Alcotest.test_case "shapes" `Quick test_shapes; Alcotest.test_case "quotes" `Quick test_quotes;
  Alcotest.test_case "blanks" `Quick test_blanks; Alcotest.test_case "all happened" `Quick finish ] ]
