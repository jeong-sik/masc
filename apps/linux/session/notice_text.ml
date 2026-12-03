open Masc_desktop_chat

let interruption : Chat_operation.interruption -> string = function
  | Stream_ended -> "답이 중간에 끊겼어요"
  | Went_quiet -> "서버가 한동안 아무것도 보내지 않았어요"
  | Unavailable status -> Printf.sprintf "서버가 지금 받을 수 없다고 했어요(HTTP %d)" status
  | Unreachable message -> Printf.sprintf "서버에 닿지 못했어요(%s)" message

let read_failure : Masc_desktop_net.Server_reads.failure -> string = function
  | Token_refused -> "토큰이 거절됐어요. 다시 연결해 주세요."
  | No_answer why -> Printf.sprintf "서버에서 읽지 못했어요. %s." (interruption why)
  | Refused status -> Printf.sprintf "서버가 읽기를 거절했어요(HTTP %d)." status
  | Unreadable message -> Printf.sprintf "서버 답을 읽지 못했어요: %s" message
  | Raised message -> Printf.sprintf "앱 안에서 오류가 나서 읽지 못했어요(앱의 결함이에요): %s" message

let ending : Chat_operation.ending -> string = function
  | Finished -> "답이 끝났어요."
  | Not_sent -> "보내지 못했어요. 다시 보내 주세요."
  | Unconfirmed -> "보냈는지 확인하지 못했어요. 기록을 확인해 주세요."
  | Other_operation id -> Printf.sprintf "다른 요청(%s)의 답이 와서 멈췄어요." id
  | Malformed (Bad_position id) -> Printf.sprintf "위치를 읽지 못한 응답(id %S)이 와서 멈췄어요." id
  | Malformed (Bad_frame message) -> Printf.sprintf "읽지 못한 응답이 와서 멈췄어요: %s" message

let notice : Chat_screen.notice -> string = function
  | Read_failed failure -> read_failure failure
  | Not_saved problem -> Printf.sprintf "보낼 메시지를 저장하지 못해 보내지 않았어요: %s" problem
  | Store_failed problem -> Printf.sprintf "보낸 메시지 기록을 저장하거나 지우지 못했어요: %s" problem
  | Record_unreadable problem -> Printf.sprintf "저장된 메시지 기록을 읽지 못했어요: %s" problem
  | Token_refused -> "토큰이 거절됐어요. 다시 연결해 주세요."
  | Interrupted why -> Printf.sprintf "%s. 다시 잇는 중이에요." (interruption why)
  | Ended ending_ -> ending ending_
  | Run_stopped problem -> Printf.sprintf "메시지를 이어 받다가 멈췄어요: %s. 앱을 다시 열면 이어 받아요." problem
