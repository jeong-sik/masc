type freshness = Fresh | Stale

let equal_freshness a b =
  match a, b with
  | Fresh, Fresh | Stale, Stale -> true
  | Fresh, Stale | Stale, Fresh -> false

let freshness_is_stale = function
  | Fresh -> false
  | Stale -> true

type read = { epoch : Epoch.t; since_ns : Clock.Mono.t; deadline_ns : Clock.Mono.t }

let read ~epoch ~since_ns ~deadline_ns = { epoch; since_ns; deadline_ns }

let equal_read a b =
  Epoch.equal a.epoch b.epoch
  && Clock.Mono.equal a.since_ns b.since_ns
  && Clock.Mono.equal a.deadline_ns b.deadline_ns

type failure = { reason : string; retryable : bool; at : Clock.Mono.t }

let equal_failure a b =
  String.equal a.reason b.reason
  && Bool.equal a.retryable b.retryable
  && Clock.Mono.equal a.at b.at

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

let loading read = Loading read
let absent = Absent
let unreported = Unreported
let failed ~reason ~retryable ~at = Failed { reason; retryable; at }

type 'a answer = { data : 'a; observed_at : Clock.Mono.t }

let answer ~observed_at data = { data; observed_at }

let settle (answer : 'a answer) (_ : 'a t) =
  Value
    { data = answer.data; observed_at = answer.observed_at; freshness = Fresh; reading = Idle }

let known ~observed_at data = Value { data; observed_at; freshness = Fresh; reading = Idle }

let fetch_failed ~reason ~retryable ~at = function
  | Value { data; observed_at; freshness = _; reading } ->
      Value { data; observed_at; freshness = Stale; reading }
  | Loading _ | Absent | Unreported | Failed _ -> Failed { reason; retryable; at }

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

let mark_stale = function
  | Value { data; observed_at; freshness = _; reading } ->
      Value { data; observed_at; freshness = Stale; reading }
  | Failed failure -> Failed { failure with retryable = true }
  | (Loading _ | Absent | Unreported) as other -> other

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
