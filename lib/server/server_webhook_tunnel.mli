(** Supervised, webhook-only HTTPS tunnel manager for local MASC servers.

    Spawns a foreground Quick Tunnel ([cloudflared tunnel --no-autoupdate --url])
    or Tailscale Funnel ([tailscale funnel]) aimed strictly at the local
    loopback HTTP listener, parses the assigned public [https://] origin, and
    registers it with {!Server_request_authority.set_webhook_tunnel_origin}.

    Requests arriving with that tunnel [Host] are tagged
    {!Server_request_authority.Webhook_tunnel_host} and restricted at
    {!Server_http_ingress} exclusively to
    [POST /api/v1/lane-webhooks/<installation>/<binding>]. *)

type provider =
  | Cloudflared
  | Tailscale_funnel

type start_error =
  | Already_starting
  | Different_provider_running of provider
  | Binary_not_found of string
  | Invalid_local_target of string
  | Cancelled
  | Start_failed of string

val provider_to_string : provider -> string
val provider_of_string : string -> provider option
val start_error_to_string : start_error -> string

val parse_cloudflared_origin : string -> string option
(** Extract the first valid [https://<label>.trycloudflare.com] origin from
    [cloudflared] log output. *)

val parse_tailscale_funnel_origin : string -> string option
(** Extract the first valid [https://<host>.ts.net[:port]] origin from
    [tailscale funnel] foreground output. *)

val configured_public_https_origin : unit -> string option
(** Return the canonical public [https://] origin from
    {!Env_config_core.masc_http_base_url_opt} when it is explicitly configured
    and non-loopback/non-unspecified. *)

val detect_binary_in_path : ?path_env:string -> string -> string option
(** Locate an executable regular file by basename on [PATH] (plus standard
    macOS Homebrew prefixes when absent from [PATH]). Does not spawn a shell. *)

val resolve_local_target_origin : unit -> (string, string) result
(** Resolve the loopback HTTP origin ([http://127.0.0.1:<port>]) of this
    server, preferring the current fiber's cleartext [Configured_bind]
    authority and falling back to {!Env_config_core.masc_http_port}. Must be
    called on the request fiber before handing off to a worker thread. *)

val effective_public_https_origin : unit -> string option
(** Return the currently active public [https://] origin (running webhook
    tunnel if active, otherwise {!configured_public_https_origin}). *)

val start :
  ?provider:provider ->
  local_target:string ->
  unit ->
  (unit, start_error) result
(** Start a supervised foreground webhook tunnel pointing at [local_target]
    (which must be a loopback [http://] origin). Blocking up to the startup
    discovery timeout; invoke inside {!Systhread_host.run} from HTTP routes. *)

val start_with_argv_for_test :
  provider:provider ->
  local_target:string ->
  argv:string list ->
  ?startup_timeout_sec:float ->
  unit ->
  (unit, start_error) result
(** Test seam that supervises an explicit [argv] through the same startup
    parser, authority registration, pipe drainer, and reaper lifecycle without
    requiring [cloudflared] or [tailscale] to be installed on the host. *)

val stop : unit -> unit
(** Stop any running or starting webhook tunnel, clear
    {!Server_request_authority.clear_webhook_tunnel_origin}, and terminate the
    child process group. Idempotent. *)

val status_json : unit -> Yojson.Safe.t
(** Current tunnel state, active/configured public origin, scope summary, and
    installed provider availability. *)
