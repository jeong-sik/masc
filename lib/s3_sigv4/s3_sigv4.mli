(** Pure AWS Signature Version 4 signing, configuration validation, and
    streaming XML response parsing for AWS S3, Cloudflare R2, and S3-compatible
    object storage. Performs no network or filesystem I/O. *)

type provider =
  | Cloudflare_r2
  | Aws_s3
  | S3_compatible

val provider_to_string : provider -> string
val provider_of_string : string -> provider option

type addressing =
  | Path_style
  | Virtual_hosted

type endpoint_config =
  { provider : provider
  ; endpoint : string
  ; region : string
  ; bucket : string
  ; prefix : string option
  ; addressing : addressing
  }

type credentials =
  { access_key_id : string
  ; secret_access_key : string
  }

type config_error =
  | Invalid_endpoint
  | Invalid_bucket
  | Invalid_region
  | Invalid_prefix
  | Invalid_credentials

val config_error_to_string : config_error -> string

(** Validate and normalize an S3/R2 endpoint configuration.
    Requires an HTTPS endpoint without userinfo, query, fragment, or path;
    valid S3 bucket syntax; lowercase region slug; and clean optional prefix
    segments without leading/trailing slashes or traversal components. *)
val validate_config :
  provider:provider ->
  endpoint:string ->
  region:string ->
  bucket:string ->
  ?prefix:string ->
  ?addressing:addressing ->
  unit ->
  (endpoint_config, config_error) result

(** Validate non-empty access key ID and secret access key without control
    characters or line breaks. *)
val validate_credentials :
  access_key_id:string ->
  secret_access_key:string ->
  (credentials, config_error) result

(** Non-secret display suffix for an access key ID (e.g. ["****1234"], or
    ["****"] for keys shorter than 8 characters). Never returns the full key. *)
val access_key_hint : string -> string

(** Human-readable bucket location URI ([s3://<bucket>] or
    [s3://<bucket>/<prefix>]). *)
val display_uri : endpoint_config -> string

(** Build the normalized S3 key prefix ending in ['/'] for a logical directory
    list beneath [config.prefix], or [""] for the bucket root. *)
val directory_prefix : endpoint_config -> directory:string list -> string

(** Build the full S3 object key for [name] inside [directory] beneath
    [config.prefix]. *)
val object_key : endpoint_config -> directory:string list -> name:string -> string

(** RFC 3986 percent-encoding used by AWS SigV4 (unreserved [A-Za-z0-9-_.~],
    uppercase hex escapes). When [encode_slash] is [false], ['/'] is kept. *)
val uri_encode : encode_slash:bool -> string -> string

type http_method =
  | GET
  | PUT
  | HEAD
  | DELETE

val http_method_to_string : http_method -> string

type signed_request =
  { method_ : http_method
  ; url : string
  ; host : string
  ; headers : (string * string) list
  ; body : string
  }

(** Produce an AWS Signature Version 4 ([AWS4-HMAC-SHA256]) signed HTTP request
    with a cryptographically hashed payload (never [UNSIGNED-PAYLOAD]). *)
val sign_request :
  now:Ptime.t ->
  config:endpoint_config ->
  credentials:credentials ->
  method_:http_method ->
  key:string ->
  ?query:(string * string) list ->
  ?extra_headers:(string * string) list ->
  ?body:string ->
  unit ->
  signed_request

(** Build a signed [ListObjectsV2] request. *)
val build_list_objects_v2 :
  now:Ptime.t ->
  config:endpoint_config ->
  credentials:credentials ->
  prefix:string ->
  ?delimiter:string ->
  max_keys:int ->
  ?continuation_token:string ->
  unit ->
  signed_request

(** Build a signed [GetObject] request. *)
val build_get_object :
  now:Ptime.t ->
  config:endpoint_config ->
  credentials:credentials ->
  key:string ->
  unit ->
  signed_request

(** Build a signed conditional [PutObject] request with [If-None-Match: *] for
    exclusive creation (supported by AWS S3 and Cloudflare R2). *)
val build_put_object_exclusive :
  now:Ptime.t ->
  config:endpoint_config ->
  credentials:credentials ->
  key:string ->
  body:string ->
  unit ->
  signed_request

type list_entry =
  { key : string
  ; size : int
  }

type list_result =
  { objects : list_entry list
  ; common_prefixes : string list
  ; is_truncated : bool
  ; next_continuation_token : string option
  }

type s3_error =
  { code : string
  ; message : string
  }

(** Streaming XML parser for S3 [ListObjectsV2] ([ListBucketResult]) responses.
    Refuses DTD declarations, malformed XML, excessive nesting, and unbounded
    entry counts. Preserves exact whitespace inside keys and prefixes. *)
val parse_list_objects_v2 : string -> (list_result, string) result

(** Streaming XML parser for S3 [<Error>] response bodies. Returns [None] when
    the body is not a valid S3 error document. Never echoes request headers or
    credentials. *)
val parse_error : string -> s3_error option
