open Agent_core_test_deps
open Llm_provider
open Types
open Api_common

let rules =
  [ holds "tls peer: an IPv4 literal is an address" (fun () ->
      match tls_peer_of_host "127.0.0.1" with
      | Ok (Peer_ip ip) -> String.equal (Ipaddr.to_string ip) "127.0.0.1"
      | Ok (Peer_host _) | Error _ -> false)
  ; holds "tls peer: an IPv6 literal is an address" (fun () ->
      match tls_peer_of_host "::1" with
      | Ok (Peer_ip _) -> true
      | Ok (Peer_host _) | Error _ -> false)
  ; holds "tls peer: a host name is a name" (fun () ->
      match tls_peer_of_host "api.example.com" with
      | Ok (Peer_host name) -> String.equal (Domain_name.to_string name) "api.example.com"
      | Ok (Peer_ip _) | Error _ -> false)
  ; holds "tls peer: neither is an error, not a nameless handshake" (fun () ->
      match tls_peer_of_host "1.2.3.4.5" with
      | Error _ -> true
      | Ok _ -> false)
  ; holds "fresh_tool_use_id fits within 40-char OpenAI bound and stays unique" (fun () ->
      let a = fresh_tool_use_id () in
      let b = fresh_tool_use_id () in
      String.starts_with ~prefix:"call_agent_core_" a
      && String.starts_with ~prefix:"call_agent_core_" b
      && String.length a <= Tool_call_id_wire.openai_max_length
      && String.length b <= Tool_call_id_wire.openai_max_length
      && not (String.equal a b)
      && String.equal (Tool_call_id_wire.wire_id_for_openai a) a
      && String.equal (Tool_call_id_wire.wire_id_for_anthropic a) a)
  ]
;;

let suites = [ "api_common", rules ]
