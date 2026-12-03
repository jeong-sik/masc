(** Project a workspace health line from a mission briefing payload. The line
    contains the workspace health word, Keeper directory listing state, and
    the number of Keepers whose state cannot be read *)

val of_briefing : Yojson.Safe.t -> Yojson.Safe.t
(** [{"workspace_health", "keepers_listing", "unreadable_keepers"}] of a
    briefing answer. A briefing without these fields gives an [Error]-shaped
    line ([{"error": ...}]), which the reader reports. *)

val observe : base_path:string -> Yojson.Safe.t -> unit
(** Observe a briefing answer. Announces
    [workspace_health] when its line differs from the last one observed. *)
