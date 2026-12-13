(** The foreground provider forwards to the dedicated webhook listener.
    Its public HTTPS origin is admitted only for signed inbound delivery. *)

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
    with a public DNS name. *)

val detect_binary_in_path : ?path_env:string -> string -> string option
(** Locate an executable file in absolute [PATH] directories (plus standard
    macOS Homebrew prefixes when absent from [PATH]). Does not spawn a shell. *)

val effective_public_https_origin : unit -> string option
(** Return the currently active public [https://] origin (running webhook
    tunnel if active, otherwise {!configured_public_https_origin}). *)

val start :
  ?provider:provider ->
  local_target:string ->
  unit ->
  (unit, start_error) result
(** Start a supervised foreground webhook tunnel pointing at [local_target]
    (the dedicated webhook listener on loopback). Blocking up to the startup
    discovery timeout; invoke inside {!Systhread_host.run} from HTTP routes. *)

val stop : unit -> unit
(** Stop any running or starting webhook tunnel, clear
    {!Server_request_authority.clear_webhook_tunnel_origin}, and terminate the
    foreground child and collect its exit status. Idempotent. *)

val status_json : unit -> Yojson.Safe.t
(** Current tunnel state, active/configured public origin, scope summary, and
    installed provider availability. *)
