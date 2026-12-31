(** Tool_misc_web_fetch — Fetch a URL and return cleaned text content.

    Uses [curl] via [Tool_local_runtime_http] for HTTP GET. The body is read in
    the encoding that the server or the page names ({!Page_encoding}). An HTML
    page is parsed once ({!Markup_document}) and read into headings, links, list
    items, table rows and code, or into plain words. A link to another page has
    its whole address, however the page writes it.

    Provides separate cache + rate-limit state (same env config keys as
    web_search) and optional [<title>] / [<meta name="description">]
    extraction. *)

val default_timeout_sec : int
(** Default timeout for HTTP fetch operations (seconds). *)

val valid_url : string -> bool
(** Whether a link of a page or a hit of a search is shown as a link: one whose
    scheme is [http] or [https], in any letter case. What the tool fetches
    passes the boundary {!handle} describes instead. *)

val source_host : string -> string option
(** A normalized HTTP(S) source host, with no credentials, port, path or
    query. Does not resolve the host or admit a network request. *)

type destination
(** A URL that passed the destination boundary {!handle} describes. *)

type rejection =
  | Rejected of string  (** The URL is at fault. The text says why. *)
  | Address_unjudged
      (** The host is an address, and this server could not read its own
          addresses to compare it with. *)

val validate_redirect_target : string -> (destination, rejection) result
(** [validate_redirect_target target] accepts a redirect hop only when
    it is a valid http(s) URL whose destination passes the literal
    boundary above (no loopback / private / link-local / unspecified
    address, no RFC 6761 localhost name).  Exposed so the per-hop
    boundary can be exercised without a network round trip. *)

val handle :
  ?base_path:string ->
  fits_ceiling:(string -> bool) ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  Yojson.Safe.t ->
  Tool_result.result
(** [handle ~fits_ceiling ~tool_name ~start_time args] handles [masc_web_fetch]
    tool dispatch. [fits_ceiling] says whether the reader is sent a message
    whole ({!Tool_projection.within_ceiling}). A page whose message does not fit
    comes back as a window of fewer characters than [maxChars], the most that
    fit.
    Required: [url] (string, http/https only).
    Optional: [timeout] (int, clamped to [\[1, 60\]], default {!default_timeout_sec}).
    Optional: [extractMode] ("markdown" or "text", default "markdown").
    Optional: [maxChars] (int, clamped to [\[1, 100000\]], default {!default_max_chars}),
    in the characters {!String_util.utf8_length} counts.

    On success [data] is the typed [Tool_args.ok_assoc] envelope holding:
	    - [url]: the requested URL
	    - [final_url]: final URL after validated redirects
	    - [http_status]: HTTP status code
	    - [redirect_count]: number of followed redirects
	    - [extract_mode]: output extraction mode
	    - [content_kind]: [html], [text], [json], or [xml]
	    - [extraction_source]: [article], [main], [body], [document], or
	      [raw_text]
	    - [text]: readable extracted content. Over [maxChars] it becomes a
	      deterministic head/tail window (three quarters of the budget from
	      the start, one quarter from the end, cut on line boundaries) around
	      a [\[TRUNCATED ... full_text_sha256=<sha256>\]] marker naming the
	      offloaded full text by content address. [kept_head_bytes] and
	      [total_bytes] less [kept_tail_bytes] are the offsets in it between
	      which the text was left out.
	      When the extraction carries markdown ATX headings and the offload
	      succeeded, the marker is followed by an [\[OUTLINE ...\]] block:
	      up to 32 [<byte-offset> <heading-line>] rows addressing the
	      offloaded bytes, so a reader fetches one section via
	      [keeper_artifact_read(sha256, offset, max_bytes)] instead of
	      paging blindly. Fenced-code [#] lines are excluded;
	      heading-free documents carry no outline
	    - [content_chars]: characters of [text], the marker among them
	    - [truncated]: whether output truncation was applied
	    - [full_text_sha256]: present only when truncation offloaded the
	      full extracted text into the content-addressed [Tool_blob_store]
	      ([<base>/.masc/tool_blobs/], #28820 — the store
	      [keeper_artifact_read] resolves, so the keeper lane can re-read
	      it; identical pages reuse one blob); absent when no truncation
	      happened or the offload failed — the marker then says
	      [full_text_unavailable=<reason>] instead of hiding it. The
	      server deletes such a blob when nothing wrote or read it for
	      [maintenance.jsonl_retention_days] and no record names it. A window never
	      splits a multi-byte sequence. Each successful
	      offload also appends one [masc.web_artifact.v1] fact row (sha256,
	      source_url, optional title, bytes, fetched_at) to [index.jsonl]
	      under [<base>/.masc/artifacts/web-fetch/]. The index is a
	      projection: deleting it changes no behavior, and an append
	      failure surfaces as an [\[index_unavailable=<reason>\]] marker
	      line without demoting the offload
	    - [content_type]: optional upstream content type
	    - [downloaded_bytes]: optional curl-reported download size
	    - [title]: optional, extracted from [<title>] tag
	    - [description]: optional, extracted from [<meta name="description">]
      or [og:description]

    Destination boundary: the initial URL and every redirect hop are
    rejected when they target the loopback surface, private networks
    (RFC 1918 / fc00::/7), link-local ranges, the unspecified address,
    or an RFC 6761 localhost name.  The check is literal (no DNS
    resolution), so a public hostname resolving to a private address is
    outside this boundary by contract; NAT64-embedded IPv4 literals
    (64:ff9b::/96) are likewise not unwrapped — only the standard
    IPv4-mapped form (::ffff:0:0/96) is.

    Failure classes:
    - [Workflow_rejection]: invalid or rejected URL — caller-input
      violation (blocked destinations included) — or a URL whose content is
      not text, or is text in an encoding that is not read here.
    - [Dependency_unavailable]: transport failure or upstream HTTP non-2xx.
      HTTP failures retain [upstream_http_status] in metadata and provide
      status-specific guidance. This does not establish retryability or
      authorize access to the resource. HTTP failures are not cached.
    - [Runtime_failure]: missing status, too many redirects, or no network
      context to resolve the host. *)

type 'a prepared = { source_urls : string list; publish : unit -> 'a }
(** A fetched response before publication. Inspect all sources first, then
    call [publish] once on the calling fiber. Dropping a preparation writes
    no full text, index entry or response cache entry. *)

val ready : ?source_urls:string list -> 'a -> 'a prepared
val map_prepared : ('a -> 'b) -> 'a prepared -> 'b prepared

val prepare :
  ?base_path:string ->
  fits_ceiling:(string -> bool) ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  Yojson.Safe.t ->
  Tool_result.result prepared
(** As {!handle}, with the effective URL of the page returned, including
    a cached one. Failed calls have no page. *)

type fetched
(** A page that was fetched, as [maxChars] lets it come back. A web search with
    page texts makes one answer of several, so it has them all before it sees
    how much of each fits. *)

val fetch :
  ?base_path:string ->
  tool_name:string ->
  start_time:Tool_timing.started ->
  Yojson.Safe.t ->
  (fetched prepared, Tool_result.result) result
(** The page that the arguments of {!handle} name, from the cache or from the
    site. [Error] is the failed result of {!handle}. *)

val with_full_text_stored : fetched -> fetched
(** Stores the text of a page that came back whole, so that {!answer_of} can
    cut it. The full text of a window is stored already. *)

val answer_of : fetched -> max_chars:int -> Yojson.Safe.t
(** The [data] of {!handle} with at most [max_chars] characters of the page. A
    page that came back whole and is not stored comes back whole. *)

val widest_answer :
  fits_ceiling:(string -> bool) ->
  max_chars:int ->
  store:('pages -> 'pages) ->
  answer:('pages -> max_chars:int -> Yojson.Safe.t) ->
  'pages ->
  Yojson.Safe.t
(** [answer pages ~max_chars] when [fits_ceiling] holds for its message.
    Otherwise the pages are stored with [store], and [answer] is asked with the
    most characters whose message fits. When none does, it is asked with
    [max_chars]. *)

type fetch_response =
  { http_status : int option
  ; final_url : string
  ; redirect_count : int
  ; content_type : string option
  ; downloaded_bytes : int option
  ; body : string
  }

type fetch_failure =
  | Transport_error of string
  | Http_status of int
  | No_http_status
  | Invalid_redirect of string
  | Redirect_limit_exceeded
  | Unsupported_content_type of string
  | Unsupported_encoding of string
      (** The name that the server or the page gives to its encoding. *)
  | Destination_refused of Outbound_address.host_refusal
      (** A DNS name whose resolved addresses, or whose lookup, the outbound
          policy did not admit. *)
  | Resolution_unavailable  (** No network context to resolve the host. *)

val with_http_fetch_for_test :
  (timeout_sec:int ->
   headers:(string * string) list ->
   max_response_bytes:int ->
   string ->
   (fetch_response, fetch_failure) result) ->
  (unit -> 'a) ->
  'a
(** [with_http_fetch_for_test http_fetch f] temporarily replaces the
    structured HTTP fetch boundary used by {!handle}. *)

val with_http_get_for_test :
  (timeout_sec:int ->
   headers:(string * string) list ->
   max_response_bytes:int ->
   string ->
   (int option * string, Tool_local_runtime_http.transport_failure) result) ->
  (unit -> 'a) ->
  'a
(** [with_http_get_for_test http_get f] temporarily replaces the HTTP
    GET boundary used by {!handle}, then restores the production curl
    implementation after [f] returns or raises.

    Test-only: URL validation, cache, rate-limit, status handling, HTML
    cleanup, title/description extraction, and result construction still
    run; only the external network request is replaced. *)

val artifacts_dirname : string
(** The directory fetched artifacts sit in below [<base>/.masc]. *)
