(** The page [GET /api/v1/board] answers on HTTP/1 and HTTP/2. *)

val signal_scan_cap : int
(** Upper bound on raw posts scanned per request when [?signal_only=true]
    expands its fetch window to fill [offset + limit + 1] signal posts
    (currently [2000], raised to [offset + limit + 1] when a higher offset is
    requested). When the cap is reached without exhausting the store or filling
    [offset + limit + 1] signal posts, the response sets
    [signal_scan_truncated = true]. *)

type signal_page =
  { paged : Board.post list
  ; filtered_out_count : int
  ; has_more : bool
  ; signal_scan_truncated : bool
  }

val scan_signal_page :
  ?scan_cap:int ->
  exclude_automation:bool ->
  offset:int ->
  limit:int ->
  (int -> Board.post list) ->
  signal_page
(** Scan with an expanding bounded window (starting at
    [min cap ((offset + limit + 1) * 2)] and doubling up to [cap]) until
    [offset + limit + 1] signal posts are collected, the store is exhausted
    ([List.length raw < scan_limit]), or [cap] is reached. Returns the exact
    [drop offset |> take limit] page of signal posts alongside
    [filtered_out_count] over the scanned window, [has_more], and
    [signal_scan_truncated]. *)

val payload :
  ?config:Workspace.config ->
  reader:Masc_board_handlers.Board_access.reader ->
  reaction_actor:string option ->
  Httpun.Request.t ->
  Dashboard_cache.cached_payload
(** The page for the request's query ([hearth], [sort_by], [exclude_system],
    [exclude_automation], [signal_only], [author], [limit], [offset], [voter])
    and the authenticated [reaction_actor]; a blank [hearth] or [author] is no
    filter.
    - When [signal_only=true], {!scan_signal_page} expands its bounded scan up
      to [max signal_scan_cap (offset + limit + 1)] so pages return full signal
      counts past interleaved noise and paginate consistently across offsets;
      response JSON includes [filtered_out_count], [has_more], and
      [signal_scan_truncated].
    It is kept with its serialized body and entity tag for the realtime TTL,
    after which the dashboard cache serves it stale while it recomputes. A board
    write that raises a board event drops every [board:list:] entry sooner.
    [origin] is [Timeout] when the page could not be computed in time; the body
    is then the cache's timeout envelope. *)
