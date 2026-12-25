type step =
  | Initializing
  | Restoring_records
  | Creating_server_state
  | Installing_keeper_owners
  | Restoring_shutdown_fences
  | Reconciling_keeper_stores
  | Recovering_transcript_tails
  | Closing_open_turns
  | Removing_unnamed_evidence
  | Starting_executors
  | Settling_restarts
  | Activating_owner_state
  | Starting_keeper_loops

let of_wire = function
  | "initializing" -> Some Initializing
  | "restoring_records" -> Some Restoring_records
  | "creating_server_state" -> Some Creating_server_state
  | "installing_keeper_owners" -> Some Installing_keeper_owners
  | "restoring_shutdown_fences" -> Some Restoring_shutdown_fences
  | "reconciling_keeper_stores" -> Some Reconciling_keeper_stores
  | "recovering_transcript_tails" -> Some Recovering_transcript_tails
  | "closing_open_turns" -> Some Closing_open_turns
  | "removing_unnamed_evidence" -> Some Removing_unnamed_evidence
  | "starting_executors" -> Some Starting_executors
  | "settling_restarts" -> Some Settling_restarts
  | "activating_owner_state" -> Some Activating_owner_state
  | "starting_keeper_loops" -> Some Starting_keeper_loops
  | _ -> None

let position = function
  | Initializing -> 1
  | Restoring_records -> 2
  | Creating_server_state -> 3
  | Installing_keeper_owners -> 4
  | Restoring_shutdown_fences -> 5
  | Reconciling_keeper_stores -> 6
  | Recovering_transcript_tails -> 7
  | Closing_open_turns -> 8
  | Removing_unnamed_evidence -> 9
  | Starting_executors -> 10
  | Settling_restarts -> 11
  | Activating_owner_state -> 12
  | Starting_keeper_loops -> 13

let total = position Starting_keeper_loops

let say = function
  | Initializing -> Say.make ~ko:"서버를 시작하고 있습니다" ~en:"Starting up"
  | Restoring_records ->
      Say.make ~ko:"Keeper 설정과 실행 기록을 읽고 있습니다"
        ~en:"Reading Keeper config and run records"
  | Creating_server_state ->
      Say.make ~ko:"런타임 설정, Board, 자격 증명을 준비하고 있습니다"
        ~en:"Preparing runtime config, Board and credentials"
  | Installing_keeper_owners ->
      Say.make ~ko:"Keeper 담당을 준비하고 있습니다"
        ~en:"Preparing Keeper owners"
  | Restoring_shutdown_fences ->
      Say.make ~ko:"이전 종료 상태를 확인하고 있습니다"
        ~en:"Checking what the last shutdown left"
  | Reconciling_keeper_stores ->
      Say.make ~ko:"현재 빌드로 읽을 수 없는 Keeper 저장소를 확인하고 있습니다"
        ~en:"Checking Keeper stores this build cannot read"
  | Recovering_transcript_tails ->
      Say.make ~ko:"이전 실행에서 남은 도구 호출을 정리하고 있습니다"
        ~en:"Cleaning up tool calls left open last time"
  | Closing_open_turns ->
      Say.make ~ko:"완료되지 않은 턴을 마무리하고 있습니다" ~en:"Closing unfinished turns"
  | Removing_unnamed_evidence ->
      Say.make ~ko:"사용하지 않는 Add-on 파일을 정리하고 있습니다"
        ~en:"Deleting unused Add-on files"
  | Starting_executors ->
      Say.make ~ko:"실행기(executor)를 시작하고 있습니다" ~en:"Starting the executors"
  | Settling_restarts ->
      Say.make ~ko:"이전 실행에서 남은 작업을 정리하고 있습니다"
        ~en:"Finishing work left from the last run"
  | Activating_owner_state ->
      Say.make ~ko:"프롬프트, 도구, MCP 자산을 불러오고 있습니다"
        ~en:"Loading prompts, tools and MCP assets"
  | Starting_keeper_loops ->
      Say.make ~ko:"Keeper 루프를 시작하고 있습니다"
        ~en:"Starting the Keeper loops"

let progress step =
  Say.map (fun text -> Printf.sprintf "%s (%d/%d)" text (position step) total) (say step)
