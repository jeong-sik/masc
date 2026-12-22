(* {!Keeper_canonical_hydrate} answers from an index of the history. Here the
   rule its interface states is followed one message at a time, and the two
   answer alike over random histories. A tail that answers at all answers as
   the whole history. *)

open Masc
module Types = Agent_core.Types
module Store = Keeper_canonical_turn_store
module Hydrate = Keeper_canonical_hydrate

module By_the_rule = struct
  type seen =
    { role : Types.role
    ; names : string option
    ; says : string list
    }

  (* The first entry under the canonical key names the turn when it is text,
     then the first one under the bridged key. *)
  let names (message : Types.message) =
    List.find_map
      (fun key ->
         match List.assoc_opt key message.metadata with
         | Some (`String turn) when String.trim turn <> "" -> Some turn
         | _ -> None)
      Keeper_turn_ref_metadata.[ canonical_key; bridged_key ]
  ;;

  let seen (message : Types.message) =
    let blocks =
      List.filter_map
        (function
          | Types.Text text -> Some text
          | _ -> None)
        message.content
    in
    { role = message.role
    ; names = names message
    ; says =
        List.filter
          (fun text -> text <> "")
          (String.trim (String.concat "\n" blocks) :: List.map String.trim blocks)
    }
  ;;

  (* Each search answers with the messages after the one it ends at. *)

  let rec after_last_naming turn = function
    | [] -> None
    | message :: rest ->
      (match after_last_naming turn rest with
       | Some _ as later -> later
       | None -> if message.names = Some turn then Some rest else None)
  ;;

  let says role text message =
    message.role = role && message.names = None && List.mem text message.says
  ;;

  let rec after_first role text = function
    | [] -> None
    | message :: rest ->
      if says role text message then Some rest else after_first role text rest
  ;;

  let rec after_reply reply = function
    | [] -> None
    | message :: _
      when message.role = Types.User && (message.names <> None || message.says <> []) -> None
    | message :: rest ->
      if says Types.Assistant reply message then Some rest else after_reply reply rest
  ;;

  let rec after_answered_input input reply messages =
    match after_first Types.User input messages with
    | None -> None
    | Some rest ->
      (match after_reply reply rest with
       | Some _ as answered -> answered
       | None -> after_answered_input input reply rest)
  ;;

  let after_turn (turn : Store.canonical_turn) messages =
    match after_last_naming (Ids.Turn_id.to_string turn.turn_id) messages with
    | Some _ as named -> named
    | None ->
      (match String.trim turn.user_input, String.trim turn.assistant_output with
       | "", "" -> None
       | input, "" -> after_first Types.User input messages
       | "", reply -> after_first Types.Assistant reply messages
       | input, reply -> after_answered_input input reply messages)
  ;;

  let turns_after_last_held history turns =
    let rec walk messages missing = function
      | [] -> missing
      | turn :: later ->
        (match after_turn turn messages with
         | Some rest -> walk rest later later
         | None -> walk messages missing later)
    in
    walk (List.map seen history) turns turns
  ;;
end

let pick random choices = List.nth choices (Random.State.int random (List.length choices))
let several random ~below make = List.init (Random.State.int random below) (fun _ -> make random)
let text random = pick random [ "a"; "b"; "c"; " a "; ""; "  "; "a\nb"; "b\n" ]
let turn_id random = pick random [ "t1"; "t2"; "t3"; "t4"; "t5" ]

(* Half the messages name no turn. The others may hold both keys, a key twice,
   and values that name nothing. *)
let metadata random =
  let entry random =
    ( pick random Keeper_turn_ref_metadata.[ canonical_key; canonical_key; bridged_key; "other" ]
    , match Random.State.int random 5 with
      | 0 -> `Int 3
      | 1 -> `String " "
      | _ -> `String (turn_id random) )
  in
  if Random.State.bool random then [] else several random ~below:4 entry
;;

let block random =
  match Random.State.int random 8 with
  | 0 -> Types.ToolUse { id = "call"; name = "tool"; input = `Assoc [] }
  | 1 ->
    Types.ToolResult
      { tool_use_id = "call"
      ; content = text random
      ; outcome = Types.Tool_succeeded
      ; json = None
      ; content_blocks = None
      }
  | _ -> Types.Text (text random)
;;

let message random : Types.message =
  { origin = Types.Conversation
  ; role = pick random Types.[ User; User; Assistant; Assistant; Assistant; Tool; System ]
  ; content = several random ~below:4 block
  ; name = None
  ; tool_call_id = None
  ; metadata = metadata random
  }
;;

let stored random position : Store.canonical_turn =
  { turn_id =
      Ids.Turn_id.of_string
        (if Random.State.int random 7 = 0
         then turn_id random
         else Printf.sprintf "t%d" (position + 1))
  ; parent_turn_id = None
  ; runtime_kind = Store.Agent_core_http
  ; runtime_id = "runtime"
  ; user_input = text random
  ; tool_calls_json = `List []
  ; assistant_output = text random
  ; usage_json = `Assoc []
  ; compaction_epoch_id = None
  ; created_at = 0.
  ; input_speaker = None
  }
;;

let cases = 20_000

(* Both answers are what is left of one list, so their lengths tell them
   apart. *)
let test_the_index_answers_by_the_rule () =
  let random = Random.State.make [| 1222 |] in
  let held = ref 0 in
  let tails_answered = ref 0 in
  for case = 1 to cases do
    let history = several random ~below:13 message in
    let turns = List.init (Random.State.int random 6) (stored random) in
    let expected = List.length (By_the_rule.turns_after_last_held history turns) in
    let answered = List.length (Hydrate.turns_after_last_held history turns) in
    if answered <> expected
    then Alcotest.failf "case %d: %d stored turns missing, the rule says %d" case answered expected;
    if expected < List.length turns then incr held;
    for first_message = 1 to List.length history do
      let tail = List.drop first_message history in
      match Hydrate.turns_after_last_held_in_tail tail turns with
      | Error (_ : Hydrate.whole_history_required) -> ()
      | Ok missing ->
        incr tails_answered;
        if List.length missing <> expected
        then
          Alcotest.failf
            "case %d: the tail from %d misses %d stored turns, the whole history %d"
            case
            first_message
            (List.length missing)
            expected
    done
  done;
  (* The random histories reach both sides of what is compared. *)
  Alcotest.(check bool) "many histories hold a stored turn" true (!held > cases / 4);
  Alcotest.(check bool) "many tails answer" true (!tails_answered > cases / 4)
;;

let () =
  Alcotest.run
    "keeper_canonical_hydrate"
    [ ( "matching"
      , [ Alcotest.test_case
            "the index answers by the rule, and a tail as the whole"
            `Quick
            test_the_index_answers_by_the_rule
        ] )
    ]
;;
