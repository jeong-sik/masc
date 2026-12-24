module R = Radio_recording

let ( let* ) = Result.bind

type op = Plan | Select | Pair | Split [@@deriving enumerate]

let op_name = function Plan -> "plan" | Select -> "select" | Pair -> "pair" | Split -> "split"

let op_of_name s = List.find_opt (fun o -> String.equal (op_name o) s) all_of_op

let reference_keys = [ "source"; "artist"; "title"; "channel"; "duration_s"; "isrc" ]

let candidate_keys =
  [ "id"; "artist"; "title"; "raw_title"; "channel"; "duration_s"; "isrc"; "playable" ]

let upload_keys = [ "title"; "uploader" ]

let plan_request_keys = [ "op"; "reference" ]
let select_request_keys = [ "op"; "reference"; "excluded_ids"; "preferred_isrc"; "candidates" ]
let pair_request_keys = [ "op"; "duration_s"; "first"; "second" ]
let split_request_keys = [ "op"; "uploads" ]

let names_line =
  let strings xs = `List (List.map (fun x -> `String x) xs) in
  Yojson.Safe.to_string
    (`Assoc
      [
        ( "names",
          `Assoc
            [
              ("op", strings (List.map op_name all_of_op));
              ("reference", strings reference_keys);
              ("candidate", strings candidate_keys);
              ("upload", strings upload_keys);
              ("source", strings (List.map R.source_kind_name R.all_of_source_kind));
              ("tier", strings (List.map R.match_tier_name R.all_of_match_tier));
              ("artist_evidence", strings (List.map R.artist_evidence_name R.all_of_artist_evidence));
              ("title_evidence", strings (List.map R.title_evidence_name R.all_of_title_evidence));
              ("rejection", strings (List.map R.rejection_reason_name R.all_of_rejection_reason));
              ("pair", strings (List.map R.pair_choice_name R.all_of_pair_choice));
            ] );
      ])

(* Reject duplicate keys and invalid UTF-8 keys before inspecting values. *)
let assoc_no_dups what = function
  | `Assoc pairs ->
      let rec check seen = function
        | [] -> Ok pairs
        | (key, _) :: rest ->
            if not (String.is_valid_utf_8 key) then
              Error (Printf.sprintf "%s has a non-UTF-8 key %S" what key)
            else if List.exists (String.equal key) seen then
              Error (Printf.sprintf "%s repeats key %S" what key)
            else check (key :: seen) rest
      in
      check [] pairs
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (what ^ " is not an object")

let require_closed_keys what keys pairs =
  let rec check = function
    | [] -> Ok pairs
    | (key, _) :: rest ->
        if not (List.exists (String.equal key) keys) then
          Error (Printf.sprintf "%s has an unknown key %S" what key)
        else check rest
  in
  check pairs

let read what key decode pairs =
  match List.assoc_opt key pairs with
  | Some json -> decode (what ^ "." ^ key) json
  | None -> Error (Printf.sprintf "%s has no %s" what key)

let utf8_string label = function
  | `String s ->
      if String.is_valid_utf_8 s then Ok s
      else Error (Printf.sprintf "%s is not valid UTF-8" label)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      Error (label ^ " is not a string")

let opt_utf8_string label = function
  | `Null -> Ok None
  | (`String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as json ->
      Result.map Option.some (utf8_string label json)

let opt_isrc label = function
  | `Null -> Ok None
  | (`String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as json ->
      let* raw = utf8_string label json in
      (match R.isrc_of_string raw with
       | Some v -> Ok (Some v)
       | None -> Error (Printf.sprintf "%s is not a valid ISRC %S" label raw))

let int_value label = function
  | `Int n -> Ok n
  | `Intlit _ -> Error (label ^ " is out of integer range")
  | `Null | `Bool _ | `Float _ | `String _ | `Assoc _ | `List _ ->
      Error (label ^ " is not an integer")

let bool_value label = function
  | `Bool b -> Ok b
  | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ ->
      Error (label ^ " is not a boolean")

let list_of decode label = function
  | `List items ->
      let rec loop idx acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest ->
            let* v = decode (Printf.sprintf "%s[%d]" label idx) item in
            loop (idx + 1) (v :: acc) rest
      in
      loop 0 [] items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Error (label ^ " is not a list")

let source_kind label json =
  let* s = utf8_string label json in
  match R.source_kind_of_name s with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "%s has no value %S" label s)

let decode_reference label json =
  let* pairs = assoc_no_dups label json in
  let* pairs = require_closed_keys label reference_keys pairs in
  let* source = read label "source" source_kind pairs in
  let* artist = read label "artist" utf8_string pairs in
  let* title = read label "title" utf8_string pairs in
  let* channel = read label "channel" opt_utf8_string pairs in
  let* duration_s = read label "duration_s" int_value pairs in
  let* isrc = read label "isrc" opt_isrc pairs in
  Ok ({ R.source; artist; title; channel; duration_s; isrc } : R.reference_track)

let decode_candidate label json =
  let* pairs = assoc_no_dups label json in
  let* pairs = require_closed_keys label candidate_keys pairs in
  let* id = read label "id" utf8_string pairs in
  let* artist = read label "artist" utf8_string pairs in
  let* title = read label "title" utf8_string pairs in
  let* raw_title = read label "raw_title" opt_utf8_string pairs in
  let* channel = read label "channel" opt_utf8_string pairs in
  let* duration_s = read label "duration_s" int_value pairs in
  let* isrc = read label "isrc" opt_isrc pairs in
  let* playable = read label "playable" bool_value pairs in
  Ok ({ R.id; artist; title; raw_title; channel; duration_s; isrc; playable } : R.candidate_track)

type upload = { title : string; uploader : string }

let decode_upload label json =
  let* pairs = assoc_no_dups label json in
  let* pairs = require_closed_keys label upload_keys pairs in
  let* title = read label "title" utf8_string pairs in
  let* uploader = read label "uploader" utf8_string pairs in
  Ok { title; uploader }

type request =
  | Plan_req of R.reference_track
  | Select_req of {
      reference : R.reference_track;
      excluded_ids : string list;
      preferred_isrc : R.isrc option;
      candidates : R.candidate_track list;
    }
  | Pair_req of {
      duration_s : int;
      first : R.candidate_track;
      second : R.candidate_track;
    }
  | Split_req of upload list

let request_of_line line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error _ -> Error "the line is not JSON"
  | json ->
      let* pairs = assoc_no_dups "request" json in
      let* op_raw = read "request" "op" utf8_string pairs in
      let* op =
        match op_of_name op_raw with
        | Some o -> Ok o
        | None -> Error (Printf.sprintf "request.op has no value %S" op_raw)
      in
      (match op with
       | Plan ->
           let* pairs = require_closed_keys "request" plan_request_keys pairs in
           let* reference = read "request" "reference" decode_reference pairs in
           Ok (Plan_req reference)
       | Select ->
           let* pairs = require_closed_keys "request" select_request_keys pairs in
           let* reference = read "request" "reference" decode_reference pairs in
           let* excluded_ids = read "request" "excluded_ids" (list_of utf8_string) pairs in
           let* preferred_isrc = read "request" "preferred_isrc" opt_isrc pairs in
           let* candidates = read "request" "candidates" (list_of decode_candidate) pairs in
           Ok (Select_req { reference; excluded_ids; preferred_isrc; candidates })
       | Pair ->
           let* pairs = require_closed_keys "request" pair_request_keys pairs in
           let* duration_s = read "request" "duration_s" int_value pairs in
           let* first = read "request" "first" decode_candidate pairs in
           let* second = read "request" "second" decode_candidate pairs in
           Ok (Pair_req { duration_s; first; second })
       | Split ->
           let* pairs = require_closed_keys "request" split_request_keys pairs in
           let* uploads = read "request" "uploads" (list_of decode_upload) pairs in
           Ok (Split_req uploads))

let json_opt f = function None -> `Null | Some v -> f v

let json_isrc v = `String (R.isrc_to_string v)

let json_match (m : R.match_record) =
  `Assoc
    [
      ("id", `String m.candidate_id);
      ("tier", `String (R.match_tier_name m.tier));
      ("rank", `Int m.rank);
      ("duration_delta_s", `Int m.duration_delta_s);
      ("artist_evidence", `String (R.artist_evidence_name m.artist_evidence));
      ("title_evidence", `String (R.title_evidence_name m.title_evidence));
      ("isrc", json_opt json_isrc m.isrc);
    ]

let json_plan (p : R.search_plan) =
  `Assoc
    [
      ("effective_artist", `String p.effective_artist);
      ("effective_title", `String p.effective_title);
      ("channel_alias", json_opt (fun s -> `String s) p.channel_alias);
      ( "swapped_credit",
        json_opt (fun (a, t) -> `List [ `String a; `String t ]) p.swapped_credit );
      ("queries", `List (List.map (fun s -> `String s) p.queries));
      ("us_bridge_query", json_opt (fun s -> `String s) p.us_bridge_query);
    ]

let json_evaluation = function
  | R.Accepted m -> `Assoc [ ("id", `String m.candidate_id); ("accepted", json_match m) ]
  | R.Rejected { candidate_id; reason } ->
      `Assoc
        [
          ("id", `String candidate_id);
          ("rejected", `String (R.rejection_reason_name reason));
        ]

let json_split { title; uploader } =
  let artist, song = R.split_upload ~title ~uploader in
  `Assoc [ ("artist", `String artist); ("title", `String song) ]

let answer line =
  Yojson.Safe.to_string
    (match request_of_line line with
     | Error reason -> `Assoc [ ("error", `String reason) ]
     | Ok (Plan_req reference) -> (
         match R.derive_search_plan reference with
         | Ok plan -> `Assoc [ ("plan", json_plan plan) ]
         | Error reason -> `Assoc [ ("rejected", `String (R.rejection_reason_name reason)) ])
     | Ok (Select_req { reference; excluded_ids; preferred_isrc; candidates }) ->
         let res = R.select_best reference ~excluded_ids ~preferred_isrc candidates in
         `Assoc
           [
             ("winner", json_opt json_match res.winner);
             ("evaluations", `List (List.map json_evaluation res.evaluations));
           ]
     | Ok (Pair_req { duration_s; first; second }) ->
         `Assoc [ ("pair", `String (R.pair_choice_name (R.settle_pair ~duration_s first second))) ]
     | Ok (Split_req uploads) -> `Assoc [ ("splits", `List (List.map json_split uploads)) ])

let serve ic oc =
  Out_channel.output_string oc (names_line ^ "\n");
  Out_channel.flush oc;
  let rec loop () =
    match In_channel.input_line ic with
    | None -> ()
    | Some line ->
        Out_channel.output_string oc (answer line ^ "\n");
        Out_channel.flush oc;
        loop ()
  in
  loop ()
