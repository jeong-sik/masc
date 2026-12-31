module Laws = Trpg_campaigns_laws

type t = {
  title : string; round : string; situation : string; choices : string; difficulty : string; goal : string;
  danger : string; party : string; down : string; operator : string; items : string; declarations : string;
  history : string; waiting : string; narrating : string; opening : string; closing : string; ended : string;
  success : string; failure : string; waiting_for : string; result : string; score : string; rounds : string;
  checks : string; standing : string; opens : string; drawing : string; stops : string; playing : string; untold : string;
  refused : string; retry : string; stop : string;
  which : string; ending : Trpg_ending.t -> string; ending_name : Trpg_ending.t -> string;
}

(* An ending in words, with the cause of a broken one. *)
let endings name cause =
  let whole : Trpg_ending.t -> string = function
    | Laws.Broken why -> name (Laws.Broken why) ^ ": " ^ cause why
    | (Laws.GoalMet | Laws.GoalMissed | Laws.PartyDown | Laws.StoppedByOperator) as other -> name other in
  whole, name

let korean =
  let ending, ending_name = endings
      (function
        | Laws.GoalMet -> "목표를 이룸" | Laws.GoalMissed -> "목표를 놓침" | Laws.PartyDown -> "모두 쓰러짐"
        | Laws.StoppedByOperator -> "운영자가 끝냄" | Laws.Broken _ -> "더 갈 수 없어 멈춤")
      (function
        | Laws.AnswerUnkeepable -> "답을 담을 수 없음"
        | Laws.DecisionUnanswered -> "어떻게 갈지 답이 오지 않음"
        | Laws.NarrationRequestUnfit -> "낭독 요청이 너무 김"
        | Laws.NarrationAnswerUnkeepable -> "낭독을 담을 수 없음") in
  { title = "TRPG"; round = "라운드"; situation = "상황"; choices = "고를 길"; difficulty = "난이도"; goal = "목표";
    danger = "위험"; party = "파티"; down = "쓰러짐"; operator = "운영자"; items = "도구";
    declarations = "선언과 주사위"; history = "지나간 장면"; waiting = "운영자의 답을 기다리는 중";
    narrating = "다음 장면을 낭독하는 중"; opening = "첫 장면을 낭독하는 중"; closing = "마지막 이야기를 낭독하는 중";
    ended = "끝"; success = "성공"; failure = "실패"; waiting_for = "선언을 기다리는 자리"; result = "결과";
    score = "점수"; rounds = "닫은 라운드"; checks = "성공한 판정"; standing = "버틴 캐릭터";
    opens = "다음 이야기를 청하는 중"; drawing = "그림이 오면 다음 이야기를 청합니다"; stops = "다음 캠페인은 열지 않음"; playing = "진행 중";
    untold = "다음 이야기를 열지 못했습니다. 종료 후 진행 설정을 다시 고르면 또 청합니다"; refused = "낭독이 거절됐습니다";
    retry = "다시 낭독을 청합니다"; stop = "캠페인을 끝냅니다"; which = "어느 길을 고릅니까"; ending; ending_name }

let english =
  let ending, ending_name = endings
      (function
        | Laws.GoalMet -> "goal met" | Laws.GoalMissed -> "goal missed" | Laws.PartyDown -> "party down"
        | Laws.StoppedByOperator -> "stopped by the operator" | Laws.Broken _ -> "could not go on")
      (function
        | Laws.AnswerUnkeepable -> "an answer could not be kept"
        | Laws.DecisionUnanswered -> "no answer came on how to go on"
        | Laws.NarrationRequestUnfit -> "the narration request is too long"
        | Laws.NarrationAnswerUnkeepable -> "the narration could not be kept") in
  { title = "TRPG table"; round = "round"; situation = "Situation"; choices = "Choices"; difficulty = "DC";
    goal = "goal"; danger = "danger"; party = "Party"; down = "down"; operator = "operator"; items = "Items";
    declarations = "Declarations and dice"; history = "Earlier scenes"; waiting = "Waiting for the operator's answer";
    narrating = "The next scene is being narrated"; opening = "The first scene is being narrated";
    closing = "The ending is being narrated"; ended = "ended"; success = "success"; failure = "failure";
    waiting_for = "Still to declare"; result = "Result"; score = "Score"; rounds = "rounds closed";
    checks = "checks succeeded"; standing = "characters standing"; opens = "The next story is being asked for";
    drawing = "The next story is asked for once the picture has come";
    stops = "No campaign is to be opened next"; playing = "being played";
    untold = "The next story opened no campaign. Say again what follows the campaign to ask for another"; refused = "The narration was refused";
    retry = "Ask for the narration again"; stop = "End the campaign"; which = "Which choice do you take?";
    ending; ending_name }

let of_language = function "ko" -> korean | _ -> english

let stakes (ruleset : Trpg_ruleset.t) language (choice : Trpg_event.choice) =
  let words = of_language language in
  let ability = Option.bind (Trpg_ruleset.place ruleset choice.ability) (List.nth_opt ruleset.abilities) in
  let named = match ability with
    | Some (ability : Trpg_ruleset.ability) -> Trpg_ruleset.in_language language ability.name
    | None -> choice.ability in
  Printf.sprintf "%s · %s %d · %s %s+%d%s · %s HP%d %s+%d" named words.difficulty choice.difficulty words.success
    words.goal choice.gain (Option.fold ~none:"" ~some:(fun item -> " " ^ item) choice.item)
    words.failure choice.hp_delta words.danger choice.danger
