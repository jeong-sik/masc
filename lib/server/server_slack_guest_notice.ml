(* See the interface. *)

module Gate = Server_slack_sender_gate

type refusal = string

type t =
  | Cannot_answer
  | Thread_too_long
  | Direct_message_too_long
  | Answer_too_long
  | No_text
  | Turned_away of refusal

let turned_away : Gate.takes_guests Gate.verdict -> t option = function
  | Gate.Turned_away { notice; receipt = _ } -> Option.map (fun refusal -> Turned_away refusal) notice
  | Gate.Admitted | Gate.Guest_admitted (_ : Authz_types.Slack_guest_grant_id.t) -> None
;;

let text = function
  | Cannot_answer -> "지금은 답할 수 없습니다."
  | Thread_too_long ->
    "이 스레드는 대화가 길어 더 이어 답할 수 없습니다. 새 스레드에서 다시 불러 주세요."
  | Direct_message_too_long -> "대화가 길어 더 이어 답할 수 없습니다."
  | Answer_too_long -> "답변이 Slack 메시지 한 건의 한도를 넘었습니다. 범위를 나눠 요청해 주세요."
  | No_text -> "이 Keeper는 글로 보낸 메시지에만 답합니다. 하고 싶은 말을 글로 적어 주세요."
  | Turned_away refusal -> refusal
;;
