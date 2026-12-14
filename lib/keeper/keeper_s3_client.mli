(** Host-side S3 / Cloudflare R2 client using AWS SigV4 ({!S3_sigv4}),
    outbound SSRF host admission ({!Outbound_address.resolve_allowed_host}),
    and pinned-address HTTPS transport ({!Masc_http_client.request}).
    Credentials stay on the host and are never returned in error strings. *)

type transport =
  { resolve : Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result
  ; send :
      resolved_addresses:Eio.Net.Ipaddr.v4v6 list ->
      max_body_bytes:int ->
      S3_sigv4.signed_request ->
      (Masc_http_client.response, Masc_http_client.failure) result
  ; now : unit -> Ptime.t option
  }

(** Override the S3 HTTP transport inside the current Eio fiber (for tests). *)
val with_transport : transport -> (unit -> 'a) -> 'a

type probe_error =
  | Endpoint_refused of string
  | Auth_failed
  | Bucket_not_found
  | Connection_failed of string

val probe_error_to_string : probe_error -> string

type transfer_error =
  | Not_found
  | Too_large
  | Different_file
  | Publication_uncertain
  | Unavailable

type listing =
  { files : (string * int) list
  ; directories : string list
  ; unavailable : string list
  }

type put_receipt =
  { name : string
  ; bytes : int
  ; sha256 : string
  }

(** Verify endpoint reachability, TLS, SigV4 authentication, bucket existence,
    and prefix list permission with a bounded [ListObjectsV2 (max-keys=1)]
    request. Rejects non-S3 HTTP 200 responses that fail XML parsing. *)
val probe :
  config:S3_sigv4.endpoint_config ->
  credentials:S3_sigv4.credentials ->
  unit ->
  (unit, probe_error) result

(** List one logical directory beneath [config.prefix] using [ListObjectsV2]
    with [delimiter="/"]. Classifies immediate files by [valid_leaf] and
    [max_bytes], matching {!Keeper_host_exchange.incoming}. *)
val list_directory :
  config:S3_sigv4.endpoint_config ->
  credentials:S3_sigv4.credentials ->
  directory:string list ->
  max_bytes:int ->
  valid_leaf:(string -> bool) ->
  unit ->
  (listing, transfer_error) result

(** Download one object bounded to [max_bytes]. *)
val get_object :
  config:S3_sigv4.endpoint_config ->
  credentials:S3_sigv4.credentials ->
  directory:string list ->
  name:string ->
  max_bytes:int ->
  unit ->
  (string, transfer_error) result

(** Exclusive object creation using [PUT] with [If-None-Match: *].
    On [412 PreconditionFailed] or [409 Conflict], fetches the existing object
    to confirm an identical-content retry or fail closed with [Different_file]. *)
val put_object_exclusive :
  config:S3_sigv4.endpoint_config ->
  credentials:S3_sigv4.credentials ->
  directory:string list ->
  name:string ->
  content:string ->
  unit ->
  (put_receipt, transfer_error) result
