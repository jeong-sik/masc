module Item = Runtime_codex_item
module Text = Runtime_codex_streamed_text
module Id_map = Map.Make (String)

(* [None] is the text that has named no message yet. *)
module Key_map = Map.Make (struct
    type t = string option

    let compare = Option.compare String.compare
  end)

type message =
  { text : Text.t
  ; completed : bool
  }

(* The newest text that is not blank, in each role a message can have. *)
type candidates =
  { final : string option
  ; fallback : string option
  }

type t =
  { messages : message Key_map.t
  ; phases : Item.message_phase Id_map.t
  ; speaking : string option
        (** The message that spoke last, until it completes. *)
  ; unfinished : string option list
        (** The messages that spoke since one last completed, the latest first.
            One that spoke before that and never completed is no reply. *)
  ; any_completed : bool
  ; said : candidates  (** by the messages that completed *)
  }

let nothing = { final = None; fallback = None }

let empty =
  { messages = Key_map.empty
  ; phases = Id_map.empty
  ; speaking = None
  ; unfinished = []
  ; any_completed = false
  ; said = nothing
  }
;;

let declare ~item_id phase t = { t with phases = Id_map.add item_id phase t.phases }

let addressed item_id t =
  match item_id with
  | Some _ -> item_id
  | None -> t.speaking
;;

(* What a message has said so far. Text that named no message goes to the first
   one that is named after it. *)
let held key t =
  match Key_map.find_opt key t.messages, Key_map.find_opt None t.messages with
  | Some message, _ -> message, Runtime_codex_turn.Item_content, t
  | None, Some unnamed ->
    let t = { t with messages = Key_map.remove None t.messages } in
    unnamed, Runtime_codex_turn.Adopted_anonymous_content, t
  | None, None ->
    { text = Text.empty; completed = false }, Runtime_codex_turn.Item_content, t
;;

let same_message = Option.equal String.equal

let piece ~item_id text t =
  let key = addressed item_id t in
  let message, _, t = held key t in
  if message.completed
  then Error "text delta arrived after item completion"
  else (
    let others = List.filter (fun other -> not (same_message other key)) t.unfinished in
    let message = { message with text = Text.add text message.text } in
    Ok
      { t with
        messages = Key_map.add key message t.messages
      ; speaking = key
      ; unfinished = key :: others
      })
;;

let consider candidates (message : Item.agent_message) =
  if String.equal (String.trim message.message_text) ""
  then candidates
  else (
    match Item.reply_candidacy message.declared_phase with
    | Item.Final_reply -> { candidates with final = Some message.message_text }
    | Item.Fallback_reply -> { candidates with fallback = Some message.message_text }
    | Item.Not_a_reply -> candidates)
;;

(* A blank message completes as well. It ends its text and is no reply. *)
let completed (whole : Item.agent_message) t =
  let key = addressed whole.message_id t in
  let message, source, t = held key t in
  match Text.rest message.text ~whole:whole.message_text with
  | None -> Error "completed agent message conflicts with streamed text"
  | Some rest when message.completed && not (String.equal rest "") ->
    Error "completed text changed after its content boundary"
  | Some rest ->
    let delta =
      if String.equal rest ""
      then []
      else
        [ Runtime_codex_turn.Text_delta { item_id = whole.message_id; delta = rest } ]
    in
    let boundary =
      if message.completed
      then []
      else [ Runtime_codex_turn.Text_completed { item_id = key; source } ]
    in
    let messages =
      match key with
      | None -> Key_map.remove None t.messages
      | Some _ ->
        let text = Text.whole whole.message_text in
        Key_map.add key { text; completed = true } t.messages
    in
    Ok
      ( { t with
          messages
        ; speaking = (if same_message t.speaking key then None else t.speaking)
        ; unfinished = []
        ; any_completed = true
        ; said = consider t.said whole
        }
      , delta @ boundary )
;;

let spoke t =
  t.any_completed
  || Key_map.exists (fun _ message -> not (Text.is_blank message.text)) t.messages
;;

(* What a message that never completed offers as the reply: its text, unless it
   was declared commentary. It is a fallback even when it was declared the final
   answer. *)
let unfinished_text t key =
  let declared = Option.bind key (fun item_id -> Id_map.find_opt item_id t.phases) in
  match Item.reply_candidacy declared, Key_map.find_opt key t.messages with
  | (Item.Final_reply | Item.Fallback_reply), Some message
    when not (Text.is_blank message.text) -> Some (Text.contents message.text)
  | (Item.Final_reply | Item.Fallback_reply | Item.Not_a_reply), (Some _ | None) -> None
;;

let has_completed t (message : Item.agent_message) =
  match message.message_id with
  | None -> false
  | Some _ as key ->
    Option.fold
      (Key_map.find_opt key t.messages)
      ~none:false
      ~some:(fun held -> held.completed)
;;

(* A final answer comes first: the newest one listed, then the newest one that
   completed. Otherwise the newest message that is neither commentary nor blank
   is the reply, whether it completed or not:
   - one that is unfinished: it spoke after every completion this turn saw;
   - then the newest one listed, which repeats or extends the completed ones;
   - then the newest one that completed.
   Two messages are never joined into one reply. A listed message that did not
   complete here completed at a point this client never saw, which ends every
   unfinished message. *)
let reply ~listed t =
  let named = List.fold_left consider nothing listed in
  let unfinished =
    if List.for_all (has_completed t) listed
    then List.find_map (unfinished_text t) t.unfinished
    else None
  in
  List.find_map
    Fun.id
    [ named.final; t.said.final; unfinished; named.fallback; t.said.fallback ]
;;
