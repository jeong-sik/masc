(** How fast the traffic of Seoul moves, from the city's traffic centre. *)

type condition =
  | Smooth
  | Slow
  | Jammed

type speed = {
  tenths : int;  (** Of a kilometre an hour. *)
  condition : condition;
}

type t = {
  checked : float;  (** When we asked: the answer does not say when it was measured. *)
  city : speed;
  centre : speed;
}

type policy = private {
  source : string;
  valid_seconds : int;  (** Lifetime from the time of the check. *)
  ahead_seconds : int;  (** How far the sender's clock may be ahead. *)
  behind_seconds : int;  (** Maximum elapsed time since sending and maximum cache age. *)
  retry_seconds : int;  (** Minimum time between attempts to fetch a report. *)
  demand_seconds : int;  (** Longest a channel waits for a gap to be filled. *)
}

val policy : string -> (policy, string) result
(** Read the complete traffic bulletin TOML. The source must be an HTTPS
    address. All durations are whole seconds. Only the two clock tolerances
    may be zero. *)

val bulletin : policy
(** Validated policy from the bundled traffic-bulletin.toml. *)

val source : string
(** The address in {!bulletin}. *)

val most_kib : int
(** Maximum response body size in KiB, including supplied responses. *)

val check_time : float -> (unit, string) result
(** Accept finite Unix seconds from the epoch through the supported calendar. *)

type refusal =
  | Source
  | Status
  | Content_type
  | Size
  | Encoding
  | Clock
  | Freshness
  | Observation

val observe : string -> date:string -> age:string -> now:float -> (t, refusal) result
(** [date] and [age] are the headers with these names, [age] ["0"] when there
    is none. [Clock] concerns the local receipt time. [Freshness] means the
    headers are missing, malformed or outside the limits in {!bulletin}.
    The transport reports [Source], [Status] and [Content_type]. *)

val reason : refusal -> string
(** Stable station log code without response data or exception text. *)

val parse : string -> date:string -> age:string -> now:float -> (t, string) result
(** The same observation with refusals rendered by {!reason}. *)

val expires : t -> float
(** A report must finish playing by this instant. *)

val title : t -> string
(** The time in Korea when the station checked the traffic. *)

val said : condition -> string
(** The condition as the presenter says it. *)

val words : t -> string
