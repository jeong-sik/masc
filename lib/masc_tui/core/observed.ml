type freshness = Fresh | Stale

let equal_freshness a b =
  match a, b with
  | Fresh, Fresh | Stale, Stale -> true
  | Fresh, Stale | Stale, Fresh -> false

let freshness_is_stale = function
  | Fresh -> false
  | Stale -> true

type read = {
  epoch : Epoch.t;
  since_ns : Clock.Mono.t;
  deadline_ns : Clock.Mono.t;
  invalidated : bool;
}

let read ~epoch ~since_ns ~deadline_ns = { epoch; since_ns; deadline_ns; invalidated = false }

let equal_read a b =
  Epoch.equal a.epoch b.epoch
  && Clock.Mono.equal a.since_ns b.since_ns
  && Clock.Mono.equal a.deadline_ns b.deadline_ns
  && Bool.equal a.invalidated b.invalidated

let read_is_current ~epoch ~now r =
  Epoch.equal r.epoch epoch && Clock.Mono.compare now r.deadline_ns < 0

type server_refusal =
  | Workspace_precondition
  | Server_starting of Server_boot.step option
  | Sandbox_not_running

type failure = {
  reason : string;
  retryable : bool;
  at : Clock.Mono.t;
  server_refusal : (server_refusal * Say.t) option;
}

let failure ~reason ~retryable ~at = { reason; retryable; at; server_refusal = None }

let refused ~request refusal ~detail ~retryable ~at =
  { reason = detail; retryable; at; server_refusal = Some (refusal, request) }

let refusal_reason = function
  | Workspace_precondition ->
      Say.make ~ko:"작업 공간 조건 불일치" ~en:"Workspace condition did not match"
  | Server_starting step ->
      let starting = Say.make ~ko:"서버 시작 중" ~en:"Server is starting" in
      (match step with
       | None -> starting
       | Some step -> Say.concat ~sep:" · " [ starting; Server_boot.progress step ])
  | Sandbox_not_running ->
      Say.make
        ~ko:"Keeper 샌드박스가 실행 중이 아닙니다 · 중지된 VM을 자동 부팅하지 않음"
        ~en:"Keeper sandbox is not running · stopped VMs are not auto-booted"

let refusal_notice failure =
  Option.map
    (fun (refusal, request) ->
      match refusal with
      | Sandbox_not_running -> refusal_reason refusal
      | Workspace_precondition | Server_starting _ ->
          Say.concat ~sep:" · "
            [ refusal_reason refusal;
              Say.concat ~sep:" "
                [ request; Say.make ~ko:"요청 거절됨" ~en:"declined by server" ] ])
    failure.server_refusal

let equal_server_refusal (a, request_a) (b, request_b) =
  a = b && Say.equal request_a request_b

let equal_failure a b =
  String.equal a.reason b.reason
  && Bool.equal a.retryable b.retryable
  && Clock.Mono.equal a.at b.at
  && Option.equal equal_server_refusal a.server_refusal b.server_refusal

type reading = Idle | Reading of read | Read_failed of failure

let equal_reading a b =
  match a, b with
  | Idle, Idle -> true
  | Reading r1, Reading r2 -> equal_read r1 r2
  | Read_failed f1, Read_failed f2 -> equal_failure f1 f2
  | Idle, (Reading _ | Read_failed _)
  | Reading _, (Idle | Read_failed _)
  | Read_failed _, (Idle | Reading _) ->
      false

type +'a t =
  | Loading of read
  | Value of {
      data : 'a;
      observed_at : Clock.Mono.t;
      freshness : freshness;
      reading : reading;
    }
  | Absent
  | Unreported
  | Failed of failure

let absent = Absent
let unreported = Unreported
let failed ~reason ~retryable ~at = Failed (failure ~reason ~retryable ~at)

type 'a answer =
  | Data of { data : 'a; observed_at : Clock.Mono.t }
  | No_item
  | Failure of failure
  | Not_ready

let answer ~observed_at data = Data { data; observed_at }
let answer_absent = No_item
let answer_failed failure = Failure failure
let answer_not_ready = Not_ready

(* Whether a notice came while the read the slot waits on was out. *)
let noticed = function
  | Loading r | Value { reading = Reading r; data = _; observed_at = _; freshness = _ } ->
      r.invalidated
  | Value { reading = Idle | Read_failed _; data = _; observed_at = _; freshness = _ }
  | Absent | Unreported | Failed _ ->
      false

let without_value = function
  | Value { reading = Reading r; data = _; observed_at = _; freshness = _ } -> Loading r
  | Value { reading = Idle | Read_failed _; data = _; observed_at = _; freshness = _ } ->
      Unreported
  | (Loading _ | Absent | Unreported | Failed _) as held -> held

let settle answer held =
  let noticed = noticed held in
  match answer with
  | Data { data; observed_at } ->
      Value { data; observed_at; freshness = (if noticed then Stale else Fresh); reading = Idle }
  | No_item -> if noticed then Unreported else Absent
  | Failure failure -> (
      (* A notice during the read makes the next read a different question, so
         it may succeed even when this failure says it would not. *)
      let failure = if noticed then { failure with retryable = true } else failure in
      match held with
      | Value v -> Value { v with freshness = Stale; reading = Read_failed failure }
      | Loading _ | Absent | Unreported | Failed _ -> Failed failure)
  | Not_ready -> (
      match held with
      | Value v -> Value { v with freshness = Stale; reading = Idle }
      | Loading _ -> Unreported
      | Failed failure -> Failed { failure with retryable = true }
      | (Absent | Unreported) as other -> other)

let known ~observed_at data = Value { data; observed_at; freshness = Fresh; reading = Idle }

let reserve next held =
  match held with
  | Unreported | Absent | Failed _ -> Loading next
  | Loading r -> if read_is_current ~epoch:next.epoch ~now:next.since_ns r then held else Loading next
  | Value v -> (
      match v.reading with
      | Reading r when read_is_current ~epoch:next.epoch ~now:next.since_ns r -> held
      | Reading _ | Idle | Read_failed _ -> Value { v with reading = Reading next })

let supersede next held =
  match held with
  | Unreported | Absent | Failed _ | Loading _ -> Loading next
  | Value v -> Value { v with reading = Reading next }

(* A page reaches the store past the guard that drops older reads, so its
   read takes the slot, whether it is the read out or a newer one. A notice
   the slot recorded stays: the store cannot tell whether it came before or
   after the newer read went out, and one more read costs less than a lost
   notice. *)
let extend next held =
  match held with
  | Loading r -> Loading { next with invalidated = r.invalidated }
  | Value v -> (
      match v.reading with
      | Reading r -> Value { v with reading = Reading { next with invalidated = r.invalidated } }
      | Idle | Read_failed _ -> supersede next held)
  | Unreported | Absent | Failed _ -> supersede next held

let map f = function
  | Loading read -> Loading read
  | Value { data; observed_at; freshness; reading } ->
      Value { data = f data; observed_at; freshness; reading }
  | Absent -> Absent
  | Unreported -> Unreported
  | Failed failure -> Failed failure

let bind t f =
  match t with
  | Loading read -> Loading read
  | Value { data; observed_at = _; freshness = _; reading = _ } -> f data
  | Absent -> Absent
  | Unreported -> Unreported
  | Failed failure -> Failed failure

let to_option = function
  | Value { data; observed_at = _; freshness = _; reading = _ } -> Some data
  | Loading _ | Absent | Unreported | Failed _ -> None

let is_loading = function
  | Loading _ -> true
  | Value _ | Absent | Unreported | Failed _ -> false

let is_value = function
  | Value _ -> true
  | Loading _ | Absent | Unreported | Failed _ -> false

let is_stale = function
  | Value { freshness; data = _; observed_at = _; reading = _ } -> freshness_is_stale freshness
  | Loading _ | Absent | Unreported | Failed _ -> false

let is_failed = function
  | Failed _ -> true
  | Loading _ | Value _ | Absent | Unreported -> false

let read_failure = function
  | Failed failure | Value { reading = Read_failed failure; _ } -> Some failure
  | Value { reading = (Idle | Reading _); _ } | Loading _ | Absent | Unreported -> None

let invalidate = function
  | Value v ->
      let reading =
        match v.reading with
        | Idle -> Idle
        | Reading r -> Reading { r with invalidated = true }
        | Read_failed failure -> Read_failed { failure with retryable = true }
      in
      Value { v with freshness = Stale; reading }
  | Loading r -> Loading { r with invalidated = true }
  | Failed failure -> Failed { failure with retryable = true }
  | (Absent | Unreported) as other -> other

let observed_at = function
  | Value { observed_at; data = _; freshness = _; reading = _ } -> Some observed_at
  | Loading _ | Absent | Unreported | Failed _ -> None

let equal eq a b =
  match a, b with
  | Loading r1, Loading r2 -> equal_read r1 r2
  | Value v1, Value v2 ->
      eq v1.data v2.data
      && Clock.Mono.equal v1.observed_at v2.observed_at
      && equal_freshness v1.freshness v2.freshness
      && equal_reading v1.reading v2.reading
  | Absent, Absent | Unreported, Unreported -> true
  | Failed f1, Failed f2 -> equal_failure f1 f2
  | Loading _, (Value _ | Absent | Unreported | Failed _)
  | Value _, (Loading _ | Absent | Unreported | Failed _)
  | Absent, (Loading _ | Value _ | Unreported | Failed _)
  | Unreported, (Loading _ | Value _ | Absent | Failed _)
  | Failed _, (Loading _ | Value _ | Absent | Unreported) ->
      false
