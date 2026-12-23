(* masc.trpg_table plays a campaign: what the host is asked next, what a call
   that comes twice does, that the dice come from the campaign alone, and that
   an answer that cannot be kept leaves something in the log all the same. *)

module T = Trpg_table
module Json = Yojson.Safe

let message = function
  | `Refused why | `Unfit why | `Invalid_result why -> why
  | (`Log_error _ | `Io_error _) as error -> Addon_records.Errors.message error

let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)
let read what = function Ok value -> value | Error (`Log_error why) -> Alcotest.failf "%s: %s" what why

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let text = function `String text -> text | _ -> Alcotest.fail "not a text"

let host =
  let prompt name tokens =
    let path = Filename.concat "../addons/trpg-table/prompts" name in
    read name (T.Prompt.read (In_channel.with_open_bin path In_channel.input_all) tokens) in
  { T.Write.narrate = prompt "narrate.md" T.Narrate.tokens; draw = T.Draw.filled (prompt "draw.md" T.Draw.tokens);
    fits = (fun _ -> true) }

let rec remove path =
  if Sys.is_directory path then begin
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path
  end else Sys.remove path

let with_folder run =
  let folder = Filename.temp_dir "trpg-play" "" in
  Fun.protect ~finally:(fun () -> remove folder) (fun () -> run folder)

let everything_fits _ ~receipt:_ ~seconds:_ = None
let table ?(too_long = everything_fits) folder = T.Flow.create folder host too_long
let log folder = In_channel.with_open_bin (Filename.concat folder "trpg-table/campaigns/1/log.jsonl") In_channel.input_all

(* -- What is played. -- *)

let write flow what ready = ok what (T.Flow.write flow (ok what ready))

let refused what = function
  | Error (`Refused _) -> ()
  | Error ((`Unfit _ | `Invalid_result _ | `Log_error _ | `Io_error _) as error) ->
    Alcotest.failf "%s: %s" what (message error)
  | Ok (_ : T.Flow.ready) -> Alcotest.failf "%s: written" what

let opens flow =
  write flow "the open" (T.Flow.opens flow {
      asked_as = "first"; words = Said { premise = "A lighthouse went dark."; goal = "Light it again."; ruleset = "basic" };
      follows = Trpg_campaigns_laws.Stop; language = "en"; theme = "classic"; party = []; pictures = false } ~at:1.0)

let choice ability said : Json.t =
  `Assoc [ "text", `String said; "ability", `String ability; "dc", `Int 12; "gain", `Int 1; "hp_delta", `Int (-2);
           "danger", `Int 1 ]

let scene choices : Json.t =
  `Assoc [ "status", `String "answered";
           "output", `Assoc [ "narration", `String "The lamp is out."; "situation", `String "The door is shut.";
                              "options", `List choices ] ]

let playable = scene [ choice "str" "Force the door."; choice "cha" "Call out." ]

(* The one request that the host is asked: its kind and its id. *)
let asked flow = match ok "the listing" (T.Flow.listing flow) with
  | [ one ] -> text (get "kind" one), text (get "request_id" one)
  | listed -> Alcotest.failf "%d requests are listed" (List.length listed)

let kind = Alcotest.(check string)
let delivers flow request_id result ~at = ok "the delivery" (T.Flow.deliver flow ~request_id result ~at)

let a_round folder =
  let flow = table folder in
  opens flow;
  let what, narration = asked flow in
  kind "a scene is asked for" "exact_output" what;
  Alcotest.(check bool) "the scene is taken" true (delivers flow narration playable ~at:2.0);
  let declares () = T.Flow.declares flow ~seat:"kiri" ~round:1 ~choice:1 ~intent:"With the shoulder." ~at:3.0 () in
  write flow "the declaration" (declares ());
  refused "declared twice" (declares ());
  Alcotest.(check bool) "an answer that nobody waits for" false (delivers flow narration playable ~at:4.0);
  let closes () = T.Flow.closes flow ~round:1 ~at:5.0 () in
  write flow "the close" (closes ());
  refused "closed twice" (closes ());
  let what, next = asked flow in
  kind "the next scene is asked for" "exact_output" what;
  Alcotest.(check bool) "by another name" false (String.equal narration next);
  log folder

let the_same_dice () =
  let once = with_folder a_round in
  Alcotest.(check string) "the same calls write the same log" once (with_folder a_round)

(* -- An answer that is not kept as it came. -- *)

let asks_the_operator flow narration result folder =
  Alcotest.(check bool) "the answer is taken" true (delivers flow narration result ~at:2.0);
  let what, question = asked flow in
  kind "the operator is asked" "ask" what;
  let written = log folder in
  let again = table folder in
  let what, _ = asked again in
  kind "after a restart too" "ask" what;
  let retry : Json.t =
    `Assoc [ "status", `String "answered"; "answered_at", `Float 3.0;
             "responder", `Assoc [ "kind", `String "operator" ];
             "answers", `List [ `Assoc [ "question_id", `String (question ^ "-choice");
                                         "response", `Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "retry" ] ] ] ] ] in
  Alcotest.(check bool) "the operator answers" true (delivers again question retry ~at:3.0);
  Alcotest.(check bool) "nothing that was written goes" true (String.starts_with ~prefix:written (log folder));
  kind "a scene is asked for again" "exact_output" (fst (asked again))

let twice folder =
  let flow = table folder in
  opens flow;
  asks_the_operator flow (snd (asked flow)) (scene [ choice "str" "Force the door."; choice "str" "Kick the door."; choice "cha" "Call out." ]) folder

let without_room folder =
  let too_long _ ~receipt ~seconds:_ =
    let is_scene : T.Event.t -> bool = function Scene_narrated _ -> true | _ -> false in
    if List.exists is_scene receipt then Some "the table's rows" else None in
  let flow = table ~too_long folder in
  opens flow;
  asks_the_operator flow (snd (asked flow)) playable folder

let () = Alcotest.run "trpg_table_play" [
    "play", [ Alcotest.test_case "a round, and the same round again" `Quick the_same_dice ];
    "answers", [
      Alcotest.test_case "a scene that offers a choice twice" `Quick (fun () -> with_folder twice);
      Alcotest.test_case "a scene that no reply could show" `Quick (fun () -> with_folder without_room);
    ];
  ]
