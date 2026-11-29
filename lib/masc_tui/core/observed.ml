type freshness = Fresh | Stale

let equal_freshness a b =
  match a, b with
  | Fresh, Fresh | Stale, Stale -> true
  | Fresh, Stale | Stale, Fresh -> false

let freshness_is_stale = function
  | Fresh -> false
  | Stale -> true

type 'a t =
  | Loading of { since_ns : Clock.Mono.t }
  | Value of { data : 'a; observed_at : Clock.Mono.t; freshness : freshness }
  | Absent
  | Unreported
  | Failed of { reason : string; retryable : bool; at : Clock.Mono.t }

let loading ~since_ns = Loading { since_ns }
let value ~observed_at ?(freshness = Fresh) data = Value { data; observed_at; freshness }
let absent = Absent
let unreported = Unreported
let failed ~reason ~retryable ~at = Failed { reason; retryable; at }

let fetch_failed ~reason ~retryable ~at = function
  | Value { data; observed_at; freshness = _ } -> Value { data; observed_at; freshness = Stale }
  | Loading _ | Absent | Unreported | Failed _ -> Failed { reason; retryable; at }

let map f = function
  | Loading { since_ns } -> Loading { since_ns }
  | Value { data; observed_at; freshness } ->
      Value { data = f data; observed_at; freshness }
  | Absent -> Absent
  | Unreported -> Unreported
  | Failed { reason; retryable; at } -> Failed { reason; retryable; at }

let bind t f =
  match t with
  | Loading { since_ns } -> Loading { since_ns }
  | Value { data; observed_at = _; freshness = _ } -> f data
  | Absent -> Absent
  | Unreported -> Unreported
  | Failed { reason; retryable; at } -> Failed { reason; retryable; at }

let to_option = function
  | Value { data; observed_at = _; freshness = _ } -> Some data
  | Loading _ | Absent | Unreported | Failed _ -> None

let is_loading = function
  | Loading _ -> true
  | Value _ | Absent | Unreported | Failed _ -> false

let is_value = function
  | Value _ -> true
  | Loading _ | Absent | Unreported | Failed _ -> false

let is_stale = function
  | Value { freshness; data = _; observed_at = _ } -> freshness_is_stale freshness
  | Loading _ | Absent | Unreported | Failed _ -> false

let is_failed = function
  | Failed _ -> true
  | Loading _ | Value _ | Absent | Unreported -> false

let mark_stale = function
  | Value { data; observed_at; freshness = _ } ->
      Value { data; observed_at; freshness = Stale }
  | Failed { reason; retryable = _; at } -> Failed { reason; retryable = true; at }
  | (Loading _ | Absent | Unreported) as other -> other

let observed_at = function
  | Value { observed_at; data = _; freshness = _ } -> Some observed_at
  | Loading _ | Absent | Unreported | Failed _ -> None

let equal eq a b =
  match a, b with
  | Loading l1, Loading l2 -> Clock.Mono.equal l1.since_ns l2.since_ns
  | Value v1, Value v2 ->
      eq v1.data v2.data
      && Clock.Mono.equal v1.observed_at v2.observed_at
      && equal_freshness v1.freshness v2.freshness
  | Absent, Absent | Unreported, Unreported -> true
  | Failed f1, Failed f2 ->
      String.equal f1.reason f2.reason
      && Bool.equal f1.retryable f2.retryable
      && Clock.Mono.equal f1.at f2.at
  | Loading _, (Value _ | Absent | Unreported | Failed _)
  | Value _, (Loading _ | Absent | Unreported | Failed _)
  | Absent, (Loading _ | Value _ | Unreported | Failed _)
  | Unreported, (Loading _ | Value _ | Absent | Failed _)
  | Failed _, (Loading _ | Value _ | Absent | Unreported) ->
      false
