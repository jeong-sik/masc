(* masc.trpg_table_worker answers what the Python worker answered. Each case of
   fixtures/trpg_table/worker.jsonl is one table: every request, what it wrote,
   and what the rows, two Keepers, the screen and the page show then. Dice
   differ, so after each request the table goes on from Python's log. *)

module T = Trpg_table
module W = Trpg_table_worker
module Json = Addon_records.Json

let seen : (string, int * string) Hashtbl.t = Hashtbl.create 64
let note what example =
  let count, first = Option.value (Hashtbl.find_opt seen what) ~default:(0, example) in
  Hashtbl.replace seen what (count + 1, first)

let cut text = if String.length text > 900 then String.sub text 0 900 else text
let plain text = String.map (function '0' .. '9' -> '#' | '\n' -> ' ' | other -> other) (if String.length text > 150 then String.sub text 0 150 else text)
let parse what text = match Json.of_string text with Ok value -> value | Error reason -> Alcotest.failf "%s: %s" what reason
let dumps value = match Json.dumps ~sort_keys:true ~separators:Json.Compact ~allow_nan:false value with
  | Ok text -> text | Error problem -> Alcotest.fail (Json.describe problem)
let digest value = String.sub (Result.get_ok (Json.digest value)) 0 12
let field value key = match value with `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null | _ -> `Null
let items = function `List items -> items | _ -> []
let text = function `String text -> text | _ -> Alcotest.fail "not a string"
let real = function `Float number -> number | `Int number -> Float.of_int number | _ -> Alcotest.fail "not a number"
let int = function `Int number -> number | _ -> Alcotest.fail "not an integer"
let fields = function `Assoc fields -> fields | _ -> []

let rec make_folder path = if not (Sys.file_exists path) then begin make_folder (Filename.dirname path); Sys.mkdir path 0o700 end
let content path = if Sys.file_exists path then In_channel.with_open_bin path In_channel.input_all else ""
let put path text = make_folder (Filename.dirname path); Out_channel.with_open_bin path (fun c -> Out_channel.output_string c text)
let logs folder =
  let campaigns = Filename.concat folder "campaigns" in
  let numbered = if Sys.file_exists campaigns then Array.to_list (Sys.readdir campaigns) else [] in
  List.map (fun name -> Printf.sprintf "campaigns/%s/log.jsonl" name) numbered @ [ "designs/log.jsonl" ]

let manifest = match W.Manifest.load () with Ok manifest -> manifest | Error why -> failwith why
let screen () = W.Status.row (W.Status.Serving 19474) ~since:1790000000.0

let head_digests row = List.filter_map (fun (key, value) -> if key = "fields" then None else Some (key, digest value)) (fields row)
let digests row = head_digests row @ List.map (fun (key, value) -> "fields." ^ key, digest value) (fields (field row "fields"))
let named row key = if String.starts_with ~prefix:"fields." key then field (field row "fields") (String.sub key 7 (String.length key - 7)) else field row key

(* What Python said where the proved rules say another thing: it named the
   seats by name, went on naming those that could no longer declare, and said
   of an ended campaign that its round is not closed. *)
let as_python = ref (fun (_ : string) -> (None : Yojson.Safe.t option))
let python_would worker =
  let table = match T.Flow.screened (W.State.flow worker) with
    | Ok screened -> screened.now.current.table
    | Error _ -> None in
  fun key -> match key, table with
    | ("waiting_for" | "fields.waiting_for"), Some (table : T.State.t) ->
      let turns = table.turns in
      let up = List.filter (fun (one : string Trpg_turn_laws.member) -> not one.down) turns.party in
      let owing = List.filter (fun who -> not (List.mem who turns.declared)) (List.map (fun (one : string Trpg_turn_laws.member) -> one.who) up) in
      let none = turns.ended || Option.is_some turns.decided || turns.round = 0 in
      Some (`List (if none then [] else List.map (fun who -> `String who) (List.sort_uniq compare owing)))
    | ("round_closed" | "fields.round_closed"), Some table -> Some (`Bool (table.turns.closed && not table.turns.ended))
    | _, (Some _ | None) -> None

let compare_digests label what python ours value =
  List.iter (fun (key, wanted) -> match List.assoc_opt key ours with
      | None -> note (Printf.sprintf "%s MISSING %s" label key) what
      | Some made when made = wanted -> ()
      | Some _ when Option.fold ~none:false ~some:(fun value -> digest value = wanted) (!as_python key) ->
        note (Printf.sprintf "KNOWN %s %s" label key) (what ^ " ocaml " ^ cut (dumps (value key)))
      | Some _ -> note (Printf.sprintf "%s OTHER %s" label key) (what ^ " ocaml " ^ cut (dumps (value key)))) python;
  List.iter (fun (key, _) -> if not (List.mem_assoc key python) then note (Printf.sprintf "%s EXTRA %s" label key) what) ours

let shown what worker frames known lines (step : Yojson.Safe.t) =
  let shown = field step "shown" in
  if shown <> `Null then begin
    as_python := python_would worker;
    let rows = items (field (match W.State.answer worker "lane_observe" (Some (parse "c" {|{"context":{"instance_id":"i","incarnation":"n"},"binding":{"sources":[]},"sources":[]}|})) with
        | { structured_content = Some body; _ } -> body | { content; _ } -> note "OBSERVE FAILED" (what ^ (match content with Mcp_protocol.Mcp_types.TextContent t :: _ -> t.text | _ -> "")); `Null) "rows") in
    List.iter (fun one -> match items one with
        | [ id; lane; told ] -> Hashtbl.replace known (text id) (text lane, List.map (fun (k, v) -> k, text v) (fields told))
        | _ -> Alcotest.fail "a row") (items (field shown "changed"));
    let ids = List.map text (items (field shown "rows")) and made = List.map (fun row -> text (field row "id")) rows in
    if ids = made then note "SAME rows, in order" "" else if List.sort compare ids = List.sort compare made then note "SAME rows, another order" what
    else note "OTHER rows" (Printf.sprintf "%s python %d ocaml %d" what (List.length ids) (List.length made));
    List.iter (fun row -> match Hashtbl.find_opt known (text (field row "id")) with
        | Some (lane, wanted) -> compare_digests ("ROW " ^ lane) what wanted (digests row) (named row)
        | None -> note "ROW that Python has not" (what ^ cut (dumps row))) rows;
    List.iter (fun (who, wanted) ->
        let call = `Assoc [ "tool", `String "trpg_table"; "arguments", `Assoc []; "caller", `Assoc [ "kind", `String "keeper"; "name", `String who ] ] in
        match W.State.answer worker "lane_call" (Some call) with
        | { structured_content = Some view; is_error = Some false; _ } ->
          note "keeper views" "";
          compare_digests "KEEPER" what (List.map (fun (k, v) -> k, text v) (fields wanted)) (List.map (fun (k, v) -> k, digest v) (fields view)) (field view)
        | { content; _ } -> note "KEEPER FAILED" (what ^ " " ^ who ^ (match content with Mcp_protocol.Mcp_types.TextContent t :: _ -> cut t.text | _ -> "")))
      (fields (field shown "keepers"));
    W.Frames.refresh frames;
    let total = int (field shown "total") in
    (match W.Frames.page frames ~campaign:None ~after:(max 0 (total - 1)) ~most:1 with
     | Error (W.Frames.Unreadable why) -> note "PAGE UNREADABLE" (what ^ why)
     | Error (W.Frames.No_campaign _) -> note "PAGE MISSING" what
     | Ok page ->
       if page.total <> total then note "PAGE another total" what;
       (match page.shown, field shown "frame" with
        | [], `Null -> note "SAME no frame" ""
        | [ frame ], (`Assoc _ as wanted) ->
          let line value = [ field value "text"; field value "ink" ] in
          let python = List.map (function `Int at -> List.nth !lines at | value -> items value) (items (field wanted "lines")) in
          let ours = List.map line (items (field frame "lines")) in
          lines := python;
          let waiting = function
            | `String said :: _ -> List.exists (fun start -> String.starts_with ~prefix:start said) [ "  Still to declare: "; "  선언을 기다리는 자리: " ]
            | _ -> false in
          let without = List.filter (fun line -> not (waiting line)) in
          if python <> ours && without python = without ours then note "KNOWN line of the waiting seats" what;
          let python = without python and ours = without ours in
          if python = ours then note "SAME lines of the screen" ""
          else begin
            let rec first = function
              | a :: python, b :: ours -> if a = b then first (python, ours) else Some (`List a, `List b)
              | a :: _, [] -> Some (`List a, `Null) | [], b :: _ -> Some (`Null, `List b) | [], [] -> None in
            match first (python, ours) with
            | Some (a, b) -> note "OTHER LINES of the screen" (Printf.sprintf "%s\n  python %s\n  ocaml  %s" what (cut (dumps a)) (cut (dumps b)))
            | None -> ()
          end;
          List.iter (fun (key, value) -> if key <> "lines" && dumps value <> dumps (field frame key) then
                        note ("FRAME OTHER " ^ key) (Printf.sprintf "%s\n  python %s\n  ocaml  %s" what (cut (dumps value)) (cut (dumps (field frame key))))) (fields wanted)
        | _, _ -> note "FRAME missing" what));
    (match W.Frames.listing frames ~before:None ~most:100 with
     | Ok listing -> List.iter (fun key ->
         let python = field (field shown "listing") key and ours = field listing key in
         if dumps python = dumps ours then note ("SAME listing " ^ key) ""
         else note ("OTHER listing " ^ key) (Printf.sprintf "%s\n  python %s\n  ocaml  %s" what (cut (dumps python)) (cut (dumps ours)))) [ "campaigns"; "designs" ]
     | Error _ -> note "LISTING unreadable" what)
  end

let play folder at case =
  let folder = Filename.concat folder (string_of_int at) in
  let now = ref 0.0 in
  let worker = W.State.create ~state:folder { manifest with max_reply_bytes = int (field case "limit") } ~now:(fun () -> !now) ~screen in
  let frames = W.Frames.create (W.State.flow worker) ~reader:"reader" in
  let folder = Filename.concat folder "trpg-table" in
  let before : (string, string) Hashtbl.t = Hashtbl.create 8 and known = Hashtbl.create 64 and lines = ref [] in
  List.iteri (fun place step ->
      let tool = text (field step "tool") in
      let what = Printf.sprintf "table %d request %d" at place in
      now := real (field step "at");
      let reply = W.State.answer ~id:(Mcp_protocol.Jsonrpc.Int 7) worker tool (Some (field step "args")) in
      let said = field step "reply" in
      let body = Option.value reply.structured_content ~default:`Null in
      let name = tool ^ " " ^ (match tool with "lane_call" -> (match field (field step "args") "tool" with `String t -> t | _ -> "?") | "lane_act" -> (match field (field (field step "args") "action") "kind" with `String k -> k | _ -> "?") | _ -> "") in
      let words = match reply.content with [ Mcp_protocol.Mcp_types.TextContent t ] -> t.text | _ -> "" in
      let reason value = match field value "reason" with `String r -> r | _ -> "" in
      let python = Printf.sprintf "%s %s %s" (dumps (field said "error")) (dumps (field said "status")) (dumps (field said "meta")) in
      let ours = Printf.sprintf "%s %s %s" (dumps (`Bool (reply.is_error = Some true))) (dumps (if tool = "lane_act" then field body "status" else `Null)) (dumps (Option.value reply._meta ~default:`Null)) in
      let python_words = if tool = "lane_act" then reason (field said "result") else if field said "error" = `Bool true then text (field said "text") else "" in
      let our_words = if tool = "lane_act" then reason (field body "result") else if reply.is_error = Some true then words else "" in
      if python <> ours then note (Printf.sprintf "OTHER ANSWER %s: python %s (%s), ocaml %s (%s)" name python (plain python_words) ours (plain our_words)) what
      else if python_words <> our_words then note (Printf.sprintf "SAME %s %s, other words: %s | %s" name python (plain python_words) (plain our_words)) what
      else note (Printf.sprintf "SAME %s %s" name python) "";
      if tool = "lane_act" && python_words = "" then begin
        let a = List.sort compare (List.map fst (fields (field said "result"))) and b = List.sort compare (List.map fst (fields (field body "result"))) in
        if a <> b then note (Printf.sprintf "OTHER RECEIPT %s: %s | %s" name (String.concat "," a) (String.concat "," b)) (what ^ dumps (field body "result"))
      end;
      let python = List.map (fun pair -> match items pair with [ n; t ] -> text n, text t | _ -> Alcotest.fail "a write") (items (field step "wrote")) in
      List.iter (fun name ->
          let path = Filename.concat folder name in
          let earlier = Option.value (Hashtbl.find_opt before name) ~default:"" in
          let made = content path and wanted = earlier ^ Option.value (List.assoc_opt name python) ~default:"" in
          if (made = earlier) <> (wanted = earlier) then note "OTHER: only one of the two wrote" (what ^ " " ^ tool);
          Hashtbl.replace before name wanted;
          if made <> wanted then put path wanted) (List.sort_uniq String.compare (logs folder @ List.map fst python));
      shown what worker frames known lines step) (items (field case "steps"))

let tables () =
  let folder = Filename.temp_dir "trpg-worker" "" in
  In_channel.with_open_bin "fixtures/trpg_table/worker.jsonl" In_channel.input_all
  |> String.split_on_char '\n' |> List.filter (fun line -> line <> "") |> List.iteri (fun at case -> play folder at (parse "a case" case))

let rec differences path (python : Yojson.Safe.t) (ours : Yojson.Safe.t) = match python, ours with
  | `Assoc a, `Assoc b ->
    let keys = List.sort_uniq compare (List.map fst a @ List.map fst b) in
    List.iter (fun key -> match List.assoc_opt key a, List.assoc_opt key b with
        | Some one, Some other -> differences (path ^ "." ^ key) one other
        | Some one, None -> note ("TOOL only in python " ^ path ^ "." ^ key) (cut (dumps one))
        | None, Some other -> note ("TOOL only in ocaml " ^ path ^ "." ^ key) (cut (dumps other))
        | None, None -> ()) keys
  | `List a, `List b when List.length a = List.length b -> List.iteri (fun at (one, other) -> differences (Printf.sprintf "%s[%d]" path at) one other) (List.combine a b)
  | one, other -> if dumps one <> dumps other then note ("TOOL differs at " ^ path) (Printf.sprintf "\n  python %s\n  ocaml  %s" (cut (dumps one)) (cut (dumps other)))

let tools () =
  let python = parse "tools" (In_channel.with_open_bin "fixtures/trpg_table/tools.json" In_channel.input_all) in
  let ours = match W.Tools.all manifest.package with Ok tools -> tools | Error why -> Alcotest.fail why in
  List.iter (fun wanted ->
      let name = text (field wanted "name") in
      match List.find_opt (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name = name) ours with
      | None -> note ("NO TOOL " ^ name) ""
      | Some tool ->
        note "tools compared" "";
        differences name wanted (Mcp_protocol.Mcp_types.tool_to_yojson tool)) (items (field python "tools"));
  if List.length ours <> List.length (items (field python "tools")) then note "ANOTHER NUMBER of tools" "";
  differences "effects" (field python "effects") (field W.Tools.effects "tools")

let layout () =
  let python = parse "layout" (In_channel.with_open_bin "fixtures/trpg_table/layout-python.json" In_channel.input_all) in
  let ours : Yojson.Safe.t = `Assoc (T.Screen.layout ()) in
  List.iter (fun (key, value) -> if key <> "wide" then
                if dumps value = dumps (field ours key) then note ("SAME layout " ^ key) "" else note ("OTHER layout " ^ key) (dumps (field ours key))) (fields python);
  let letters value = List.concat_map (fun pair -> match items pair with [ `Int a; `Int b ] -> List.init (b - a + 1) (fun at -> a + at) | _ -> Alcotest.fail "a range") (items (field value "wide")) in
  let module Set = Set.Make (Int) in
  let python = Set.of_list (letters python) and mine = Set.of_list (letters ours) in
  let hex set = String.concat " " (List.map (Printf.sprintf "%X") (Set.elements set)) in
  note "layout wide only in python" (hex (Set.diff python mine)); note "layout wide only in ocaml" (hex (Set.diff mine python));
  Printf.printf "LAYOUT %s\n%!" (Yojson.Safe.to_string ours)

let results () =
  Hashtbl.fold (fun what (count, example) rest -> (what, count, example) :: rest) seen []
  |> List.sort compare |> List.iter (fun (what, count, example) -> Printf.printf "RESULT %6d %s\nEXAMPLE %s\n" count what example);
  Printf.printf "RESULT cases %d\n%!" (Hashtbl.length seen)

let () = Fun.protect ~finally:results (fun () -> Eio_main.run (fun _ -> Alcotest.run ~and_exit:false "trpg_table_calls" [
    "what the Python worker answered", [ Alcotest.test_case "layout" `Quick layout; Alcotest.test_case "tools" `Quick tools; Alcotest.test_case "every request" `Quick tables ];
  ]))
