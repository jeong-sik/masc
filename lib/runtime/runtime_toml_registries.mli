(** The registry tables of the Runtime TOML parser that sit beside the
    provider layers: SSH exec endpoints, egress allowlists and LSP
    servers. *)

open Runtime_toml_base

val parse_egress_allowlists :
  Otoml.t ->
  (Egress_allowlist.t list, parse_error list) result

val parse_exec_endpoints :
  Otoml.t ->
  ((Exec_ssh_endpoint.t * string option) list, parse_error list) result
(** Each [\[exec.ssh.endpoints.<name>\]] table with its [note], the
    operator's words for whoever picks an endpoint. The note is beside the
    endpoint, not in it: {!Exec_ssh_endpoint.t} identifies the endpoint to
    probe records, session limits and approval inputs, which a reworded note
    must not restart. *)

val parse_lsp_servers :
  Otoml.t ->
  ((string * (string * string list)) list,
   parse_error list)
  result
