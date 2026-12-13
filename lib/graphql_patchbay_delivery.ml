module Schema = Graphql.Schema
module E = Patchbay_engine
module FC = Patchbay_first_class

(* GraphQL enum values must compare by physical equality. Receiver text may
   contain credentials, host paths or provider responses. Keep it out of
   both the enum and the recovery guidance. *)
type status =
  | Ready
  | Receiver_refused
  | Awaiting_receipt
  | Outcome_unknown
  | Authority_unverified
  | Authority_unavailable
  | Authority_changed
  | Worker_not_ready
  | Request_target_conflict
[@@deriving enumerate]

let status_name = function
  | Ready -> "READY"
  | Receiver_refused -> "RECEIVER_REFUSED"
  | Awaiting_receipt -> "AWAITING_RECEIPT"
  | Outcome_unknown -> "OUTCOME_UNKNOWN"
  | Authority_unverified -> "AUTHORITY_UNVERIFIED"
  | Authority_unavailable -> "AUTHORITY_UNAVAILABLE"
  | Authority_changed -> "AUTHORITY_CHANGED"
  | Worker_not_ready -> "WORKER_NOT_READY"
  | Request_target_conflict -> "REQUEST_TARGET_CONFLICT"

let status = function
  | E.Ready -> Ready
  | E.Receiver_refused _ -> Receiver_refused
  | E.Awaiting_receipt _ -> Awaiting_receipt
  | E.Outcome_unknown _ -> Outcome_unknown
  | E.Addon_act_held E.Authority_unverified -> Authority_unverified
  | E.Addon_act_held E.Authority_unavailable -> Authority_unavailable
  | E.Addon_act_held E.Authority_changed -> Authority_changed
  | E.Addon_act_held E.Worker_not_ready -> Worker_not_ready
  | E.Addon_act_held E.Request_target_conflict -> Request_target_conflict

let target = function
  | E.Keeper { name; _ } -> FC.module_addr_to_string (FC.Mod_keeper name)
  | E.Fusion { preset; _ } -> FC.module_addr_to_string (FC.Mod_fusion preset)
  | E.Addon_refresh { run_id; installation_id }
  | E.Addon_observation { run_id; installation_id; _ } ->
      FC.in_jack_to_string
        { target = Mod_addon { run_id; installation_id }; port = In_addon_refresh }
  | E.Addon_act { run_id; installation_id; action_id; _ } ->
      FC.in_jack_to_string
        { target = Mod_addon { run_id; installation_id }; port = In_addon_act action_id }

let refusal_hint = function
  | E.Keeper { wake = FC.Wake_carry; _ } ->
      "수신 Keeper의 접근 권한과 다음 턴에 동봉할 내용의 저장 상태를 확인하세요."
  | E.Keeper { wake = FC.Wake_steer | FC.Wake_now | FC.Wake_at_tick; _ } ->
      "수신 Keeper의 접근 권한과 깨움 예약을 확인하세요."
  | E.Addon_refresh _ ->
      "설치한 Add-on에 실행 중인 인스턴스가 있는지 확인하세요."
  | E.Addon_observation _ ->
      "Add-on 인스턴스의 관찰 요청과 워커 상태를 확인하세요."
  | E.Addon_act _ ->
      "Add-on 설치 상태와 요청한 동작의 영수증을 확인하세요."
  | E.Fusion _ ->
      "Fusion 프리셋과 심의에 필요한 입력을 확인하세요."

let detail (row : E.pending_delivery) =
  match row.status with
  | E.Ready -> None
  | E.Addon_act_held E.Authority_unverified ->
      Some "요청 당시 실행 권한을 확인할 수 없어 자동으로 다시 보내지 않습니다. 원래 요청과 연결 권한을 확인하세요."
  | E.Addon_act_held E.Authority_unavailable ->
      Some "원래 연결의 권한 정보를 읽을 수 없습니다. 설치와 권한 저장소를 확인하세요."
  | E.Addon_act_held E.Authority_changed ->
      Some "실행 패키지나 연결 권한이 바뀌었습니다. 이전 요청은 변경된 연결로 보내지 않습니다."
  | E.Addon_act_held E.Worker_not_ready ->
      Some "워커가 요청을 받기 전에 대기 중입니다. 준비되면 원래 권한으로 다시 확인합니다."
  | E.Addon_act_held E.Request_target_conflict ->
      Some "같은 요청 번호가 다른 수신처나 입력에 쓰였습니다. 기존 영수증과 배선을 확인하세요. 자동으로 다시 보내지 않습니다."
  | E.Receiver_refused _ -> Some (refusal_hint row.target)
  | E.Awaiting_receipt _ ->
      Some "새로 요청하기 전에 수신자가 처리 중인 작업과 영수증을 확인하세요."
  | E.Outcome_unknown _ ->
      Some "이미 실행됐을 수 있어 자동으로 다시 보내지 않습니다. 수신 기록을 확인하세요."

let make_type () =
  let status_typ =
    Schema.enum "PatchbayDeliveryStatus"
      ~values:(List.map (fun v -> Schema.enum_value (status_name v) ~value:v) all_of_status)
  in
  let text_field name read =
    Schema.field name ~typ:(Schema.non_null Schema.string) ~args:Schema.Arg.[]
      ~resolve:(fun _ (row : E.pending_delivery) -> read row)
  in
  let jack name read =
    Schema.field name ~typ:Schema.string ~args:Schema.Arg.[]
      ~resolve:(fun _ (row : E.pending_delivery) -> Option.map read row.endpoints)
  in
  Schema.obj "PatchbayPendingDelivery"
    ~fields:
      [ text_field "deliveryId" (fun row -> string_of_int row.id)
      ; text_field "patchId" (fun row -> row.primary.ref_patch_id)
      ; text_field "cableId" (fun row -> row.primary.ref_cable_id)
      ; jack "fromJack" (fun (source, _) -> FC.out_jack_to_string source)
      ; jack "toJack" (fun (_, destination) -> FC.in_jack_to_string destination)
      ; Schema.field "plannedAt" ~typ:(Schema.non_null Schema.float) ~args:Schema.Arg.[]
          ~resolve:(fun _ (row : E.pending_delivery) -> row.planned_at)
      ; text_field "eventId" (fun row -> row.event.event_id)
      ; text_field "target" (fun row -> target row.target)
      ; Schema.field "status" ~typ:(Schema.non_null status_typ) ~args:Schema.Arg.[]
          ~resolve:(fun _ (row : E.pending_delivery) -> status row.status)
      ; Schema.field "detail" ~typ:Schema.string ~args:Schema.Arg.[]
          ~resolve:(fun _ -> detail)
      ]
