open Masc_desktop_chat

let interruption : Chat_operation.interruption -> string = function
  | Stream_ended -> "응답이 중간에 끊겼습니다"
  | Went_quiet -> "서버가 한동안 아무것도 보내지 않았습니다"
  | Unavailable status -> Printf.sprintf "서버가 지금 요청을 받을 수 없습니다(HTTP %d)" status
  | Unreachable message -> Printf.sprintf "서버에 연결하지 못했습니다(%s)" message

let read_failure : Masc_desktop_net.Server_reads.failure -> string = function
  | Token_refused -> "서버가 로그인을 거절했습니다(HTTP 401)."
  | No_answer why -> Printf.sprintf "서버에서 읽지 못했습니다. %s." (interruption why)
  | Refused status -> Printf.sprintf "서버가 읽기를 거절했습니다(HTTP %d)." status
  | Unreadable message -> Printf.sprintf "서버 응답을 읽지 못했습니다: %s" message
  | Raised message -> Printf.sprintf "앱 안에서 오류가 나서 읽지 못했습니다(앱의 결함입니다): %s" message

let ending : Chat_operation.ending -> string = function
  | Finished -> "응답이 끝났습니다."
  | Not_sent -> "보내지 못했습니다. 다시 보내 주세요."
  | Unconfirmed -> "보냈는지 확인하지 못했습니다. 기록을 확인해 주세요."
  | Other_operation id -> Printf.sprintf "다른 요청(%s)의 응답이 와서 멈췄습니다." id
  | Malformed (Bad_position id) -> Printf.sprintf "위치를 읽지 못한 응답(id %S)이 와서 멈췄습니다." id
  | Malformed (Bad_frame message) -> Printf.sprintf "읽지 못한 응답이 와서 멈췄습니다: %s" message

let notice : Chat_screen.notice -> string = function
  | Read_failed failure -> read_failure failure
  | Not_saved problem -> Printf.sprintf "보낼 메시지를 저장하지 못해 보내지 않았습니다: %s" problem
  | Store_failed problem -> Printf.sprintf "보낸 메시지 기록을 저장하거나 지우지 못했습니다: %s" problem
  | Record_unreadable problem -> Printf.sprintf "저장된 메시지 기록을 읽지 못했습니다: %s" problem
  | Token_refused -> "로그인이 거절돼 멈췄습니다. 다시 연결되면 이어 받습니다."
  | Interrupted why -> Printf.sprintf "%s. 다시 연결하는 중입니다." (interruption why)
  | Ended ending_ -> ending ending_
  | Run_stopped problem -> Printf.sprintf "메시지를 이어 받다가 멈췄습니다: %s. 앱을 다시 열면 이어 받습니다." problem

let sign_in_failure : Masc_desktop_net.Local_login.failure -> string = function
  | Not_loopback -> "작업 폴더로는 이 컴퓨터의 서버(127.0.0.1, localhost, ::1)에만 연결할 수 있습니다."
  | Key_missing path -> Printf.sprintf "로그인 키 파일이 없습니다: %s" path
  | Key_unreadable { path; why } -> Printf.sprintf "로그인 키 파일을 쓸 수 없습니다(%s): %s" path why
  | Refused { status; error = Some error } -> Printf.sprintf "서버가 로그인을 거절했습니다(HTTP %d): %s" status error
  | Refused { status; error = None } -> Printf.sprintf "서버가 로그인을 거절했습니다(HTTP %d)." status
  | No_session -> "서버가 로그인 세션을 주지 않았습니다."
  | Unreadable message -> Printf.sprintf "서버의 로그인 응답을 읽지 못했습니다: %s" message
  | No_answer why -> Printf.sprintf "서버에 로그인하지 못했습니다. %s." (interruption why)
  | Raised message -> Printf.sprintf "앱 안에서 오류가 나서 로그인하지 못했습니다(앱의 결함입니다): %s" message

let identify_failure : Worker.identify_failure -> string = function
  | Sign_in failure -> sign_in_failure failure
  | Whoami failure -> read_failure failure

let credential_problem : Masc_desktop_store.Settings.credential_problem -> string = function
  | Blank_workspace -> "masc 작업 폴더를 넣어 주세요."
  | Relative_workspace folder -> Printf.sprintf "작업 폴더는 /로 시작하는 경로로 넣어 주세요: %s" folder
  | Blank_token -> "토큰을 넣어 주세요."

(* The credential the window used was refused: the form says which. *)
let credential_refused : Masc_desktop_store.Settings.credential -> string = function
  | Workspace _ -> "작업 폴더로 로그인한 세션이 거절됐습니다. 다시 연결해 주세요."
  | Token _ -> "토큰이 거절됐습니다. 다시 연결해 주세요."
