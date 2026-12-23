open Connector_laws

let description = function
  | Explain Unspecified -> "event_error", "The Keeper turn failed."
  | Explain Timeout -> "timeout", "시간 내에 응답을 완료하지 못했습니다."
  | Explain Conversation_full ->
    "context_full", "대화의 길이 한도에 도달했습니다. 새 대화에 필요한 내용을 요약해 주세요."
  | Explain Input_limit ->
    "input_limit", "입력 한도에 도달했습니다. 요청이나 첨부 내용을 나눠 주세요."
  | Explain Busy -> "busy", "지금은 요청이 많아 응답할 수 없습니다."
  | Explain Interrupted -> "interrupted", "응답이 중단됐습니다."
  | Explain Unavailable -> "unavailable", "지금은 응답 서비스를 사용할 수 없습니다."
  | Explain No_answer -> "no_answer", "보낼 수 있는 답변을 만들지 못했습니다."
  | Check_effect ->
    "check_effect", "작업 결과를 확인하지 못했습니다. 같은 요청을 다시 보내기 전에 처리 내역을 확인해 주세요."
  | Already_done ->
    "effect_committed", "이미 처리된 동작이 있습니다. 답변을 완료하지 못했습니다. 같은 작업을 반복하지 마세요."

let to_wire issue = fst (description issue)
let message issue = snd (description issue)

let of_wire tag =
  List.find_opt (fun issue -> String.equal tag (to_wire issue))
    all_issues
