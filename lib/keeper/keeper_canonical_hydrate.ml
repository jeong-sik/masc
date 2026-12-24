module Store = Keeper_canonical_turn_store
module Types = Agent_core.Types
module Turn_id = Ids.Turn_id
module Positions = Set.Make (Int)
open Result.Syntax

(* The texts a message says: each of its text blocks, and those blocks joined
   by newlines. A tool's result is not one of them: a user message that only
   carries results asks nothing. *)
let texts (message : Types.message) =
  let blocks =
    List.filter_map
      (function
        | Types.Text text -> Some text
        | Types.Thinking _
        | Types.ReasoningDetails _
        | Types.RedactedThinking _
        | Types.ToolUse _
        | Types.ToolResult _
        | Types.ToolReference _
        | Types.Image _
        | Types.Document _
        | Types.Audio _ -> None)
      message.content
  in
  match List.filter (fun text -> not (String.equal text "")) (List.map String.trim blocks) with
  | ([] | [ _ ]) as said -> said
  | _ :: _ :: _ as said -> String.trim (String.concat "\n" blocks) :: said
;;

let names_a_turn message = Option.is_some (Keeper_turn_ref_metadata.turn_of_message message)

(* A history as stored turns are looked for in it. A position is a message's
   place in the history. The parts read from text are made when they are first
   asked for. *)
type history =
  { last_named : (string, int) Hashtbl.t
    (* For each turn a message names, the last message naming it. *)
  ; inputs : (string, Positions.t) Hashtbl.t Lazy.t
    (* For each text, the user messages that say it and name no turn. *)
  ; replies : (string, Positions.t) Hashtbl.t Lazy.t
    (* The same for assistant messages. *)
  ; questions : Positions.t Lazy.t
    (* The user messages that name a turn or say something. A reply answers the
       last one before it. *)
  }

let said_by role messages =
  let said = Hashtbl.create 64 in
  Array.iteri
    (fun position (message : Types.message) ->
       if message.role = role && not (names_a_turn message)
       then
         List.iter
           (fun text ->
              let before = Option.value ~default:Positions.empty (Hashtbl.find_opt said text) in
              Hashtbl.replace said text (Positions.add position before))
           (texts message))
    messages;
  said
;;

let questions_of messages =
  let asks (message : Types.message) =
    message.role = Types.User && (names_a_turn message || not (List.is_empty (texts message)))
  in
  Array.to_seqi messages
  |> Seq.filter_map (fun (position, message) -> if asks message then Some position else None)
  |> Positions.of_seq
;;

let history_of messages =
  let messages = Large_array.of_list messages in
  let last_named = Hashtbl.create 256 in
  Array.iteri
    (fun position message ->
       Option.iter
         (fun turn -> Hashtbl.replace last_named (Turn_id.to_string turn) position)
         (Keeper_turn_ref_metadata.turn_of_message message))
    messages;
  { last_named
  ; inputs = lazy (said_by Types.User messages)
  ; replies = lazy (said_by Types.Assistant messages)
  ; questions = lazy (questions_of messages)
  }
;;

let last_named history (turn : Store.canonical_turn) =
  Hashtbl.find_opt history.last_named (Turn_id.to_string turn.turn_id)
;;

let positions_of said text =
  Option.value ~default:Positions.empty (Hashtbl.find_opt (Lazy.force said) text)
;;

let first_from from positions = Positions.find_first_opt (fun position -> position >= from) positions
let last_to upto positions = Positions.find_last_opt (fun position -> position <= upto) positions

(* Where a turn no message names ends, looked for from [from] on. *)
let end_by_text history ~from (turn : Store.canonical_turn) =
  match String.trim turn.user_input, String.trim turn.assistant_output with
  | "", "" -> None
  | input, "" -> Option.map succ (first_from from (positions_of history.inputs input))
  | "", reply -> Option.map succ (first_from from (positions_of history.replies reply))
  | input, reply ->
    let open Option.Syntax in
    let inputs = positions_of history.inputs input in
    let replies = lazy (positions_of history.replies reply) in
    (* When the reply found answers a later question, no input before that
       question has this reply. *)
    let rec end_from from =
      let* asked = first_from from inputs in
      let* replied = first_from asked (Lazy.force replies) in
      match last_to replied (Lazy.force history.questions) with
      | Some question when question > asked -> end_from question
      | Some _ | None -> Some (replied + 1)
    in
    end_from from
;;

(* Where [turn] ends when the history holds it at or after [from]. *)
let end_of_turn history ~from turn =
  match last_named history turn with
  | Some last when last >= from -> Some (last + 1)
  | Some _ | None -> end_by_text history ~from turn
;;

let rec after_last_held history ~from ~missing = function
  | [] -> missing
  | turn :: later ->
    (match end_of_turn history ~from turn with
     | Some next -> after_last_held history ~from:next ~missing:later later
     | None -> after_last_held history ~from ~missing later)
;;

let turns_after_last_held messages = function
  | [] -> []
  | turns -> after_last_held (history_of messages) ~from:0 ~missing:turns turns
;;

let holds_conversation messages =
  List.exists (fun (message : Types.message) -> message.role <> Types.System) messages
;;

let missing_turns ~keepers_dir ~keeper_id ~existing_messages =
  let+ (handoff : Store.handoff_context) = Store.load_handoff_context ~keepers_dir ~keeper_id in
  let on_the_pool work = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work in
  if holds_conversation existing_messages
  then (
    match handoff.turns_after_anchor with
    | [] -> []
    | _ :: _ as turns ->
      on_the_pool (fun () ->
        turns_after_last_held existing_messages turns
        |> List.concat_map Store.messages_of_canonical_turn))
  else on_the_pool (fun () -> Store.handoff_messages handoff)
;;

type whole_history_required =
  | No_conversation_in_tail
  | No_stored_turn_in_tail
  | Earlier_turn_marked_after_newest of
      { turn_id : Turn_id.t
      ; newest : Turn_id.t
      }
  | No_user_message_up_to_newest of { newest : Turn_id.t }
  | Earlier_turn_text_after_newest of
      { turn_id : Turn_id.t
      ; newest : Turn_id.t
      }

let whole_history_required_to_string = function
  | No_conversation_in_tail -> "the tail holds no conversation message"
  | No_stored_turn_in_tail -> "the tail marks no stored turn"
  | Earlier_turn_marked_after_newest { turn_id; newest } ->
    Printf.sprintf
      "stored turn %s is marked at or after the last mark of the later turn %s"
      (Turn_id.to_string turn_id)
      (Turn_id.to_string newest)
  | No_user_message_up_to_newest { newest } ->
    Printf.sprintf
      "no user message in the tail ends a reply search up to the last mark of %s"
      (Turn_id.to_string newest)
  | Earlier_turn_text_after_newest { turn_id; newest } ->
    Printf.sprintf
      "the text of stored turn %s is unmarked in the tail after the later turn %s"
      (Turn_id.to_string turn_id)
      (Turn_id.to_string newest)
;;

type tail_hydration =
  | Hydrated of Types.message list
  | Whole_history_required of whole_history_required

(* The latest stored turn the tail names, the last message naming it, and the
   stored turns on each side of it. *)
type newest_named =
  { newest : Store.canonical_turn
  ; mark : int
  ; earlier_rev : Store.canonical_turn list
  ; later : Store.canonical_turn list
  }

let newest_named history turns =
  let rec walk found ~earlier_rev = function
    | [] -> found
    | newest :: later ->
      let found =
        match last_named history newest with
        | Some mark -> Some { newest; mark; earlier_rev; later }
        | None -> found
      in
      walk found ~earlier_rev:(newest :: earlier_rev) later
  in
  walk None ~earlier_rev:[] turns
;;

(* The whole history's matching reaches the newest turn the tail names with
   nothing consumed past its last mark, when no earlier turn can end a match
   after that mark:
   - a turn that is named ends at its last mark, so no earlier turn is named
     at or after the newest one's;
   - a reply search stops at a question, so an earlier input matched before
     the last question up to the mark ends there, and none of those inputs is
     unmarked from that question on;
   - a turn with no input ends at its reply, so none of those replies is
     unmarked after the mark.
   Then the newest turn ends at its last mark, which no message before the
   tail can follow, and every later turn reads only the tail after it. *)
let refusal history { newest; mark; earlier_rev; later = (_ : Store.canonical_turn list) } =
  let earlier = List.rev earlier_rev in
  let newest = newest.turn_id in
  let named_after_mark turn =
    match last_named history turn with
    | Some last -> last >= mark
    | None -> false
  in
  let said_from from said text = Option.is_some (first_from from (positions_of said text)) in
  match List.find_opt named_after_mark earlier, last_to mark (Lazy.force history.questions) with
  | Some turn, _ -> Some (Earlier_turn_marked_after_newest { turn_id = turn.turn_id; newest })
  | None, None -> Some (No_user_message_up_to_newest { newest })
  | None, Some question ->
    let may_end_after_mark (turn : Store.canonical_turn) =
      match String.trim turn.user_input, String.trim turn.assistant_output with
      | "", "" -> false
      | "", reply -> said_from (mark + 1) history.replies reply
      | input, _ -> said_from question history.inputs input
    in
    List.find_opt may_end_after_mark earlier
    |> Option.map (fun (turn : Store.canonical_turn) ->
      Earlier_turn_text_after_newest { turn_id = turn.turn_id; newest })
;;

let turns_after_last_held_in_tail messages turns =
  let history = history_of messages in
  match newest_named history turns with
  | None -> Error No_stored_turn_in_tail
  | Some ({ mark; later; newest = _; earlier_rev = _ } as found) ->
    (match refusal history found with
     | Some reason -> Error reason
     | None -> Ok (after_last_held history ~from:(mark + 1) ~missing:later later))
;;

let missing_turns_after ~keepers_dir ~keeper_id ~first_message ~tail_messages =
  if first_message = 0
  then
    Result.map
      (fun messages -> Hydrated messages)
      (missing_turns ~keepers_dir ~keeper_id ~existing_messages:tail_messages)
  else if not (holds_conversation tail_messages)
  then Ok (Whole_history_required No_conversation_in_tail)
  else
    let* (handoff : Store.handoff_context) = Store.load_handoff_context ~keepers_dir ~keeper_id in
    match handoff.turns_after_anchor with
    | [] -> Ok (Hydrated [])
    | _ :: _ as turns ->
      Ok
        (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
           match turns_after_last_held_in_tail tail_messages turns with
           | Ok missing -> Hydrated (List.concat_map Store.messages_of_canonical_turn missing)
           | Error reason -> Whole_history_required reason))
;;
