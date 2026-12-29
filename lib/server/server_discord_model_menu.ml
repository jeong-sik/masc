module Choice = Keeper_model_choice

type origin =
  { guild : string option
  ; channel : string
  ; keeper : string
  ; author : string
  ; binding : Channel_gate_discord_binding.target
  ; bot : string option
  }

type response =
  | Ordinary
  | Notice of string
  | Menu of { content : string; posted : string -> unit }
  | Confirmed of { question : string; question_message_id : string; choice : Choice.t option }
  | Ignore

type prompt =
  { origin : origin
  ; question_message_id : string
  ; created : float
  ; question : string
  ; options : Choice.t list
  ; current : unit -> bool
  ; mutable sent : string option
  }

type t =
  { now : unit -> float
  ; available : keeper_name:string -> Choice.t list
  ; capture : keeper_name:string -> unit -> bool
  ; lock : Mutex.t
  ; mutable pending : prompt list
  ; mutable seen : (string * float) list
  ; mutable posted_ids : string list
  }

let create ~now ~capture ~available =
  { now; capture; available; lock = Mutex.create (); pending = []; seen = []; posted_ids = [] }

(* Keep at most one draft per speaker and binding. Bound retained Discord
   text even when nobody ever replies. This cache never contains credentials,
   attachments or an authorization to run a model. *)
let cache_capacity = 256
let menu_lifetime = 15. *. 60.

let under_lock t f =
  Mutex.protect t.lock (fun () ->
    let now = t.now () in
    let live created = created <= now && now -. created < menu_lifetime in
    t.pending <- List.filter (fun p -> live p.created) t.pending;
    t.seen <- List.filter (fun (_, created) -> live created) t.seen;
    f now)
;;

let word text =
  let text = String.trim text in
  let n = String.length text in
  let rec scan i =
    if i = n then text, ""
    else match text.[i] with
    | ' ' | '\n' | '\t' | '\r' ->
      String.sub text 0 i, String.trim (String.sub text i (n - i))
    | _ -> scan (i + 1)
  in
  scan 0
;;

(* A closed command grammar. Ordinary questions, quoted commands and bare
   numbers never acquire control meaning from a past conversation. *)
type command = Ask of string | Select of string | Other

let command ~bot ~explicit_mentions_bot text =
  let text = String.trim text in
  let body = match bot, explicit_mentions_bot with
    | None, _ | Some _, false -> text
    | Some id, true ->
      let prefixes = ["<@" ^ id ^ ">"; "<@!" ^ id ^ ">"] in
      match List.find_opt (fun prefix -> String.starts_with ~prefix text) prefixes with
      | None -> text
      | Some prefix ->
        let n = String.length prefix in
        String.sub text n (String.length text - n)
  in
  let name, args = word body in
  match name with
  | "/모델" | "/model" -> Ask args
  | "/선택" | "/choose" -> Select args
  | _ -> Other
;;

(* A reply to a menu cannot turn into a paid question when the menu is
   consumed or the reference's author is missing. Discord message ids are
   global. Keep just recent receipt ids, without drafts, beyond expiry. *)
let menu_reply t = function
  | None -> false
  | Some id ->
    under_lock t (fun _ ->
      List.mem id t.posted_ids || List.exists (fun p -> p.sent = Some id) t.pending)
;;

let reserved t ~bot ~explicit_mentions_bot ~reply_message text =
  match command ~bot ~explicit_mentions_bot text with
  | Ask _ | Select _ -> true
  | Other -> menu_reply t reply_message
;;

let remember t id =
  if id <> "" then t.posted_ids <- id :: List.take (cache_capacity - 1) t.posted_ids
;;

let notice_posted t id = under_lock t (fun _ -> remember t id)

let menu_text ~question candidates =
  let title = "이번 질문에 어떤 모델을 먼저 사용하시겠습니까?\n**1**  자동 선택 (추천)" in
  let example =
    if String.equal question "" then "`/선택 1 달은 왜 한쪽만 보일까?`"
    else "`/선택 1`"
  in
  let help =
    "\n\n15분 안에 이 글에 **답장**하고 봇을 멘션해 " ^ example ^
    "처럼 보내세요. 취소하려면 `/선택 취소`라고 답하세요.\n" ^
    "선택은 이번 질문에만 적용됩니다. 한도나 도구 제한에 따라 다른 모델이 답할 수 있습니다.\n" ^
    "보내면 사용료가 발생할 수 있으며, 연결한 도구의 외부 전송·자동 제출 설정은 그대로 적용됩니다."
  in
  (* Keep menu and instructions on a single reply target. Only numbers
     actually shown to this speaker are selectable. *)
  let rec add n shown lines = function
    | [] -> lines ^ help, List.rev shown
    | choice :: more ->
      let next = Printf.sprintf "%s\n**%d**  `%s` 우선" lines n (Choice.label choice) in
      let text = next ^ help in
      if String.equal (Discord_rest_client.truncate_to_limit text) text
      then add (n + 1) (choice :: shown) next more
      else add n shown lines more
  in
  let content, offered = add 2 [] title candidates in
  match offered with
  | [only] ->
    Printf.sprintf "지금 선택할 수 있는 모델은 `%s` 하나입니다.\n**1**  질문 보내기%s"
      (Choice.label only) help, offered
  | [] | _ :: _ -> content, offered
;;

let stale = Notice "이 선택지는 사용할 수 없습니다. 봇을 멘션하고 `/모델`로 다시 시작하세요."
let text_only = Notice "모델 선택은 텍스트만 지원합니다. 첨부가 있으면 일반 멘션으로 보내세요."
let invalid = Notice "선택지에 표시된 번호를 사용해 원래 목록에 `/선택 번호`로 답장하세요."

let ask t origin question_message_id question =
  let current = t.capture ~keeper_name:origin.keeper in
  let models = t.available ~keeper_name:origin.keeper in
  let content, options = menu_text ~question models in
  under_lock t (fun now ->
    let others = List.filter (fun p -> p.origin <> origin) t.pending in
    match options with
    | [] ->
        t.pending <- others;
        Notice "현재 선택할 수 있는 모델이 없습니다. 일반 멘션으로 질문할 수 있습니다."
    | _ :: _ ->
        let prompt = { origin; question_message_id; created = now; question; options; current; sent = None } in
        t.pending <- prompt :: List.take (cache_capacity - 1) others;
        let posted id =
          under_lock t (fun _ ->
            if id <> "" && Option.is_none prompt.sent then begin
              prompt.sent <- Some id;
              remember t id
            end)
        in
        Menu { content; posted })
;;

let answer t origin reply_message args render =
  let key, extra = word args in
  let read () = under_lock t (fun _ ->
    List.find_opt (fun p -> p.origin = origin && p.sent = Some reply_message) t.pending) in
  let consume prompt result =
    under_lock t (fun _ ->
      if not (List.exists (fun p -> p == prompt) t.pending) then stale
      else begin
        t.pending <- List.filter (fun p -> p != prompt) t.pending;
        result
      end)
  in
  match read () with
  | None -> stale
  | Some prompt ->
    match key, extra with
    | ("취소" | "cancel"), "" -> consume prompt (Notice "취소했습니다. 모델에 질문을 보내지 않았습니다.")
    | _ ->
      let numbers = match prompt.options with
        | [only] -> [ "1", Some only ]
        | _ -> ("1", None) :: List.mapi (fun i c -> string_of_int (i + 2), Some c) prompt.options
      in
      match List.assoc_opt key numbers with
      | None -> invalid
      | Some _ when String.equal prompt.question "" && String.equal extra "" ->
        Notice "번호 뒤에 질문도 적어 주세요. 예를 들어 `/선택 1 달은 왜 한쪽만 보일까?`"
      | Some _ when prompt.question <> "" && extra <> "" ->
        Notice "이미 질문이 있습니다. 번호만 선택하거나 `/모델`로 새 질문을 시작하세요."
      | Some choice ->
        let current = t.available ~keeper_name:origin.keeper in
        let _, options = menu_text ~question:prompt.question current in
        if options <> prompt.options || not (prompt.current ()) then consume prompt stale
        else
          let question = if prompt.question = "" then render extra else prompt.question in
          consume prompt (Confirmed { question; question_message_id = prompt.question_message_id; choice })
;;

let has_claim t message_id =
  List.mem_assoc message_id t.seen ||
  List.exists (fun p -> String.equal p.question_message_id message_id) t.pending
;;

let claimed t ~message_id = under_lock t (fun _ -> has_claim t message_id)

let first_delivery t ~message_id =
  under_lock t (fun now ->
    if has_claim t message_id then false
    else begin
      t.seen <- (message_id, now) :: List.take (cache_capacity - 1) t.seen;
      true
    end)
;;

let handle t ~origin ~explicit_mentions_bot ~author_is_user_message ~message_id ~reply_channel ~reply_author ~reply_message
    ~has_attachments ~render text =
  match command ~bot:origin.bot ~explicit_mentions_bot text with
  | Other when not (menu_reply t reply_message) -> Ordinary
  | (Other | Ask _ | Select _)
    when not author_is_user_message || Option.is_none origin.bot
         || not (first_delivery t ~message_id) -> Ignore
  | Other -> invalid
  | (Ask _ | Select _) when has_attachments -> text_only
  | Ask args -> ask t origin message_id (if args = "" then "" else render args)
  | Select args ->
    (match reply_message with
     | Some id when reply_author = origin.bot && reply_channel = Some origin.channel ->
       answer t origin id args render
     | None | Some _ -> stale)
;;
